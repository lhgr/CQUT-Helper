import 'dart:convert';

import 'package:dio/dio.dart';

import 'diagnostic_error.dart';

const _sensitiveField =
    r'password|passwd|token|secret|cookie|authorization|csrf|^pwd$|^pass$|^sid$|^ticket$|^stuno$|^student_?(id|no)$|^account$|user_?id$';
final _sensitive = RegExp(_sensitiveField, caseSensitive: false);
final _body = RegExp(
  r'^(request_body|response_body|body|payload|data|courses|schedule_data|stack|log_file)$',
  caseSensitive: false,
);
final _jwt = RegExp(r'eyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+');
final _identifier = RegExp(r'[^A-Za-z0-9_.:-]');

bool isDiagnosticCancellation(Object? error) =>
    error is DioException && error.type == DioExceptionType.cancel;

bool canLinkDiagnosticError(Object value) =>
    value is! String && value is! num && value is! bool && value is! Record;

String diagnosticIdentifier(String value) {
  final safe = value.replaceAll(_identifier, '_');
  return safe.length <= 128 ? safe : safe.substring(0, 128);
}

String boundedDiagnosticText(String value, int maxBytes) {
  final safe = sanitizeDiagnosticText(value).replaceAll(_jwt, '<jwt:redacted>');
  if (utf8.encode(jsonEncode(safe)).length <= maxBytes) return safe;
  const marker = '…[截断]';
  var bytes = utf8.encode(jsonEncode(marker)).length;
  final text = StringBuffer();
  for (final rune in safe.runes) {
    final char = String.fromCharCode(rune);
    bytes += utf8.encode(jsonEncode(char)).length - 2;
    if (bytes > maxBytes) break;
    text.write(char);
  }
  return '$text$marker';
}

Map<String, Object?> sanitizeDiagnosticFields(Map<String, Object?> fields) {
  Object? sanitize(Object? value, String key, int depth) {
    if (_sensitive.hasMatch(key)) return '<redacted>';
    if (_body.hasMatch(key)) return '<omitted>';
    if (depth > 4) return '<depth limited>';
    if (value == null || value is bool) return value;
    if (value is num) return value.isFinite ? value : null;
    if (value is Map) {
      return {
        for (final entry in value.entries.take(24))
          boundedDiagnosticText(entry.key.toString(), 128): sanitize(
            entry.value,
            entry.key.toString(),
            depth + 1,
          ),
      };
    }
    if (value is Iterable) {
      return value
          .take(16)
          .map((item) => sanitize(item, '', depth + 1))
          .toList();
    }
    return boundedDiagnosticText(value.toString(), 1024);
  }

  const byteBudget = 4 * 1024;
  final result = <String, Object?>{};
  var bytes = 0;
  for (final field in fields.entries.take(48)) {
    final key = boundedDiagnosticText(field.key, 128);
    final value = sanitize(field.value, field.key, 0);
    final size =
        utf8.encode(jsonEncode(key)).length +
        utf8.encode(jsonEncode(value)).length +
        2;
    if (bytes + size > byteBudget) {
      result['fields_truncated'] = true;
      continue;
    }
    bytes += size;
    result[key] = value;
  }
  return result;
}

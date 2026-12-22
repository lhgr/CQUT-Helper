import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'jwxt_session.dart';

class JwxtQueryVerificationException implements Exception {
  const JwxtQueryVerificationException();
}

typedef JwxtQueryOption = ({String value, String label});

class JwxtQueryForm {
  const JwxtQueryForm(this.uri, this.html);

  final Uri uri;
  final String html;

  ({List<JwxtQueryOption> options, String selected}) select(String id) {
    for (final select in _selectPattern.allMatches(html)) {
      if (_attributes(select[1]!)['id'] != id) continue;
      final options = <JwxtQueryOption>[];
      String? selected;
      for (final option in _optionPattern.allMatches(select[2]!)) {
        final attrs = _attributes(option[1]!);
        final label = _decodeHtml(option[2]!.trim());
        final value = attrs['value'] ?? label;
        if (attrs.containsKey('selected')) selected = value;
        if (!attrs.containsKey('disabled')) {
          options.add((value: value, label: label));
        }
      }
      if (options.isEmpty) break;
      return (
        options: List.unmodifiable(options),
        selected: selected ?? options.first.value,
      );
    }
    throw const FormatException('教务查询选项格式有误');
  }

  String? value(String id) {
    for (final input in _inputPattern.allMatches(html)) {
      final attrs = _attributes(input[1]!);
      if (attrs['id'] == id) return attrs['value'];
    }
    return null;
  }

  static final _selectPattern = RegExp(
    r'<select\b([^>]*)>(.*?)</select\s*>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _optionPattern = RegExp(
    r'<option\b([^>]*)>(.*?)</option\s*>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _inputPattern = RegExp(
    r'<input\b([^>]*)>',
    caseSensitive: false,
  );
  static final _attributePattern = RegExp(
    r'''([^\s=/>]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?''',
  );

  static Map<String, String> _attributes(String source) => {
    for (final match in _attributePattern.allMatches(source))
      match[1]!.toLowerCase(): _decodeHtml(
        match[2] ?? match[3] ?? match[4] ?? '',
      ),
  };

  static String _decodeHtml(String source) => source.replaceAllMapped(
    RegExp(
      r'&(#x[0-9a-f]+|#\d+|amp|quot|apos|lt|gt|nbsp);',
      caseSensitive: false,
    ),
    (match) {
      final entity = match[1]!.toLowerCase();
      return switch (entity) {
        'amp' => '&',
        'quot' => '"',
        'apos' => "'",
        'lt' => '<',
        'gt' => '>',
        'nbsp' => ' ',
        _ => String.fromCharCode(
          entity.startsWith('#x')
              ? int.parse(entity.substring(2), radix: 16)
              : int.parse(entity.substring(1)),
        ),
      };
    },
  );
}

class JwxtQueryGrid {
  const JwxtQueryGrid(this._session);

  final JwxtSession _session;
  static const host = 'https://jwxt.cqut.edu.cn';

  Future<JwxtQueryForm> open(String path) async {
    final uri = Uri.parse('$host$path');
    final response = await _session.getFollowingRedirects(uri.toString());
    _checkResponse(response);
    final body = response.data;
    if (response.realUri.path != uri.path || body is! String) {
      throw const FormatException('教务查询页面无法读取');
    }
    return JwxtQueryForm(response.realUri, body);
  }

  Future<Map<String, dynamic>> json(
    String path,
    JwxtQueryForm form,
    Map<String, String> parameters, {
    bool post = true,
  }) async {
    final decoded = await _jsonValue(path, form, parameters, post: post);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('教务查询返回数据格式有误');
    }
    return decoded;
  }

  Future<List<Map<String, dynamic>>> jsonList(
    String path,
    JwxtQueryForm form,
    Map<String, String> parameters,
  ) async {
    final decoded = await _jsonValue(path, form, parameters, post: true);
    if (decoded is! List ||
        decoded.any((row) => row is! Map<String, dynamic>)) {
      throw const FormatException('教务查询返回列表格式有误');
    }
    return decoded.cast<Map<String, dynamic>>();
  }

  Future<dynamic> _jsonValue(
    String path,
    JwxtQueryForm form,
    Map<String, String> parameters, {
    required bool post,
  }) async {
    final options = Options(
      contentType: Headers.formUrlEncodedContentType,
      headers: {
        'Origin': host,
        'Referer': form.uri.toString(),
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
    final url = '$host$path';
    final token = form.value('csrftoken');
    final response = post
        ? await _session.dio.post<dynamic>(
            url,
            data: {...parameters, 'csrftoken': ?token},
            options: options,
          )
        : await _session.dio.get<dynamic>(
            url,
            queryParameters: parameters,
            options: options,
          );
    _checkResponse(response);
    final data = response.data;
    return data is String ? jsonDecode(data) : data;
  }

  Future<List<T>> allRows<T>(
    String path,
    JwxtQueryForm form,
    Map<String, String> parameters,
    T Function(Map<String, dynamic>) parse,
  ) async {
    final result = <T>[];
    var pageCount = 1;
    int? total;
    for (var page = 1; page <= pageCount; page++) {
      final data = await json(path, form, {
        ...parameters,
        '_search': 'false',
        'nd': '${DateTime.now().millisecondsSinceEpoch}',
        'queryModel.showCount': '100',
        'queryModel.currentPage': '$page',
      });
      final current = data['currentPage'];
      final count = data['totalCount'];
      final size = data['showCount'];
      final pages = data['totalPage'];
      final rows = data['items'];
      if (count is! int ||
          count < 0 ||
          size is! int ||
          size < 1 ||
          rows is! List ||
          pages is! int) {
        throw const FormatException('教务查询分页格式有误');
      }
      if (count == 0 &&
          page == 1 &&
          rows.isEmpty &&
          (current == 0 || current == 1) &&
          (pages == 0 || pages == 1)) {
        return const [];
      }
      if (page == 1) {
        pageCount = pages;
        total = count;
      }
      if (current != page ||
          total != count ||
          pageCount != pages ||
          pages != (count + size - 1) ~/ size ||
          page > pages ||
          rows.length != math.min(size, count - (page - 1) * size)) {
        throw const FormatException('教务查询结果不完整');
      }
      for (final row in rows) {
        if (row is! Map<String, dynamic>) {
          throw const FormatException('教务查询条目格式有误');
        }
        result.add(parse(row));
      }
    }
    if (result.length != total) {
      throw const FormatException('教务查询结果不完整');
    }
    return List.unmodifiable(result);
  }

  static void _checkResponse(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    final location = response.headers.value('location');
    if (status == 401 ||
        status == 403 ||
        _isLoginUri(response.realUri) ||
        (location != null && _isLoginUri(response.realUri.resolve(location)))) {
      throw const JwxtAuthenticationException();
    }
    if (status < 200 || status >= 300) {
      throw DioException.badResponse(
        statusCode: status,
        requestOptions: response.requestOptions,
        response: response,
      );
    }
  }

  static bool _isLoginUri(Uri uri) =>
      uri.host == 'uis.cqut.edu.cn' ||
      uri.path.startsWith('/jwglxt/xtgl/login_');
}

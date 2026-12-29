import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const diagnosticFileBytes = 256 * 1024;
const diagnosticTotalBytes = 20 * 1024 * 1024;
const diagnosticRetention = Duration(days: 7);

class DiagnosticSnapshot {
  DiagnosticSnapshot(this.directory, this.files);
  final Directory directory;
  final List<File> files;
  Future<void> release() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  static Future<DiagnosticSnapshot> open(String path) async {
    final directory = Directory(path);
    final files = await directory
        .list(followLinks: false)
        .where((e) => e is File && e.path.endsWith('.jsonl'))
        .cast<File>()
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return DiagnosticSnapshot(directory, files);
  }
}

abstract class DiagnosticStorage {
  String? get path;
  Future<void> initialize();
  Future<void> write(Map<String, Object?> event);
  Future<void> writeBatch(List<Map<String, Object?>> events) async {
    for (final event in events) {
      await write(event);
    }
  }

  Future<DiagnosticSnapshot> snapshotFiles() =>
      throw UnsupportedError('File snapshots unavailable');
  Future<List<Map<String, Object?>>> snapshot() async {
    final copy = await snapshotFiles();
    try {
      final paths = copy.files.map((f) => f.path).toList();
      return await Isolate.run(() => _readSnapshotFiles(paths));
    } finally {
      await copy.release();
    }
  }

  Future<int> bytes();
  Future<int> clear();
  Future<void> prune();
  Future<void> flush() async {}
}

/// Native storage serializes all engines and widget writers with the same store.
class AndroidDiagnosticStorage extends DiagnosticStorage {
  AndroidDiagnosticStorage(this.source);
  final String source;
  static const channel = MethodChannel('cqut/diagnostics');
  String? _path;
  @override
  String? get path => _path;
  @override
  Future<void> initialize() async {
    await channel.invokeMethod<Object?>('init', {'source': source});
    _path =
        (await channel.invokeMapMethod<String, Object?>('stats'))?['path']
            as String?;
  }

  @override
  Future<void> write(Map<String, Object?> event) => writeBatch([event]);
  @override
  Future<void> writeBatch(List<Map<String, Object?>> events) async {
    if (events.isEmpty) return;
    final ok = await channel.invokeMethod<bool>('writeBatch', {
      'source': source,
      'events': events,
    });
    if (ok != true) {
      throw const FileSystemException('Diagnostic batch write failed');
    }
  }

  @override
  Future<DiagnosticSnapshot> snapshotFiles() async => DiagnosticSnapshot.open(
    (await channel.invokeMethod<String>('snapshotFiles'))!,
  );
  @override
  Future<int> bytes() async =>
      (await channel.invokeMapMethod<String, Object?>('stats'))?['bytes']
          as int? ??
      0;
  @override
  Future<int> clear() async => await channel.invokeMethod<int>('clear') ?? 0;
  @override
  Future<void> prune() => channel.invokeMethod<void>('prune');
  @override
  Future<void> flush() => prune();
}

class IOSDiagnosticStorage extends AndroidDiagnosticStorage {
  IOSDiagnosticStorage(super.source);
  Future<int> _cleanOld({bool clear = false}) async {
    final support = await getApplicationSupportDirectory();
    return _cleanLegacyFiles(
      Directory('${support.path}/logs/diagnostics'),
      clear: clear,
    );
  }

  @override
  Future<void> initialize() async {
    await super.initialize();
    await _cleanOld();
  }

  @override
  Future<void> prune() async {
    await super.prune();
    await _cleanOld();
  }

  @override
  Future<int> clear() async =>
      await super.clear() + await _cleanOld(clear: true);
}

Future<int> _cleanLegacyFiles(
  Directory directory, {
  bool clear = false,
  DateTime? now,
}) async {
  if (!await directory.exists()) return 0;
  final pattern = RegExp(r'^(foreground|background|native)-[0-3]\.jsonl$');
  final cutoff = (now ?? DateTime.now()).subtract(diagnosticRetention);
  var count = 0;
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is File &&
        pattern.hasMatch(entry.uri.pathSegments.last) &&
        (clear || (await entry.lastModified()).isBefore(cutoff))) {
      await entry.delete();
      count++;
    }
  }
  return count;
}

/// File storage for platforms without a native writer.
class FileDiagnosticStorage extends DiagnosticStorage {
  FileDiagnosticStorage(this.directory, this.source, {DateTime Function()? now})
    : _now = now ?? DateTime.now;
  final Directory directory;
  final String source;
  final DateTime Function() _now;
  static final Map<String, Future<void>> _tails = {};
  static final _segment = RegExp(r'^segment-(\d{20})\.jsonl$');
  DateTime? _nextPrune;
  final Map<String, DateTime> _earliest = {};
  final Map<String, int> _knownSizes = {};
  @override
  String get path => directory.path;
  Future<T> _serial<T>(Future<T> Function() action) {
    final key = directory.absolute.path;
    final result = (_tails[key] ?? Future<void>.value()).then((_) => action());
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[key] = settled;
    unawaited(
      settled.whenComplete(() {
        if (identical(_tails[key], settled)) _tails.remove(key);
      }),
    );
    return result;
  }

  Future<List<File>> _files() async {
    if (!await directory.exists()) return [];
    final files = await directory
        .list(followLinks: false)
        .where((e) => e is File && _segment.hasMatch(e.uri.pathSegments.last))
        .cast<File>()
        .toList();
    return files..sort((a, b) => a.path.compareTo(b.path));
  }

  @override
  Future<void> initialize() => _serial(() async {
    await directory.create(recursive: true);
    await _prune();
  });
  @override
  Future<void> write(Map<String, Object?> event) => writeBatch([event]);
  @override
  Future<void> writeBatch(
    List<Map<String, Object?>> events,
  ) => _serial(() async {
    await directory.create(recursive: true);
    if (_nextPrune == null || !_now().isBefore(_nextPrune!)) await _prune();
    var files = await _files();
    var total = 0;
    for (final file in files) {
      total += await file.length();
    }
    File? current = files.isEmpty ? null : files.last;
    var size = current == null ? 0 : await current.length();
    if (current != null && _knownSizes[current.path] != size) {
      _earliest.remove(current.path);
    }
    final buffer = BytesBuilder(copy: false);
    Future<void> drain() async {
      if (buffer.isNotEmpty) {
        await current!.writeAsBytes(buffer.takeBytes(), mode: FileMode.append);
      }
    }

    for (final event in events) {
      final data = utf8.encode('${jsonEncode(event)}\n');
      final at = DateTime.tryParse(
        (event['ts'] ?? event['timestamp'])?.toString() ?? '',
      );
      if (data.length > 16 * 1024 ||
          at == null ||
          at.isBefore(_now().subtract(diagnosticRetention))) {
        continue;
      }
      if (current == null || size + data.length > diagnosticFileBytes) {
        await drain();
        final previous = current == null
            ? 0
            : int.parse(
                _segment.firstMatch(current.uri.pathSegments.last)!.group(1)!,
              );
        final id = maxInt(_now().microsecondsSinceEpoch, previous + 1);
        current = File(
          '${directory.path}/segment-${id.toString().padLeft(20, '0')}.jsonl',
        );
        size = 0;
      }
      while (total + data.length > diagnosticTotalBytes &&
          files.isNotEmpty &&
          files.first.path != current.path) {
        final oldest = files.removeAt(0);
        final length = await oldest.length();
        await oldest.delete();
        total -= length;
      }
      buffer.add(data);
      final earliest = _earliest[current.path];
      if ((earliest == null && size == 0) ||
          (earliest != null && at.isBefore(earliest))) {
        _earliest[current.path] = at;
      }
      if (!files.contains(current)) files.add(current);
      total += data.length;
      size += data.length;
      _knownSizes[current.path] = size;
    }
    await drain();
  });
  Future<void> _prune() async {
    await _cleanLegacyFiles(directory, now: _now());
    final snapshots = Directory(
      '${directory.parent.path}/diagnostic-snapshots',
    );
    if (await snapshots.exists()) {
      await for (final entry in snapshots.list(followLinks: false)) {
        if (entry is Directory &&
            (await entry.stat()).modified.isBefore(
              _now().subtract(const Duration(days: 1)),
            )) {
          await entry.delete(recursive: true);
        }
      }
    }
    final cutoff = _now().subtract(diagnosticRetention);
    final files = await _files();
    var total = 0;
    final retained = <File>[];
    for (final file in files) {
      final earliest = _earliest[file.path];
      final length = await file.length();
      if (earliest != null &&
          _knownSizes[file.path] == length &&
          !earliest.isBefore(cutoff)) {
        total += length;
        retained.add(file);
        continue;
      }
      final lines = await file.readAsLines();
      DateTime? minimum;
      final kept = lines.where((line) {
        try {
          final event = jsonDecode(line) as Map;
          final at = DateTime.tryParse(
            (event['ts'] ?? event['timestamp'])?.toString() ?? '',
          );
          if (at == null || at.isBefore(cutoff)) return false;
          if (minimum == null || at.isBefore(minimum!)) minimum = at;
          return true;
        } catch (_) {
          return false;
        }
      }).toList();
      if (kept.isEmpty) {
        await file.delete();
        continue;
      }
      if (minimum != null) _earliest[file.path] = minimum!;
      if (kept.length != lines.length) {
        await file.writeAsString('${kept.join('\n')}\n');
      }
      final currentLength = await file.length();
      _knownSizes[file.path] = currentLength;
      total += currentLength;
      retained.add(file);
    }
    for (final file in retained) {
      if (total <= diagnosticTotalBytes) break;
      final length = await file.length();
      await file.delete();
      total -= length;
    }
    _nextPrune = _now().add(const Duration(minutes: 1));
  }

  @override
  Future<void> prune() => _serial(_prune);
  @override
  Future<DiagnosticSnapshot> snapshotFiles() => _serial(() async {
    await _prune();
    final target = await Directory(
      '${directory.parent.path}/diagnostic-snapshots',
    ).create(recursive: true);
    final copy = await target.createTemp('snapshot-');
    try {
      for (final file in await _files()) {
        await file.copy('${copy.path}/${file.uri.pathSegments.last}');
      }
      return await DiagnosticSnapshot.open(copy.path);
    } catch (_) {
      await copy.delete(recursive: true);
      rethrow;
    }
  });
  @override
  Future<int> bytes() => _serial(() async {
    var total = 0;
    for (final f in await _files()) {
      total += await f.length();
    }
    return total;
  });
  @override
  Future<int> clear() => _serial(() async {
    final files = await _files();
    for (final f in files) {
      await f.delete();
    }
    return files.length + await _cleanLegacyFiles(directory, clear: true);
  });
}

int maxInt(int a, int b) => a > b ? a : b;

Future<List<Map<String, Object?>>> _readSnapshotFiles(
  List<String> paths,
) async {
  final rows = <Map<String, Object?>>[];
  for (final path in paths) {
    await for (final line in File(
      path,
    ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
      try {
        rows.add(Map<String, Object?>.from(jsonDecode(line) as Map));
      } catch (_) {}
    }
  }
  return rows;
}

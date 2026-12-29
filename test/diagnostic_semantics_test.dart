import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostics_export.dart';
import 'package:cqut_helper/utils/diagnostics_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _now = DateTime.utc(2026, 12, 29, 2);
const _device = DiagnosticDevice(
  version: '1.4.0+2018',
  operatingSystem: 'test',
  operatingSystemVersion: '1',
  model: 'CQUT Test',
  timeZone: 'UTC',
  utcOffsetMinutes: 0,
);

class _ObservedStorage extends FileDiagnosticStorage {
  _ObservedStorage(Directory directory)
    : super(directory, 'foreground', now: () => _now);

  final sealed = Completer<DiagnosticSnapshot>();
  final resumeExport = Completer<void>();

  @override
  Future<DiagnosticSnapshot> snapshotFiles() async {
    final snapshot = await super.snapshotFiles();
    if (!sealed.isCompleted) {
      sealed.complete(snapshot);
      await resumeExport.future;
    }
    return snapshot;
  }
}

class _IncompleteSnapshotStorage extends FileDiagnosticStorage {
  _IncompleteSnapshotStorage(Directory directory)
    : super(directory, 'foreground', now: () => _now);

  late DiagnosticSnapshot failedSnapshot;

  @override
  Future<DiagnosticSnapshot> snapshotFiles() async {
    final copy = await super.snapshotFiles();
    failedSnapshot = DiagnosticSnapshot(copy.directory, [
      ...copy.files,
      File('${copy.directory.path}/missing.jsonl'),
    ]);
    return failedSnapshot;
  }
}

T _readArchive<T>(File zip, T Function(Archive) read) {
  final input = InputFileStream(zip.path);
  try {
    return read(ZipDecoder().decodeStream(input, verify: true));
  } finally {
    input.closeSync();
  }
}

Iterable<Map<String, Object?>> _rawRows(Archive archive) sync* {
  for (final member in archive.files.where(
    (file) => file.name.startsWith('logs/'),
  )) {
    final text = utf8.decode(member.content);
    for (final line in const LineSplitter().convert(text)) {
      yield jsonDecode(line) as Map<String, Object?>;
    }
    member.closeSync();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory logs;
  late Directory exports;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cqut-export-test-');
    logs = Directory('${root.path}/logs');
    exports = Directory('${root.path}/exports');
  });
  tearDown(() => root.delete(recursive: true));

  test('operational ZIP contains a recovered timeout and an independent widget failure', () async {
    final logger = AppLogger.I;
    PackageInfo.setMockInitialValues(
      appName: 'CQUT',
      packageName: 'cqut',
      version: '1.4.0',
      buildNumber: '2018',
      buildSignature: '',
    );
    await logger.init(
      storage: FileDiagnosticStorage(logs, 'foreground', now: () => _now),
      exportDirectory: exports,
      enableConsole: false,
      clock: () => _now,
    );
    addTearDown(logger.dispose);

    await logger.operation(
      'schedule.refresh',
      trigger: 'manual',
      operationId: 'refresh-manual',
      body: (operation) async {
        await logger.runWithRetryGroup(() async {
          final group = logger.currentRetryGroupId;
          Map<String, Object?> fields(int attempt) => {
            'request_id': 'request-$attempt',
            'retry_group_id': group,
            'retry_request_slot': 1,
            'attempt': attempt,
            'method': 'GET',
            'uri': 'https://example.test/schedule',
          };
          logger.request(
            'request.transport',
            'ScheduleApi',
            outcome: 'failed',
            fields: fields(1),
            reason: 'timeout',
            error: TimeoutException('schedule'),
          );
          logger.request(
            'request.transport',
            'ScheduleApi',
            outcome: 'received',
            fields: fields(2),
          );
          logger.request(
            'request.validated',
            'ScheduleApi',
            outcome: 'succeeded',
            fields: fields(2),
          );
        });
        logger.step(
          'schedule.pageApplied',
          outcome: 'succeeded',
          fields: {'count': 30},
        );
        logger.step(
          'widget.bridge',
          outcome: 'failed',
          fields: {'branch': true},
          reason: 'platform_error',
        );
        operation.finish('succeeded');
      },
    );

    final file = File(await logger.exportLogs());
    expect(file.path, endsWith('.zip'));
    _readArchive(file, (archive) {
      final text = utf8.decode(archive.findFile('report.txt')!.content);
      final device = jsonDecode(
        utf8.decode(archive.findFile('device.json')!.content),
      ) as Map;
      final raw = _rawRows(archive).toList();
      final timeout = raw.singleWhere((row) => row['reason'] == 'timeout');
      final widget = raw.singleWhere((row) => row['name'] == 'widget.bridge');
      final recovered = raw.singleWhere(
        (row) => row['name'] == 'retry.recovered',
      );
      final sections = text.split(RegExp(r'[二三]、'));
      expect(
        sections[0],
        contains('操作 refresh-manual  事件 ${widget['eventId']}'),
      );
      expect(sections[0], isNot(contains(timeout['eventId'] as String)));
      expect(
        sections[1],
        contains('操作 refresh-manual  事件 ${timeout['eventId']}'),
      );
      expect(sections[1], contains('恢复证据 ${recovered['eventId']}'));
      expect(sections[2], contains('部分成功'));
      expect(
        raw.every((row) => row['operationId'] == 'refresh-manual'),
        isTrue,
      );
      expect(raw.every((row) => row['v'] == 6), isTrue);
      expect(raw.any((row) => row.containsKey('derivedBy')), isFalse);
      expect(device['version'], '1.4.0+2018');
      expect(device['coverage'], containsPair('records', raw.length));
    });
    final pending = await exports.createTemp('export-orphan-');
    File('${pending.path}/unfinished').writeAsStringSync('old');
    await DiagnosticExport(exports).cleanUp();
    expect(await pending.exists(), isFalse);
    expect(await Directory(logger.logFilePath!).exists(), isTrue);
    expect(await logger.getLogBytes(), greaterThan(0));
  });

  test(
    'exports near 20 MiB exactly once at the sealed snapshot boundary',
    () async {
      final storage = _ObservedStorage(logs);
      final export = DiagnosticExport(exports);
      Map<String, Object?> event(String id) => {
        'v': 6,
        'ts': _now.toIso8601String(),
        'eventId': id,
        'source': 'foreground',
        'level': 'info',
        'kind': 'step',
        'name': 'schedule.dataCompared',
        'operationId': 'full-snapshot',
        'outcome': 'succeeded',
        'fields': {'changed': false, 'stackTrace': '课' * 3400},
      };
      const count = 1950;
      final expected = List.generate(count, (i) => event('event-$i'));
      await storage.initialize();
      await storage.writeBatch(expected);
      final bytes = await storage.bytes();
      expect(bytes, greaterThan(19 * 1024 * 1024));
      expect(bytes, lessThanOrEqualTo(diagnosticTotalBytes));

      final ongoing = export.create(storage, device: _device, now: _now);
      final snapshot = await storage.sealed.future;
      try {
        await storage.write(event('after-boundary'));
      } finally {
        storage.resumeExport.complete();
      }
      final zip = await ongoing;
      expect(await snapshot.directory.exists(), isFalse);
      _readArchive(zip, (archive) {
        final device = jsonDecode(
          utf8.decode(archive.findFile('device.json')!.content),
        ) as Map;
        final text = utf8.decode(archive.findFile('report.txt')!.content);
        final eventIds = <Object?>[];
        var index = 0;
        for (final row in _rawRows(archive)) {
          expect(row, expected[index]);
          eventIds.add(row['eventId']);
          index++;
        }
        expect(eventIds.toSet(), hasLength(count));
        expect(eventIds, hasLength(count));
        expect(eventIds, isNot(contains('after-boundary')));
        expect(text, contains('事件 event-0 '));
        expect(text, contains('事件 event-${count - 1} '));
        expect(text, contains('"changed":false'));
        expect(device['model'], 'CQUT Test');
        expect(device['coverage'], containsPair('records', count));
      });

      final next = await export.create(storage, device: _device, now: _now);
      _readArchive(next, (archive) {
        expect(_rawRows(archive).last['eventId'], 'after-boundary');
      });
    },
  );

  test(
    'packaging failure releases temporary files and keeps runtime records',
    () async {
      final storage = _IncompleteSnapshotStorage(logs);
      await storage.initialize();
      await storage.write({
        'v': 6,
        'ts': _now.toIso8601String(),
        'eventId': 'retained',
        'source': 'foreground',
        'level': 'info',
        'kind': 'step',
        'name': 'schedule.cacheRead',
      });
      final bytes = await storage.bytes();
      await expectLater(
        DiagnosticExport(exports).create(storage, device: _device, now: _now),
        throwsA(isA<FileSystemException>()),
      );
      expect(bytes, greaterThan(0));
      expect(await storage.bytes(), bytes);
      expect(await storage.failedSnapshot.directory.exists(), isFalse);
      expect(await exports.list().isEmpty, isTrue);
    },
  );
}

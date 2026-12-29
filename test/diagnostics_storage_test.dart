import 'dart:convert';
import 'dart:io';

import 'package:cqut_helper/utils/diagnostics_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  var now = DateTime.utc(2026, 10, 15, 12);
  Map<String, Object?> event(String id, {DateTime? at, String text = ''}) => {
    'v': 6,
    'ts': (at ?? now).toIso8601String(),
    'eventId': id,
    'message': text,
  };
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cqut-storage-');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test(
    'snapshot is stable while later writes continue across sources',
    () async {
      final first = FileDiagnosticStorage(
        directory,
        'foreground',
        now: () => now,
      );
      final second = FileDiagnosticStorage(
        directory,
        'background',
        now: () => now,
      );
      await first.initialize();
      await first.write(event('before'));
      final snapshot = await second.snapshotFiles();
      await first.write(event('after'));
      expect(snapshot.files.length, 1);
      expect(await snapshot.files.single.readAsString(), contains('before'));
      expect(
        await snapshot.files.single.readAsString(),
        isNot(contains('after')),
      );
      await snapshot.release();
      expect(await snapshot.directory.exists(), isFalse);
      expect((await first.snapshot()).map((e) => e['eventId']), [
        'before',
        'after',
      ]);
    },
  );

  test('retention removes expired rows from a mixed segment', () async {
    final storage = FileDiagnosticStorage(
      directory,
      'foreground',
      now: () => now,
    );
    await storage.initialize();
    await storage.write(event('fresh'));
    final file = (await directory.list().where((e) => e is File).first) as File;
    await file.writeAsString(
      '${jsonEncode(event('expired', at: now.subtract(const Duration(days: 8))))}\n',
      mode: FileMode.append,
    );
    now = now.add(const Duration(days: 1));
    await storage.prune();
    expect((await storage.snapshot()).map((e) => e['eventId']), ['fresh']);
  });

  test(
    'shared capacity rotates oldest segments and preserves complete records',
    () async {
      final storage = FileDiagnosticStorage(
        directory,
        'foreground',
        now: () => now,
      );
      await storage.initialize();
      final text = '课' * 4000;
      await storage.writeBatch([
        for (var i = 0; i < 1800; i++) event('$i', text: text),
      ]);
      expect(await storage.bytes(), lessThanOrEqualTo(diagnosticTotalBytes));
      final rows = await storage.snapshot();
      expect(rows.first['eventId'], isNot('0'));
      expect(rows.last['eventId'], '1799');
    },
  );
}

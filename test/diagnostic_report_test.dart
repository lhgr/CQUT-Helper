import 'dart:convert';
import 'dart:io';

import 'package:cqut_helper/utils/diagnostic_report.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 12, 29, 2);

Map<String, Object?> _event(
  String id,
  int seconds, {
  String name = 'schedule.refresh',
  String kind = 'step',
  String? operation = 'refresh-a',
  String? outcome,
  String? cause,
  String? step,
  String? group,
  String? reason,
  String source = 'foreground',
  Map<String, Object?> fields = const {},
}) => {
  'v': 6,
  'ts': _now.add(Duration(seconds: seconds)).toIso8601String(),
  'eventId': id,
  'kind': kind,
  'name': name,
  'operationId': ?operation,
  'level': outcome == 'failed' ? 'error' : 'info',
  'outcome': ?outcome,
  'causeEventId': ?cause,
  'stepId': ?step,
  'retryGroupId': ?group,
  'reason': ?reason,
  'source': source,
  'fields': fields,
};

void main() {
  late Directory directory;
  late File report;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cqut-report-');
    report = File('${directory.path}/report.txt');
  });
  tearDown(() => directory.delete(recursive: true));

  File segment(String name, List<Map<String, Object?>> rows) =>
      File('${directory.path}/$name.jsonl')
        ..writeAsStringSync('${rows.map(jsonEncode).join('\n')}\n');

  test(
    'recovers the matching step and lists the component failure separately',
    () {
      final first = segment('first', [
        _event('start-a', 0, kind: 'operation', outcome: 'started'),
        _event(
          'timeout',
          1,
          name: 'request.transport',
          kind: 'request',
          outcome: 'failed',
          group: 'request-a',
        ),
        _event(
          'retry-attempt',
          2,
          name: 'retry.attempt',
          kind: 'retry',
          outcome: 'failed',
          cause: 'timeout',
        ),
        _event(
          'page-a',
          5,
          name: 'schedule.pageApplied',
          outcome: 'succeeded',
          fields: {'changed': false, 'count': 42},
        ),
        _event('terminal-a', 5, kind: 'operation', outcome: 'succeeded'),
      ]);
      final second = segment('second', [
        _event(
          'start-b',
          1,
          operation: 'refresh-b',
          kind: 'operation',
          outcome: 'started',
        ),
        _event(
          'success-b',
          3,
          operation: 'refresh-b',
          kind: 'operation',
          outcome: 'succeeded',
        ),
        _event(
          'validated-a',
          4,
          name: 'request.validated',
          kind: 'request',
          outcome: 'succeeded',
          group: 'request-a',
        ),
        _event(
          'recovery-a',
          4,
          name: 'retry.recovered',
          kind: 'retry',
          outcome: 'succeeded',
          cause: 'timeout',
        ),
        _event(
          'widget-failure',
          6,
          name: 'widget.nativeFailed',
          source: 'android',
          outcome: 'failed',
          reason: 'host_unavailable',
        ),
      ]);
      final coverage = writeDiagnosticReport([first, second], report);
      final text = report.readAsStringSync();
      final unrecovered = text.split('二、已恢复异常').first;
      final recovered = text.split('二、已恢复异常').last.split('三、操作时间线').first;
      final timeline = text.split('三、操作时间线').last;
      expect(unrecovered, contains('操作 refresh-a  事件 widget-failure'));
      expect(unrecovered, isNot(contains('timeout')));
      expect(recovered, contains('操作 refresh-a  事件 timeout'));
      expect(recovered, contains('恢复证据 recovery-a'));
      expect(recovered, isNot(contains('retry-attempt')));
      expect(timeline, contains('操作 refresh-a  刷新课表（schedule.refresh）  部分成功'));
      expect(timeline, contains('操作 refresh-b  刷新课表（schedule.refresh）  成功'));
      expect(timeline, contains('事件 retry-attempt'));
      expect(timeline, contains('{"changed":false,"count":42}'));
      expect(
        timeline.indexOf('事件 page-a'),
        lessThan(timeline.indexOf('事件 terminal-a')),
      );
      expect(
        timeline.indexOf('事件 recovery-a'),
        lessThan(timeline.indexOf('事件 page-a')),
      );
      expect(coverage.records, 10);
      expect(coverage.firstAt, _now);
      expect(coverage.lastAt, _now.add(const Duration(seconds: 6)));
    },
  );

  test('transport, other operations, and receipt-only steps cannot recover a failure', () {
    final input = segment('input', [
      _event(
        'failed-validation',
        0,
        name: 'request.validated',
        kind: 'request',
        step: 'validation',
        outcome: 'failed',
      ),
      _event(
        'transport-success',
        1,
        name: 'request.transport',
        kind: 'request',
        step: 'validation',
        outcome: 'succeeded',
      ),
      _event(
        'other-operation',
        2,
        operation: 'other',
        name: 'request.validated',
        kind: 'request',
        step: 'validation',
        outcome: 'succeeded',
        cause: 'failed-validation',
      ),
      _event(
        'widget-receipt',
        3,
        name: 'widget.nativeSubmitted',
        outcome: 'submitted',
      ),
      _event('late-terminal', 4, kind: 'operation', outcome: 'succeeded'),
      _event(
        'unmatched-start',
        5,
        operation: 'incomplete',
        kind: 'operation',
        outcome: 'started',
      ),
      _event(
        'offline-crash',
        6,
        operation: null,
        name: 'app.flutterError',
        kind: 'error',
        outcome: 'failed',
      ),
    ]);
    writeDiagnosticReport([input], report);
    final text = report.readAsStringSync();
    final summary = text.split('二、已恢复异常').first;
    expect(summary, contains('failed-validation'));
    expect(summary, contains('操作 （无关联）  事件 offline-crash'));
    expect(text, contains('二、已恢复异常\n无'));
    expect(text, contains('已提交，结果未确认'));
    expect(text, contains('操作 refresh-a  刷新课表（schedule.refresh）  记录不完整'));
    expect(text, contains('操作 incomplete  刷新课表（schedule.refresh）  记录不完整'));
  });

  test(
    'keeps chronological order across segments and skips malformed UTF-8',
    () {
      final fileA = segment('a', [
        _event('later', 2, fields: {'message': '一' * 6000}),
        _event('tied-first', 1),
      ]);
      fileA.writeAsBytesSync([0xff, 0x0a], mode: FileMode.append);
      final fileB = File('${directory.path}/b.jsonl')
        ..writeAsStringSync(jsonEncode(_event('tied-second', 1)));
      final coverage = writeDiagnosticReport([fileA, fileB], report);
      final text = report.readAsStringSync();
      expect(text, contains('有 1 条记录无法解析'));
      expect(
        text.indexOf('事件 tied-first'),
        lessThan(text.indexOf('事件 tied-second')),
      );
      expect(
        text.indexOf('事件 tied-second'),
        lessThan(text.indexOf('事件 later')),
      );
      expect(text, contains('一' * 6000));
      expect(coverage.records, 3);
      expect(coverage.unreadableRecords, 1);
    },
  );

  test('native submissions recover only their own component step', () {
    final input = segment('widget', [
      _event('start', 0, kind: 'operation', outcome: 'started'),
      _event(
        'first-failure',
        1,
        name: 'widget.nativeFailed',
        outcome: 'failed',
        step: 'first.native',
      ),
      _event(
        'second-failure',
        2,
        name: 'widget.nativeFailed',
        outcome: 'failed',
        step: 'second.native',
      ),
      _event(
        'second-receipt',
        3,
        name: 'widget.nativeSubmitted',
        outcome: 'submitted',
        step: 'second.native',
      ),
      _event('end', 4, kind: 'operation', outcome: 'succeeded'),
    ]);
    writeDiagnosticReport([input], report);
    final part = report.readAsStringSync().split(RegExp(r'[二三]、'));
    expect(part[0], contains('first-failure'));
    expect(part[0], isNot(contains('second-failure')));
    expect(part[1], contains('事件 second-failure  恢复证据 second-receipt'));
    expect(part[2], contains('部分成功'));
    expect(part[2], contains('已提交，结果未确认'));
  });
}

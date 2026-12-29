import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';

class DiagnosticCoverage {
  const DiagnosticCoverage({
    required this.records,
    required this.unreadableRecords,
    required this.firstAt,
    required this.lastAt,
  });

  final int records;
  final int unreadableRecords;
  final DateTime? firstAt;
  final DateTime? lastAt;

  Map<String, Object?> toJson() => {
    'records': records,
    'unreadableRecords': unreadableRecords,
    'firstAt': firstAt?.toIso8601String(),
    'lastAt': lastAt?.toIso8601String(),
  };
}

/// The index holds byte locations and the fields needed to link operations and
/// exceptions. Full records are decoded one at a time on the export isolate.
DiagnosticCoverage writeDiagnosticReport(List<File> files, File report) {
  final streams = <InputFileStream>[];
  final locations = <_Location>[];
  var unreadable = 0;
  try {
    for (final file in files) {
      final stream = InputFileStream(file.path, bufferSize: 16 * 1024);
      final fileIndex = streams.length;
      streams.add(stream);
      while (!stream.isEOS) {
        final offset = stream.position;
        while (!stream.isEOS && stream.readByte() != 0x0a) {}
        final length = stream.position - offset;
        final row = _readRow(stream, offset, length);
        final timestamp = DateTime.tryParse(_text(row?['ts']) ?? '')?.toUtc();
        if (row == null || timestamp == null || _text(row['eventId']) == null) {
          unreadable++;
          continue;
        }
        locations.add(
          _Location(fileIndex, offset, length, timestamp, _Event.fromRow(row)),
        );
      }
    }
    locations.sort((a, b) {
      final order = a.at.compareTo(b.at);
      if (order != 0) return order;
      final fileOrder = a.file.compareTo(b.file);
      return fileOrder == 0 ? a.offset.compareTo(b.offset) : fileOrder;
    });

    final coverage = DiagnosticCoverage(
      records: locations.length,
      unreadableRecords: unreadable,
      firstAt: locations.firstOrNull?.at,
      lastAt: locations.lastOrNull?.at,
    );
    final summary = _ReportSummary();
    for (final location in locations) {
      summary.accept(location.event);
    }

    final output = OutputFileStream(report.path, bufferSize: 64 * 1024);
    try {
      void line(String text) => output.writeBytes(utf8.encode('$text\n'));

      line('CQUT 问题日志');
      line('一、未恢复异常');
      summary.writeFailures(line, recovered: false);
      line('');
      line('二、已恢复异常');
      summary.writeFailures(line, recovered: true);
      line('');
      line('三、操作时间线');
      final first = coverage.firstAt;
      final last = coverage.lastAt;
      line(
        first == null
            ? '暂无可读记录'
            : '覆盖时间（UTC） ${first.toIso8601String()} 至 ${last!.toIso8601String()}，${coverage.records} 条记录',
      );
      if (unreadable > 0) {
        line('有 $unreadable 条记录无法解析，请查看压缩包内原始 JSONL。');
      }

      final introduced = <String>{};
      for (final location in locations) {
        final event = location.event;
        final operationId = event.operationId;
        if (operationId != null && introduced.add(operationId)) {
          final operation = summary.operations[operationId]!;
          final name = operation.name ?? event.name;
          line('');
          line('操作 $operationId  ${_eventLabel(name)}  ${operation.label}');
        }
        final row = _readRow(
          streams[location.file],
          location.offset,
          location.length,
        )!;
        line(_timelineLine(location, row));
      }
    } finally {
      output.closeSync();
    }
    return coverage;
  } finally {
    for (final stream in streams) {
      stream.closeSync();
    }
  }
}

Map<String, Object?>? _readRow(InputFileStream stream, int offset, int length) {
  try {
    final value = jsonDecode(
      utf8.decode(stream.file.readBytes(offset, length)),
    );
    return value is Map<String, Object?> ? value : null;
  } on FormatException {
    return null;
  }
}

String? _text(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

class _Location {
  const _Location(this.file, this.offset, this.length, this.at, this.event);
  final int file, offset, length;
  final DateTime at;
  final _Event event;
}

class _Event {
  _Event.fromRow(Map<String, Object?> row)
    : id = row['eventId'] as String,
      operationId = _text(row['operationId']),
      name = _text(row['name']) ?? 'unknown',
      kind = _text(row['kind']) ?? 'event',
      source = _text(row['source']) ?? 'unknown',
      level = _text(row['level']) ?? 'info',
      stepId = _text(row['stepId']),
      retryGroupId = _text(row['retryGroupId']),
      cause = _text(row['causeEventId']),
      outcome = _text(row['outcome']) ?? _text(_fields(row)['outcome']),
      reason = _text(row['reason']) ?? _text(_fields(row)['reason']),
      hasException = _fields(row)['errorType'] is String,
      branch =
          _fields(row)['branch'] == true ||
          {
            'widget.nativeSubmitted',
            'widget.nativeFailed',
            'widget.snapshotRead',
          }.contains(row['name']);

  final String id, name, kind, source, level;
  final String? operationId, stepId, retryGroupId, cause, outcome, reason;
  final bool branch, hasException;

  bool get failed {
    if (kind == 'operation') {
      return outcome == 'failed' && (hasException || cause != null);
    }
    return kind == 'error' ||
        level == 'error' ||
        level == 'fatal' ||
        outcome == 'failed';
  }

  bool get confirmsStep =>
      (outcome == 'succeeded' &&
          kind != 'operation' &&
          (kind != 'request' || name == 'request.validated')) ||
      (outcome == 'submitted' && name == 'widget.nativeSubmitted');

  (String, String?, String)? get stepKey {
    final op = operationId;
    final step = stepId;
    if (op == null || step == null) return null;
    return (op, retryGroupId, step);
  }
}

Map<String, Object?> _fields(Map<String, Object?> row) {
  final fields = row['fields'];
  return fields is Map<String, Object?> ? fields : const {};
}

class _Failure {
  _Failure(this.event);
  final _Event event;
  String? recoveryId;
}

class _ReportSummary {
  final operations = <String, _Operation>{};
  final _failures = <_Failure>[];
  final _failureForEvent = <String, _Failure>{};
  final _pendingSteps = <(String, String?, String), List<_Failure>>{};

  void accept(_Event event) {
    final op = event.operationId;
    if (op != null) {
      operations.putIfAbsent(op, _Operation.new).accept(event);
    }
    final referenced = _failureForEvent[event.cause];
    final cause = referenced?.event.operationId == op ? referenced : null;
    final stepKey = event.stepKey;
    if (event.failed) {
      final root = cause ?? _Failure(event);
      _failureForEvent[event.id] = root;
      if (cause != null) return;
      _failures.add(root);
      if (stepKey != null) {
        _pendingSteps.putIfAbsent(stepKey, () => []).add(root);
      }
      return;
    }
    if (!event.confirmsStep) return;
    if (cause != null) cause.recoveryId ??= event.id;
    if (stepKey != null) {
      for (final failure in _pendingSteps.remove(stepKey) ?? <_Failure>[]) {
        failure.recoveryId ??= event.id;
      }
    }
  }

  void writeFailures(void Function(String) line, {required bool recovered}) {
    var any = false;
    for (final failure in _failures) {
      final recovery = failure.recoveryId;
      if ((recovery != null) != recovered) continue;
      any = true;
      final event = failure.event;
      final operation = event.operationId ?? '（无关联）';
      final reason = event.reason;
      line(
        '• ${_eventLabel(event.name)}  操作 $operation  事件 ${event.id}'
        '${reason == null ? '' : '  ${_reasonLabel(reason)}'}'
        '${recovery == null ? '' : '  恢复证据 $recovery'}',
      );
    }
    if (!any) line('无');
  }
}

class _Operation {
  String? name;
  bool _started = false;
  String? _outcome;
  final _branches = <String, String>{};

  void accept(_Event event) {
    final outcome = event.outcome;
    if (event.kind == 'operation') {
      name = event.name;
      if (outcome == 'started') {
        _started = true;
      } else if (outcome != null) {
        _outcome = outcome;
      }
    }
    if (event.branch && outcome != null) {
      final branch =
          event.stepId ??
          switch (event.name) {
            'widget.nativeSubmitted' ||
            'widget.nativeFailed' => 'widget.native',
            _ => event.name,
          };
      _branches[branch] = outcome;
    }
  }

  String get label {
    final outcome = _outcome;
    if (!_started || outcome == null) return '记录不完整';
    if (outcome == 'succeeded' && _branches.containsValue('failed')) {
      return '部分成功';
    }
    if (outcome == 'succeeded' && _branches.containsValue('submitted')) {
      return '成功，分支已提交，结果未确认';
    }
    return _outcomeLabel(outcome);
  }
}

String _timelineLine(_Location location, Map<String, Object?> row) {
  final event = location.event;
  final fields = Map<String, Object?>.of(_fields(row))
    ..remove('outcome')
    ..remove('reason')
    ..remove('stackTrace')
    ..remove('branch');
  return [
    location.at.toIso8601String(),
    '[${_sources[event.source] ?? event.source}/${_levels[event.level] ?? event.level}]',
    if (event.operationId case final operation?) '操作 $operation',
    '事件 ${event.id}',
    _eventLabel(event.name),
    if (event.outcome case final outcome?) _outcomeLabel(outcome),
    if (event.reason case final reason?) _reasonLabel(reason),
    if (row['durationMs'] case final num milliseconds) '$milliseconds ms',
    if (event.stepId case final step?) '步骤 $step',
    if (row['requestId'] case final String request) '请求 $request',
    if (event.retryGroupId case final group?) '重试组 $group',
    if (row['attempt'] case final num attempt) '第 $attempt 次尝试',
    if (event.cause case final cause?) '关联事件 $cause',
    if (fields.isNotEmpty) jsonEncode(fields),
  ].join('  ');
}

String _eventLabel(String name) {
  final label = _eventNames[name];
  return label == null ? name : '$label（$name）';
}

String _reasonLabel(String reason) {
  final label = _reasons[reason];
  return label == null ? '原因 $reason' : '$label（$reason）';
}

String _outcomeLabel(String outcome) => _outcomes[outcome] ?? outcome;

const _eventNames = {
  'app.startup': '启动应用',
  'app.loggerInitialized': '初始化日志存储',
  'app.firstFrame': '应用已绘制首帧',
  'auth.signIn': '登录',
  'auth.logout': '退出登录',
  'auth.credentialSelected': '选择登录凭据来源',
  'auth.sessionPersisted': '保存登录状态',
  'auth.verified': '验证登录凭据',
  'auth.pageApplied': '应用登录结果到页面',
  'auth.recoverySendCode': '发送找回密码验证码',
  'auth.recoveryVerifyCode': '校验找回密码验证码',
  'auth.recoveryResetPassword': '重置密码',
  'academic.grades': '查询成绩',
  'academic.classrooms': '查询空闲教室',
  'academic.preselection': '查询课程预选',
  'academic.graduation': '查询学业情况',
  'academic.graduationCourses': '查询学业课程明细',
  'academic.session': '建立教务会话',
  'calendar.refresh': '刷新校历',
  'calendar.checkFreshness': '检查校历是否需要刷新',
  'calendar.dataApplied': '应用校历数据',
  'exam.refresh': '刷新考试安排',
  'exam.dataApplied': '应用考试数据',
  'notice.fetch': '查询调课通知',
  'notice.availability': '检查调课通知连接',
  'settings.queryService': '更新教务查询设置',
  'settings.backupExport': '导出备份',
  'settings.backupRestore': '恢复备份',
  'settings.remindersEnabled': '开关课前提醒',
  'settings.reminderTime': '调整课程提醒时间',
  'settings.reminderTimeSaved': '保存课程提醒时间',
  'settings.remindersRescheduled': '更新课程提醒计划',
  'settings.courseMode': '设置上课期间勿扰与静音',
  'settings.courseModeSaved': '保存上课模式',
  'settings.courseModeApplied': '应用上课模式',
  'settings.openPermission': '打开系统授权设置',
  'settings.permissionRequested': '请求系统授权',
  'schedule.refresh': '刷新课表',
  'schedule.workerRun': '执行后台课表任务',
  'schedule.workerStage': '执行后台课表更新步骤',
  'schedule.foregroundSync': '同步前台课表',
  'schedule.initialLoad': '首次加载课表',
  'schedule.todayLoad': '加载今日课表',
  'schedule.weekSelected': '切换课表周次',
  'schedule.openWeek': '从消息打开课表',
  'schedule.prefetch': '预加载课表',
  'schedule.cacheRead': '读取课表缓存',
  'schedule.networkLoad': '获取在线课表',
  'schedule.networkJoined': '复用进行中的课表请求',
  'schedule.widgetProjection': '准备桌面组件课表',
  'schedule.checkNotices': '检查调课通知',
  'schedule.pageUpdateRequested': '通知课表页面更新',
  'schedule.dataCompared': '比较课表数据',
  'schedule.pageApplied': '应用课表到页面',
  'schedule.pageSkipped': '跳过页面更新',
  'schedule.dataLoaded': '加载课表数据',
  'schedule.dataSource': '选择课表数据来源',
  'widget.update': '更新桌面组件',
  'widget.bridge': '调用桌面组件桥接',
  'widget.nativeSubmitted': '向系统提交组件更新',
  'widget.nativeFailed': '组件更新失败',
  'widget.snapshotRead': '读取组件快照',
  'retry.decision': '判断是否重试',
  'retry.attempt': '处理重试尝试结果',
  'retry.wait': '等待重试',
  'retry.recovered': '重试后成功',
  'request.started': '发起网络请求',
  'request.transport': '网络传输',
  'request.validated': '校验业务响应',
  'logger.dropped': '日志写入队列丢弃',
};

const _outcomes = {
  'started': '开始',
  'succeeded': '成功',
  'failed': '失败',
  'skipped': '跳过',
  'cancelled': '已取消',
  'submitted': '已提交，结果未确认',
  'received': '已收到响应',
  'noChange': '数据无变化',
};

const _reasons = {
  'selection_changed': '选择已变更',
  'page_disposed': '页面已关闭',
  'no_change': '数据无变化',
  'fresh_cache': '本地缓存仍有效',
  'cache_hit': '命中本地缓存',
  'query_disabled': '教务查询功能未开启',
  'request_in_flight': '已有同类请求进行中',
  'missing_credentials': '缺少账号凭据',
  'request_cancelled': '请求已取消',
  'selectionChanged': '用户已切换周次',
  'noChange': '数据无变化',
  'cacheHit': '命中缓存',
  'missingCredentials': '缺少账号凭据',
};

const _sources = {
  'foreground': 'Flutter 前台',
  'background': 'Flutter 后台',
  'flutter': 'Flutter',
  'native': '原生',
  'android': 'Android',
  'ios': 'iOS',
  'ios_widget': 'iOS 组件',
};

const _levels = {
  'debug': '调试',
  'info': '信息',
  'warn': '警告',
  'error': '错误',
  'fatal': '严重',
};

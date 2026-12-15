import 'dart:convert';

import 'package:cqut_helper/utils/notice_service_clock.dart';
import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/api/schedule/schedule_api.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/model/schedule_notice.dart';
import 'package:cqut_helper/model/schedule_week_change.dart';
import 'package:cqut_helper/utils/schedule_notice_parser.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ScheduleNoticeRefreshResult {
  final List<ScheduleWeekChange> changes;
  final int changedNoticeCount;
  final Set<String> affectedWeeks;
  final Set<String> affectedKeys;
  final bool apiClosed;
  final String generatedAt;
  final String? skipReason;

  const ScheduleNoticeRefreshResult({
    required this.changes,
    required this.changedNoticeCount,
    required this.affectedWeeks,
    required this.affectedKeys,
    required this.apiClosed,
    required this.generatedAt,
    this.skipReason,
  });
}

class ScheduleNoticeRefreshPipeline {
  final ScheduleApi scheduleApi;
  final CredentialStore credentialStore;
  final Future<void> Function(String weekNum, String yearTerm) refreshWeek;
  final Future<void> Function(String userId)? afterWeeksSaved;
  final Future<SharedPreferences> Function() prefsProvider;
  final DateTime Function() nowProvider;
  String _stage = 'not_started';
  final List<String> _completedStages = [];
  int _refreshedWeekCount = 0;
  final Map<String, int> _stageDurations = {};
  final Stopwatch _stageClock = Stopwatch();
  String _networkOutcome = 'not_attempted';

  void _enterStage(String stage) {
    if (_stageClock.isRunning) {
      _stageDurations[_stage] =
          (_stageDurations[_stage] ?? 0) + _stageClock.elapsedMilliseconds;
    }
    _stage = stage;
    _stageClock
      ..reset()
      ..start();
  }

  /// Only phase names and counts: no notice text, credentials, or week data.
  /// The caller attaches this bounded snapshot if the pipeline fails.
  Map<String, Object?> get diagnosticProgress => {
    'pipeline_stage': _stage,
    'pipeline_completed_stages': List<String>.of(_completedStages),
    'refreshed_week_count': _refreshedWeekCount,
    'stage_durations_ms': {
      ..._stageDurations,
      if (_stageClock.isRunning && _stage != 'completed' && _stage != 'skipped')
        _stage:
            (_stageDurations[_stage] ?? 0) + _stageClock.elapsedMilliseconds,
    },
    'network_outcome': _networkOutcome,
    'network_attempted': _networkOutcome != 'not_attempted',
    'data_source': _networkOutcome == 'succeeded' ? 'network' : 'none',
  };

  ScheduleNoticeRefreshResult _skip(String reason, {bool apiClosed = false}) {
    _enterStage('skipped');
    return ScheduleNoticeRefreshResult(
      changes: const <ScheduleWeekChange>[],
      changedNoticeCount: 0,
      affectedWeeks: const <String>{},
      affectedKeys: const <String>{},
      apiClosed: apiClosed,
      generatedAt: '',
      skipReason: reason,
    );
  }

  ScheduleNoticeRefreshPipeline({
    required this.refreshWeek,
    this.afterWeeksSaved,
    ScheduleApi? scheduleApi,
    CredentialStore? credentialStore,
    Future<SharedPreferences> Function()? prefsProvider,
    DateTime Function()? nowProvider,
  }) : scheduleApi = scheduleApi ?? ScheduleApi(),
       credentialStore = credentialStore ?? CredentialStore(),
       prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
       nowProvider = nowProvider ?? DateTime.now;

  String _stateKey(String userId, String yearTerm) =>
      'schedule_notice_state_${userId}_$yearTerm';

  String _loginMarkerKey(String userId) =>
      'schedule_notice_login_marker_$userId';

  Future<ScheduleNoticeRefreshResult> run({
    required ScheduleData currentData,
    String envName = 'prod',
    bool headless = true,
    bool respectQuietHours = true,
  }) async {
    _stageDurations.clear();
    _stageClock.stop();
    _enterStage('validate_schedule');
    _completedStages.clear();
    _refreshedWeekCount = 0;
    _networkOutcome = 'not_attempted';
    final now = nowProvider();
    if (respectQuietHours && isNoticeServiceQuietHours(now)) {
      return _skip('deep_night', apiClosed: true);
    }
    final yearTerm = (currentData.yearTerm ?? '').trim();
    final weekList = currentData.weekList ?? const <String>[];
    if (yearTerm.isEmpty || weekList.isEmpty) {
      return _skip('invalid_schedule_data');
    }
    if (!RegExp(r'^\d{4}-\d{4}-[12]$').hasMatch(yearTerm)) {
      throw ArgumentError.value(yearTerm, 'yearTerm', '学期格式错误，应为YYYY-YYYY-1/2');
    }

    _completedStages.add(_stage);
    _enterStage('validate_credentials');
    final prefs = await prefsProvider();
    await prefs.reload();
    final settings = ScheduleSettingsManager.queryServiceSettingsIn(prefs);
    if (!settings.canQueryNotices) {
      return _skip('disabled');
    }
    final userId = (prefs.getString('account') ?? '').trim();
    final encryptedPassword =
        ((await credentialStore.readEncryptedPassword()) ?? '').trim();
    if (userId.isEmpty || encryptedPassword.isEmpty) {
      return _skip('missing_credentials');
    }
    bool isCurrentAccount() {
      final currentSettings = ScheduleSettingsManager.queryServiceSettingsIn(
        prefs,
      );
      return (prefs.getString('account') ?? '').trim() == userId &&
          currentSettings.canQueryNotices &&
          currentSettings.baseUrl == settings.baseUrl;
    }

    await prefs.reload();
    if (!isCurrentAccount()) return _skip('stale_account');

    _completedStages.add(_stage);
    _enterStage('fetch_notices');
    ScheduleNoticePollData pollData;
    try {
      _networkOutcome = 'failed';
      pollData = await scheduleApi.fetchTermScheduleNotices(
        userId: userId,
        encryptedPassword: encryptedPassword,
        yearTerm: yearTerm,
        envName: envName,
        headless: headless,
      );
      _networkOutcome = 'succeeded';
    } on NoticeApiForbiddenException {
      _networkOutcome = 'skipped';
      return _skip('api_closed', apiClosed: true);
    }
    _completedStages.add(_stage);
    _enterStage('compare_notices');
    await prefs.reload();
    if (!isCurrentAccount()) return _skip('stale_account');
    final polledYearTerm = pollData.yearTerm.trim();
    if (polledYearTerm.isNotEmpty && polledYearTerm != yearTerm) {
      throw StateError(
        '调课通知轮询学期不一致: current=$yearTerm, polled=$polledYearTerm',
      );
    }

    final stateKey = _stateKey(userId, yearTerm);
    final loginMarker = prefs.getInt(_loginMarkerKey(userId)) ?? 0;
    final previous = _loadState(prefs.getString(stateKey));
    final previousNotices = previous['notices'] as Map<String, dynamic>;
    final currentNotices = <String, Map<String, dynamic>>{};
    final changedImpacts = <ScheduleNoticeImpact>[];

    for (final notice in pollData.notices) {
      final impact = ScheduleNoticeParser.parseImpact(notice);
      currentNotices[impact.noticeId] = impact.toJson();
      final previousEntry = previousNotices[impact.noticeId];
      final previousVersion = previousEntry is Map
          ? (previousEntry['noticeVersion'] ?? '').toString().trim()
          : '';
      if (previousVersion != impact.noticeVersion) {
        changedImpacts.add(impact);
      }
    }

    final previousLoginMarker = (previous['loginMarker'] as num?)?.toInt() ?? 0;
    final isFirstSnapshot =
        previousNotices.isEmpty || previousLoginMarker != loginMarker;
    if (isFirstSnapshot) {
      _completedStages.add(_stage);
      _enterStage('write_notice_state');
      final initialState = <String, dynamic>{
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'generatedAt': pollData.generatedAt,
        'loginMarker': loginMarker,
        'notices': currentNotices,
      };
      await prefs.setString(stateKey, json.encode(initialState));
      _completedStages.add(_stage);
      _enterStage('completed');
      return ScheduleNoticeRefreshResult(
        changes: const <ScheduleWeekChange>[],
        changedNoticeCount: 0,
        affectedWeeks: const <String>{},
        affectedKeys: const <String>{},
        apiClosed: false,
        generatedAt: pollData.generatedAt,
      );
    }

    final removedIds = previousNotices.keys
        .where((id) => !currentNotices.containsKey(id))
        .toList(growable: false);
    for (final id in removedIds) {
      final raw = previousNotices[id];
      if (raw is! Map) continue;
      final parsed = ScheduleNoticeImpact.fromJson(raw.cast<String, dynamic>());
      changedImpacts.add(
        ScheduleNoticeImpact(
          noticeId: parsed.noticeId,
          noticeVersion: 'removed',
          weeks: parsed.weeks,
          keys: parsed.keys,
          line: '撤销调课通知',
        ),
      );
    }

    final availableWeeks = weekList.map((e) => e.trim()).toSet();
    final affectedWeeks = <String>{};
    final affectedKeys = <String>{};
    final weekLines = <String, List<String>>{};
    for (final impact in changedImpacts) {
      affectedKeys.addAll(impact.keys);
      for (final week in impact.weeks) {
        if (!availableWeeks.contains(week)) continue;
        affectedWeeks.add(week);
        weekLines.putIfAbsent(week, () => <String>[]);
        if (impact.line.isNotEmpty) {
          weekLines[week]!.add(impact.line);
        }
      }
    }

    _completedStages.add(_stage);
    _enterStage('refresh_affected_weeks');
    try {
      for (final week in affectedWeeks) {
        await prefs.reload();
        if (!isCurrentAccount()) return _skip('stale_account');
        await refreshWeek(week, yearTerm);
        _refreshedWeekCount++;
      }
    } finally {
      // A later week may fail after earlier weeks were saved. Their reminders
      // must still be rebuilt, without committing the notice snapshot early.
      if (_refreshedWeekCount > 0 && isCurrentAccount()) {
        try {
          await afterWeeksSaved?.call(userId);
        } catch (error, stackTrace) {
          AppLogger.I.warn(
            'ScheduleNoticeRefreshPipeline',
            'reminder update failed after saved weeks',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }
    _completedStages.add(_stage);

    final changes = <ScheduleWeekChange>[];
    for (final week in affectedWeeks) {
      final lines = weekLines[week] ?? const <String>[];
      changes.add(ScheduleWeekChange(weekNum: week, lines: lines));
    }
    changes.sort((a, b) {
      final ai = int.tryParse(a.weekNum) ?? 0;
      final bi = int.tryParse(b.weekNum) ?? 0;
      return ai.compareTo(bi);
    });

    _enterStage('write_notice_state');
    await prefs.reload();
    if (!isCurrentAccount()) return _skip('stale_account');
    final newState = <String, dynamic>{
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'generatedAt': pollData.generatedAt,
      'loginMarker': loginMarker,
      'notices': currentNotices,
    };
    await prefs.setString(stateKey, json.encode(newState));
    _completedStages.add(_stage);
    _enterStage('completed');

    return ScheduleNoticeRefreshResult(
      changes: changes,
      changedNoticeCount: changedImpacts.length,
      affectedWeeks: affectedWeeks,
      affectedKeys: affectedKeys,
      apiClosed: false,
      generatedAt: pollData.generatedAt,
    );
  }

  Map<String, dynamic> _loadState(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return <String, dynamic>{'notices': <String, dynamic>{}};
    }
    try {
      final decoded = json.decode(raw);
      if (decoded is Map<String, dynamic>) {
        final notices = decoded['notices'];
        if (notices is Map<String, dynamic>) return decoded;
        if (notices is Map) {
          final copied = Map<String, dynamic>.from(decoded);
          copied['notices'] = notices.cast<String, dynamic>();
          return copied;
        }
      } else if (decoded is Map) {
        final casted = decoded.cast<String, dynamic>();
        final notices = casted['notices'];
        if (notices is Map) {
          return <String, dynamic>{
            ...casted,
            'notices': notices.cast<String, dynamic>(),
          };
        }
      }
    } catch (_) {}
    return <String, dynamic>{'notices': <String, dynamic>{}};
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:cqut_helper/api/exam/exam_api.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/manager/exam_reminder_scheduler.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/exam_model.dart';
import 'package:cqut_helper/utils/keyed_snapshot_diff.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ExamRepository extends ChangeNotifier {
  ExamRepository({
    ExamApi? api,
    CredentialStore? credentialStore,
    Future<void> Function()? updateWidgets,
    Future<void> Function(String title, String body)? notifyExamChange,
    Future<void> Function(String userId, List<ExamRecord> exams)?
    rescheduleExams,
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _api = api ?? ExamApi(),
       _credentials = credentialStore ?? CredentialStore(),
       _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
       _updateWidgets =
           updateWidgets ??
           (() async {
             await WidgetUpdater.updateTodayWidget(trigger: 'exam_refresh');
           }),
       _notifyExamChange =
           notifyExamChange ??
           ((String title, String body) =>
               LocalNotifications.showScheduleUpdate(title: title, body: body)),
       _rescheduleExams =
           rescheduleExams ??
           ((String userId, List<ExamRecord> exams) =>
               ExamReminderScheduler.rescheduleForUser(userId, exams: exams));
  static final ExamRepository instance = ExamRepository();
  static const maxAge = Duration(minutes: 30);
  static Future<void> _cacheWrites = Future<void>.value();
  static const _sessionEpochKey = 'exam_session_epoch';
  static String cacheKey(String account) => 'exam_cache_v1_${account.trim()}';
  final ExamApi _api;
  final CredentialStore _credentials;
  final Future<SharedPreferences> Function() _prefsProvider;
  final Future<void> Function() _updateWidgets;
  final Future<void> Function(String title, String body) _notifyExamChange;
  final Future<void> Function(String userId, List<ExamRecord> exams)
  _rescheduleExams;
  String? _account;
  int _generation = 0;
  CancelToken? _cancelToken;
  Future<ExamSnapshot?>? _pending;
  ExamSnapshot? _snapshot;
  Object? _error;
  bool _enabled = false;
  bool get enabled => _enabled;
  bool get refreshing => _pending != null;
  ExamSnapshot? get snapshot => _snapshot;
  List<ExamRecord> get exams => _snapshot?.exams ?? const [];
  Object? get error => _error;
  bool get requiresReauthentication => _error is ExamAuthenticationException;

  /// Reads this account's cache; refresh is explicit so callers can render it first.
  Future<ExamSnapshot?> load() async {
    final prefs = await _prefsProvider();
    await prefs.reload();
    return _loadFromPrefs(prefs);
  }

  ExamSnapshot? _loadFromPrefs(SharedPreferences prefs) {
    final account = (prefs.getString('account') ?? '').trim();
    final enabled = ScheduleSettingsManager.isExamQueryEnabledIn(prefs);
    if (_account != account || _enabled != enabled) {
      _reset();
      _account = account;
      _enabled = enabled;
    }
    if (!enabled || account.isEmpty) {
      notifyListeners();
      return null;
    }
    final raw = prefs.getString(cacheKey(account));
    ExamSnapshot? cached;
    if (raw != null) {
      try {
        cached = ExamSnapshot.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
        );
      } catch (_) {}
    }
    if (cached != null &&
        (_snapshot == null || cached.fetchedAt.isAfter(_snapshot!.fetchedAt))) {
      _error = null;
    }
    _snapshot = cached;
    notifyListeners();
    return cached;
  }

  /// Deduplicated across pages; returns cached data on failure and exposes [error].
  Future<ExamSnapshot?> refresh({bool force = false, String? trigger}) =>
      traceDiagnosticWork(
        'exam.refresh',
        trigger: trigger ?? (force ? 'manual' : 'automatic'),
        fields: const {'branch': true},
        body: (operation) => _refresh(force, operation),
      );

  Future<ExamSnapshot?> _refresh(
    bool force,
    DiagnosticOperation operation,
  ) async {
    final prefs = await _prefsProvider();
    await prefs.reload();
    final account = (prefs.getString('account') ?? '').trim();
    if (account.isNotEmpty &&
        _account == account &&
        ScheduleSettingsManager.isExamQueryEnabledIn(prefs) &&
        _pending != null) {
      operation.finish('skipped', reason: 'request_in_flight');
      return _pending;
    }
    _loadFromPrefs(prefs);
    if (!_enabled || account.isEmpty || _account != account) {
      operation.finish(
        'skipped',
        reason: account.isEmpty ? 'no_account' : 'query_disabled',
      );
      return null;
    }
    if (_pending != null) {
      operation.finish('skipped', reason: 'request_in_flight');
      return _pending;
    }
    if (!force &&
        _snapshot != null &&
        DateTime.now().difference(_snapshot!.fetchedAt) < maxAge) {
      operation.finish(
        'skipped',
        reason: 'fresh_cache',
        fields: {'source': 'cache', 'count': exams.length},
      );
      return _snapshot;
    }
    final generation = _generation;
    final cancelToken = CancelToken();
    final request = _fetch(account, generation, cancelToken, operation);
    _cancelToken = cancelToken;
    _pending = request;
    notifyListeners();
    try {
      return await request;
    } finally {
      if (generation == _generation) {
        _cancelToken = null;
        _pending = null;
        notifyListeners();
      }
    }
  }

  Future<ExamSnapshot?> _fetch(
    String account,
    int generation,
    CancelToken cancelToken,
    DiagnosticOperation operation,
  ) async {
    final previousSnapshot = _snapshot;
    int? requestEpoch;
    bool isCurrent(SharedPreferences prefs) {
      final settings = ScheduleSettingsManager.queryServiceSettingsIn(prefs);
      return generation == _generation &&
          (prefs.getString('account') ?? '').trim() == account &&
          (requestEpoch == null ||
              (prefs.getInt(_sessionEpochKey) ?? 0) == requestEpoch) &&
          settings.canQueryExams;
    }

    ExamSnapshot? discard(SharedPreferences prefs) {
      operation.finish('skipped', reason: 'session_changed');
      if (generation == _generation) _loadFromPrefs(prefs);
      return null;
    }

    try {
      final initialPrefs = await _prefsProvider();
      await initialPrefs.reload();
      requestEpoch = initialPrefs.getInt(_sessionEpochKey) ?? 0;
      if (!isCurrent(initialPrefs)) return discard(initialPrefs);
      final password = await _credentials.readEncryptedPassword();
      if (password == null || password.isEmpty) {
        throw const ExamAuthenticationException();
      }
      await initialPrefs.reload();
      if (!isCurrent(initialPrefs)) return discard(initialPrefs);
      final result = await _api.fetch(
        username: account,
        encryptedPassword: password,
        cancelToken: cancelToken,
      );
      final prefs = await _prefsProvider();
      await prefs.reload();
      if (!isCurrent(prefs)) return discard(prefs);
      var persisted = false;
      final write = _cacheWrites.then((_) async {
        await prefs.reload();
        if (!isCurrent(prefs)) return;
        await prefs.setString(cacheKey(account), jsonEncode(result.toJson()));
        persisted = true;
      });
      _cacheWrites = write.catchError((Object _) {});
      await write;
      if (persisted) await prefs.reload();
      if (!persisted || !isCurrent(prefs)) return discard(prefs);
      _snapshot = result;
      _error = null;
      notifyListeners();
      AppLogger.I.step(
        'exam.dataApplied',
        outcome: 'succeeded',
        fields: {'source': 'network', 'count': result.exams.length},
      );
      if (previousSnapshot != null && isCurrent(prefs)) {
        try {
          final message = buildChangeMessage(
            previousSnapshot.exams,
            result.exams,
          );
          if (message != null) {
            await _notifyExamChange('考试安排更新', message);
          }
          AppLogger.I.step(
            'exam.changeNotification',
            outcome: message == null ? 'skipped' : 'succeeded',
            reason: message == null ? 'no_change' : null,
            fields: const {'branch': true},
          );
        } catch (error, stackTrace) {
          AppLogger.I.step(
            'exam.changeNotification',
            outcome: 'failed',
            error: error,
            stackTrace: stackTrace,
            fields: const {'branch': true},
          );
        }
      }
      await prefs.reload();
      if (!isCurrent(prefs)) return discard(prefs);
      try {
        await _rescheduleExams(account, result.exams);
        AppLogger.I.step(
          'exam.remindersRescheduled',
          outcome: 'succeeded',
          fields: const {'branch': true},
        );
      } catch (error, stackTrace) {
        AppLogger.I.step(
          'exam.remindersRescheduled',
          outcome: 'failed',
          error: error,
          stackTrace: stackTrace,
          fields: const {'branch': true},
        );
      }
      try {
        await _updateWidgets();
      } catch (error, stackTrace) {
        AppLogger.I.step(
          'exam.widgetUpdated',
          outcome: 'failed',
          error: error,
          stackTrace: stackTrace,
          fields: const {'branch': true},
        );
      }
      return result;
    } catch (error, stackTrace) {
      final prefs = await _prefsProvider();
      await prefs.reload();
      if (!isCurrent(prefs)) return discard(prefs);
      _error = error;
      notifyListeners();
      operation.finish(
        'failed',
        reason: error is ExamAuthenticationException
            ? 'reauthentication_required'
            : 'query_failed',
        error: error,
        stackTrace: stackTrace,
        fields: {
          'source': _snapshot == null ? 'none' : 'cache',
          'count': exams.length,
        },
      );
      return _snapshot;
    }
  }

  /// Returns null when nothing changed; a single-line message otherwise.
  @visibleForTesting
  static String? buildChangeMessage(
    List<ExamRecord> previous,
    List<ExamRecord> current,
  ) {
    final diff = diffByKey<ExamRecord>(
      previous: previous,
      current: current,
      keyOf: (e) => e.key,
      differs: (a, b) =>
          a.courseName != b.courseName ||
          a.timeText != b.timeText ||
          a.startAt != b.startAt ||
          a.endAt != b.endAt ||
          a.campus != b.campus ||
          a.building != b.building ||
          a.room != b.room,
    );
    if (!diff.hasChanges) return null;

    final parts = <String>[];
    if (diff.added.isNotEmpty) parts.add('新增 ${diff.added.length} 门');
    if (diff.removed.isNotEmpty) parts.add('取消 ${diff.removed.length} 门');
    if (diff.changed.isNotEmpty) parts.add('变更 ${diff.changed.length} 门');

    final names = <String>{
      ...diff.added.map((e) => e.courseName),
      ...diff.removed.map((e) => e.courseName),
      ...diff.changed.map((e) => e.courseName),
    }.take(3).toList();
    final totalAffected =
        diff.added.length + diff.removed.length + diff.changed.length;
    final detail = names.join('、');
    final detailSuffix = names.length < totalAffected ? ' 等' : '';
    return '${parts.join('，')}$detailSuffix：$detail';
  }

  /// Invalidates in-flight writes before account cache removal.
  void invalidate({String? account}) {
    if (account != null && _account != account.trim()) return;
    _reset();
    _account = null;
    notifyListeners();
  }

  void _reset() {
    _generation++;
    _cancelToken?.cancel();
    _cancelToken = null;
    _pending = null;
    _snapshot = null;
    _error = null;
  }

  Future<void> onQuerySettingsChanged() async {
    invalidate();
    try {
      await load();
      final account = _account;
      await Future.wait([
        _updateWidgets(),
        if (_enabled && account != null && account.isNotEmpty)
          _rescheduleExams(account, exams)
        else
          ExamReminderScheduler.cancelIfQueryDisabled(),
      ]);
      if (_enabled) unawaited(refresh(force: true));
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'ExamRepository',
        'exam settings update failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static Future<void> clearAccountCache(String account) {
    instance.invalidate(account: account);
    final clear = _cacheWrites.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await prefs.setInt(
        _sessionEpochKey,
        (prefs.getInt(_sessionEpochKey) ?? 0) + 1,
      );
      await prefs.remove(cacheKey(account));
    });
    _cacheWrites = clear.catchError((Object _) {});
    return clear.then((_) async {
      await WidgetUpdater.updateTodayWidget(trigger: 'exam_cache_clear');
    });
  }
}

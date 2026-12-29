import 'package:cqut_helper/api/schedule/schedule_api.dart';
import 'package:cqut_helper/manager/schedule_cache_database.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ScheduleRepository {
  ScheduleRepository(this.api);

  static final ScheduleRepository shared = ScheduleRepository(ScheduleApi());

  final ScheduleApi api;
  final _networkRequests = <String, (Future<ScheduleData>, String?)>{};

  Future<ScheduleData> loadFromNetwork({
    required String userId,
    required String encryptedPassword,
    String? weekNum,
    String? yearTerm,
    bool persistLastViewed = true,
    bool updateWidgetPins = false,
    bool waitForSideEffects = true,
    bool refreshReminders = true,
  }) async {
    final key = [
      userId.trim(),
      yearTerm?.trim() ?? '',
      weekNum?.trim() ?? '',
      persistLastViewed,
      updateWidgetPins,
      waitForSideEffects,
      refreshReminders,
    ].join('|');
    final existing = _networkRequests[key];
    if (existing != null) {
      AppLogger.I.step(
        'schedule.networkJoined',
        outcome: 'started',
        fields: {
          'sourceOperationId': existing.$2,
          'week': weekNum,
          'term': yearTerm,
        },
      );
      return existing.$1;
    }

    final request = api.loadFromNetwork(
      userId: userId,
      encryptedPassword: encryptedPassword,
      weekNum: weekNum,
      yearTerm: yearTerm,
      persistLastViewed: persistLastViewed,
      updateWidgetPins: updateWidgetPins,
      waitForSideEffects: waitForSideEffects,
      refreshReminders: refreshReminders,
    );
    _networkRequests[key] = (request, AppLogger.I.currentTraceId);
    try {
      return await request;
    } finally {
      if (identical(_networkRequests[key]?.$1, request)) {
        _networkRequests.remove(key);
      }
    }
  }

  Future<bool> isFresh(
    ScheduleData data, {
    Duration maxAge = const Duration(minutes: 15),
  }) async {
    final term = (data.yearTerm ?? '').trim();
    final week = (data.weekNum ?? '').trim();
    if (term.isEmpty || week.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    final userId = (prefs.getString('account') ?? '').trim();
    if (userId.isEmpty) return false;
    DateTime? fetchedAt;
    try {
      fetchedAt = await ScheduleCacheDatabase.instance.fetchedAt(
        userId: userId,
        yearTerm: term,
        weekNum: week,
      );
    } catch (_) {
      // Keeps pure Dart/widget tests and pre-migration metadata readable when
      // the sqflite platform channel is unavailable.
    }
    final legacyFetchedAt = prefs.getInt(
      ScheduleApi.lastFetchAtKey(userId, term, week),
    );
    fetchedAt ??= legacyFetchedAt == null || legacyFetchedAt <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(legacyFetchedAt);
    if (fetchedAt == null) return false;
    final age = DateTime.now().difference(fetchedAt);
    return !age.isNegative && age <= maxAge;
  }

  int get inFlightCount => _networkRequests.length;
}

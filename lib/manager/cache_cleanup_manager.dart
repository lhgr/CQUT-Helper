import 'dart:convert';
import 'dart:io';

import 'package:cqut_helper/manager/app_network_image_cache.dart';
import 'package:cqut_helper/manager/background_image_temp_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/manager/schedule_cache_database.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/exam_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppCacheType { timetable, userInfo, imageCache, logs }

@immutable
class AppCacheUsage {
  final AppCacheType type;
  final String title;
  final String description;
  final int? bytes;
  final bool supported;

  const AppCacheUsage({
    required this.type,
    required this.title,
    required this.description,
    required this.bytes,
    required this.supported,
  });
}

class CacheCleanupManager {
  static final ValueNotifier<int> timetableCacheEpoch = ValueNotifier(0);
  static final ValueNotifier<int> userInfoCacheEpoch = ValueNotifier(0);
  static final ValueNotifier<int> imageCacheEpoch = ValueNotifier(0);
  static final ValueNotifier<int> logCacheEpoch = ValueNotifier(0);

  static const Map<AppCacheType, String> _titles = {
    AppCacheType.timetable: '课表缓存',
    AppCacheType.userInfo: '个人信息缓存',
    AppCacheType.imageCache: '图片缓存',
    AppCacheType.logs: '日志缓存',
  };

  static Future<List<AppCacheUsage>> getUsages() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();

    final timetableKeys = keys.where(_isTimetableCacheKey);
    var timetableBytes = _estimatePrefsBytes(prefs, timetableKeys);
    try {
      timetableBytes += await ScheduleCacheDatabase.instance.estimatedBytes();
    } catch (_) {
      // sqflite is unavailable in pure widget tests; preference usage remains
      // useful there.
    }

    final userInfoKeys = keys.where((k) => k.startsWith('user_info_'));
    final userInfoBytes = _estimatePrefsBytes(prefs, userInfoKeys);

    final imageCacheBytes = await _getImageCacheBytes();
    final logBytes = await AppLogger.I.getLogBytes();

    return [
      AppCacheUsage(
        type: AppCacheType.timetable,
        title: titleOf(AppCacheType.timetable),
        description: '包含周课表、提醒状态与待处理调课信息',
        bytes: timetableBytes,
        supported: true,
      ),
      AppCacheUsage(
        type: AppCacheType.userInfo,
        title: titleOf(AppCacheType.userInfo),
        description: '包含“我的”页面的用户资料与展示状态',
        bytes: userInfoBytes,
        supported: true,
      ),
      AppCacheUsage(
        type: AppCacheType.imageCache,
        title: titleOf(AppCacheType.imageCache),
        description: '包含网络图片及背景处理临时文件，不含已保存的自定义背景图',
        bytes: imageCacheBytes,
        supported: true,
      ),
      AppCacheUsage(
        type: AppCacheType.logs,
        title: titleOf(AppCacheType.logs),
        description: '包含最近异常诊断、小组件原生日志及已导出的诊断文件',
        bytes: logBytes,
        supported: true,
      ),
    ];
  }

  static Future<Map<AppCacheType, int>> clear(Set<AppCacheType> types) async {
    if (types.isEmpty) return {};

    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    final clearedCounts = <AppCacheType, int>{};

    if (types.contains(AppCacheType.timetable)) {
      final examAccounts = keys
          .where((key) => key.startsWith('exam_cache_v1_'))
          .map((key) => key.substring('exam_cache_v1_'.length))
          .toSet();
      final currentAccount = (prefs.getString('account') ?? '').trim();
      if (currentAccount.isNotEmpty) examAccounts.add(currentAccount);
      for (final account in examAccounts) {
        await ExamRepository.clearAccountCache(account);
      }
      final toRemove = keys.where(_isTimetableCacheKey).toList(growable: false);
      for (final k in toRemove) {
        await prefs.remove(k);
      }
      var removedRows = 0;
      try {
        removedRows = await ScheduleCacheDatabase.instance.clearAll();
      } catch (_) {}
      clearedCounts[AppCacheType.timetable] = toRemove.length + removedRows;
      timetableCacheEpoch.value = timetableCacheEpoch.value + 1;
    }

    if (types.contains(AppCacheType.userInfo)) {
      final toRemove = keys
          .where((k) => k.startsWith('user_info_'))
          .toList(growable: false);
      for (final k in toRemove) {
        await prefs.remove(k);
      }
      clearedCounts[AppCacheType.userInfo] = toRemove.length;
      userInfoCacheEpoch.value = userInfoCacheEpoch.value + 1;
    }

    if (types.contains(AppCacheType.imageCache)) {
      for (final manager in AppNetworkImageCache.managers) {
        await manager.emptyCache();
      }
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      try {
        final tempDir = await getTemporaryDirectory();
        for (final dir in imageCacheDirectoriesIn(tempDir)) {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        }
        await BackgroundImageTempManager.cleanupIn(tempDir);
      } catch (_) {}
      clearedCounts[AppCacheType.imageCache] = 1;
      imageCacheEpoch.value = imageCacheEpoch.value + 1;
    }

    if (types.contains(AppCacheType.logs)) {
      final removed = await AppLogger.I.clearLogFiles();
      clearedCounts[AppCacheType.logs] = removed;
      logCacheEpoch.value = logCacheEpoch.value + 1;
    }

    try {
      await prefs.reload();
    } catch (_) {}

    return clearedCounts;
  }

  /// Removes data that belongs to one signed-in account while preserving
  /// device-wide appearance and service settings.
  static Future<int> clearAccountData(String userId) async {
    final normalizedUserId = userId.trim();
    if (normalizedUserId.isEmpty) return 0;
    await ExamRepository.clearAccountCache(normalizedUserId);

    final prefs = await SharedPreferences.getInstance();
    final toRemove = prefs
        .getKeys()
        .where((key) => isAccountScopedKey(key, normalizedUserId))
        .toList(growable: false);
    for (final key in toRemove) {
      await prefs.remove(key);
    }
    var removedScheduleRows = 0;
    try {
      removedScheduleRows = await ScheduleCacheDatabase.instance.clearUser(
        normalizedUserId,
      );
    } catch (_) {}
    timetableCacheEpoch.value = timetableCacheEpoch.value + 1;
    userInfoCacheEpoch.value = userInfoCacheEpoch.value + 1;
    try {
      await prefs.reload();
    } catch (_) {}
    return toRemove.length + removedScheduleRows;
  }

  @visibleForTesting
  static bool isAccountScopedKey(String key, String userId) {
    final normalizedUserId = userId.trim();
    if (normalizedUserId.isEmpty) return false;
    if (key == 'user_info_$normalizedUserId') return true;
    if (key == ExamRepository.cacheKey(normalizedUserId)) return true;

    final exactKeys = <String>{
      'schedule_last_week_$normalizedUserId',
      'schedule_last_term_$normalizedUserId',
      'schedule_widget_week_$normalizedUserId',
      'schedule_widget_term_$normalizedUserId',
      'schedule_pending_changes_$normalizedUserId',
      'schedule_notice_login_marker_$normalizedUserId',
      'schedule_last_successful_refresh_at_$normalizedUserId',
      'schedule_widget_refresh_state_$normalizedUserId',
      'schedule_widget_refresh_failure_$normalizedUserId',
    };
    if (exactKeys.contains(key)) return true;

    return key.startsWith('schedule_${normalizedUserId}_') ||
        key.startsWith('schedule_remote_${normalizedUserId}_') ||
        key.startsWith('schedule_fetch_at_${normalizedUserId}_') ||
        key.startsWith('schedule_notice_state_${normalizedUserId}_') ||
        key.startsWith('schedule_notified_${normalizedUserId}_') ||
        key.startsWith('schedule_course_color_map_v1_$normalizedUserId|');
  }

  static String titleOf(AppCacheType type) {
    return _titles[type] ?? type.name;
  }

  static bool _isTimetableCacheKey(String key) {
    if (key.startsWith('exam_cache_v1_')) return true;
    if (key == ScheduleSettingsManager.weekendModeKey ||
        key == ScheduleSettingsManager.legacyShowWeekendKey) {
      return false;
    }
    if (key == 'schedule_time_info_enabled') return false;
    if (key.startsWith('schedule_update_')) return false;
    if (key == 'schedule_open_update_from_notification') return false;

    if (key.startsWith('schedule_pending_changes_')) return true;
    if (key.startsWith('schedule_notified_')) return true;
    if (key.startsWith('schedule_last_week_')) return true;
    if (key.startsWith('schedule_last_term_')) return true;

    return key.startsWith('schedule_');
  }

  static int _estimatePrefsBytes(
    SharedPreferences prefs,
    Iterable<String> keys,
  ) {
    int total = 0;
    for (final k in keys) {
      final v = prefs.get(k);
      if (v == null) continue;
      total += utf8.encode(k).length + _estimateValueBytes(v);
    }
    return total;
  }

  static int _estimateValueBytes(Object value) {
    if (value is String) return utf8.encode(value).length;
    if (value is bool) return 1;
    if (value is int) return 8;
    if (value is double) return 8;
    if (value is List<String>) {
      int total = 0;
      for (final s in value) {
        total += utf8.encode(s).length;
      }
      return total;
    }
    return utf8.encode(value.toString()).length;
  }

  static Future<int?> _getImageCacheBytes() async {
    try {
      final tempDir = await getTemporaryDirectory();
      return await getImageCacheBytesIn(tempDir);
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static Iterable<Directory> imageCacheDirectoriesIn(Directory tempDir) sync* {
    for (final key in AppNetworkImageCache.diskCacheKeys) {
      yield Directory('${tempDir.path}${Platform.pathSeparator}$key');
    }
  }

  @visibleForTesting
  static Future<int> getImageCacheBytesIn(Directory tempDir) async {
    var total = 0;
    for (final dir in imageCacheDirectoriesIn(tempDir)) {
      if (await dir.exists()) {
        total += await _getDirectoryBytes(dir);
      }
    }
    total += await BackgroundImageTempManager.bytesIn(tempDir);
    return total;
  }

  static Future<int> _getDirectoryBytes(Directory dir) async {
    int total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
    return total;
  }
}

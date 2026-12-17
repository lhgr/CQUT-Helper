import 'package:cqut_helper/utils/preference_writes.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:cqut_helper/manager/exam_repository.dart';
import 'package:cqut_helper/utils/schedule_background_brightness_analyzer.dart';
import 'package:cqut_helper/utils/widget_updater.dart';

enum ScheduleDisplayDensity {
  compact(48),
  comfortable(60),
  spacious(76);

  final double sessionHeight;
  const ScheduleDisplayDensity(this.sessionHeight);
}

enum ScheduleColorMode { auto, light, dark, followApp }

enum ScheduleWeekendMode {
  automatic,
  alwaysShow,
  alwaysHide;

  static ScheduleWeekendMode? fromStored(Object? value, Object? legacyValue) {
    for (final mode in values) {
      if (mode.name == value) return mode;
    }
    return switch (legacyValue) {
      true => alwaysShow,
      false => automatic,
      _ => null,
    };
  }

  bool showsWeekend({required bool hasWeekendSchedule}) => switch (this) {
    automatic => hasWeekendSchedule,
    alwaysShow => true,
    alwaysHide => false,
  };
}

enum ScheduleDisplayOption { periodTime, location, teacher, trimCampus }

enum CourseAutoMode { off, dnd, silent }

@immutable
class QueryServiceSettings {
  final String baseUrl;
  final bool consented;
  final bool noticeEnabled;
  final bool examsEnabled;

  const QueryServiceSettings({
    required this.baseUrl,
    required this.consented,
    required this.noticeEnabled,
    required this.examsEnabled,
  });

  bool get canQueryNotices => consented && noticeEnabled;
  bool get canQueryExams => consented && examsEnabled;
}

class ScheduleSettingsManager {
  static ScheduleLayoutSettings _cachedLayoutSettings =
      const ScheduleLayoutSettings();

  static ScheduleLayoutSettings get cachedLayoutSettings =>
      _cachedLayoutSettings;

  static final ValueNotifier<int> experienceEpoch = ValueNotifier<int>(0);
  static final ValueNotifier<int> settingsEpoch = ValueNotifier<int>(0);
  static final ValueNotifier<int> displayOptionsEpoch = ValueNotifier<int>(0);
  static Future<void>? _displayWrites;
  static final _pendingDisplayOptions =
      <ScheduleDisplayOption, ({Object request, bool enabled})>{};
  static ({Object request, ScheduleWeekendMode mode})? _pendingWeekendMode;
  static const String weekendModeKey = 'schedule_weekend_mode';
  static const String legacyShowWeekendKey = 'schedule_show_weekend';
  static const String weekendMakeupNoticeDismissedKey =
      'schedule_weekend_makeup_notice_dismissed';
  static const String _prefsKeyTimeInfoEnabled = 'schedule_time_info_enabled';
  static const String backgroundPollingEnabledKey =
      'schedule_background_polling_enabled';
  static const String examQueryEnabledKey = 'schedule_exam_query_enabled';
  static const String noticePrivacyConsentVersionKey =
      'schedule_notice_privacy_consent_version';
  static const int currentNoticePrivacyConsentVersion = 3;
  static const String _prefsKeyNoticeApiBaseUrl =
      'schedule_notice_api_base_url';
  static Future<void>? _querySettingsWrites;
  static const String remindersEnabledKey = 'schedule_course_reminders_enabled';
  static const String defaultReminderMinutesKey =
      'schedule_default_reminder_minutes';
  static const String defaultReminderAtStartKey =
      'schedule_default_reminder_at_start';
  static const String courseAutoModeKey = 'schedule_course_auto_mode';
  static const String displayDensityKey = 'schedule_display_density';
  static const String defaultHomeTabKey = 'schedule_default_home_tab';
  static const String _gridCellWidthKey = 'schedule_grid_cell_width';
  static const String _gridCellHeightKey = 'schedule_grid_cell_height';
  static const String _showGridLinesKey = 'schedule_show_grid_lines';
  static const String _gridLineOpacityKey = 'schedule_grid_line_opacity';
  static const String backgroundImagePathKey = 'schedule_background_image_path';
  static const String backgroundOpacityKey = 'schedule_background_opacity';
  static const String backgroundOpacitySemanticsVersionKey =
      'schedule_background_opacity_semantics_version';
  static const int currentBackgroundOpacitySemanticsVersion = 2;
  static const String _backgroundBlurKey = 'schedule_background_blur';
  static const String scheduleColorModeKey = 'schedule_color_mode';
  static const String analyzedBackgroundBrightnessKey =
      'schedule_background_interface_brightness';
  static const String _hideLocationKey = 'schedule_card_hide_location';
  static const String _hideTeacherKey = 'schedule_card_hide_teacher';
  static const String _removeCampusPrefixKey =
      'schedule_card_remove_campus_prefix';
  static const String _horizontalCenterKey = 'schedule_card_horizontal_center';
  static const String _verticalCenterKey = 'schedule_card_vertical_center';
  static const String _cardRadiusKey = 'schedule_card_radius';
  static const String _cardTextScaleKey = 'schedule_card_text_scale';
  static const String _cardOpacityKey = 'schedule_card_opacity';
  static const String officialNoticeApiBaseUrl =
      'https://notice.dawndrizzle.top';

  bool weekendMakeupNoticeDismissed = false;
  bool timeInfoEnabled = true;
  bool backgroundPollingEnabled = false;
  bool remindersEnabled = false;
  int defaultReminderMinutes = 10;
  bool defaultReminderAtStart = false;
  CourseAutoMode courseAutoMode = CourseAutoMode.off;
  ScheduleDisplayDensity displayDensity = ScheduleDisplayDensity.comfortable;
  ScheduleLayoutSettings layoutSettings = _cachedLayoutSettings;
  int defaultHomeTab = 1;
  SharedPreferences? _displayPreferences;

  static ScheduleWeekendMode readWeekendMode(SharedPreferences? prefs) =>
      ScheduleWeekendMode.fromStored(
        prefs?.get(weekendModeKey),
        prefs?.get(legacyShowWeekendKey),
      ) ??
      ScheduleWeekendMode.automatic;

  ScheduleWeekendMode get weekendMode =>
      _pendingWeekendMode?.mode ?? readWeekendMode(_displayPreferences);

  static ({String key, bool defaultValue, bool inverted}) _displayStorage(
    ScheduleDisplayOption option,
  ) => switch (option) {
    ScheduleDisplayOption.periodTime => (
      key: _prefsKeyTimeInfoEnabled,
      defaultValue: true,
      inverted: false,
    ),
    ScheduleDisplayOption.location => (
      key: _hideLocationKey,
      defaultValue: false,
      inverted: true,
    ),
    ScheduleDisplayOption.teacher => (
      key: _hideTeacherKey,
      defaultValue: false,
      inverted: true,
    ),
    ScheduleDisplayOption.trimCampus => (
      key: _removeCampusPrefixKey,
      defaultValue: false,
      inverted: false,
    ),
  };

  Future<void> loadDisplayOptions() async {
    _displayPreferences = await SharedPreferences.getInstance();
  }

  bool displayOptionEnabled(ScheduleDisplayOption option) {
    final pending = _pendingDisplayOptions[option];
    if (pending != null) return pending.enabled;
    final storage = _displayStorage(option);
    final value =
        _displayPreferences?.getBool(storage.key) ?? storage.defaultValue;
    return storage.inverted ? !value : value;
  }

  Future<void> setWeekendMode(ScheduleWeekendMode mode) async {
    final request = Object();
    _pendingWeekendMode = (request: request, mode: mode);
    displayOptionsEpoch.value++;
    try {
      await _queueDisplayWrite(() async {
        final prefs = await SharedPreferences.getInstance();
        await writePreferences(prefs, {
          weekendModeKey: mode.name,
          legacyShowWeekendKey: null,
        });
        _displayPreferences = prefs;
        settingsEpoch.value++;
      });
    } finally {
      if (identical(_pendingWeekendMode?.request, request)) {
        _pendingWeekendMode = null;
        displayOptionsEpoch.value++;
      }
    }
  }

  ScheduleLayoutSettings get displayLayoutSettings {
    final layout = layoutSettings;
    final hideLocation = !displayOptionEnabled(ScheduleDisplayOption.location);
    final hideTeacher = !displayOptionEnabled(ScheduleDisplayOption.teacher);
    final trimCampus = displayOptionEnabled(ScheduleDisplayOption.trimCampus);
    if (layout.hideLocation == hideLocation &&
        layout.hideTeacher == hideTeacher &&
        layout.removeCampusPrefix == trimCampus) {
      return layout;
    }
    return layout.copyWith(
      hideLocation: hideLocation,
      hideTeacher: hideTeacher,
      removeCampusPrefix: trimCampus,
    );
  }

  Future<void> setDisplayOption(
    ScheduleDisplayOption option,
    bool enabled,
  ) async {
    final request = Object();
    _pendingDisplayOptions[option] = (request: request, enabled: enabled);
    displayOptionsEpoch.value++;
    try {
      await _queueDisplayWrite(() async {
        final prefs = await SharedPreferences.getInstance();
        final storage = _displayStorage(option);
        await writePreferences(prefs, {
          storage.key: storage.inverted ? !enabled : enabled,
        });
        _displayPreferences = prefs;
        timeInfoEnabled = prefs.getBool(_prefsKeyTimeInfoEnabled) ?? true;
        final hideLocation = prefs.getBool(_hideLocationKey) ?? false;
        final hideTeacher = prefs.getBool(_hideTeacherKey) ?? false;
        final trimCampus = prefs.getBool(_removeCampusPrefixKey) ?? false;
        layoutSettings = layoutSettings.copyWith(
          hideLocation: hideLocation,
          hideTeacher: hideTeacher,
          removeCampusPrefix: trimCampus,
        );
        _cachedLayoutSettings = _cachedLayoutSettings.copyWith(
          hideLocation: hideLocation,
          hideTeacher: hideTeacher,
          removeCampusPrefix: trimCampus,
        );
        settingsEpoch.value++;
      });
    } finally {
      if (identical(_pendingDisplayOptions[option]?.request, request)) {
        _pendingDisplayOptions.remove(option);
        displayOptionsEpoch.value++;
      }
    }
  }

  static Future<void> _queueDisplayWrite(Future<void> Function() write) {
    final operation = (_displayWrites ?? Future<void>.value()).then(
      (_) => write(),
    );
    late final Future<void> completion;
    void clearCompletedWrite() {
      if (identical(_displayWrites, completion)) _displayWrites = null;
    }

    completion = operation.then(
      (_) => clearCompletedWrite(),
      onError: (Object _, StackTrace _) => clearCompletedWrite(),
    );
    _displayWrites = completion;
    return operation;
  }

  static String normalizeNoticeApiBaseUrl(String raw) {
    final value = raw.trim();
    if (!isValidNoticeApiBaseUrl(value)) return officialNoticeApiBaseUrl;
    return Uri.parse(value).replace(path: '').toString();
  }

  static bool isValidNoticeApiBaseUrl(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return false;
    final parsed = Uri.tryParse(value);
    if (parsed == null) return false;
    if (parsed.scheme != 'https') return false;
    if (parsed.host.isEmpty || parsed.userInfo.isNotEmpty) return false;
    if (parsed.path.isNotEmpty && parsed.path != '/') return false;
    if (parsed.hasQuery || parsed.hasFragment) return false;
    return true;
  }

  static Future<String> loadNoticeApiBaseUrl() async {
    return (await loadQueryServiceSettings()).baseUrl;
  }

  static String _noticeApiBaseUrlIn(SharedPreferences prefs) =>
      normalizeNoticeApiBaseUrl(
        prefs.getString(_prefsKeyNoticeApiBaseUrl) ?? '',
      );

  static Future<QueryServiceSettings> loadQueryServiceSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return queryServiceSettingsIn(prefs);
  }

  static QueryServiceSettings queryServiceSettingsIn(SharedPreferences prefs) {
    final consented = _hasQueryServiceConsent(prefs);
    return QueryServiceSettings(
      baseUrl: _noticeApiBaseUrlIn(prefs),
      consented: consented,
      noticeEnabled:
          consented && (prefs.getBool(backgroundPollingEnabledKey) ?? false),
      examsEnabled: consented && (prefs.getBool(examQueryEnabledKey) ?? false),
    );
  }

  static Future<void> saveQueryServiceSettings({
    required String baseUrl,
    required bool consented,
    required bool noticeEnabled,
    required bool examsEnabled,
  }) async {
    if (baseUrl.trim().isNotEmpty && !isValidNoticeApiBaseUrl(baseUrl)) {
      throw ArgumentError.value(baseUrl, 'baseUrl', '需要 HTTPS 服务根地址');
    }
    await _saveQueryServiceSettings(
      baseUrl: normalizeNoticeApiBaseUrl(baseUrl),
      consented: consented,
      noticeEnabled: noticeEnabled,
      examsEnabled: examsEnabled,
    );
  }

  static Future<void> _saveQueryServiceSettings({
    String? baseUrl,
    required bool consented,
    required bool noticeEnabled,
    required bool examsEnabled,
  }) async {
    final pending = _querySettingsWrites;
    final write = () async {
      await pending;
      final prefs = await SharedPreferences.getInstance();
      final previous = queryServiceSettingsIn(prefs);
      final addressChanged = baseUrl != null && baseUrl != previous.baseUrl;
      if ((!consented || addressChanged) &&
          !await prefs.remove(noticePrivacyConsentVersionKey)) {
        throw StateError('教务查询隐私授权更新失败');
      }
      if (!await prefs.setBool(
            backgroundPollingEnabledKey,
            consented && noticeEnabled,
          ) ||
          !await prefs.setBool(
            examQueryEnabledKey,
            consented && examsEnabled,
          ) ||
          (baseUrl != null &&
              !await prefs.setString(_prefsKeyNoticeApiBaseUrl, baseUrl))) {
        throw StateError('教务查询设置保存失败');
      }
      if (consented &&
          !await prefs.setInt(
            noticePrivacyConsentVersionKey,
            currentNoticePrivacyConsentVersion,
          )) {
        throw StateError('教务查询隐私授权保存失败');
      }
      return (
        noticesChanged:
            previous.canQueryNotices != (consented && noticeEnabled),
        examsChanged:
            previous.canQueryExams != (consented && examsEnabled) ||
            (previous.canQueryExams && addressChanged),
      );
    }();
    final barrier = write.then<void>((_) {}, onError: (Object _) {});
    _querySettingsWrites = barrier;
    final changes = await write.whenComplete(() {
      if (identical(_querySettingsWrites, barrier)) _querySettingsWrites = null;
    });
    settingsEpoch.value++;
    if (changes.examsChanged) {
      await ExamRepository.instance.onQuerySettingsChanged();
    } else if (changes.noticesChanged) {
      await WidgetUpdater.updateTodayWidget(trigger: 'notice_polling_changed');
    }
  }

  static bool _hasQueryServiceConsent(SharedPreferences prefs) =>
      prefs.getInt(noticePrivacyConsentVersionKey) ==
      currentNoticePrivacyConsentVersion;

  static bool isNoticeEnhancementEnabledIn(SharedPreferences prefs) =>
      _hasQueryServiceConsent(prefs) &&
      (prefs.getBool(backgroundPollingEnabledKey) ?? false);

  static Future<bool> isNoticeEnhancementEnabled() async =>
      (await loadQueryServiceSettings()).canQueryNotices;

  static bool isExamQueryEnabledIn(SharedPreferences prefs) =>
      _hasQueryServiceConsent(prefs) &&
      (prefs.getBool(examQueryEnabledKey) ?? false);

  static Future<bool> isExamQueryEnabled() async =>
      (await loadQueryServiceSettings()).canQueryExams;

  static bool isOfficialNoticeApiBaseUrl(String raw) {
    return normalizeNoticeApiBaseUrl(raw) == officialNoticeApiBaseUrl;
  }

  static Future<void> clearQueryServiceAuthorization() =>
      _saveQueryServiceSettings(
        consented: false,
        noticeEnabled: false,
        examsEnabled: false,
      );

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _displayPreferences = prefs;
    final storedBackgroundOpacity = prefs.getDouble(backgroundOpacityKey);
    final storedBackgroundOpacityVersion =
        prefs.getInt(backgroundOpacitySemanticsVersionKey) ?? 1;
    // Version 1 controlled image opacity. Version 2 controls the surface layer
    // drawn over a fully opaque image. Complementing the value keeps the same
    // pixels on upgrade; the next explicit save persists the version 2 value.
    final backgroundOpacity = storedBackgroundOpacity == null
        ? const ScheduleLayoutSettings().backgroundOpacity
        : storedBackgroundOpacityVersion >=
              currentBackgroundOpacitySemanticsVersion
        ? storedBackgroundOpacity
        : 1 - storedBackgroundOpacity;
    final backgroundImagePath = prefs.getString(backgroundImagePathKey)?.trim();
    final savedColorMode = prefs.getString(scheduleColorModeKey);
    final scheduleColorMode = ScheduleColorMode.values.firstWhere(
      (mode) => mode.name == savedColorMode,
      orElse: () => ScheduleColorMode.auto,
    );
    final savedBrightness = prefs.getString(analyzedBackgroundBrightnessKey);
    Brightness? analyzedBackgroundBrightness = switch (savedBrightness) {
      'light' => Brightness.light,
      'dark' => Brightness.dark,
      _ => null,
    };
    if (backgroundImagePath == null || backgroundImagePath.isEmpty) {
      analyzedBackgroundBrightness = null;
      await prefs.remove(analyzedBackgroundBrightnessKey);
    } else if (scheduleColorMode == ScheduleColorMode.auto &&
        analyzedBackgroundBrightness == null) {
      analyzedBackgroundBrightness =
          await ScheduleBackgroundBrightnessAnalyzer.analyzePath(
            backgroundImagePath,
          );
      final brightness = analyzedBackgroundBrightness;
      if (brightness != null) {
        await prefs.setString(analyzedBackgroundBrightnessKey, brightness.name);
      }
    }
    weekendMakeupNoticeDismissed =
        prefs.getBool(weekendMakeupNoticeDismissedKey) ?? false;
    timeInfoEnabled = prefs.getBool(_prefsKeyTimeInfoEnabled) ?? true;
    backgroundPollingEnabled = isNoticeEnhancementEnabledIn(prefs);
    remindersEnabled = prefs.getBool(remindersEnabledKey) ?? false;
    defaultReminderMinutes = (prefs.getInt(defaultReminderMinutesKey) ?? 10)
        .clamp(1, 120);
    defaultReminderAtStart = prefs.getBool(defaultReminderAtStartKey) ?? false;
    final savedAutoMode = prefs.getString(courseAutoModeKey);
    courseAutoMode = CourseAutoMode.values.firstWhere(
      (mode) => mode.name == savedAutoMode,
      orElse: () => CourseAutoMode.off,
    );
    final densityName = prefs.getString(displayDensityKey);
    displayDensity = ScheduleDisplayDensity.values.firstWhere(
      (value) => value.name == densityName,
      orElse: () => ScheduleDisplayDensity.comfortable,
    );
    layoutSettings = ScheduleLayoutSettings(
      gridCellWidth: (prefs.getDouble(_gridCellWidthKey) ?? 52)
          .clamp(
            ScheduleLayoutSettings.minGridCellWidth,
            ScheduleLayoutSettings.maxGridCellWidth,
          )
          .toDouble(),
      gridCellHeight:
          (prefs.getDouble(_gridCellHeightKey) ?? displayDensity.sessionHeight)
              .clamp(
                ScheduleLayoutSettings.minGridCellHeight,
                ScheduleLayoutSettings.maxGridCellHeight,
              )
              .toDouble(),
      showGridLines: prefs.getBool(_showGridLinesKey) ?? true,
      gridLineOpacity:
          (prefs.getDouble(_gridLineOpacityKey) ??
                  ScheduleLayoutSettings.defaultGridLineOpacity)
              .clamp(0.0, 1.0)
              .toDouble(),
      backgroundImagePath: backgroundImagePath,
      backgroundOpacity: backgroundOpacity.clamp(0.0, 1.0).toDouble(),
      backgroundBlur: (prefs.getDouble(_backgroundBlurKey) ?? 0)
          .clamp(0.0, 20.0)
          .toDouble(),
      colorMode: scheduleColorMode,
      analyzedBackgroundBrightness: analyzedBackgroundBrightness,
      hideLocation: prefs.getBool(_hideLocationKey) ?? false,
      hideTeacher: prefs.getBool(_hideTeacherKey) ?? false,
      removeCampusPrefix: prefs.getBool(_removeCampusPrefixKey) ?? false,
      horizontalCenter: prefs.getBool(_horizontalCenterKey) ?? false,
      verticalCenter: prefs.getBool(_verticalCenterKey) ?? false,
      cardRadius: (prefs.getDouble(_cardRadiusKey) ?? 12)
          .clamp(0.0, 28.0)
          .toDouble(),
      textScale: (prefs.getDouble(_cardTextScaleKey) ?? 1)
          .clamp(0.7, 1.5)
          .toDouble(),
      cardOpacity: (prefs.getDouble(_cardOpacityKey) ?? 1)
          .clamp(0.1, 1.0)
          .toDouble(),
    );
    _cachedLayoutSettings = layoutSettings;
    defaultHomeTab = (prefs.getInt(defaultHomeTabKey) ?? 1).clamp(0, 2);
  }

  Future<void> dismissWeekendMakeupNotice() async {
    weekendMakeupNoticeDismissed = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(weekendMakeupNoticeDismissedKey, true);
  }

  Future<void> saveExperienceSettings({
    required bool remindersEnabled,
    required int defaultReminderMinutes,
    required ScheduleDisplayDensity displayDensity,
    required int defaultHomeTab,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    this.remindersEnabled = remindersEnabled;
    this.defaultReminderMinutes = defaultReminderMinutes.clamp(0, 120);
    this.displayDensity = displayDensity;
    this.defaultHomeTab = defaultHomeTab.clamp(0, 2);
    await prefs.setBool(remindersEnabledKey, this.remindersEnabled);
    await prefs.setInt(defaultReminderMinutesKey, this.defaultReminderMinutes);
    await prefs.setString(displayDensityKey, displayDensity.name);
    await prefs.setInt(defaultHomeTabKey, this.defaultHomeTab);
    experienceEpoch.value++;
    settingsEpoch.value++;
  }

  Future<void> saveReminderSettings({
    required bool remindersEnabled,
    required int defaultReminderMinutes,
    required bool defaultReminderAtStart,
    required CourseAutoMode courseAutoMode,
  }) async {
    if (defaultReminderMinutes < 1 || defaultReminderMinutes > 120) {
      throw ArgumentError.value(
        defaultReminderMinutes,
        'defaultReminderMinutes',
        'must be between 1 and 120',
      );
    }
    final prefs = await SharedPreferences.getInstance();
    this.remindersEnabled = remindersEnabled;
    this.defaultReminderMinutes = defaultReminderMinutes;
    this.defaultReminderAtStart = defaultReminderAtStart;
    this.courseAutoMode = courseAutoMode;
    await prefs.setBool(remindersEnabledKey, remindersEnabled);
    await prefs.setInt(defaultReminderMinutesKey, defaultReminderMinutes);
    await prefs.setBool(defaultReminderAtStartKey, defaultReminderAtStart);
    await prefs.setString(courseAutoModeKey, courseAutoMode.name);
    experienceEpoch.value++;
    settingsEpoch.value++;
  }

  Future<void> saveLayoutSettings(
    ScheduleLayoutSettings value, {
    bool preserveDisplayOptions = false,
  }) => _queueDisplayWrite(() async {
    final prefs = await SharedPreferences.getInstance();
    final normalized = preserveDisplayOptions
        ? value.normalized().copyWith(
            hideLocation: prefs.getBool(_hideLocationKey) ?? false,
            hideTeacher: prefs.getBool(_hideTeacherKey) ?? false,
            removeCampusPrefix: prefs.getBool(_removeCampusPrefixKey) ?? false,
          )
        : value.normalized();
    final backgroundPath = normalized.backgroundImagePath;
    final hasBackground = backgroundPath != null && backgroundPath.isNotEmpty;
    await writePreferences(prefs, {
      _gridCellWidthKey: normalized.gridCellWidth,
      _gridCellHeightKey: normalized.gridCellHeight,
      _showGridLinesKey: normalized.showGridLines,
      _gridLineOpacityKey: normalized.gridLineOpacity,
      backgroundImagePathKey: hasBackground ? backgroundPath : null,
      backgroundOpacityKey: normalized.backgroundOpacity,
      backgroundOpacitySemanticsVersionKey:
          currentBackgroundOpacitySemanticsVersion,
      _backgroundBlurKey: normalized.backgroundBlur,
      scheduleColorModeKey: normalized.colorMode.name,
      analyzedBackgroundBrightnessKey: hasBackground
          ? normalized.analyzedBackgroundBrightness?.name
          : null,
      'schedule_top_bar_surface_opacity': null,
      'schedule_side_bar_surface_opacity': null,
      'schedule_bottom_bar_surface_opacity': null,
      'schedule_navigation_surface_opacity': null,
      'schedule_navigation_surface_advanced_mode': null,
      'schedule_navigation_surface_advanced_initialized': null,
      if (!preserveDisplayOptions) ...{
        _hideLocationKey: normalized.hideLocation,
        _hideTeacherKey: normalized.hideTeacher,
        _removeCampusPrefixKey: normalized.removeCampusPrefix,
      },
      _horizontalCenterKey: normalized.horizontalCenter,
      _verticalCenterKey: normalized.verticalCenter,
      _cardRadiusKey: normalized.cardRadius,
      _cardTextScaleKey: normalized.textScale,
      _cardOpacityKey: normalized.cardOpacity,
    });
    _displayPreferences = prefs;
    layoutSettings = normalized;
    _cachedLayoutSettings = normalized;
    if (!preserveDisplayOptions) displayOptionsEpoch.value++;
    settingsEpoch.value++;
  });
}

@immutable
class ScheduleLayoutSettings {
  static const double minGridCellWidth = 40;
  static const double maxGridCellWidth = 96;
  static const double minGridCellHeight = 40;
  static const double maxGridCellHeight = 96;
  static const double defaultGridLineOpacity = 0.2;

  final double gridCellWidth;
  final double gridCellHeight;
  final bool showGridLines;
  final double gridLineOpacity;
  final String? backgroundImagePath;
  final double backgroundOpacity;
  final double backgroundBlur;
  final ScheduleColorMode colorMode;
  final Brightness? analyzedBackgroundBrightness;
  final bool hideLocation;
  final bool hideTeacher;
  final bool removeCampusPrefix;
  final bool horizontalCenter;
  final bool verticalCenter;
  final double cardRadius;
  final double textScale;
  final double cardOpacity;

  const ScheduleLayoutSettings({
    this.gridCellWidth = 52,
    this.gridCellHeight = 60,
    this.showGridLines = true,
    this.gridLineOpacity = defaultGridLineOpacity,
    this.backgroundImagePath,
    this.backgroundOpacity = 0.68,
    this.backgroundBlur = 0,
    this.colorMode = ScheduleColorMode.auto,
    this.analyzedBackgroundBrightness,
    this.hideLocation = false,
    this.hideTeacher = false,
    this.removeCampusPrefix = false,
    this.horizontalCenter = false,
    this.verticalCenter = false,
    this.cardRadius = 12,
    this.textScale = 1,
    this.cardOpacity = 1,
  });

  ScheduleLayoutSettings copyWith({
    double? gridCellWidth,
    double? gridCellHeight,
    bool? showGridLines,
    double? gridLineOpacity,
    String? backgroundImagePath,
    bool clearBackgroundImage = false,
    double? backgroundOpacity,
    double? backgroundBlur,
    ScheduleColorMode? colorMode,
    Brightness? analyzedBackgroundBrightness,
    bool clearAnalyzedBackgroundBrightness = false,
    bool? hideLocation,
    bool? hideTeacher,
    bool? removeCampusPrefix,
    bool? horizontalCenter,
    bool? verticalCenter,
    double? cardRadius,
    double? textScale,
    double? cardOpacity,
  }) {
    return ScheduleLayoutSettings(
      gridCellWidth: gridCellWidth ?? this.gridCellWidth,
      gridCellHeight: gridCellHeight ?? this.gridCellHeight,
      showGridLines: showGridLines ?? this.showGridLines,
      gridLineOpacity: gridLineOpacity ?? this.gridLineOpacity,
      backgroundImagePath: clearBackgroundImage
          ? null
          : backgroundImagePath ?? this.backgroundImagePath,
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      colorMode: colorMode ?? this.colorMode,
      analyzedBackgroundBrightness: clearAnalyzedBackgroundBrightness
          ? null
          : analyzedBackgroundBrightness ?? this.analyzedBackgroundBrightness,
      hideLocation: hideLocation ?? this.hideLocation,
      hideTeacher: hideTeacher ?? this.hideTeacher,
      removeCampusPrefix: removeCampusPrefix ?? this.removeCampusPrefix,
      horizontalCenter: horizontalCenter ?? this.horizontalCenter,
      verticalCenter: verticalCenter ?? this.verticalCenter,
      cardRadius: cardRadius ?? this.cardRadius,
      textScale: textScale ?? this.textScale,
      cardOpacity: cardOpacity ?? this.cardOpacity,
    );
  }

  ScheduleLayoutSettings normalized() => copyWith(
    gridCellWidth: gridCellWidth
        .clamp(minGridCellWidth, maxGridCellWidth)
        .toDouble(),
    gridCellHeight: gridCellHeight
        .clamp(minGridCellHeight, maxGridCellHeight)
        .toDouble(),
    gridLineOpacity: gridLineOpacity.clamp(0.0, 1.0).toDouble(),
    backgroundOpacity: backgroundOpacity.clamp(0.0, 1.0).toDouble(),
    backgroundBlur: backgroundBlur.clamp(0.0, 20.0).toDouble(),
    cardRadius: cardRadius.clamp(0.0, 28.0).toDouble(),
    textScale: textScale.clamp(0.7, 1.5).toDouble(),
    cardOpacity: cardOpacity.clamp(0.1, 1.0).toDouble(),
    backgroundImagePath: backgroundImagePath?.trim(),
  );

  Brightness resolveBrightness({
    required Brightness appBrightness,
    required bool hasBackground,
  }) {
    if (!hasBackground) return appBrightness;
    return switch (colorMode) {
      ScheduleColorMode.light => Brightness.light,
      ScheduleColorMode.dark => Brightness.dark,
      ScheduleColorMode.followApp => appBrightness,
      ScheduleColorMode.auto => analyzedBackgroundBrightness ?? appBrightness,
    };
  }
}

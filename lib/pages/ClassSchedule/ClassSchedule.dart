import 'dart:async';

import 'package:cqut_helper/manager/exam_repository.dart';

import 'package:dio/dio.dart';

import 'package:cqut_helper/manager/cache_cleanup_manager.dart';
import 'package:cqut_helper/manager/academic_calendar_manager.dart';
import 'package:cqut_helper/pages/ClassSchedule/controllers/schedule_controller.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/schedule_refresh_state.dart';
import 'package:cqut_helper/manager/schedule_update_manager.dart';
import 'package:cqut_helper/manager/schedule_customization_manager.dart';
import 'package:cqut_helper/manager/onboarding_manager.dart';
import 'package:cqut_helper/manager/schedule_message_center_manager.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/model/schedule_week_change.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/utils/academic_calendar_resolver.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/schedule_diagnostics.dart';
import 'package:cqut_helper/pages/ClassSchedule/controllers/schedule_week_loader.dart'
    show ScheduleCredentialsUnavailable;
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_app_bar.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_inline_notice_panel.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_onboarding_hint.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_page_view.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_return_week_button.dart';
import 'package:cqut_helper/pages/ClassSchedule/course_preference_editor.dart';
import 'package:cqut_helper/pages/ClassSchedule/custom_course_editor_page.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/term_picker_sheet.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/week_picker_sheet.dart';
import 'package:cqut_helper/pages/Settings/app_settings_page.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:cqut_helper/manager/schedule_update_intents.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cqut_helper/utils/schedule_ics_service.dart';
import 'package:cqut_helper/pages/Login/Login.dart';

part 'class_schedule_actions.dart';
part 'class_schedule_loading.dart';
part 'class_schedule_updates.dart';
part 'class_schedule_navigation.dart';

class ClassscheduleView extends StatefulWidget {
  final ScheduleController? controller;

  const ClassscheduleView({super.key, this.controller});

  @override
  State<ClassscheduleView> createState() => _ClassscheduleViewState();
}

class _ClassscheduleViewState extends State<ClassscheduleView>
    with WidgetsBindingObserver {
  late final ScheduleController _controller;
  final ScheduleSettingsManager _settingsManager = ScheduleSettingsManager();
  late final ScheduleUpdateManager _updateManager;

  ScheduleData? _currentScheduleData; // 当前显示的周数据
  AcademicCalendarSnapshot? _academicCalendar;

  // 获取控制器属性的 Getter
  Map<int, ScheduleData> get _weekCache => _controller.weekCache;
  List<String>? get _weekList => _controller.weekList;
  String? get _actualCurrentWeekStr => _controller.actualCurrentWeekStr;
  String? get _actualCurrentTermStr => _controller.actualCurrentTermStr;
  String? get _currentTerm => _controller.currentTerm;
  bool? get _nowInTeachingWeek => _controller.nowInTeachingWeek;
  String? get _nowStatusLabel => _controller.nowStatusLabel;

  bool _loading = true; // 默认为 true，防止初始空数据渲染
  String? _error;
  final Set<(String, int)> _failedWeeks = {};
  bool _locationReady = false;
  bool _locationLoading = false;
  ScheduleLocationRequest? _locationTarget;
  String? _locationError;
  bool _locationNeedsLogin = false;
  bool _locationAuthenticating = false;
  DateTime? _lastSuccessfulRefreshAt;

  int _lastOpenChangesToken = 0;
  int _lastTimetableCacheEpoch = CacheCleanupManager.timetableCacheEpoch.value;

  // 用于周切换的 PageController
  PageController? _pageController;
  int _currentWeekIndex = 0; // 对应 weekList 的 0 基索引
  bool _initialBootRequestPending = true;
  bool _userChangedWeekDuringInitialBoot = false;
  bool _weekPageScrolling = false;
  bool _initialBackgroundSyncStarted = false;
  bool _allWeeksPrefetchInFlight = false;
  bool _allWeeksPrefetchComplete = false;
  bool _allWeeksPrefetchAttempted = false;
  int _viewGeneration = 0;
  String? _prefetchScope;
  String? _prefetchWeekList;
  ScheduleData? _deferredBackgroundData;
  Timer? _initialBackgroundSyncTimer;
  Timer? _allWeeksPrefetchTimer;
  Timer? _deviceDateTimer;
  bool _followDeviceWeek = true;
  DateTime? _schoolTodayDate;
  DateTime? _schoolTodayReceivedAt;

  DateTime? _lastMessageTime;
  List<String> _inlineNoticeMessages = const <String>[];

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? ScheduleController();
    _updateManager = ScheduleUpdateManager(controller: _controller);
    ExamRepository.instance.addListener(_onExamsChanged);
    unawaited(ExamRepository.instance.load());
    WidgetsBinding.instance.addObserver(this);
    ScheduleUpdateIntents.openChangesSheet.addListener(_onOpenChangesSheet);
    ScheduleUpdateIntents.scheduleUpdated.addListener(_onScheduleUpdated);
    ScheduleUpdateIntents.openWeek.addListener(_onOpenWeek);
    CacheCleanupManager.timetableCacheEpoch.addListener(
      _onTimetableCacheCleared,
    );
    ScheduleCustomizationManager.instance.addListener(_onCustomizationChanged);
    ScheduleSettingsManager.settingsEpoch.addListener(_onSettingsChanged);
    ScheduleSettingsManager.displayOptionsEpoch.addListener(
      _onDisplayOptionsChanged,
    );
    AcademicCalendarManager.instance.epoch.addListener(
      _onAcademicCalendarChanged,
    );
    _loadPreferences();
    _loadInitialData().whenComplete(() {
      if (!mounted) return;
      _locationReady = true;
      _onOpenWeek();
    });
    _scheduleDeviceDateCheck();
  }

  @override
  void dispose() {
    ExamRepository.instance.removeListener(_onExamsChanged);
    WidgetsBinding.instance.removeObserver(this);
    ScheduleUpdateIntents.openChangesSheet.removeListener(_onOpenChangesSheet);
    ScheduleUpdateIntents.scheduleUpdated.removeListener(_onScheduleUpdated);
    ScheduleUpdateIntents.openWeek.removeListener(_onOpenWeek);
    CacheCleanupManager.timetableCacheEpoch.removeListener(
      _onTimetableCacheCleared,
    );
    ScheduleCustomizationManager.instance.removeListener(
      _onCustomizationChanged,
    );
    ScheduleSettingsManager.settingsEpoch.removeListener(_onSettingsChanged);
    ScheduleSettingsManager.displayOptionsEpoch.removeListener(
      _onDisplayOptionsChanged,
    );
    AcademicCalendarManager.instance.epoch.removeListener(
      _onAcademicCalendarChanged,
    );
    _updateManager.dispose();
    _initialBackgroundSyncTimer?.cancel();
    _allWeeksPrefetchTimer?.cancel();
    _deviceDateTimer?.cancel();
    _controller.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  void _setState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  void _onExamsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _restoreExamTimeAxis() async {
    await _controller.refreshTimeInfoIfEnabled(force: true);
    if (mounted) setState(() {});
  }

  void _dismissWeekendMakeupNotice() {
    if (_settingsManager.weekendMakeupNoticeDismissed) return;
    unawaited(_settingsManager.dismissWeekendMakeupNotice());
    setState(() {});
  }

  String? get _refreshStatusText {
    final at = _lastSuccessfulRefreshAt;
    if (at == null) return null;
    final now = DateTime.now();
    final sameDay =
        now.year == at.year && now.month == at.month && now.day == at.day;
    final prefix = sameDay ? '今天' : '${at.month}/${at.day}';
    final hour = at.hour.toString().padLeft(2, '0');
    final minute = at.minute.toString().padLeft(2, '0');
    return '$prefix $hour:$minute更新';
  }

  bool get _requiresReauthentication {
    final text = (_error ?? '').toLowerCase();
    return text.contains('登录') ||
        text.contains('凭证') ||
        text.contains('鉴权') ||
        text.contains('credential');
  }

  Future<void> _reauthenticate() async {
    if (!await requestReauthentication(context) || !mounted) return;
    await _controller.loadCredentials();
    await _loadFromNetwork(trigger: 'reauthenticated');
  }

  void _onTimetableCacheCleared() {
    final epoch = CacheCleanupManager.timetableCacheEpoch.value;
    if (epoch == _lastTimetableCacheEpoch) return;
    _lastTimetableCacheEpoch = epoch;
    _viewGeneration++;
    _resetDeferredWork();
    _controller.reset();
    _cancelLocation();
    _failedWeeks.clear();
    _schoolTodayDate = null;
    _schoolTodayReceivedAt = null;
    if (!mounted) return;
    final pc = _pageController;
    setState(() {
      _currentScheduleData = null;
      _error = null;
      _loading = true;
      _currentWeekIndex = 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (pc != null && pc.hasClients) {
        pc.jumpToPage(0);
      }
    });
    _loadFromNetwork(trigger: 'cache_cleared');
  }

  void _onScheduleUpdated() {
    if (!mounted) return;
    if (_weekList != null &&
        _currentWeekIndex >= 0 &&
        _currentWeekIndex < _weekList!.length) {
      final week = _weekList![_currentWeekIndex];
      final wInt = int.tryParse(week) ?? 0;
      final data = _controller.weekCache[wInt];
      if (data != null) {
        setState(() {
          _currentScheduleData = data;
        });
        return;
      }
    }
    setState(() {});
  }

  Future<void> _onCustomizationChanged() async {
    final generation = _viewGeneration;
    final current = _currentScheduleData;
    final week = (current?.weekNum ?? '').trim();
    final term = (current?.yearTerm ?? '').trim();
    if (week.isEmpty || term.isEmpty) return;
    await _controller.reloadMemoryCacheFromDisk(yearTerm: term);
    if (!mounted || generation != _viewGeneration) return;
    final currentWeek = int.tryParse(week);
    final refreshed = currentWeek == null ? null : _weekCache[currentWeek];
    setState(() {
      if (refreshed != null) _currentScheduleData = refreshed;
    });
  }

  Future<void> _onSettingsChanged() async {
    await _settingsManager.load();
    if (mounted) setState(() {});
    if (_settingsManager.timeInfoEnabled) {
      final loaded = await _controller.loadTimeInfoFromCacheIfAny();
      if (loaded && mounted) setState(() {});
      unawaited(
        _controller.refreshTimeInfoIfEnabled(force: true).then((changed) {
          if (changed && mounted) setState(() {});
        }),
      );
    }
  }

  void _onDisplayOptionsChanged() => _setState(() {});

  void _onAcademicCalendarChanged() {
    final term = (_currentScheduleData?.yearTerm ?? '').trim();
    if (term.isEmpty) return;
    unawaited(_loadAcademicCalendar(term));
  }

  bool _weekHasDisplayedCourses(ScheduleData data) {
    final days = data.weekDayList ?? const [];
    final resolved = <AcademicCalendarResolvedDay>[];
    for (final day in days) {
      final date = ScheduleDate.tryParseWeekDate(day.weekDate);
      if (date == null) continue;
      resolved.add(
        resolveAcademicCalendarDay(
          actualDate: date,
          schedules: _weekCache.values,
          calendar: _academicCalendar,
          includeHolidayEvents: true,
        ),
      );
    }
    if (resolved.isEmpty) return (data.eventList ?? const []).isNotEmpty;
    return resolved.any((day) => day.events.isNotEmpty);
  }

  Future<void> _loadAcademicCalendar(
    String term, {
    bool checkDue = false,
  }) async {
    final manager = AcademicCalendarManager.instance;
    final cached = await manager.loadCached(term);
    if (!mounted || (_currentScheduleData?.yearTerm ?? '').trim() != term) {
      return;
    }
    setState(() => _academicCalendar = cached);
    final current = _currentScheduleData;
    if (cached != null && current != null) {
      unawaited(_ensureCalendarSourceWeeks(cached, current));
    }
    if (checkDue) {
      unawaited(manager.refreshIfDue(term, trigger: 'schedule_page_load'));
    }
  }

  Future<void> _ensureCalendarSourceWeeks(
    AcademicCalendarSnapshot calendar,
    ScheduleData current,
  ) async {
    final currentRange = ScheduleDate.tryExtractWeekRange(
      current.weekDayList,
      reference: DateTime.now(),
    );
    final currentWeek = int.tryParse((current.weekNum ?? '').trim());
    final term = (current.yearTerm ?? '').trim();
    if (currentRange == null ||
        currentWeek == null ||
        calendar.yearTerm != term) {
      return;
    }
    final account = _controller.userId;
    final needed = <int>{};
    for (final day in calendar.days) {
      if (!day.isTeachingDay || day.scheduleDate == null) continue;
      if (day.date.isBefore(currentRange.start) ||
          day.date.isAfter(currentRange.end)) {
        continue;
      }
      final source = day.scheduleDate!;
      final delta = source.difference(currentRange.start).inDays;
      final sourceWeek = (delta / 7).floor();
      needed.add(currentWeek + sourceWeek);
    }
    var changed = false;
    for (final week in needed) {
      if (_weekCache.containsKey(week)) continue;
      final loaded = await _controller.ensureWeekLoaded(
        week.toString(),
        term,
        updateLastViewed: false,
      );
      if (!mounted || _currentTerm != term || _controller.userId != account) {
        return;
      }
      changed |= loaded;
    }
    if (changed) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncToDeviceDate());
      final current = _currentScheduleData;
      if (current != null) {
        _allWeeksPrefetchAttempted = false;
        _scheduleAllWeeksPrefetch(current);
      }
      _scheduleDeviceDateCheck();
      _consumePendingChangesIfAny();
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasBackground = ScheduleBackground.hasImage(
      _settingsManager.layoutSettings,
    );
    final chromeColor = hasBackground ? Colors.transparent : null;
    if (_currentScheduleData == null &&
        (_locationLoading || _locationError != null)) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('课表'),
          centerTitle: true,
          backgroundColor: chromeColor,
        ),
        body: Center(
          child: SingleChildScrollView(child: _buildLocationNotice()),
        ),
      );
    }
    if ((_currentScheduleData == null || _weekList == null) && _loading) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text("课表"),
          centerTitle: true,
          backgroundColor: chromeColor,
          surfaceTintColor: Colors.transparent,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if ((_currentScheduleData == null || _weekList == null) && _error != null) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text("课表"),
          centerTitle: true,
          backgroundColor: chromeColor,
          surfaceTintColor: Colors.transparent,
        ),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  if (_requiresReauthentication)
                    FilledButton.icon(
                      onPressed: _reauthenticate,
                      icon: const Icon(Icons.login),
                      label: const Text('重新登录'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => _loadFromNetwork(),
                    icon: const Icon(Icons.refresh),
                    label: const Text("重试"),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // 防止 _weekList 为空时导致的 Null Check Error
    if (_weekList == null || _weekList!.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text("课表"),
          centerTitle: true,
          backgroundColor: chromeColor,
          surfaceTintColor: Colors.transparent,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final displayedWeek = _weekList![_currentWeekIndex];
    final displayedSchedule = _weekCache[int.tryParse(displayedWeek) ?? -1];
    final deviceDate = DateTime.now();
    final todayDate = DateUtils.isSameDay(_schoolTodayReceivedAt, deviceDate)
        ? _schoolTodayDate ?? deviceDate
        : deviceDate;
    final showFab = shouldShowScheduleReturnWeekButton(
      displayedWeek: displayedWeek,
      displayedTerm: _currentScheduleData?.yearTerm,
      actualCurrentWeek: _actualCurrentWeekStr,
      actualCurrentTerm: _actualCurrentTermStr,
      displayedScheduleCoversToday:
          _currentScheduleData != null &&
          ScheduleDate.dataCoversDate(_currentScheduleData!, DateTime.now()),
    );

    return LayoutBuilder(
      builder: (context, constraints) => Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: showFab
            ? ScheduleReturnWeekButton(
                onPressed: _returnToCurrentWeek,
                transparentBackground: hasBackground,
              )
            : null,
        appBar: ScheduleAppBar(
          context: context,
          availableWidth: constraints.maxWidth,
          loading: _loading,
          weekList: _weekList,
          currentWeekIndex: _currentWeekIndex,
          currentScheduleData: _currentScheduleData,
          nowInTeachingWeek: _nowInTeachingWeek,
          nowStatusLabel: _nowStatusLabel,
          refreshStatusText: _refreshStatusText,
          onRefresh: () {
            unawaited(ExamRepository.instance.refresh(force: true));
            unawaited(
              _loadFromNetwork(
                weekNum: _weekList![_currentWeekIndex],
                yearTerm: _currentScheduleData?.yearTerm,
                updateWidgetPins:
                    _actualCurrentWeekStr == null ||
                    _actualCurrentTermStr == null ||
                    (_weekList![_currentWeekIndex] == _actualCurrentWeekStr &&
                        _currentScheduleData?.yearTerm ==
                            _actualCurrentTermStr),
              ),
            );
          },
          onSettings: _showScheduleSettingsPage,
          onWeekPicker: _showWeekPickerSheet,
          onTermPicker: _showTermPickerSheet,
          onAddCourse: _openCustomCourseEditor,
          onExportIcs: _exportIcs,
          settingsScope: SettingsScheduleScope(
            userId: _controller.userId ?? '',
            yearTerm: _currentScheduleData?.yearTerm ?? '',
          ),
          transparentBackground: hasBackground,
        ),
        body: Column(
          children: [
            if (_locationLoading || _locationError != null)
              _buildLocationNotice(),
            if (_inlineNoticeMessages.isNotEmpty)
              ScheduleInlineNoticePanel(
                notices: _inlineNoticeMessages,
                onDismissOne: _dismissInlineNoticeAt,
                onDismissAll: _clearInlineNotices,
              ),
            ScheduleOnboardingHintVisibility(
              manager: OnboardingManager.instance,
              readyToShow:
                  !_loading &&
                  _currentScheduleData != null &&
                  _weekList != null &&
                  _weekList!.isNotEmpty &&
                  _weekCache[int.tryParse(displayedWeek) ?? -1] != null,
              hasInlineNotices: _inlineNoticeMessages.isNotEmpty,
              hasCourses: () =>
                  displayedSchedule != null &&
                  _weekHasDisplayedCourses(displayedSchedule),
            ),
            Expanded(
              child: SchedulePageView(
                pageController: _pageController,
                onPageChanged: _onPageChanged,
                onScrollActivityChanged: _onWeekPageScrollActivityChanged,
                weekList: _weekList!,
                weekCache: _weekCache,
                failedWeeks: {
                  for (final failure in _failedWeeks)
                    if (failure.$1 == _currentTerm) failure.$2,
                },
                onRetryWeek: (week) {
                  final term = _currentTerm;
                  if (term != null) _ensureWeekLoaded(week, term);
                },
                todayDate: todayDate,
                weekendMode: _settingsManager.weekendMode,
                weekendNoticeDismissed:
                    _settingsManager.weekendMakeupNoticeDismissed,
                onDismissWeekendNotice: _dismissWeekendMakeupNotice,
                academicCalendar: _academicCalendar,
                onBoundaryMessage: _showBoundaryMessage,
                currentWeekIndex: _currentWeekIndex,
                timeInfoList: _controller.timeInfoList,
                showTimeLabels: _settingsManager.displayOptionEnabled(
                  ScheduleDisplayOption.periodTime,
                ),
                exams: ExamRepository.instance.exams,
                onRestoreExamTimeAxis: () => unawaited(_restoreExamTimeAxis()),
                layoutSettings: _settingsManager.displayLayoutSettings,
                resolveCourseDetailEvents: _resolveCourseDetailEvents,
                onEditCourse: _editCourse,
                onDeleteCourse: _deleteCustomCourse,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

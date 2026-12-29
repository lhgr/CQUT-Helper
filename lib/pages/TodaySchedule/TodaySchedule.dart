import 'dart:async';
import 'dart:ui' as ui show FontFeature;

import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/manager/academic_calendar_manager.dart';
import 'package:cqut_helper/manager/schedule_refresh_state.dart';
import 'package:cqut_helper/manager/schedule_customization_manager.dart';
import 'package:cqut_helper/pages/ClassSchedule/controllers/schedule_controller.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/course_detail_dialog.dart';
import 'package:cqut_helper/pages/TodaySchedule/widgets/daily_quote_card.dart';
import 'package:cqut_helper/utils/schedule_date.dart';
import 'package:cqut_helper/utils/academic_calendar_resolver.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/schedule_diagnostics.dart';
import 'package:cqut_helper/pages/ClassSchedule/controllers/schedule_week_loader.dart'
    show ScheduleCredentialsUnavailable;
import 'package:cqut_helper/utils/widget_navigation.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class TodayScheduleView extends StatefulWidget {
  final bool isActive;
  final ScheduleController? controller;

  const TodayScheduleView({super.key, this.isActive = true, this.controller});

  @override
  State<TodayScheduleView> createState() => _TodayScheduleViewState();
}

class _TodayScheduleViewState extends State<TodayScheduleView> {
  late final ScheduleController _controller;
  bool _refreshing = false;
  bool _reauthenticating = false;

  ScheduleData? _scheduleData;
  bool _loading = true;
  String? _error;
  DateTime? _lastSuccessfulRefreshAt;
  String _dataSource = '缓存';
  AcademicCalendarSnapshot? _academicCalendar;
  String? _academicCalendarTerm;
  int _lastHandledWidgetNavigationToken = 0;
  bool _handlingWidgetNavigation = false;
  DateTime? _widgetDate;
  DateTime get _displayDate => _widgetDate ?? _now;
  bool get _displayingToday =>
      academicCalendarDateKey(_displayDate) == academicCalendarDateKey(_now);
  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  int _quoteRefreshToken = 0;

  List<CampusTimeInfo>? get _timeInfoList => _controller.timeInfoList;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? ScheduleController();
    WidgetNavigation.request.addListener(_onWidgetNavigation);
    ScheduleCustomizationManager.instance.addListener(_onCustomizationChanged);
    AcademicCalendarManager.instance.epoch.addListener(
      _onAcademicCalendarChanged,
    );
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _loadInitialData();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onWidgetNavigation());
  }

  @override
  void dispose() {
    WidgetNavigation.request.removeListener(_onWidgetNavigation);
    ScheduleCustomizationManager.instance.removeListener(
      _onCustomizationChanged,
    );
    AcademicCalendarManager.instance.epoch.removeListener(
      _onAcademicCalendarChanged,
    );
    _clockTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onAcademicCalendarChanged() {
    final term = (_scheduleData?.yearTerm ?? '').trim();
    if (term.isEmpty) return;
    unawaited(_loadAcademicCalendar(term));
  }

  Future<void> _loadAcademicCalendar(
    String term, {
    bool checkDue = false,
  }) async {
    if (!mounted) return;
    if (_academicCalendarTerm != term) {
      _academicCalendarTerm = term;
      if (_academicCalendar != null) {
        setState(() => _academicCalendar = null);
      }
    }
    final manager = AcademicCalendarManager.instance;
    final cached = await manager.loadCached(term);
    if (!mounted || (_scheduleData?.yearTerm ?? '').trim() != term) return;
    setState(() => _academicCalendar = cached);
    if (cached != null) unawaited(_ensureCalendarSourceWeek(cached));
    if (checkDue) {
      unawaited(manager.refreshIfDue(term, trigger: 'today_page_load'));
    }
  }

  Future<void> _ensureCalendarSourceWeek(
    AcademicCalendarSnapshot calendar,
  ) async {
    final data = _scheduleData;
    final rule = calendar.dayAt(_displayDate);
    final sourceDate = rule?.isTeachingDay == true ? rule!.scheduleDate : null;
    if (data == null || sourceDate == null) return;
    final range = ScheduleDate.tryExtractWeekRange(
      data.weekDayList,
      reference: _displayDate,
    );
    final currentWeek = int.tryParse((data.weekNum ?? '').trim());
    final term = (data.yearTerm ?? '').trim();
    if (range == null || currentWeek == null || term.isEmpty) return;
    final delta = sourceDate.difference(range.start).inDays;
    final week = currentWeek + (delta / 7).floor();
    if (_controller.weekCache.containsKey(week)) return;
    await _controller.ensureWeekLoaded(
      week.toString(),
      term,
      updateLastViewed: false,
    );
    if (mounted) setState(() {});
  }

  Future<void> _onCustomizationChanged() async {
    final current = _scheduleData;
    if (current == null) return;
    final refreshed = await _controller.loadFromCache(
      weekNum: current.weekNum,
      yearTerm: current.yearTerm,
    );
    if (refreshed != null && mounted) {
      setState(() => _scheduleData = refreshed);
    }
  }

  Future<void> _loadInitialData() async {
    unawaited(
      _controller.loadTimeInfoFromCacheIfAny().then((loaded) {
        if (loaded && mounted) {
          setState(() {});
        }
      }),
    );
    unawaited(
      _controller.refreshTimeInfoIfEnabled().then((changed) {
        if (changed && mounted) {
          setState(() {});
        }
      }),
    );
    await _loadSchedule();
    _onWidgetNavigation();
  }

  Future<void> _onWidgetNavigation() async {
    final navigation = WidgetNavigation.request.value;
    if (navigation?.itemKind == 'exam') return;
    if (!mounted ||
        !widget.isActive ||
        _loading ||
        _refreshing ||
        _handlingWidgetNavigation ||
        navigation == null ||
        navigation.token == _lastHandledWidgetNavigationToken) {
      return;
    }
    _handlingWidgetNavigation = true;
    try {
      if (WidgetNavigation.consumeSyncAction(navigation)) {
        await _loadSchedule(forceRefresh: true, widgetSync: true);
      }
      if (!mounted) return;
      final data = _scheduleData;
      if (data == null) return;
      _lastHandledWidgetNavigationToken = navigation.token;
      final target = navigation.targetDate();
      final term = (data.yearTerm ?? '').trim();
      final calendar = await AcademicCalendarManager.instance.loadCached(term);
      if (!mounted) return;
      setState(() => _academicCalendar = calendar);
      final sourceDate = calendar?.dayAt(target)?.scheduleDate ?? target;
      final week = ScheduleDate.weekNumberForDate(data, sourceDate);
      if (week != null && !_controller.weekCache.containsKey(week)) {
        await _controller.ensureWeekLoaded(
          week.toString(),
          term,
          updateLastViewed: false,
        );
      }
      if (!mounted) return;
      setState(() {
        _widgetDate =
            academicCalendarDateKey(target) ==
                academicCalendarDateKey(DateTime.now())
            ? null
            : target;
      });
      if (!navigation.hasCourse) return;
      final resolved = resolveAcademicCalendarDay(
        actualDate: target,
        schedules: {..._controller.weekCache.values, data},
        calendar: calendar,
      );
      final eventId = navigation.eventId?.trim() ?? '';
      final eventName = navigation.eventName?.trim() ?? '';
      final events = resolved.events
          .map((item) => item.event)
          .where(
            (event) => eventId.isNotEmpty
                ? (event.eventID ?? '').trim() == eventId
                : (event.eventName ?? '').trim() == eventName,
          )
          .toList(growable: false);
      if (events.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showCourseDetailDialog(
          context,
          courseName: (events.first.eventName ?? '').trim(),
          events: events,
        );
      });
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'TodaySchedule',
        'widget navigation failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _handlingWidgetNavigation = false;
      if (WidgetNavigation.request.value?.token != navigation.token) {
        unawaited(_onWidgetNavigation());
      }
    }
  }

  @override
  void didUpdateWidget(covariant TodayScheduleView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _onWidgetNavigation(),
      );
    }
  }

  Future<void> _loadSchedule({
    bool forceRefresh = false,
    bool widgetSync = false,
    String? trigger,
  }) => AppLogger.I.operation(
    'schedule.todayLoad',
    trigger:
        trigger ??
        (widgetSync
            ? 'widget_manual_refresh'
            : forceRefresh
            ? 'manual_refresh'
            : 'page_opened'),
    body: (operation) => _loadScheduleInOperation(
      operation,
      forceRefresh: forceRefresh,
      widgetSync: widgetSync,
    ),
  );

  Future<void> _loadScheduleInOperation(
    DiagnosticOperation operation, {
    required bool forceRefresh,
    required bool widgetSync,
  }) async {
    if (!mounted || _refreshing) {
      operation.finish(
        'skipped',
        reason: mounted ? 'refresh_in_progress' : 'page_disposed',
      );
      return;
    }
    setState(() {
      _refreshing = true;
      if (forceRefresh) {
        _quoteRefreshToken++;
      } else {
        _loading = true;
      }
      if (_scheduleData == null) _error = null;
    });

    ScheduleData? cached;
    try {
      if (widgetSync) {
        await _controller.loadCredentials();
        await ScheduleRefreshState.markLoading(_controller.userId ?? '');
        await WidgetUpdater.updateTodayWidget(trigger: 'widget_manual_loading');
      }
      if (!forceRefresh) {
        cached = await _controller.loadFromCache();
        if (cached != null && mounted) {
          setState(() {
            final term = (cached!.yearTerm ?? '').trim();
            if (_academicCalendarTerm != term) {
              _academicCalendarTerm = term;
              _academicCalendar = null;
            }
            _scheduleData = cached;
            _loading = false;
            _dataSource = '缓存';
          });
          AppLogger.I.step(
            'schedule.pageApplied',
            outcome: 'succeeded',
            fields: {'data_source': 'disk_cache', 'week': cached.weekNum},
          );
          final term = (cached.yearTerm ?? '').trim();
          if (term.isNotEmpty) await _loadAcademicCalendar(term);
          await _loadRefreshSnapshot();
        }
      }

      final cacheCoversToday =
          cached != null && ScheduleDate.dataCoversDate(cached, DateTime.now());
      final cacheIsFresh =
          cacheCoversToday && await _controller.isFresh(cached);
      final shouldFetchNetwork =
          forceRefresh || cached == null || !cacheCoversToday || !cacheIsFresh;

      if (shouldFetchNetwork) {
        final before = _scheduleData;
        final networkData = await _controller.loadFromNetwork(
          persistLastViewed: false,
          updateWidgetPins: false,
          trigger: forceRefresh ? 'today_manual_refresh' : 'today_initial_load',
        );
        _controller.processLoadedData(networkData);
        if (!mounted) {
          AppLogger.I.step(
            'schedule.pageApplied',
            outcome: 'skipped',
            reason: 'page_disposed',
          );
          operation.finish('skipped', reason: 'page_disposed');
          return;
        }
        recordScheduleDataCompared(before, networkData);
        setState(() {
          final term = (networkData.yearTerm ?? '').trim();
          if (_academicCalendarTerm != term) {
            _academicCalendarTerm = term;
            _academicCalendar = null;
          }
          _scheduleData = networkData;
          _error = null;
          _dataSource = '在线';
        });
        AppLogger.I.step(
          'schedule.pageApplied',
          outcome: 'succeeded',
          fields: {'data_source': 'network', 'week': networkData.weekNum},
        );
        await _loadRefreshSnapshot();
      } else {
        AppLogger.I.step(
          'schedule.networkLoad',
          outcome: 'skipped',
          reason: 'cache_fresh',
        );
      }
      final term = (_scheduleData?.yearTerm ?? '').trim();
      if (term.isNotEmpty) {
        unawaited(_loadAcademicCalendar(term, checkDue: true));
      }
    } catch (e, stackTrace) {
      if (widgetSync) {
        await ScheduleRefreshState.markFailure(
          _controller.userId ?? '',
          failure: ScheduleRefreshState.looksLikeCredentialFailure(e)
              ? ScheduleWidgetRefreshFailure.credentialInvalid
              : ScheduleWidgetRefreshFailure.generic,
        );
      }
      if (e is ScheduleCredentialsUnavailable) {
        operation.finish('skipped', reason: e.reason);
      } else {
        operation.finish('failed', error: e, stackTrace: stackTrace);
      }
      AppLogger.I.step(
        'schedule.pageApplied',
        outcome: 'skipped',
        reason: 'load_failed',
      );
      if (!mounted) return;
      final term = (_scheduleData?.yearTerm ?? '').trim();
      if (term.isNotEmpty) {
        unawaited(
          AcademicCalendarManager.instance.refreshIfDue(
            term,
            trigger: 'today_page_cached_fallback',
          ),
        );
      }
      setState(() {
        _error = _mapError(e);
      });
    } finally {
      if (widgetSync) {
        await WidgetUpdater.updateTodayWidget(
          trigger: 'widget_manual_complete',
        );
      }
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
        unawaited(_onWidgetNavigation());
      }
    }
  }

  Future<void> _loadRefreshSnapshot() async {
    final userId = _controller.userId;
    if (userId == null || userId.trim().isEmpty) return;
    final snapshot = await ScheduleRefreshState.load(userId);
    if (!mounted) return;
    setState(() {
      _lastSuccessfulRefreshAt = snapshot.lastSuccessfulRefreshAt;
    });
  }

  String get _freshnessText {
    final at = _lastSuccessfulRefreshAt;
    final saved = _error != null || _dataSource == '缓存';
    if (at == null) return saved ? '使用已保存课表' : '课表已更新';
    final now = DateTime.now();
    final sameDay =
        now.year == at.year && now.month == at.month && now.day == at.day;
    final date = sameDay ? '' : '${at.month}月${at.day}日 ';
    final hour = at.hour.toString().padLeft(2, '0');
    final minute = at.minute.toString().padLeft(2, '0');
    final updated = '更新于 $date$hour:$minute';
    return saved ? '已保存课表 · $updated' : updated;
  }

  String _mapError(Object error) {
    if (error.toString().toLowerCase().contains('login')) {
      return '需要登录后才能查看今日课表。';
    }
    if (ScheduleRefreshState.looksLikeCredentialFailure(error) ||
        error.toString().contains('鉴权')) {
      return '登录凭证已失效，请重新登录。';
    }
    return '无法加载今日课表，请检查网络后重试。';
  }

  bool get _requiresReauthentication {
    final text = (_error ?? '').toLowerCase();
    return text.contains('登录') ||
        text.contains('凭证') ||
        text.contains('鉴权') ||
        text.contains('credential');
  }

  Future<void> _reauthenticate() async {
    if (_reauthenticating || _refreshing) return;
    setState(() => _reauthenticating = true);
    try {
      if (!await requestReauthentication(context) || !mounted) return;
      await _loadSchedule(forceRefresh: true, trigger: 'reauthenticated');
    } finally {
      if (mounted) setState(() => _reauthenticating = false);
    }
  }

  List<EventItem> _todayEvents(ScheduleData data) {
    final resolved = _resolvedToday(data);
    if (resolved != null &&
        (resolved.sourceSchedule != null ||
            _academicCalendar != null ||
            !_displayingToday)) {
      final events = resolved.events
          .map((item) {
            if (!item.isMapped) return item.event;
            final originalNote = (item.event.note ?? '').trim();
            return EventItem.fromJson({
              ...item.event.toJson(),
              'weekDay': item.actualDate.weekday.toString(),
              'note': [
                if (originalNote.isNotEmpty) originalNote,
                '调休：原${academicCalendarDateKey(item.sourceDate)}课程',
              ].join(' · '),
            });
          })
          .toList(growable: true);
      events.sort((a, b) {
        final bySession = _sessionStart(a).compareTo(_sessionStart(b));
        if (bySession != 0) return bySession;
        return _sessionEnd(a).compareTo(_sessionEnd(b));
      });
      return events;
    }
    final weekDay = _displayDate.weekday.toString();
    final events = (data.eventList ?? const <EventItem>[])
        .where((event) => (event.weekDay ?? '').trim() == weekDay)
        .toList(growable: false);
    events.sort((a, b) {
      final bySession = _sessionStart(a).compareTo(_sessionStart(b));
      if (bySession != 0) return bySession;
      final byEnd = _sessionEnd(a).compareTo(_sessionEnd(b));
      if (byEnd != 0) return byEnd;
      return (a.eventName ?? '').compareTo(b.eventName ?? '');
    });
    return events;
  }

  AcademicCalendarResolvedDay? _resolvedToday(ScheduleData data) {
    final schedules = <ScheduleData>{..._controller.weekCache.values, data};
    return resolveAcademicCalendarDay(
      actualDate: _displayDate,
      schedules: schedules,
      calendar: _academicCalendar,
    );
  }

  int _sessionStart(EventItem event) {
    final parsed = int.tryParse((event.sessionStart ?? '').trim());
    if (parsed != null && parsed > 0) return parsed;
    var minSession = 99;
    for (final raw in event.sessionList ?? const <String>[]) {
      final value = int.tryParse(raw.trim());
      if (value != null && value > 0 && value < minSession) {
        minSession = value;
      }
    }
    return minSession == 99 ? 99 : minSession;
  }

  int _sessionLast(EventItem event) {
    final parsed = int.tryParse((event.sessionLast ?? '').trim());
    if (parsed != null && parsed > 0) return parsed;
    final sessions = event.sessionList ?? const <String>[];
    return sessions.isEmpty ? 1 : sessions.length;
  }

  int _sessionEnd(EventItem event) {
    final start = _sessionStart(event);
    if (start <= 0 || start >= 99) return start;
    return start + _sessionLast(event) - 1;
  }

  String _sessionLabel(EventItem event) {
    final start = _sessionStart(event);
    final end = _sessionEnd(event);
    if (start > 0 && start < 99 && end >= start) {
      return '第$start-$end节';
    }
    final sessions = (event.sessionList ?? const <String>[])
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .join('、');
    return sessions.isEmpty ? '' : '第$sessions节';
  }

  String? _timeRangeLabel(EventItem event) {
    final timeInfoList = _timeInfoList;
    if (timeInfoList == null || timeInfoList.isEmpty) return null;

    final startNum = _sessionStart(event);
    final endNum = _sessionEnd(event);
    if (startNum <= 0 || endNum < startNum) return null;

    CampusTimeInfo? startInfo;
    CampusTimeInfo? endInfo;
    for (final info in timeInfoList) {
      if (info.sessionNum == startNum) startInfo = info;
      if (info.sessionNum == endNum) endInfo = info;
    }
    final start = (startInfo?.startTime ?? '').trim();
    final end = (endInfo?.endTime ?? '').trim();
    if (start.isEmpty || end.isEmpty) return null;
    return '$start - $end';
  }

  _CourseMoment? _courseMoment(List<EventItem> events) {
    final timeInfo = _timeInfoList;
    if (timeInfo == null || timeInfo.isEmpty || events.isEmpty) return null;
    final clocks = <int, ({int start, int end})>{};
    for (final info in timeInfo) {
      final session = info.sessionNum;
      final start = _minuteOfDay(info.startTime);
      final end = _minuteOfDay(info.endTime);
      if (session != null && start != null && end != null) {
        clocks[session] = (start: start, end: end);
      }
    }
    final nowMinute = _now.hour * 60 + _now.minute;
    _CourseMoment? next;
    for (final event in events) {
      final start = clocks[_sessionStart(event)]?.start;
      final end = clocks[_sessionEnd(event)]?.end;
      if (start == null || end == null) continue;
      if (nowMinute >= start && nowMinute < end) {
        return _CourseMoment(
          kind: _CourseMomentKind.ongoing,
          event: event,
          minutes: end - nowMinute,
        );
      }
      if (start > nowMinute) {
        final candidate = _CourseMoment(
          kind: _CourseMomentKind.next,
          event: event,
          minutes: start - nowMinute,
        );
        if (next == null || candidate.minutes < next.minutes) next = candidate;
      }
    }
    return next ??
        _CourseMoment(
          kind: _CourseMomentKind.finished,
          event: events.last,
          minutes: 0,
        );
  }

  int? _minuteOfDay(String? raw) {
    final match = RegExp(r'(\d{1,2})\s*[:：]\s*(\d{1,2})').firstMatch(raw ?? '');
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null || hour > 23 || minute > 59) return null;
    return hour * 60 + minute;
  }

  bool _isTodayCovered(ScheduleData data) {
    return {
      ..._controller.weekCache.values,
      data,
    }.any((schedule) => ScheduleDate.dataCoversDate(schedule, _displayDate));
  }

  String _weekDayLabel(int weekDay) {
    const labels = <int, String>{
      1: '星期一',
      2: '星期二',
      3: '星期三',
      4: '星期四',
      5: '星期五',
      6: '星期六',
      7: '星期日',
    };
    return labels[weekDay] ?? '今天';
  }

  @override
  Widget build(BuildContext context) {
    final data = _scheduleData;
    final background = AppTheme.pageBackground(context);
    final now = _displayDate;
    final appBar = AppTheme.pageAppBar(
      context,
      _displayingToday ? '今日' : '${now.month}月${now.day}日课表',
      actions: [
        if (!_displayingToday)
          TextButton(
            onPressed: () => setState(() => _widgetDate = null),
            child: const Text('回到今日'),
          ),
      ],
    );
    if (_loading && data == null) {
      return Scaffold(
        backgroundColor: background,
        appBar: appBar,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (data == null) {
      return Scaffold(
        backgroundColor: background,
        appBar: appBar,
        body: ListView(
          padding: AppTheme.pagePadding,
          children: [
            AppGroupSurface(
              child: _EmptyState(
                icon: Icons.event_busy_outlined,
                title: _requiresReauthentication ? '需要重新登录' : '课表暂时不可用',
                message: _error ?? '暂无可用的课表数据。',
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_requiresReauthentication)
                  FilledButton.icon(
                    onPressed: _reauthenticating || _refreshing
                        ? null
                        : _reauthenticate,
                    icon: const Icon(Icons.login),
                    label: const Text('重新登录'),
                  ),
                OutlinedButton.icon(
                  onPressed: _refreshing
                      ? null
                      : () => _loadSchedule(forceRefresh: true),
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final week = ScheduleDate.weekNumberForDate(data, now);
    final coveredToday = _isTodayCovered(data);
    final resolvedToday = _academicCalendar == null
        ? null
        : _resolvedToday(data);
    final calendarHoliday = resolvedToday?.isHoliday == true;
    final calendarMissingSource = resolvedToday?.sourceMissing == true;
    final events =
        (coveredToday || resolvedToday?.isTeachingDay == true) &&
            !calendarHoliday &&
            !calendarMissingSource
        ? _todayEvents(data)
        : const <EventItem>[];
    final moment = events.isEmpty || !_displayingToday
        ? null
        : _courseMoment(events);
    final hasCourseCount =
        calendarHoliday ||
        (!calendarMissingSource &&
            (coveredToday || resolvedToday?.isTeachingDay == true));

    return Scaffold(
      backgroundColor: background,
      appBar: appBar,
      body: RefreshIndicator(
        onRefresh: () => _loadSchedule(forceRefresh: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: AppTheme.pagePadding,
          children: [
            _DateSummary(
              dateText:
                  '${now.month}月${now.day}日 ${_weekDayLabel(now.weekday)}',
              termText: data.yearTerm?.trim().isNotEmpty == true
                  ? data.yearTerm!.trim()
                  : '当前学期',
              weekText: week == null ? '本周' : '第$week周',
              freshnessText: _freshnessText,
            ),
            if (!calendarHoliday &&
                !calendarMissingSource &&
                resolvedToday?.isTeachingDay == true) ...[
              const SizedBox(height: AppTheme.groupSpacing),
              _InfoBanner(
                icon: Icons.event_available_outlined,
                message: [
                  if (resolvedToday!.label.isNotEmpty) resolvedToday.label,
                  '按原课表${academicCalendarDateKey(resolvedToday.scheduleDate!)}上课',
                ].join(' · '),
              ),
            ],
            if (moment != null) ...[
              const SizedBox(height: AppTheme.groupSpacing),
              _NowNextCard(
                moment: moment,
                time:
                    _timeRangeLabel(moment.event) ??
                    _sessionLabel(moment.event),
                onTap: moment.kind == _CourseMomentKind.finished
                    ? null
                    : () => _openEventDetails(moment.event),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: AppTheme.groupSpacing),
              _InfoBanner(
                icon: _requiresReauthentication
                    ? Icons.login_outlined
                    : Icons.wifi_off_outlined,
                message: _requiresReauthentication
                    ? '请重新登录后刷新，正在显示已保存课表。'
                    : '刷新失败，正在显示已保存课表。',
                actionLabel: _requiresReauthentication ? '重新登录' : '重试',
                onAction: _refreshing || _reauthenticating
                    ? null
                    : _requiresReauthentication
                    ? _reauthenticate
                    : () => _loadSchedule(forceRefresh: true),
              ),
            ],
            const SizedBox(height: AppTheme.groupSpacing),
            AppGroup(
              title: _displayingToday ? '今日课程' : '当日课程',
              caption: hasCourseCount ? '${events.length}项安排' : null,
              children: [
                if (calendarHoliday)
                  _EmptyState(
                    icon: Icons.event_busy_outlined,
                    title: _displayingToday ? '今日放假' : '当日放假',
                    message: resolvedToday!.label.isEmpty
                        ? '当天没有课程安排。'
                        : '${resolvedToday.label}，当天没有课程安排。',
                  )
                else if (calendarMissingSource)
                  _EmptyState(
                    icon: Icons.sync_problem_outlined,
                    title: '调休课表尚未加载',
                    message: [
                      if (resolvedToday!.label.isNotEmpty) resolvedToday.label,
                      if (resolvedToday.scheduleDate != null)
                        '按原课表${academicCalendarDateKey(resolvedToday.scheduleDate!)}上课',
                      '请下拉刷新后重试。',
                    ].join(' · '),
                  )
                else if (!coveredToday && resolvedToday?.isTeachingDay != true)
                  const _EmptyState(
                    icon: Icons.event_note_outlined,
                    title: '当前不在教学周',
                    message: '当天不在已加载课表对应的教学周范围内。',
                  )
                else if (events.isEmpty)
                  _EmptyState(
                    icon: Icons.free_breakfast_outlined,
                    title: _displayingToday ? '今天没课' : '当天没课',
                  )
                else
                  for (final (index, event) in events.indexed)
                    _buildEventRow(event, index),
              ],
            ),
            DailyQuoteCard(
              key: const ValueKey('today_daily_quote'),
              active: widget.isActive,
              refreshToken: _quoteRefreshToken,
            ),
          ],
        ),
      ),
    );
  }

  void _openEventDetails(EventItem event) {
    showCourseDetailDialog(
      context,
      courseName: event.eventName ?? '未命名课程',
      events: [event],
    );
  }

  Widget _buildEventRow(EventItem event, int index) {
    final time = _timeRangeLabel(event) ?? _sessionLabel(event);
    final name = (event.eventName ?? '').trim();

    return _TodayCourseRow(
      accentColor: index.isEven ? Colors.blue : Colors.deepPurple,
      title: name.isEmpty ? '未命名课程' : name,
      location: (event.address ?? '').trim(),
      note: (event.note ?? '').trim(),
      time: time,
      onTap: () => _openEventDetails(event),
    );
  }
}

class _TodayCourseRow extends StatelessWidget {
  const _TodayCourseRow({
    required this.accentColor,
    required this.title,
    required this.location,
    required this.note,
    required this.time,
    required this.onTap,
  });

  final Color accentColor;
  final String title;
  final String location;
  final String note;
  final String time;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppGroupIcon(icon: Icons.menu_book_outlined, color: accentColor),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (location.isNotEmpty || time.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      _CoursePlaceAndTime(location: location, time: time),
                    ],
                    if (note.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        note,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CoursePlaceAndTime extends StatelessWidget {
  const _CoursePlaceAndTime({required this.location, required this.time});

  final String location;
  final String time;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 4,
      children: [
        if (location.isNotEmpty)
          Text(
            location,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        if (time.isNotEmpty)
          Text(
            time,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurface,
              fontWeight: FontWeight.w600,
              fontFeatures: const [ui.FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

class _DateSummary extends StatelessWidget {
  final String dateText;
  final String termText;
  final String weekText;
  final String freshnessText;

  const _DateSummary({
    required this.dateText,
    required this.termText,
    required this.weekText,
    required this.freshnessText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final dateStyle = theme.textTheme.bodyMedium?.copyWith(color: muted);
    final metadataStyle = theme.textTheme.bodySmall?.copyWith(color: muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(dateText, style: dateStyle),
            Text(weekText, style: dateStyle),
          ],
        ),
        const SizedBox(height: 3),
        Wrap(
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(termText, style: metadataStyle),
            Text(freshnessText, style: metadataStyle),
          ],
        ),
      ],
    );
  }
}

class _InfoBanner extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _InfoBanner({
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AppGroupSurface(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppGroupIcon(icon: icon),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (actionLabel case final label?)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton(
                        onPressed: onAction,
                        child: Text(label),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;

  const _EmptyState({required this.icon, required this.title, this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppGroupIcon(icon: icon),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message case final description?)
                  Text(
                    description,
                    style: theme.textTheme.bodyMedium?.copyWith(color: color),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _CourseMomentKind { ongoing, next, finished }

class _CourseMoment {
  final _CourseMomentKind kind;
  final EventItem event;
  final int minutes;

  const _CourseMoment({
    required this.kind,
    required this.event,
    required this.minutes,
  });
}

class _NowNextCard extends StatelessWidget {
  final _CourseMoment moment;
  final String time;
  final VoidCallback? onTap;

  const _NowNextCard({required this.moment, required this.time, this.onTap});

  String get _title => switch (moment.kind) {
    _CourseMomentKind.ongoing => '正在上课',
    _CourseMomentKind.next => '下一节课',
    _CourseMomentKind.finished => '今日课程已结束',
  };

  String get _countdownDuration {
    final hours = moment.minutes ~/ 60;
    final minutes = moment.minutes % 60;
    return hours > 0 ? '$hours小时$minutes分钟' : '$minutes分钟';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final finished = moment.kind == _CourseMomentKind.finished;
    final name = (moment.event.eventName ?? '').trim();
    final location = (moment.event.address ?? '').trim();
    final labelStyle = theme.textTheme.labelLarge?.copyWith(
      color: finished ? colors.onSurfaceVariant : colors.primary,
      fontWeight: FontWeight.w600,
    );
    final focusSurface = Color.alphaBlend(
      colors.primaryContainer.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.66 : 0.42,
      ),
      AppTheme.groupSurface(context),
    );
    final countdownSurface = Color.alphaBlend(
      colors.primaryContainer.withValues(alpha: 0.55),
      focusSurface,
    );
    return Semantics(
      key: const ValueKey('today-course-moment'),
      container: true,
      button: onTap != null,
      hint: onTap == null ? null : '查看课程详情',
      onTap: onTap,
      child: AppGroupSurface(
        color: finished ? null : focusSurface,
        child: InkWell(
          onTap: onTap,
          excludeFromSemantics: true,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(_title, style: labelStyle),
                    if (!finished)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: countdownSurface,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Text(
                            moment.kind == _CourseMomentKind.ongoing
                                ? '距离下课 $_countdownDuration'
                                : '$_countdownDuration后开始',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colors.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (!finished) ...[
                  const SizedBox(height: 8),
                  Text(
                    name.isEmpty ? '未命名课程' : name,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (location.isNotEmpty || time.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _CoursePlaceAndTime(location: location, time: time),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

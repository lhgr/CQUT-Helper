import 'dart:async';

import 'package:cqut_helper/api/update/update_api.dart';
import 'package:cqut_helper/manager/announcement_manager.dart';
import 'package:cqut_helper/manager/donation_reminder.dart';
import 'package:cqut_helper/manager/exam_repository.dart';
import 'package:cqut_helper/manager/onboarding_manager.dart';
import 'package:cqut_helper/pages/Exams/exams_page.dart';
import 'package:cqut_helper/manager/schedule_update_intents.dart';
import 'package:cqut_helper/manager/schedule_update_worker.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/update_manager.dart';
import 'package:cqut_helper/model/announcement_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/ClassSchedule.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/pages/Mine/Mine.dart';
import 'package:cqut_helper/pages/TodaySchedule/TodaySchedule.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/theme/app_theme_catalog.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/local_notifications.dart';
import 'package:cqut_helper/utils/widget_navigation.dart';
import 'package:cqut_helper/widgets/donation_dialog.dart';
import 'package:cqut_helper/widgets/ios_prerelease_notice.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MainPage extends StatefulWidget {
  const MainPage({super.key, this.announcementManager, this.updateManager});

  final AnnouncementManager? announcementManager;
  final UpdateManager? updateManager;

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> with WidgetsBindingObserver {
  bool _isCheckingLogin = true;
  int _lastOpenFromNotificationToken = 0;
  int _currentIndex = 1;
  int _lastWidgetNavigationToken = 0;
  late final AnnouncementManager _announcementManager =
      widget.announcementManager ?? AnnouncementManager();
  late final UpdateManager _updateManager =
      widget.updateManager ?? UpdateManager();
  bool _startupNavigationComplete = false;
  bool _announcementChecked = false;
  bool _updateChecked = false;
  bool _showingStartupPrompt = false;
  Timer? _donationDayBoundary;
  AnnouncementModel? _pendingAnnouncement;
  UpdateFetchResult? _pendingUpdate;
  final ScheduleSettingsManager _scheduleSettingsManager =
      ScheduleSettingsManager();
  ScheduleLayoutSettings _scheduleLayoutSettings =
      ScheduleSettingsManager.cachedLayoutSettings;
  int _scheduleLayoutLoadGeneration = 0;

  static const _destinations = [
    NavigationDestination(
      icon: Icon(Icons.today_outlined),
      selectedIcon: Icon(Icons.today),
      label: '今日',
    ),
    NavigationDestination(
      icon: Icon(Icons.calendar_view_week_outlined),
      selectedIcon: Icon(Icons.calendar_view_week_rounded),
      label: '课表',
    ),
    NavigationDestination(
      icon: Icon(Icons.person_outline),
      selectedIcon: Icon(Icons.person),
      label: '我的',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _lastOpenFromNotificationToken =
        ScheduleUpdateIntents.openFromSystemNotification.value;
    WidgetsBinding.instance.addObserver(this);
    OnboardingManager.instance.addListener(_scheduleStartupPrompt);
    ScheduleUpdateIntents.openFromSystemNotification.addListener(
      _onOpenFromSystemNotification,
    );
    WidgetNavigation.request.addListener(_onWidgetNavigation);
    ScheduleUpdateIntents.openWeek.addListener(_onOpenWeek);
    LocalNotifications.courseReminderOpened.addListener(
      _onCourseReminderOpened,
    );
    ScheduleSettingsManager.settingsEpoch.addListener(
      _loadScheduleLayoutSettings,
    );
    _loadScheduleLayoutSettings();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await showIosPrereleaseNotice(context);
      if (!mounted) return;
      await _checkLoginStatus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe here so returning from another route resumes pending prompts.
    ModalRoute.isCurrentOf(context);
    _scheduleStartupPrompt();
  }

  @override
  void dispose() {
    _pendingAnnouncement = null;
    _pendingUpdate = null;
    WidgetsBinding.instance.removeObserver(this);
    OnboardingManager.instance.removeListener(_scheduleStartupPrompt);
    _donationDayBoundary?.cancel();
    ScheduleUpdateIntents.openFromSystemNotification.removeListener(
      _onOpenFromSystemNotification,
    );
    WidgetNavigation.request.removeListener(_onWidgetNavigation);
    ScheduleUpdateIntents.openWeek.removeListener(_onOpenWeek);
    LocalNotifications.courseReminderOpened.removeListener(
      _onCourseReminderOpened,
    );
    ScheduleSettingsManager.settingsEpoch.removeListener(
      _loadScheduleLayoutSettings,
    );
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _donationDayBoundary?.cancel();
    if (state == AppLifecycleState.resumed && !_isCheckingLogin) {
      _markActive();
      unawaited(_recordDonationUseDay());
      if (_currentIndex == 1) unawaited(ExamRepository.instance.refresh());
      unawaited(ScheduleUpdateWorker.syncFromPreferences());
      unawaited(_onCourseReminderOpened());
      _scheduleStartupPrompt();
    }
  }

  Future<void> _markActive() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      'app_last_active_at',
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  bool get _isForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  Future<void> _recordDonationUseDay() async {
    if (!mounted || !_isForeground) return;
    final now = DateTime.now();
    final nextDay = DateTime(now.year, now.month, now.day + 1);
    _donationDayBoundary?.cancel();
    _donationDayBoundary = Timer(
      nextDay.difference(now),
      _recordDonationUseDay,
    );
    try {
      await DonationReminder.recordUse(now);
      if (mounted) _scheduleStartupPrompt();
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'MainPage',
        'Donation usage day could not be recorded',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _loadScheduleLayoutSettings() async {
    final generation = ++_scheduleLayoutLoadGeneration;
    await _scheduleSettingsManager.load();
    if (!mounted) return;
    final layoutSettings = _scheduleSettingsManager.layoutSettings;
    final backgroundPath = layoutSettings.backgroundImagePath?.trim();
    if (backgroundPath != null && backgroundPath.isNotEmpty) {
      await ScheduleBackground.precacheFile(
        context,
        backgroundPath,
        evict: false,
      );
    }
    if (!mounted || generation != _scheduleLayoutLoadGeneration) return;
    setState(() {
      _scheduleLayoutSettings = layoutSettings;
    });
  }

  Future<void> _checkLoginStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final account = prefs.getString('account');

    if (account == null || account.isEmpty) {
      if (mounted) {
        Navigator.of(context).pushReplacementNamed('/login');
      }
      return;
    }

    if (!mounted) return;
    setState(() {
      _currentIndex =
          (prefs.getInt(ScheduleSettingsManager.defaultHomeTabKey) ?? 1).clamp(
            0,
            2,
          );
      _isCheckingLogin = false;
    });
    if (_currentIndex == 1) unawaited(ExamRepository.instance.refresh());

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      _onWidgetNavigation();
      _onOpenWeek();
      _onOpenFromSystemNotification();
      unawaited(_fetchStartupAnnouncement());
      unawaited(_fetchStartupUpdate());
      unawaited(ScheduleUpdateWorker.syncFromPreferences());
      _markActive();
      unawaited(_recordDonationUseDay());
      final open = await LocalNotifications.consumeOpenScheduleUpdateFlag();
      if (!mounted) return;
      if (open) {
        _openScheduleAndChanges();
      }
      final openCourse =
          await LocalNotifications.consumeOpenCourseReminderFlag();
      if (openCourse && mounted && _currentIndex != 0) {
        setState(() => _currentIndex = 0);
      }
      if (!mounted) return;
      _startupNavigationComplete = true;
      _scheduleStartupPrompt();
    });
  }

  Future<void> _fetchStartupAnnouncement() async {
    try {
      final item = await _announcementManager.fetchPendingAnnouncement();
      if (mounted) _pendingAnnouncement = item;
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'MainPage',
        'Startup announcement fetch failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (mounted) {
        _announcementChecked = true;
        _scheduleStartupPrompt();
      }
    }
  }

  Future<void> _fetchStartupUpdate() async {
    try {
      final result = await _updateManager.fetchUpdate();
      if (mounted) _pendingUpdate = result;
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'MainPage',
        'Startup update fetch failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (mounted) {
        _updateChecked = true;
        _scheduleStartupPrompt();
      }
    }
  }

  bool get _canShowStartupPrompt =>
      mounted &&
      !_isCheckingLogin &&
      _startupNavigationComplete &&
      _isForeground &&
      (ModalRoute.isCurrentOf(context) ?? true);

  bool get _canShowDonationPrompt =>
      _canShowStartupPrompt &&
      (_currentIndex != 1 || !OnboardingManager.instance.showScheduleHint) &&
      (_currentIndex != 2 || !OnboardingManager.instance.showOptionalFeatures);

  void _scheduleStartupPrompt() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_showNextStartupPrompt());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _showNextStartupPrompt() async {
    if (!_canShowStartupPrompt ||
        _showingStartupPrompt ||
        !_announcementChecked) {
      return;
    }
    final announcement = _pendingAnnouncement;
    final update = _pendingUpdate;
    if (announcement == null && !_updateChecked) return;
    _showingStartupPrompt = true;
    var consumed = false;
    try {
      if (announcement != null) {
        consumed = await _announcementManager.showPendingAnnouncement(
          context,
          announcement,
          canShow: () => _canShowStartupPrompt,
        );
        if (consumed) _pendingAnnouncement = null;
      } else if (update != null) {
        consumed = await _updateManager.showFetchedUpdate(
          context,
          update,
          canShow: () => _canShowStartupPrompt,
        );
        if (consumed) _pendingUpdate = null;
      } else if (_canShowDonationPrompt &&
          await DonationReminder.isDue() &&
          mounted &&
          _canShowDonationPrompt) {
        final shownAt = DateTime.now();
        final dialog = showDonationDialog(context);
        await Future.wait([dialog, DonationReminder.markShown(shownAt)]);
      }
    } catch (error, stackTrace) {
      AppLogger.I.warn(
        'MainPage',
        'Startup prompt failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (announcement != null) {
        _pendingAnnouncement = null;
      } else if (update != null) {
        _pendingUpdate = null;
      }
      consumed = announcement != null || update != null;
    } finally {
      _showingStartupPrompt = false;
      if (mounted && consumed) _scheduleStartupPrompt();
    }
  }

  Future<void> _onCourseReminderOpened() async {
    if (_isCheckingLogin) return;
    final open = await LocalNotifications.consumeOpenCourseReminderFlag();
    if (open && mounted && !_isCheckingLogin && _currentIndex != 0) {
      setState(() => _currentIndex = 0);
    }
  }

  void _onOpenFromSystemNotification() {
    if (_isCheckingLogin) return;
    final token = ScheduleUpdateIntents.openFromSystemNotification.value;
    if (token == _lastOpenFromNotificationToken) return;
    _lastOpenFromNotificationToken = token;
    _openScheduleAndChanges();
  }

  void _onWidgetNavigation() {
    final navigation = WidgetNavigation.request.value;
    if (navigation == null ||
        navigation.token == _lastWidgetNavigationToken ||
        _isCheckingLogin ||
        !mounted) {
      return;
    }
    _lastWidgetNavigationToken = navigation.token;
    if (navigation.action == 'sync') {
      unawaited(ExamRepository.instance.refresh(force: true));
    }
    if (navigation.itemKind == 'exam') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ExamsPage(initialExamKey: navigation.examKey),
            ),
          );
        }
      });
      return;
    }
    if (_currentIndex != 0) {
      setState(() {
        _currentIndex = 0;
      });
    }
  }

  void _onOpenWeek() {
    if (ScheduleUpdateIntents.openWeek.value == null ||
        _isCheckingLogin ||
        !mounted) {
      return;
    }
    if (_currentIndex != 1) setState(() => _currentIndex = 1);
  }

  void _openScheduleAndChanges() {
    if (!mounted) return;
    if (_currentIndex != 1) {
      setState(() {
        _currentIndex = 1;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ScheduleUpdateIntents.requestOpenChangesSheet();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isCheckingLogin) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final appTheme = Theme.of(context);
    final hasScheduleBackground = ScheduleBackground.hasImage(
      _scheduleLayoutSettings,
    );
    final showScheduleBackground = _currentIndex == 1 && hasScheduleBackground;
    final scheduleBrightness = _scheduleLayoutSettings.resolveBrightness(
      appBrightness: appTheme.brightness,
      hasBackground: hasScheduleBackground,
    );
    final effectiveTheme = _currentIndex == 1
        ? scheduleInterfaceTheme(context, scheduleBrightness)
        : appTheme;

    return Theme(
      data: effectiveTheme,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ScheduleBackgroundLayer(
            settings: _scheduleLayoutSettings,
            visible: showScheduleBackground,
          ),
          Scaffold(
            backgroundColor: Colors.transparent,
            body: LazyIndexedStack(
              index: _currentIndex,
              childBuilders: [
                () => TodayScheduleView(isActive: _currentIndex == 0),
                () => const ClassscheduleView(),
                () => const MineView(),
              ],
            ),
            bottomNavigationBar: _MainNavigationBar(
              showWallpaper: showScheduleBackground,
              selectedIndex: _currentIndex,
              onSelected: (index) {
                if (index == 1) unawaited(ExamRepository.instance.refresh());
                setState(() => _currentIndex = index);
                _scheduleStartupPrompt();
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MainNavigationBar extends StatelessWidget {
  const _MainNavigationBar({
    required this.showWallpaper,
    required this.selectedIndex,
    required this.onSelected,
  });

  final bool showWallpaper;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: showWallpaper
            ? Colors.transparent
            : AppTheme.groupSurface(context),
        border: showWallpaper
            ? null
            : Border(
                top: BorderSide(
                  color: colors.outlineVariant.withValues(alpha: .55),
                ),
              ),
      ),
      child: NavigationBarTheme(
        data: theme.navigationBarTheme.copyWith(
          iconTheme: WidgetStateProperty.resolveWith((states) {
            return IconThemeData(
              size: 21,
              color: states.contains(WidgetState.selected)
                  ? colors.onSecondaryContainer
                  : showWallpaper
                  ? colors.onSurface
                  : colors.onSurfaceVariant,
            );
          }),
        ),
        child: NavigationBar(
          height: 56,
          labelPadding: const EdgeInsets.only(top: 2),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return theme.textTheme.labelMedium?.copyWith(
              color: showWallpaper
                  ? colors.onSurface
                  : selected
                  ? colors.primary
                  : colors.onSurfaceVariant,
              fontWeight: selected
                  ? showWallpaper
                        ? FontWeight.w700
                        : FontWeight.w600
                  : FontWeight.w500,
            );
          }),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          indicatorShape: const StadiumBorder(),
          indicatorColor: colors.secondaryContainer,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          selectedIndex: selectedIndex,
          onDestinationSelected: onSelected,
          destinations: _MainPageState._destinations,
        ),
      ),
    );
  }
}

class LazyIndexedStack extends StatefulWidget {
  final int index;
  final List<Widget Function()> childBuilders;

  const LazyIndexedStack({
    super.key,
    required this.index,
    required this.childBuilders,
  }) : assert(index >= 0 && index < childBuilders.length);

  @override
  State<LazyIndexedStack> createState() => _LazyIndexedStackState();
}

class _LazyIndexedStackState extends State<LazyIndexedStack> {
  late final Set<int> _initializedIndexes = <int>{widget.index};

  @override
  void didUpdateWidget(covariant LazyIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    assert(widget.index >= 0 && widget.index < widget.childBuilders.length);
    _initializedIndexes.add(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    return IndexedStack(
      index: widget.index,
      children: List<Widget>.generate(widget.childBuilders.length, (index) {
        if (!_initializedIndexes.contains(index)) {
          return const SizedBox.shrink();
        }
        return widget.childBuilders[index]();
      }),
    );
  }
}

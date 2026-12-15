import 'dart:async';

import 'package:cqut_helper/manager/background_image_temp_manager.dart';
import 'package:cqut_helper/manager/schedule_customization_manager.dart';
import 'package:cqut_helper/manager/schedule_background_file_manager.dart';
import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/academic_calendar_manager.dart';
import 'package:cqut_helper/model/academic_calendar_model.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/hidden_courses_sheet.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/utils/background_color_extractor.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/schedule_background_brightness_analyzer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'app_settings_page.dart';
import 'schedule_background_crop_page.dart';
import 'schedule_layout_preview.dart';
import 'settings_schedule_scope.dart';
import 'settings_section_tile.dart';

class ScheduleCoursesSettingsPage extends StatefulWidget {
  final SettingsScheduleScope scope;

  const ScheduleCoursesSettingsPage({super.key, required this.scope});

  @override
  State<ScheduleCoursesSettingsPage> createState() =>
      _ScheduleCoursesSettingsPageState();
}

class _ScheduleCoursesSettingsPageState
    extends State<ScheduleCoursesSettingsPage> {
  final ScheduleSettingsManager _manager = ScheduleSettingsManager();

  bool _loading = true;
  Future<void> _displaySaveQueue = Future<void>.value();
  int _displaySettingsRevision = 0;
  bool _showWeekend = false;
  bool _timeInfoEnabled = true;
  ScheduleLayoutSettings _layout = const ScheduleLayoutSettings();
  int? _hiddenCourseCount;
  AcademicCalendarSnapshot? _academicCalendar;
  AcademicCalendarSyncState _calendarState =
      const AcademicCalendarSyncState.idle();
  DateTime? _calendarLastSuccessfulAt;

  @override
  void initState() {
    super.initState();
    AcademicCalendarManager.instance.addListener(_onCalendarChanged);
    _load();
  }

  @override
  void dispose() {
    AcademicCalendarManager.instance.removeListener(_onCalendarChanged);
    super.dispose();
  }

  void _onCalendarChanged() {
    if (!mounted) return;
    setState(() {
      _calendarState = AcademicCalendarManager.instance.stateFor(
        widget.scope.yearTerm,
      );
    });
    unawaited(_loadCalendarCache());
  }

  Future<void> _load() async {
    await _manager.load();
    final hiddenCourses = widget.scope.canManageCourses
        ? await ScheduleCustomizationManager.instance.hiddenCourses(
            userId: widget.scope.userId,
            yearTerm: widget.scope.yearTerm,
          )
        : null;
    if (!mounted) return;
    setState(() {
      _showWeekend = _manager.showWeekend;
      _timeInfoEnabled = _manager.timeInfoEnabled;
      _layout = _manager.layoutSettings;
      _hiddenCourseCount = hiddenCourses?.length;
      _loading = false;
    });
    unawaited(_loadCalendarCache());
  }

  void _changeDisplaySettings({
    bool? showWeekend,
    bool? timeInfoEnabled,
    bool? hideLocation,
    bool? hideTeacher,
    bool? removeCampusPrefix,
  }) {
    final changesGeneralDisplay =
        showWeekend != null || timeInfoEnabled != null;
    final previousShowWeekend = _showWeekend;
    final previousTimeInfoEnabled = _timeInfoEnabled;
    final previousLayout = _layout;
    final updatedLayout = _layout.copyWith(
      hideLocation: hideLocation,
      hideTeacher: hideTeacher,
      removeCampusPrefix: removeCampusPrefix,
    );
    setState(() {
      _showWeekend = showWeekend ?? _showWeekend;
      _timeInfoEnabled = timeInfoEnabled ?? _timeInfoEnabled;
      _layout = updatedLayout;
    });
    final revision = ++_displaySettingsRevision;
    _displaySaveQueue = _displaySaveQueue.then(
      (_) => _saveDisplaySettings(
        revision: revision,
        changesGeneralDisplay: changesGeneralDisplay,
        showWeekend: _showWeekend,
        timeInfoEnabled: _timeInfoEnabled,
        layout: updatedLayout,
        previousShowWeekend: previousShowWeekend,
        previousTimeInfoEnabled: previousTimeInfoEnabled,
        previousLayout: previousLayout,
      ),
    );
  }

  Future<void> _saveDisplaySettings({
    required int revision,
    required bool changesGeneralDisplay,
    required bool showWeekend,
    required bool timeInfoEnabled,
    required ScheduleLayoutSettings layout,
    required bool previousShowWeekend,
    required bool previousTimeInfoEnabled,
    required ScheduleLayoutSettings previousLayout,
  }) async {
    try {
      if (changesGeneralDisplay) {
        await _manager.save(
          showWeekend: showWeekend,
          timeInfoEnabled: timeInfoEnabled,
        );
      } else {
        await _manager.saveLayoutSettings(layout);
      }
    } catch (error, stackTrace) {
      // A completed newer request owns the visible state. An older failed
      // request must not roll it back, but it still reports its failure.
      final isLatest = revision == _displaySettingsRevision;
      if (isLatest) {
        _manager.showWeekend = previousShowWeekend;
        _manager.timeInfoEnabled = previousTimeInfoEnabled;
        _manager.layoutSettings = previousLayout;
        if (mounted) {
          setState(() {
            _showWeekend = previousShowWeekend;
            _timeInfoEnabled = previousTimeInfoEnabled;
            _layout = previousLayout;
          });
        }
        // A storage write may have partially completed. Restore the latest
        // known-good snapshot on a best-effort basis.
        try {
          if (changesGeneralDisplay) {
            await _manager.save(
              showWeekend: previousShowWeekend,
              timeInfoEnabled: previousTimeInfoEnabled,
            );
          } else {
            await _manager.saveLayoutSettings(previousLayout);
          }
        } catch (_) {
          // The failed write and its rollback are both best effort.
        }
      }
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'save display settings failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('课表显示设置保存失败，请重试')));
      }
    }
  }

  Future<void> _openLayoutSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const _ScheduleLayoutSettingsPage()),
    );
    if (mounted) await _load();
  }

  Future<void> _openHiddenCourses() async {
    if (!widget.scope.canManageCourses) return;
    await showHiddenCoursesSheet(
      context,
      userId: widget.scope.userId,
      yearTerm: widget.scope.yearTerm,
    );
    if (mounted) await _loadHiddenCourseCount();
  }

  Future<void> _loadHiddenCourseCount() async {
    final hiddenCourses = await ScheduleCustomizationManager.instance
        .hiddenCourses(
          userId: widget.scope.userId,
          yearTerm: widget.scope.yearTerm,
        );
    if (mounted) setState(() => _hiddenCourseCount = hiddenCourses.length);
  }

  Future<void> _loadCalendarCache() async {
    final term = widget.scope.yearTerm.trim();
    if (term.isEmpty) return;
    final manager = AcademicCalendarManager.instance;
    final snapshot = await manager.loadCached(term);
    final last = await manager.lastSuccessfulAtFor(term);
    if (!mounted) return;
    setState(() {
      _academicCalendar = snapshot;
      _calendarLastSuccessfulAt = last;
      _calendarState = manager.stateFor(term);
    });
  }

  Future<void> _refreshCalendar() async {
    final term = widget.scope.yearTerm.trim();
    if (term.isEmpty || _calendarState.isLoading) return;
    setState(() {
      _calendarState = const AcademicCalendarSyncState(
        phase: AcademicCalendarSyncPhase.loading,
      );
    });
    final result = await AcademicCalendarManager.instance.refresh(
      term,
      trigger: 'settings_calendar_manual',
    );
    if (!mounted) return;
    final changedDayCount = AcademicCalendarManager.instance
        .stateFor(term)
        .changedDayCount;
    if (result.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('假期与调休暂时无法更新，请稍后重试')));
    } else if (result.updated) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('假期与调休已更新 $changedDayCount 天')));
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('假期与调休已是最新')));
    }
    await _loadCalendarCache();
  }

  String _calendarSubtitle() {
    final snapshot = _academicCalendar;
    final state = _calendarState;
    final last = _calendarLastSuccessfulAt;
    final version = snapshot?.revision.trim();
    final versionText = version == null || version.isEmpty
        ? '尚未同步'
        : '版本 ${version.length > 18 ? version.substring(0, 18) : version}';
    final lastText = last == null
        ? '上次成功未知'
        : '上次成功 ${last.month}/${last.day} ${last.hour.toString().padLeft(2, '0')}:${last.minute.toString().padLeft(2, '0')}';
    return '$versionText · $lastText · ${state.message}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('课表设置')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                _sectionTitle(context, '课表显示'),
                Card(
                  elevation: 0,
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text('显示节次时间'),
                        subtitle: const Text('关闭后仅保留节次数字'),
                        value: _timeInfoEnabled,
                        onChanged: (value) =>
                            _changeDisplaySettings(timeInfoEnabled: value),
                      ),
                      SwitchListTile(
                        title: const Text('显示周末'),
                        subtitle: const Text('关闭后仅显示周一到周五'),
                        value: _showWeekend,
                        onChanged: (value) =>
                            _changeDisplaySettings(showWeekend: value),
                      ),
                      SwitchListTile(
                        title: const Text('隐藏上课地点'),
                        value: _layout.hideLocation,
                        onChanged: (value) =>
                            _changeDisplaySettings(hideLocation: value),
                      ),
                      SwitchListTile(
                        title: const Text('隐藏授课老师'),
                        value: _layout.hideTeacher,
                        onChanged: (value) =>
                            _changeDisplaySettings(hideTeacher: value),
                      ),
                      SwitchListTile(
                        title: const Text('移除地点前的校区标识'),
                        subtitle: const Text('仅移除“花溪校区”和“两江校区”'),
                        value: _layout.removeCampusPrefix,
                        onChanged: (value) =>
                            _changeDisplaySettings(removeCampusPrefix: value),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                _sectionTitle(context, '布局与外观'),
                Card(
                  elevation: 0,
                  child: ListTile(
                    key: const ValueKey('schedule-layout-settings-entry'),
                    leading: const Icon(Icons.dashboard_customize_outlined),
                    title: const Text('布局与外观'),
                    subtitle: const Text('背景、网格和课程卡片样式'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _openLayoutSettings,
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  elevation: 0,
                  child: SettingsSectionTile(
                    icon: Icons.dns_outlined,
                    title: '教务查询服务',
                    subtitle: '在课表中显示考试与调课信息',
                    onTap: () => openAppSettings(
                      context,
                      section: AppSettingsSection.queryService,
                      userId: widget.scope.userId,
                      yearTerm: widget.scope.yearTerm,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                _sectionTitle(context, '课程管理'),
                Card(
                  elevation: 0,
                  child: ListTile(
                    leading: const Icon(Icons.visibility_off_outlined),
                    title: const Text('已隐藏课程'),
                    subtitle: Text(
                      !widget.scope.canManageCourses
                          ? '请先打开一次课表以确定当前学期'
                          : _hiddenCourseCount == 0
                          ? '${widget.scope.yearTerm} 学期 · 暂无隐藏课程'
                          : '${widget.scope.yearTerm} 学期 · $_hiddenCourseCount 门',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: widget.scope.canManageCourses
                        ? _openHiddenCourses
                        : null,
                  ),
                ),
                const SizedBox(height: 24),
                _sectionTitle(context, '校历'),
                Card(
                  elevation: 0,
                  child: ListTile(
                    leading: const Icon(Icons.event_available_outlined),
                    title: const Text('假期与调休'),
                    subtitle: Text(_calendarSubtitle()),
                    trailing: FilledButton.tonal(
                      onPressed: _calendarState.isLoading
                          ? null
                          : _refreshCalendar,
                      child: Text(
                        _calendarState.isLoading ? '刷新中…' : '刷新假期与调休',
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    );
  }
}

class _ScheduleLayoutSettingsPage extends StatefulWidget {
  const _ScheduleLayoutSettingsPage();

  @override
  State<_ScheduleLayoutSettingsPage> createState() =>
      _ScheduleLayoutSettingsPageState();
}

class _ScheduleLayoutSettingsPageState
    extends State<_ScheduleLayoutSettingsPage> {
  static const ScheduleLayoutSettings _defaultLayout = ScheduleLayoutSettings();

  final ScheduleSettingsManager _manager = ScheduleSettingsManager();
  final ImagePicker _imagePicker = ImagePicker();

  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _handlingPop = false;
  bool _extractingThemeColor = false;
  bool _backgroundChanged = false;
  bool _backgroundRemoved = false;
  bool _showWeekend = false;
  bool _timeInfoEnabled = true;
  ScheduleLayoutSettings _layout = const ScheduleLayoutSettings();
  String? _pickedImagePath;
  Color? _pendingExtractedThemeColor;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    final pendingPath = _pickedImagePath;
    if (pendingPath != null) {
      unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
    }
    super.dispose();
  }

  Future<void> _load() async {
    await _manager.load();
    if (!mounted) return;
    setState(() {
      _showWeekend = _manager.showWeekend;
      _timeInfoEnabled = _manager.timeInfoEnabled;
      _layout = _manager.layoutSettings;
      _loading = false;
      _dirty = false;
      _backgroundChanged = false;
      _backgroundRemoved = false;
      _pendingExtractedThemeColor = null;
    });
  }

  void _change(VoidCallback update) {
    setState(() {
      update();
      _dirty = true;
    });
  }

  Future<void> _pickBackground() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final existingPendingPath = _pickedImagePath;
      await BackgroundImageTempManager.cleanupIn(
        tempDir,
        excluding: existingPendingPath == null
            ? const []
            : [existingPendingPath],
      );
      final image = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2400,
        imageQuality: 92,
      );
      if (image == null) return;
      if (!mounted) {
        await BackgroundImageTempManager.deleteTemporaryPathIn(
          image.path,
          tempDir,
        );
        await BackgroundImageTempManager.cleanupIn(tempDir);
        return;
      }
      final screenSize = MediaQuery.sizeOf(context);
      String? croppedPath;
      try {
        croppedPath = await Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (_) => ScheduleBackgroundCropPage(
              imagePath: image.path,
              targetAspectRatio: screenSize.width / screenSize.height,
            ),
          ),
        );
      } finally {
        await BackgroundImageTempManager.deleteTemporaryPathIn(
          image.path,
          tempDir,
        );
        final excludedPaths = <String>[];
        final currentPendingPath = _pickedImagePath;
        if (currentPendingPath != null) excludedPaths.add(currentPendingPath);
        if (croppedPath != null) excludedPaths.add(croppedPath);
        await BackgroundImageTempManager.cleanupIn(
          tempDir,
          excluding: excludedPaths,
        );
      }
      if (croppedPath == null) return;
      if (!mounted) {
        await BackgroundImageTempManager.deleteTemporaryPath(croppedPath);
        return;
      }
      final analyzedBrightness =
          await ScheduleBackgroundBrightnessAnalyzer.analyzePath(croppedPath);
      if (!mounted) {
        await BackgroundImageTempManager.deleteTemporaryPath(croppedPath);
        return;
      }
      final previousPickedPath = _pickedImagePath;
      _change(() {
        _pickedImagePath = croppedPath;
        _layout = _layout.copyWith(
          backgroundImagePath: croppedPath,
          analyzedBackgroundBrightness: analyzedBrightness,
          clearAnalyzedBackgroundBrightness: analyzedBrightness == null,
        );
        _pendingExtractedThemeColor = null;
        _backgroundChanged = true;
        _backgroundRemoved = false;
      });
      if (previousPickedPath != null && previousPickedPath != croppedPath) {
        unawaited(
          BackgroundImageTempManager.deleteTemporaryPath(previousPickedPath),
        );
      }
      final shouldExtract = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('从背景图片取色？'),
          content: const Text('可以提取背景图片的代表色，保存后将其作为应用全局主题色。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('暂不取色'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('开始取色'),
            ),
          ],
        ),
      );
      if (shouldExtract == true && mounted) {
        await _extractThemeColor(croppedPath);
      }
    } catch (error, stackTrace) {
      if (!mounted) return;
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'read selected background image failed',
        error: error,
        stackTrace: stackTrace,
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法读取图片，请重新选择')));
    }
  }

  void _removeBackground() {
    final pendingPath = _pickedImagePath;
    _change(() {
      _pickedImagePath = null;
      _layout = _layout.copyWith(
        clearBackgroundImage: true,
        clearAnalyzedBackgroundBrightness: true,
      );
      _pendingExtractedThemeColor = null;
      _backgroundChanged = true;
      _backgroundRemoved = true;
    });
    if (pendingPath != null) {
      unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('保存后将删除背景图，并切换为系统自动取色')));
  }

  Future<void> _extractThemeColor([String? sourcePath]) async {
    final path = sourcePath ?? _layout.backgroundImagePath;
    if (path == null || path.trim().isEmpty || _extractingThemeColor) return;
    setState(() => _extractingThemeColor = true);
    try {
      final color = await BackgroundColorExtractor.extractFromPath(path);
      if (!mounted) return;
      if (color == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能从这张图片提取合适的主题色')));
        return;
      }
      _change(() => _pendingExtractedThemeColor = color);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已完成取色，保存后将作为应用全局主题色')));
    } catch (error, stackTrace) {
      if (!mounted) return;
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'extract background theme color failed',
        error: error,
        stackTrace: stackTrace,
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('背景取色失败，请重试')));
    } finally {
      if (mounted) setState(() => _extractingThemeColor = false);
    }
  }

  Future<String?> _persistPickedBackground() async {
    final sourcePath = _pickedImagePath;
    if (sourcePath == null) return _layout.backgroundImagePath;
    return ScheduleBackgroundFileManager.copyToDocuments(sourcePath);
  }

  Future<void> _chooseColorMode() async {
    final selected = await showModalBottomSheet<ScheduleColorMode>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('课表配色模式'),
              subtitle: Text('仅影响课表界面，不改变应用的全局主题'),
            ),
            for (final mode in ScheduleColorMode.values)
              ListTile(
                leading: Icon(_colorModeIcon(mode)),
                title: Text(_colorModeTitle(mode)),
                subtitle: Text(_colorModeDescription(mode)),
                trailing: mode == _layout.colorMode
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(sheetContext, mode),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == _layout.colorMode || !mounted) return;
    Brightness? analyzedBrightness;
    final backgroundPath = _layout.backgroundImagePath;
    if (selected == ScheduleColorMode.auto &&
        _layout.analyzedBackgroundBrightness == null &&
        backgroundPath != null) {
      analyzedBrightness =
          await ScheduleBackgroundBrightnessAnalyzer.analyzePath(
            backgroundPath,
          );
      if (!mounted) return;
    }
    _change(() {
      _layout = _layout.copyWith(
        colorMode: selected,
        analyzedBackgroundBrightness: analyzedBrightness,
      );
    });
  }

  String _colorModeStatus(BuildContext context) {
    return switch (_layout.colorMode) {
      ScheduleColorMode.auto =>
        _layout.analyzedBackgroundBrightness == null
            ? '自动 · 当前：跟随应用'
            : '自动 · 当前：${_brightnessTitle(_layout.analyzedBackgroundBrightness!)}',
      ScheduleColorMode.light => '浅色界面',
      ScheduleColorMode.dark => '深色界面',
      ScheduleColorMode.followApp =>
        '跟随应用 · 当前：${_brightnessTitle(Theme.of(context).brightness)}',
    };
  }

  static String _brightnessTitle(Brightness brightness) =>
      brightness == Brightness.dark ? '深色界面' : '浅色界面';

  static String _colorModeTitle(ScheduleColorMode mode) => switch (mode) {
    ScheduleColorMode.auto => '自动匹配背景',
    ScheduleColorMode.light => '浅色界面',
    ScheduleColorMode.dark => '深色界面',
    ScheduleColorMode.followApp => '跟随应用',
  };

  static String _colorModeDescription(ScheduleColorMode mode) => switch (mode) {
    ScheduleColorMode.auto => '根据背景关键区域的明暗自动选择',
    ScheduleColorMode.light => '使用深色文字与浅色控件',
    ScheduleColorMode.dark => '使用浅色文字与深色控件',
    ScheduleColorMode.followApp => '与应用当前的浅色或深色模式一致',
  };

  static IconData _colorModeIcon(ScheduleColorMode mode) => switch (mode) {
    ScheduleColorMode.auto => Icons.auto_awesome_outlined,
    ScheduleColorMode.light => Icons.light_mode_outlined,
    ScheduleColorMode.dark => Icons.dark_mode_outlined,
    ScheduleColorMode.followApp => Icons.sync_outlined,
  };

  Future<bool> _save() async {
    if (_saving) return false;
    setState(() => _saving = true);
    final pendingPath = _pickedImagePath;
    try {
      final backgroundPath = await _persistPickedBackground();
      final layout = backgroundPath == null
          ? _layout.copyWith(clearBackgroundImage: true)
          : _layout.copyWith(backgroundImagePath: backgroundPath);
      if (_backgroundChanged && backgroundPath != null) {
        if (!mounted) return false;
        await ScheduleBackground.precacheFile(context, backgroundPath);
        if (!mounted) return false;
      }
      await _manager.saveLayoutSettings(layout);
      final themeManager = ThemeManager();
      if (layout.backgroundImagePath == null || _backgroundRemoved) {
        await themeManager.clearScheduleBackgroundColor();
      } else if (_pendingExtractedThemeColor != null) {
        await themeManager.applyScheduleBackgroundColor(
          _pendingExtractedThemeColor!,
        );
      } else if (_backgroundChanged) {
        await themeManager.invalidateScheduleBackgroundColor();
      }
      await ScheduleBackgroundFileManager.removeObsolete(
        keeping: layout.backgroundImagePath,
      );
      if (!mounted) return false;
      setState(() {
        _layout = layout;
        _pickedImagePath = null;
        _dirty = false;
        _backgroundChanged = false;
        _backgroundRemoved = false;
        _pendingExtractedThemeColor = null;
      });
      if (pendingPath != null) {
        unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('布局与外观已保存')));
      return true;
    } catch (error, stackTrace) {
      if (!mounted) return false;
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'save layout settings failed',
        error: error,
        stackTrace: stackTrace,
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('布局与外观保存失败，请重试')));
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _handlePopInvoked(bool didPop) async {
    if (didPop || !_dirty || _handlingPop) return;
    _handlingPop = true;
    final action = await showDialog<_UnsavedAction>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('修改尚未保存'),
        content: const Text('离开前是否保存“布局与外观”的修改？'),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, _UnsavedAction.keepEditing),
            child: const Text('继续编辑'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, _UnsavedAction.discard),
            child: const Text('不保存'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, _UnsavedAction.save),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == _UnsavedAction.discard) {
      setState(() => _dirty = false);
      Navigator.of(context).pop();
    } else if (action == _UnsavedAction.save) {
      final saved = await _save();
      if (saved && mounted) Navigator.of(context).pop();
    }
    _handlingPop = false;
  }

  void _reset() {
    final pendingPath = _pickedImagePath;
    final currentLayout = _layout;
    _change(() {
      _layout = const ScheduleLayoutSettings().copyWith(
        hideLocation: currentLayout.hideLocation,
        hideTeacher: currentLayout.hideTeacher,
        removeCampusPrefix: currentLayout.removeCampusPrefix,
      );
      _pickedImagePath = null;
      _pendingExtractedThemeColor = null;
      _backgroundChanged = true;
      _backgroundRemoved = true;
    });
    if (pendingPath != null) {
      unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
    }
  }

  Future<void> _confirmReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重置布局与外观？'),
        content: const Text('背景、网格与课程卡片样式将恢复默认值。课表显示设置不会改变，确认后仍需保存才能生效。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确认重置'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) _reset();
  }

  @override
  Widget build(BuildContext context) {
    final page = Scaffold(
      appBar: AppBar(
        title: const Text('布局与外观'),
        actions: [
          TextButton(
            onPressed: _loading ? null : _confirmReset,
            child: const Text('重置'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton.tonal(
              onPressed: !_dirty || _saving ? null : _save,
              child: Text(_saving ? '保存中…' : '保存'),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) {
                final previewHeight = (constraints.maxHeight * 0.42)
                    .clamp(210.0, 310.0)
                    .toDouble();
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                      child: Row(
                        children: [
                          Text(
                            '实时预览',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const Spacer(),
                          Text(
                            '可横向、纵向滑动',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SizedBox(
                        height: previewHeight,
                        child: ScheduleLayoutPreview(
                          settings: _layout,
                          showWeekend: _showWeekend,
                          timeInfoEnabled: _timeInfoEnabled,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Divider(height: 1),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                        children: [
                          _sectionTitle(context, '背景'),
                          Card(
                            elevation: 0,
                            child: Column(
                              children: [
                                ListTile(
                                  leading: const Icon(Icons.image_outlined),
                                  title: const Text('自定义背景图片'),
                                  subtitle: Text(
                                    _layout.backgroundImagePath == null
                                        ? '未选择图片'
                                        : '已选择，可在上方实时预览',
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_layout.backgroundImagePath != null)
                                        IconButton(
                                          tooltip: '移除背景',
                                          onPressed: _removeBackground,
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                        ),
                                      TextButton(
                                        onPressed: _pickBackground,
                                        child: Text(
                                          _layout.backgroundImagePath == null
                                              ? '选择'
                                              : '更换',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_layout.backgroundImagePath != null) ...[
                                  const Divider(height: 1),
                                  ListTile(
                                    leading: _ThemeColorPreview(
                                      color:
                                          _pendingExtractedThemeColor ??
                                          (_backgroundChanged
                                              ? null
                                              : ThemeManager()
                                                    .scheduleBackgroundColor),
                                    ),
                                    title: const Text('从背景图片取色'),
                                    subtitle: Text(
                                      _extractingThemeColor
                                          ? '正在分析背景图片…'
                                          : _pendingExtractedThemeColor != null
                                          ? '已提取颜色，保存后将作为应用全局主题色'
                                          : !_backgroundChanged &&
                                                ThemeManager().colorSource ==
                                                    ThemeColorSource
                                                        .scheduleBackground
                                          ? '当前背景图片颜色正在作为应用全局主题色'
                                          : '提取代表色并作为应用全局主题色',
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: _extractingThemeColor
                                          ? null
                                          : _extractThemeColor,
                                      child: Text(
                                        _extractingThemeColor ? '取色中…' : '提取颜色',
                                      ),
                                    ),
                                  ),
                                  _slider(
                                    context,
                                    label: '背景图片不透明度',
                                    value: _layout.backgroundOpacity,
                                    defaultValue:
                                        _defaultLayout.backgroundOpacity,
                                    min: 0,
                                    max: 1,
                                    divisions: 20,
                                    valueLabel:
                                        '${(_layout.backgroundOpacity * 100).round()}%',
                                    onChanged: (value) => _change(
                                      () => _layout = _layout.copyWith(
                                        backgroundOpacity: value,
                                      ),
                                    ),
                                  ),
                                  _slider(
                                    context,
                                    label: '背景模糊度',
                                    value: _layout.backgroundBlur,
                                    defaultValue: _defaultLayout.backgroundBlur,
                                    min: 0,
                                    max: 20,
                                    divisions: 20,
                                    valueLabel: _layout.backgroundBlur
                                        .round()
                                        .toString(),
                                    onChanged: (value) => _change(
                                      () => _layout = _layout.copyWith(
                                        backgroundBlur: value,
                                      ),
                                    ),
                                  ),
                                  ListTile(
                                    key: const ValueKey(
                                      'schedule-color-mode-selector',
                                    ),
                                    leading: Icon(
                                      _colorModeIcon(_layout.colorMode),
                                    ),
                                    title: const Text('课表配色模式'),
                                    subtitle: Text(_colorModeStatus(context)),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: _chooseColorMode,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 24),
                          _sectionTitle(context, '网格'),
                          Card(
                            elevation: 0,
                            child: Column(
                              children: [
                                _slider(
                                  context,
                                  label: '网格宽度',
                                  value: _layout.gridCellWidth,
                                  defaultValue: _defaultLayout.gridCellWidth,
                                  min: ScheduleLayoutSettings.minGridCellWidth,
                                  max: ScheduleLayoutSettings.maxGridCellWidth,
                                  divisions: 28,
                                  valueLabel:
                                      '${_layout.gridCellWidth.round()} dp',
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      gridCellWidth: value,
                                    ),
                                  ),
                                ),
                                _slider(
                                  context,
                                  label: '网格高度',
                                  value: _layout.gridCellHeight,
                                  defaultValue: _defaultLayout.gridCellHeight,
                                  min: ScheduleLayoutSettings.minGridCellHeight,
                                  max: ScheduleLayoutSettings.maxGridCellHeight,
                                  divisions: 28,
                                  valueLabel:
                                      '${_layout.gridCellHeight.round()} dp',
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      gridCellHeight: value,
                                    ),
                                  ),
                                ),
                                SwitchListTile(
                                  title: const Text('显示网格线'),
                                  subtitle: const Text('颜色跟随当前动态主题，关闭后隐藏全部分隔线'),
                                  value: _layout.showGridLines,
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      showGridLines: value,
                                    ),
                                  ),
                                ),
                                _slider(
                                  context,
                                  label: '网格线透明度',
                                  value: _layout.gridLineOpacity,
                                  defaultValue: _defaultLayout.gridLineOpacity,
                                  min: 0,
                                  max: 1,
                                  divisions: 20,
                                  valueLabel:
                                      '${(_layout.gridLineOpacity * 100).round()}%',
                                  enabled: _layout.showGridLines,
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      gridLineOpacity: value,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 24),
                          _sectionTitle(context, '课程卡片'),
                          Card(
                            elevation: 0,
                            child: Column(
                              children: [
                                SwitchListTile(
                                  title: const Text('文字水平居中'),
                                  value: _layout.horizontalCenter,
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      horizontalCenter: value,
                                    ),
                                  ),
                                ),
                                SwitchListTile(
                                  title: const Text('文字垂直居中'),
                                  value: _layout.verticalCenter,
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      verticalCenter: value,
                                    ),
                                  ),
                                ),
                                _slider(
                                  context,
                                  label: '课程卡片不透明度',
                                  value: _layout.cardOpacity,
                                  defaultValue: _defaultLayout.cardOpacity,
                                  min: 0.1,
                                  max: 1,
                                  divisions: 18,
                                  valueLabel:
                                      '${(_layout.cardOpacity * 100).round()}%',
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      cardOpacity: value,
                                    ),
                                  ),
                                ),
                                _slider(
                                  context,
                                  label: '卡片圆角',
                                  value: _layout.cardRadius,
                                  defaultValue: _defaultLayout.cardRadius,
                                  min: 0,
                                  max: 28,
                                  divisions: 28,
                                  valueLabel:
                                      '${_layout.cardRadius.round()} dp',
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      cardRadius: value,
                                    ),
                                  ),
                                ),
                                _slider(
                                  context,
                                  label: '文字缩放',
                                  value: _layout.textScale,
                                  defaultValue: _defaultLayout.textScale,
                                  min: 0.7,
                                  max: 1.5,
                                  divisions: 16,
                                  valueLabel:
                                      '${(_layout.textScale * 100).round()}%',
                                  onChanged: (value) => _change(
                                    () => _layout = _layout.copyWith(
                                      textScale: value,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
    );
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) => _handlePopInvoked(didPop),
      child: page,
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    );
  }

  Widget _slider(
    BuildContext context, {
    required String label,
    required double value,
    required double defaultValue,
    required double min,
    required double max,
    required int divisions,
    required String valueLabel,
    required ValueChanged<double> onChanged,
    bool enabled = true,
  }) {
    final isDefault = (value - defaultValue).abs() < 0.0001;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label)),
              if (!isDefault)
                IconButton(
                  tooltip: '重置$label',
                  visualDensity: VisualDensity.compact,
                  onPressed: enabled ? () => onChanged(defaultValue) : null,
                  icon: const Icon(Icons.restart_alt_rounded, size: 19),
                ),
              Text(
                valueLabel,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            label: valueLabel,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}

enum _UnsavedAction { keepEditing, discard, save }

class _ThemeColorPreview extends StatelessWidget {
  final Color? color;

  const _ThemeColorPreview({this.color});

  @override
  Widget build(BuildContext context) {
    final value = color;
    if (value == null) return const Icon(Icons.colorize_outlined);
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: value,
        shape: BoxShape.circle,
        border: Border.all(color: Theme.of(context).colorScheme.outline),
      ),
    );
  }
}

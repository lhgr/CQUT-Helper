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
import 'package:cqut_helper/pages/ClassSchedule/widgets/unsaved_schedule_changes_dialog.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/schedule_background_brightness_analyzer.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'app_settings_page.dart';
import 'schedule_background_crop_page.dart';
import 'schedule_display_options.dart';
import 'schedule_layout_preview.dart';
import 'schedule_wallpaper_color_draft.dart';
import 'settings_schedule_scope.dart';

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
  String? _displaySaveError;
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
    await _manager.loadDisplayOptions();
    final hiddenCourses = widget.scope.canManageCourses
        ? await ScheduleCustomizationManager.instance.hiddenCourses(
            userId: widget.scope.userId,
            yearTerm: widget.scope.yearTerm,
          )
        : null;
    if (!mounted) return;
    setState(() {
      _hiddenCourseCount = hiddenCourses?.length;
      _loading = false;
    });
    unawaited(_loadCalendarCache());
  }

  Future<void> _changeDisplayOption(
    ScheduleDisplayOption option,
    bool enabled,
  ) => _updateDisplaySetting(
    () => saveScheduleDisplayOption(_manager, option, enabled),
  );

  Future<void> _updateDisplaySetting(Future<String?> Function() update) async {
    if (_displaySaveError != null) setState(() => _displaySaveError = null);
    final message = await update();
    if (mounted && message != null) setState(() => _displaySaveError = message);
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
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(context, '课表设置'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: AppTheme.pagePadding,
              children: [
                ListenableBuilder(
                  listenable: ScheduleSettingsManager.displayOptionsEpoch,
                  builder: (context, _) => AppGroup(
                    title: '显示',
                    children: [
                      AppGroupTile(
                        icon: Icons.calendar_today_outlined,
                        title: '周末',
                        subtitle: _manager.weekendMode.label,
                        onTap: () => _updateDisplaySetting(
                          () => chooseScheduleWeekendMode(context, _manager),
                        ),
                      ),
                      for (final option in ScheduleDisplayOption.values)
                        AppGroupSwitchTile(
                          icon: option.icon,
                          title: option.label,
                          subtitle: option == ScheduleDisplayOption.trimCampus
                              ? '花溪校区、两江校区'
                              : null,
                          value: _manager.displayOptionEnabled(option),
                          onChanged: (value) =>
                              _changeDisplayOption(option, value),
                        ),
                      if (_displaySaveError case final message?)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: ScheduleDisplayError(message: message),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppTheme.groupSpacing),
                AppGroup(
                  title: '课表管理',
                  children: [
                    AppGroupTile(
                      key: const ValueKey('schedule-layout-settings-entry'),
                      icon: Icons.dashboard_customize_outlined,
                      title: '布局与外观',
                      subtitle: '背景、网格和课程卡片样式',
                      onTap: _openLayoutSettings,
                    ),
                    AppGroupTile(
                      icon: Icons.visibility_off_outlined,
                      title: '已隐藏课程',
                      subtitle: !widget.scope.canManageCourses
                          ? '请先打开一次课表以确定当前学期'
                          : _hiddenCourseCount == 0
                          ? '当前学期暂无隐藏课程'
                          : '${widget.scope.yearTerm} 学期 · $_hiddenCourseCount 门',
                      onTap: widget.scope.canManageCourses
                          ? _openHiddenCourses
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: AppTheme.groupSpacing),
                AppGroup(
                  title: '教务与校历',
                  children: [
                    AppGroupTile(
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
                    AppGroupTile(
                      icon: Icons.event_available_outlined,
                      title: '假期与调休',
                      subtitle: _calendarSubtitle(),
                      trailing: IconButton(
                        tooltip: '刷新假期与调休',
                        onPressed: _calendarState.isLoading
                            ? null
                            : _refreshCalendar,
                        icon: _calendarState.isLoading
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded),
                      ),
                    ),
                  ],
                ),
              ],
            ),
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
  final _themeColorDraft = ScheduleWallpaperColorDraft();

  bool _loading = true;
  bool _saving = false;
  bool _handlingPop = false;
  bool _pickingBackground = false;
  bool _explicitColorSelection = false;
  Future<bool>? _themeColorAnalysis;
  bool _timeInfoEnabled = true;
  ScheduleLayoutSettings _initialLayout = _defaultLayout;
  ScheduleLayoutSettings _layout = _defaultLayout;
  String? _pickedImagePath;

  bool get _backgroundChanged =>
      _layout.backgroundImagePath != _initialLayout.backgroundImagePath;

  bool get _dirty =>
      _themeColorDraft.color != null ||
      _layoutValues(_layout) != _layoutValues(_initialLayout);

  static Object _layoutValues(ScheduleLayoutSettings layout) => (
    layout.gridCellWidth,
    layout.gridCellHeight,
    layout.showGridLines,
    layout.gridLineOpacity,
    layout.backgroundImagePath,
    layout.backgroundOpacity,
    layout.backgroundBlur,
    layout.colorMode,
    layout.horizontalCenter,
    layout.verticalCenter,
    layout.cardRadius,
    layout.textScale,
    layout.cardOpacity,
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _themeColorDraft.clear();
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
      _timeInfoEnabled = _manager.displayOptionEnabled(
        ScheduleDisplayOption.periodTime,
      );
      _initialLayout = _manager.displayLayoutSettings;
      _layout = _initialLayout;
      _loading = false;
    });
  }

  void _change(VoidCallback update) {
    if (!_saving) setState(update);
  }

  Future<void> _pickBackground() async {
    if (_saving || _pickingBackground) return;
    setState(() => _pickingBackground = true);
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
        _themeColorDraft.clear();
      });
      if (previousPickedPath != null && previousPickedPath != croppedPath) {
        unawaited(
          BackgroundImageTempManager.deleteTemporaryPath(previousPickedPath),
        );
      }
      if (ThemeManager().colorSource == ThemeColorSource.scheduleBackground) {
        unawaited(_extractThemeColor(activate: false));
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
    } finally {
      if (mounted) setState(() => _pickingBackground = false);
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
      _themeColorDraft.clear();
    });
    if (pendingPath != null) {
      unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
    }
  }

  Future<void> _extractThemeColor({bool activate = true}) async {
    final path = _layout.backgroundImagePath;
    if (path == null || path.trim().isEmpty || _saving) return;
    _explicitColorSelection = activate;
    final extraction = _themeColorAnalysis = _themeColorDraft.analyze(path);
    setState(() {});
    if (await extraction && mounted) setState(() {});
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

  bool get _canSave =>
      !_saving && !_pickingBackground && !_themeColorDraft.extracting && _dirty;

  Future<void> _saveAndClose() async {
    if (!_canSave) return;
    setState(() => _saving = true);
    final pendingPath = _pickedImagePath;
    final backgroundChanged = _backgroundChanged;
    String? stagedPath;
    var layoutSaved = false;
    try {
      if (pendingPath != null) {
        stagedPath = await ScheduleBackgroundFileManager.copyToDocuments(
          pendingPath,
        );
      }
      final layout = stagedPath == null
          ? _layout
          : _layout.copyWith(backgroundImagePath: stagedPath);
      if (stagedPath != null && mounted) {
        await ScheduleBackground.precacheFile(context, stagedPath);
      }
      await _manager.saveLayoutSettings(layout, preserveDisplayOptions: true);
      layoutSaved = true;
      try {
        final themeManager = ThemeManager();
        final color = _themeColorDraft.color;
        if (color != null && _explicitColorSelection) {
          await themeManager.applyScheduleBackgroundColor(color);
        } else if (backgroundChanged) {
          if (layout.backgroundImagePath == null) {
            await themeManager.clearScheduleBackgroundColor();
          } else {
            await themeManager.updateScheduleBackgroundColor(color);
          }
        }
      } catch (_) {
        await _manager.saveLayoutSettings(
          _initialLayout,
          preserveDisplayOptions: true,
        );
        layoutSaved = false;
        rethrow;
      }
      if (backgroundChanged) {
        await ScheduleBackgroundFileManager.removeObsolete(
          keeping: layout.backgroundImagePath,
        );
      }
      _pickedImagePath = null;
      if (pendingPath != null) {
        unawaited(BackgroundImageTempManager.deleteTemporaryPath(pendingPath));
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              _themeColorDraft.failed ? '布局与外观已保存，主题色未更新，可重新取色' : '布局与外观已保存',
            ),
          ),
        );
      Navigator.of(context).pop();
    } catch (error, stackTrace) {
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'save layout settings failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('布局与外观保存失败，请重试')));
    } finally {
      if (!layoutSaved && stagedPath != null) {
        unawaited(ScheduleBackgroundFileManager.removeUncommitted(stagedPath));
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _handlePopInvoked(bool didPop) async {
    if (didPop || !_dirty || _saving || _pickingBackground || _handlingPop) {
      return;
    }
    _handlingPop = true;
    final action = await showUnsavedScheduleChanges(context, subject: '布局与外观');
    if (!mounted) return;
    switch (action) {
      case UnsavedScheduleAction.discard:
        Navigator.of(context).pop();
      case UnsavedScheduleAction.save:
        if (_themeColorDraft.extracting) await _themeColorAnalysis;
        if (mounted) await _saveAndClose();
      case null:
        break;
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
      _themeColorDraft.clear();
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
            onPressed: _loading || _saving || _pickingBackground
                ? null
                : _confirmReset,
            child: const Text('重置'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton.tonal(
              onPressed: _canSave ? _saveAndClose : null,
              child: Text(_saving ? '保存中…' : '保存'),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : IgnorePointer(
              ignoring: _saving,
              child: LayoutBuilder(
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
                            weekendMode: _manager.weekendMode,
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
                                            onPressed: _pickingBackground
                                                ? null
                                                : _removeBackground,
                                            icon: const Icon(
                                              Icons.delete_outline,
                                            ),
                                          ),
                                        TextButton(
                                          onPressed: _pickingBackground
                                              ? null
                                              : _pickBackground,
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
                                            _themeColorDraft.color ??
                                            (_backgroundChanged
                                                ? null
                                                : ThemeManager()
                                                      .scheduleBackgroundColor),
                                      ),
                                      title: const Text('从背景图片取色'),
                                      subtitle: Text(
                                        _themeColorDraft.extracting
                                            ? '正在分析背景图片…'
                                            : _themeColorDraft.failed
                                            ? '背景取色失败，可以重试'
                                            : _themeColorDraft.color != null
                                            ? '已提取颜色，保存后将作为应用全局主题色'
                                            : !_backgroundChanged &&
                                                  ThemeManager().colorSource ==
                                                      ThemeColorSource
                                                          .scheduleBackground
                                            ? '当前主题使用背景取色'
                                            : '提取代表色并作为应用全局主题色',
                                      ),
                                      trailing: FilledButton.tonal(
                                        onPressed:
                                            _themeColorDraft.extracting ||
                                                _pickingBackground
                                            ? null
                                            : _extractThemeColor,
                                        child: Text(
                                          _themeColorDraft.extracting
                                              ? '取色中…'
                                              : _themeColorDraft.failed
                                              ? '重试取色'
                                              : '提取颜色',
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
                                      defaultValue:
                                          _defaultLayout.backgroundBlur,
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
                                    min:
                                        ScheduleLayoutSettings.minGridCellWidth,
                                    max:
                                        ScheduleLayoutSettings.maxGridCellWidth,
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
                                    min: ScheduleLayoutSettings
                                        .minGridCellHeight,
                                    max: ScheduleLayoutSettings
                                        .maxGridCellHeight,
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
                                    subtitle: const Text(
                                      '颜色跟随当前动态主题，关闭后隐藏全部分隔线',
                                    ),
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
                                    defaultValue:
                                        _defaultLayout.gridLineOpacity,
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
            ),
    );
    return PopScope(
      canPop: !_dirty && !_saving && !_pickingBackground,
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

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/background_color_extractor.dart';
import 'package:cqut_helper/utils/document_file_service.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

String settingsThemeModeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => '跟随系统',
  ThemeMode.light => '亮色模式',
  ThemeMode.dark => '深色模式',
};

class AppearanceStartupSettingsPage extends StatefulWidget {
  const AppearanceStartupSettingsPage({super.key});

  @override
  State<AppearanceStartupSettingsPage> createState() =>
      _AppearanceStartupSettingsPageState();
}

class _AppearanceStartupSettingsPageState
    extends State<AppearanceStartupSettingsPage> {
  final ScheduleSettingsManager _settingsManager = ScheduleSettingsManager();
  bool _loading = true;
  bool _extractingBackgroundColor = false;
  bool _updatingFont = false;
  int _defaultHomeTab = 1;

  static const _homeTabs = [
    (label: '今日', icon: Icons.today_outlined, color: Colors.blue),
    (label: '课表', icon: Icons.calendar_month_outlined, color: Colors.green),
    (label: '我的', icon: Icons.person_outline, color: Colors.deepPurple),
  ];

  static const List<Color> _colors = [
    Colors.blue,
    Colors.red,
    Colors.green,
    Colors.orange,
    Colors.purple,
    Colors.teal,
    Colors.pink,
    Colors.indigo,
    Colors.brown,
    Colors.cyan,
    Colors.amber,
    Colors.lime,
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _settingsManager.load();
    if (!mounted) return;
    setState(() {
      _defaultHomeTab = _settingsManager.defaultHomeTab;
      _loading = false;
    });
  }

  Future<void> _saveDefaultHomeTab(int value) async {
    if (_defaultHomeTab == value) return;
    setState(() => _defaultHomeTab = value);
    await _settingsManager.saveExperienceSettings(
      remindersEnabled: _settingsManager.remindersEnabled,
      defaultReminderMinutes: _settingsManager.defaultReminderMinutes,
      displayDensity: _settingsManager.displayDensity,
      defaultHomeTab: value,
    );
  }

  Future<void> _openThemeModes() {
    final manager = ThemeManager();
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => ListenableBuilder(
          listenable: manager,
          builder: (context, _) => _AppearanceChoices(
            title: '主题模式',
            children: [
              for (final mode in ThemeMode.values)
                _AppearanceChoice(
                  label: settingsThemeModeLabel(mode),
                  icon: switch (mode) {
                    ThemeMode.system => Icons.phone_android_outlined,
                    ThemeMode.light => Icons.light_mode_outlined,
                    ThemeMode.dark => Icons.dark_mode_outlined,
                  },
                  color: switch (mode) {
                    ThemeMode.system => Colors.blue,
                    ThemeMode.light => Colors.amber,
                    ThemeMode.dark => Colors.deepPurple,
                  },
                  selected: mode == manager.themeMode,
                  onTap: () => manager.setThemeMode(mode),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openHomeTabs() async {
    final selected = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (context) => _AppearanceChoices(
          title: '启动页面',
          children: [
            for (var index = 0; index < _homeTabs.length; index++)
              _AppearanceChoice(
                label: _homeTabs[index].label,
                icon: _homeTabs[index].icon,
                color: _homeTabs[index].color,
                selected: index == _defaultHomeTab,
                onTap: () => Navigator.of(context).pop(index),
              ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) await _saveDefaultHomeTab(selected);
  }

  Future<void> _unlockWingColor() async {
    if (_extractingBackgroundColor) return;
    final themeManager = ThemeManager();
    final newlyUnlocked = await themeManager.unlockWingColor();
    await themeManager.setCustomColor(ThemeManager.wingColor);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(newlyUnlocked ? 'Wing 已解锁 · #FF98A1' : 'Wing 已经解锁并应用'),
      ),
    );
  }

  Future<void> _selectColorSource(ThemeColorSource? source) async {
    if (source == null || _extractingBackgroundColor) return;
    final themeManager = ThemeManager();
    if (source != ThemeColorSource.scheduleBackground ||
        themeManager.canUseScheduleBackgroundColor) {
      await themeManager.setColorSource(source);
      return;
    }

    final path =
        ScheduleSettingsManager.cachedLayoutSettings.backgroundImagePath;
    if (path == null || path.isEmpty) return;
    final previousSource = themeManager.colorSource;
    setState(() => _extractingBackgroundColor = true);
    try {
      Color? color;
      try {
        color = await BackgroundColorExtractor.extractFromPath(path);
      } on Exception catch (error, stackTrace) {
        AppLogger.I.logOperationFailure(
          'AppearanceSettings',
          'extract background theme color failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!mounted ||
          themeManager.colorSource != previousSource ||
          ScheduleSettingsManager.cachedLayoutSettings.backgroundImagePath !=
              path) {
        return;
      }
      if (color == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('背景取色失败，请重试')));
        return;
      }
      await themeManager.applyScheduleBackgroundColor(color);
    } finally {
      if (mounted) setState(() => _extractingBackgroundColor = false);
    }
  }

  Future<void> _showCustomFontActions() async {
    if (_updatingFont) return;
    final themeManager = ThemeManager();
    final action = await showModalBottomSheet<_CustomFontAction>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.file_open_outlined),
                title: const Text('选择字体文件'),
                subtitle: const Text('支持 TTF 和 OTF 文件'),
                onTap: () =>
                    Navigator.of(sheetContext)
                        .pop(_CustomFontAction.chooseFile),
              ),
              if (themeManager.customFontName != null)
                ListTile(
                  leading: const Icon(Icons.restart_alt_rounded),
                  title: const Text('恢复默认字体'),
                  onTap: () =>
                      Navigator.of(sheetContext).pop(_CustomFontAction.reset),
                ),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted || _updatingFont) return;

    setState(() => _updatingFont = true);
    try {
      switch (action) {
        case _CustomFontAction.chooseFile:
          final font = await DocumentFileService.pickCustomFont();
          if (font != null) {
            await themeManager.setCustomFont(
              fileName: font.fileName,
              bytes: font.bytes,
            );
          }
        case _CustomFontAction.reset:
          await themeManager.resetCustomFont();
      }
    } catch (error, stackTrace) {
      AppLogger.I.logOperationFailure(
        'AppearanceSettings',
        'update custom font failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      final message = switch ((action, error)) {
        (_CustomFontAction.reset, _) => '恢复默认字体失败，请重试',
        (
          _,
          PlatformException(code: 'font_too_large', message: final message?),
        ) =>
          message,
        (_, PlatformException(code: 'font_type_unsupported')) ||
        (_, FormatException()) => '请选择有效的 TTF 或 OTF 字体文件',
        _ => '导入字体失败，请重试',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _updatingFont = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = AppTheme.pageBackground(context);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(backgroundColor: background, title: const Text('外观与启动')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: ThemeManager(),
              builder: (context, _) {
                final themeManager = ThemeManager();
                final backgroundPath = ScheduleSettingsManager
                    .cachedLayoutSettings
                    .backgroundImagePath;
                final hasBackground = backgroundPath?.isNotEmpty ?? false;
                final availableColors = [
                  ..._colors,
                  if (themeManager.wingColorUnlocked) ThemeManager.wingColor,
                ];
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    AppGroup(
                      children: [
                        AppGroupTile(
                          icon: Icons.dark_mode_outlined,
                          iconColor: Colors.deepPurple,
                          title: '主题模式',
                          value: settingsThemeModeLabel(themeManager.themeMode),
                          onTap: _openThemeModes,
                        ),
                        AppGroupTile(
                          icon: Icons.web_asset_outlined,
                          iconColor: Colors.green,
                          title: '启动页面',
                          value: _homeTabs[_defaultHomeTab].label,
                          onTap: _openHomeTabs,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    AppGroup(
                      title: '主题颜色',
                      children: [
                        RadioGroup<ThemeColorSource>(
                          groupValue: themeManager.colorSource,
                          onChanged: _selectColorSource,
                          child: Column(
                            children: [
                              RadioListTile(
                                title: const Text('系统自动取色'),
                                subtitle: const Text('使用设备壁纸生成的动态配色'),
                                value: ThemeColorSource.system,
                                enabled: !_extractingBackgroundColor,
                                secondary: const Icon(
                                  Icons.auto_awesome_outlined,
                                ),
                              ),
                              RadioListTile(
                                title: const Text('课表背景取色'),
                                subtitle: Text(
                                  !hasBackground
                                      ? '请先在课表设置中保存背景图片'
                                      : themeManager
                                            .canUseScheduleBackgroundColor
                                      ? '使用已从课表背景图片提取的颜色'
                                      : '从已保存的课表背景图片提取主题色',
                                ),
                                value: ThemeColorSource.scheduleBackground,
                                enabled:
                                    hasBackground &&
                                    !_extractingBackgroundColor,
                                secondary: _extractingBackgroundColor
                                    ? const SizedBox.square(
                                        dimension: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          semanticsLabel: '正在提取主题色',
                                        ),
                                      )
                                    : _ColorDot(
                                        color: themeManager
                                            .scheduleBackgroundColor,
                                      ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onLongPress: _extractingBackgroundColor
                                    ? null
                                    : _unlockWingColor,
                                child: RadioListTile(
                                  title: const Text('手动选择颜色'),
                                  subtitle: const Text('使用下方选择的固定主题颜色'),
                                  value: ThemeColorSource.custom,
                                  enabled: !_extractingBackgroundColor,
                                  secondary: _ColorDot(
                                    color: themeManager.customColor,
                                  ),
                                ),
                              ),
                              if (themeManager.colorSource ==
                                  ThemeColorSource.custom) ...[
                                const Divider(height: 1),
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Wrap(
                                    spacing: 12,
                                    runSpacing: 12,
                                    children: availableColors.map((color) {
                                      final selected =
                                          themeManager.customColor == color;
                                      final isWing =
                                          color == ThemeManager.wingColor;
                                      return Tooltip(
                                        message: isWing
                                            ? 'Wing · #FF98A1'
                                            : '选择主题颜色',
                                        child: Semantics(
                                          button: true,
                                          selected: selected,
                                          label: isWing
                                              ? 'Wing 主题颜色'
                                              : '选择主题颜色',
                                          child: InkWell(
                                            onTap: _extractingBackgroundColor
                                                ? null
                                                : () => themeManager
                                                      .setCustomColor(color),
                                            customBorder: const CircleBorder(),
                                            child: Container(
                                              width: 42,
                                              height: 42,
                                              decoration: BoxDecoration(
                                                color: color,
                                                shape: BoxShape.circle,
                                                border: selected
                                                    ? Border.all(
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .onSurface,
                                                        width: 3,
                                                      )
                                                    : null,
                                              ),
                                              child: selected
                                                  ? const Icon(
                                                      Icons.check,
                                                      color: Colors.white,
                                                    )
                                                  : null,
                                            ),
                                          ),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    AppGroup(
                      title: '字体',
                      children: [
                        AppGroupTile(
                          icon: Icons.font_download_outlined,
                          iconColor: Colors.indigo,
                          title: '自定义字体',
                          value: themeManager.customFontName ?? '默认字体',
                          trailing: _updatingFont
                              ? const SizedBox.square(
                                  dimension: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    semanticsLabel: '正在更新字体',
                                  ),
                                )
                              : null,
                          enabled: !_updatingFont,
                          onTap: _updatingFont ? null : _showCustomFontActions,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    AppGroup(
                      title: '页面导航',
                      children: [
                        AppGroupSwitchTile(
                          icon: Icons.swipe_outlined,
                          iconColor: Colors.blue,
                          title: '关闭预测性返回手势',
                          subtitle: '遇到返回动画异常时可关闭，关闭后使用普通页面返回动画',
                          value: themeManager.predictiveBackDisabled,
                          onChanged: themeManager.setPredictiveBackDisabled,
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
    );
  }
}

class _AppearanceChoices extends StatelessWidget {
  const _AppearanceChoices({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final background = AppTheme.pageBackground(context);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(backgroundColor: background, title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [AppGroup(children: children)],
      ),
    );
  }
}

class _AppearanceChoice extends StatelessWidget {
  const _AppearanceChoice({
    required this.label,
    required this.icon,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => AppGroupTile(
    icon: icon,
    iconColor: color,
    title: label,
    selected: selected,
    trailing: selected
        ? Icon(
            Icons.check_rounded,
            color: Theme.of(context).colorScheme.primary,
          )
        : const SizedBox.shrink(),
    onTap: onTap,
  );
}

enum _CustomFontAction { chooseFile, reset }

class _ColorDot extends StatelessWidget {
  final Color? color;

  const _ColorDot({this.color});

  @override
  Widget build(BuildContext context) {
    final value = color;
    if (value == null) return const Icon(Icons.colorize_outlined);
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: value,
        shape: BoxShape.circle,
        border: Border.all(color: Theme.of(context).colorScheme.outline),
      ),
    );
  }
}

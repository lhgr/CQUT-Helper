import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_background.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_header.dart';
import 'package:cqut_helper/pages/Mine/ClearCache.dart';
import 'package:cqut_helper/pages/Mine/mine_menu_section.dart';
import 'package:cqut_helper/pages/Settings/about_settings_page.dart';
import 'package:cqut_helper/pages/Settings/app_settings_page.dart';
import 'package:cqut_helper/pages/Settings/appearance_startup_settings_page.dart';
import 'package:cqut_helper/pages/Settings/backup_restore_page.dart';
import 'package:cqut_helper/pages/Settings/notification_settings_page.dart';
import 'package:cqut_helper/pages/Settings/query_service_settings_page.dart';
import 'package:cqut_helper/pages/Settings/schedule_courses_settings_page.dart';
import 'package:cqut_helper/pages/Settings/schedule_layout_preview.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:cqut_helper/pages/Settings/sync_diagnostics_page.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _openLayoutSettings(WidgetTester tester) async {
  expect(find.text('课表设置'), findsOneWidget);
  expect(find.byType(ScheduleLayoutPreview), findsNothing);
  await tester.tap(
    find.byKey(const ValueKey('schedule-layout-settings-entry')),
  );
  await tester.pumpAndSettle();
  expect(find.text('布局与外观'), findsOneWidget);
  expect(find.byType(ScheduleLayoutPreview), findsOneWidget);
}

Future<void> _ensureSettingsTargetVisible(
  WidgetTester tester,
  Finder target,
) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'account': 'test-user'});
  });

  testWidgets('从我的设置可进入八个子页并返回', (tester) async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'CQUT Helper',
      packageName: 'top.dawndrizzle.cqut',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MineMenuSection())),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    const destinations = [
      ('课表与课程', ScheduleCoursesSettingsPage),
      ('通知与提醒', NotificationSettingsPage),
      ('教务查询服务', QueryServiceSettingsPage),
      ('外观与启动', AppearanceStartupSettingsPage),
      ('备份与恢复', BackupRestorePage),
      ('同步与修复', SyncDiagnosticsPage),
      ('存储与日志', ClearCachePage),
      ('关于应用', AboutSettingsPage),
    ];
    for (final (label, page) in destinations) {
      final entry = find.text(label);
      await tester.scrollUntilVisible(entry, 120);
      await tester.tap(entry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(page), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
    }
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MineMenuSection), findsOneWidget);
  });

  testWidgets('窄屏大字号下切换主题和启动页，返回显示已保存的值', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final manager = ThemeManager();
    await manager.init();
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: manager,
        builder: (context, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: manager.themeMode,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: const AppSettingsPage(
            initialScope: SettingsScheduleScope(userId: '', yearTerm: ''),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final appearance = find.text('外观与启动');
    final themeValue = find.text('跟随系统');
    expect(themeValue, findsOneWidget);
    expect(
      tester.getTopLeft(themeValue).dy,
      greaterThan(tester.getTopLeft(appearance).dy),
    );
    await tester.ensureVisible(appearance);
    await tester.tap(appearance);
    await tester.pumpAndSettle();
    await tester.tap(find.text('主题模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色模式'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('主题模式'))).brightness,
      Brightness.dark,
    );
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('深色模式'), findsOneWidget);
    await tester.tap(find.text('启动页面'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(find.text('我的'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('深色模式'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme_mode'), 'dark');
    expect(prefs.getInt(ScheduleSettingsManager.defaultHomeTabKey), 2);
  });

  testWidgets('课表设置总页的五个显示选项切换后即时保存', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('周末'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('始终隐藏'));
    await tester.pumpAndSettle();

    final manager = ScheduleSettingsManager();
    await manager.load();
    expect(manager.weekendMode, ScheduleWeekendMode.alwaysHide);
    expect(find.text('始终隐藏'), findsOneWidget);

    await _openLayoutSettings(tester);
    final header = find.byType(ScheduleHeader);
    expect(tester.widget<ScheduleHeader>(header).showWeekend, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('周末'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动'));
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);
    expect(tester.widget<ScheduleHeader>(header).showWeekend, isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('节次时间'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上课地点'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('授课老师'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除地点前的校区标识'));
    await tester.pumpAndSettle();

    await manager.load();
    expect(manager.timeInfoEnabled, isFalse);
    expect(manager.layoutSettings.hideLocation, isTrue);
    expect(manager.layoutSettings.hideTeacher, isTrue);
    expect(manager.layoutSettings.removeCampusPrefix, isTrue);
  });

  testWidgets('课表设置的显示标题和周末入口各有独立的无障碍节点', (tester) async {
    SharedPreferences.setMockInitialValues({'schedule_show_weekend': true});
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final heading = tester.getSemantics(find.text('显示'));
    final weekend = tester.getSemantics(find.text('周末'));
    final periods = tester.getSemantics(find.text('节次时间'));
    final headingData = heading.getSemanticsData();
    final weekendData = weekend.getSemanticsData();

    expect({heading.id, weekend.id, periods.id}, hasLength(3));
    expect(headingData.label, '显示');
    expect(headingData.flagsCollection.isHeader, isTrue);
    expect(headingData.hasAction(SemanticsAction.tap), isFalse);
    expect(weekendData.label, '周末\n始终显示');
    expect(weekendData.hasAction(SemanticsAction.tap), isTrue);
    expect(
      weekend.rect.height,
      tester.getSize(find.widgetWithText(ListTile, '周末')).height,
    );

    tester.semantics.tap(find.semantics.byLabel(weekendData.label));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, '周末'), findsOneWidget);
    expect(find.text('始终隐藏').hitTestable(), findsOneWidget);
  });

  testWidgets('同步与修复入口打开同步修复页面', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        home: AppSettingsPage(
          initialScope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.text('同步与修复');
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(SyncDiagnosticsPage), findsOneWidget);
    expect(find.text('同步与修复'), findsOneWidget);
  });

  testWidgets('设置和课表设置进入同一教务查询页面', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppSettingsPage(
          initialScope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final queryEntry = find.text('教务查询服务');
    expect(queryEntry, findsOneWidget);
    await tester.tap(queryEntry);
    await tester.pumpAndSettle();
    expect(find.byType(QueryServiceSettingsPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('课表与课程'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(queryEntry.hitTestable(), 260);
    await tester.tap(queryEntry);
    await tester.pumpAndSettle();
    expect(find.byType(QueryServiceSettingsPage), findsOneWidget);
  });

  testWidgets('布局子页预览固定在顶部且无背景时隐藏背景调节项', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    final preview = find.byType(ScheduleLayoutPreview);
    expect(preview, findsOneWidget);

    final backgroundSetting = find.text('自定义背景图片');
    await _ensureSettingsTargetVisible(tester, backgroundSetting);
    expect(backgroundSetting, findsOneWidget);
    expect(find.text('背景图片不透明度'), findsNothing);
    expect(find.text('背景模糊度'), findsNothing);
    expect(find.text('从背景图片取色'), findsNothing);
  });

  testWidgets('已选择背景时显示背景与课表局部配色设置', (tester) async {
    final backgroundPath = [
      Directory.current.path,
      'lib',
      'assets',
      'Icon.png',
    ].join(Platform.pathSeparator);
    SharedPreferences.setMockInitialValues({
      'account': 'test-user',
      'schedule_background_image_path': backgroundPath,
      'schedule_background_interface_brightness': 'light',
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    await _ensureSettingsTargetVisible(tester, find.text('自定义背景图片'));
    expect(find.text('背景图片不透明度'), findsOneWidget);
    expect(find.text('背景模糊度'), findsOneWidget);
    expect(find.text('从背景图片取色'), findsOneWidget);
    expect(find.text('课表配色模式'), findsOneWidget);
    expect(find.textContaining('自动 · 当前：'), findsOneWidget);

    Finder backgroundOpacitySlider() {
      final setting = find
          .ancestor(of: find.text('背景图片不透明度'), matching: find.byType(Padding))
          .first;
      return find.descendant(of: setting, matching: find.byType(Slider));
    }

    tester.widget<Slider>(backgroundOpacitySlider()).onChanged!(1);
    await tester.pump();
    var previewOverlay = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byType(ScheduleLayoutPreview),
        matching: find.byKey(ScheduleBackground.opacityOverlayKey),
      ),
    );
    expect(previewOverlay.color.a, 1);

    tester.widget<Slider>(backgroundOpacitySlider()).onChanged!(0);
    await tester.pump();
    previewOverlay = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byType(ScheduleLayoutPreview),
        matching: find.byKey(ScheduleBackground.opacityOverlayKey),
      ),
    );
    expect(previewOverlay.color.a, 0);

    final colorModeSetting = find.text('课表配色模式');
    await _ensureSettingsTargetVisible(tester, colorModeSetting);
    await tester.tap(colorModeSetting);
    await tester.pumpAndSettle();
    expect(find.text('自动匹配背景'), findsOneWidget);
    expect(find.text('浅色界面'), findsOneWidget);
    expect(find.text('深色界面'), findsOneWidget);
    expect(find.text('跟随应用'), findsOneWidget);

    await tester.tap(find.text('深色界面'));
    await tester.pumpAndSettle();
    expect(find.text('深色界面'), findsOneWidget);
    expect(
      tester
          .widget<ScheduleLayoutPreview>(find.byType(ScheduleLayoutPreview))
          .settings
          .colorMode,
      ScheduleColorMode.dark,
    );
  });

  testWidgets('课表布局修改未保存时离开会显示提示', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    final showGridLines = find.text('显示网格线');
    await _ensureSettingsTargetVisible(tester, showGridLines);
    await tester.tap(showGridLines);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('修改尚未保存'), findsOneWidget);
    expect(find.text('继续编辑'), findsOneWidget);
    expect(find.text('放弃修改'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '保存'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('网格线透明度仅在显示网格线时可调整', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    final showGridLines = find.text('显示网格线');
    await _ensureSettingsTargetVisible(tester, showGridLines);

    Slider opacitySlider() => tester.widget<Slider>(
      find.byWidgetPredicate(
        (widget) => widget is Slider && widget.value == 0.2,
      ),
    );

    expect(find.text('网格线透明度'), findsOneWidget);
    expect(opacitySlider().onChanged, isNotNull);

    await tester.tap(showGridLines);
    await tester.pumpAndSettle();

    expect(opacitySlider().onChanged, isNull);

    await _ensureSettingsTargetVisible(tester, showGridLines);
    await tester.tap(showGridLines);
    await tester.pumpAndSettle();

    expect(opacitySlider().onChanged, isNotNull);
  });

  testWidgets('布局重置需要二次确认并保留课表显示选项', (tester) async {
    SharedPreferences.setMockInitialValues({
      'account': 'test-user',
      'schedule_grid_cell_width': 72.0,
      'schedule_card_hide_location': true,
      'schedule_card_hide_teacher': true,
      'schedule_card_remove_campus_prefix': true,
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    expect(
      tester
          .widget<ScheduleLayoutPreview>(find.byType(ScheduleLayoutPreview))
          .settings
          .gridCellWidth,
      72,
    );

    await tester.tap(find.widgetWithText(TextButton, '重置'));
    await tester.pumpAndSettle();
    expect(find.text('重置布局与外观？'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ScheduleLayoutPreview>(find.byType(ScheduleLayoutPreview))
          .settings
          .gridCellWidth,
      72,
    );

    await tester.tap(find.widgetWithText(TextButton, '重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确认重置'));
    await tester.pumpAndSettle();

    expect(find.text('重置布局与外观？'), findsNothing);
    final settings = tester
        .widget<ScheduleLayoutPreview>(find.byType(ScheduleLayoutPreview))
        .settings;
    expect(
      settings.gridCellWidth,
      const ScheduleLayoutSettings().gridCellWidth,
    );
    expect(settings.hideLocation, isTrue);
    expect(settings.hideTeacher, isTrue);
    expect(settings.removeCampusPrefix, isTrue);
  });

  testWidgets('滑杆独立重置按钮直接恢复且不弹确认框', (tester) async {
    SharedPreferences.setMockInitialValues({
      'account': 'test-user',
      'schedule_grid_cell_width': 72.0,
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openLayoutSettings(tester);

    final resetWidth = find.byTooltip('重置网格宽度');
    expect(resetWidth, findsOneWidget);
    expect(find.byTooltip('重置网格高度'), findsNothing);

    await _ensureSettingsTargetVisible(tester, resetWidth);
    await tester.tap(resetWidth);
    await tester.pumpAndSettle();

    expect(find.text('重置布局与外观？'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byTooltip('重置网格宽度'), findsNothing);
    expect(
      tester
          .widget<ScheduleLayoutPreview>(find.byType(ScheduleLayoutPreview))
          .settings
          .gridCellWidth,
      const ScheduleLayoutSettings().gridCellWidth,
    );
  });

  testWidgets('已保存课表背景可直接取色，再次选择沿用已保存的色值', (tester) async {
    final image = File('lib/assets/Icon.png').absolute;
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundImagePathKey: image.path,
      ScheduleSettingsManager.analyzedBackgroundBrightnessKey: 'light',
    });
    final manager = ThemeManager();
    await manager.init();
    await tester.pumpWidget(
      const MaterialApp(
        home: AppSettingsPage(
          initialScope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final appearanceEntry = find.text('外观与启动');
    await tester.ensureVisible(appearanceEntry);
    await tester.tap(appearanceEntry);
    await tester.pumpAndSettle();

    final entry = find.widgetWithText(
      RadioListTile<ThemeColorSource>,
      '课表背景取色',
    );
    expect(
      tester.widget<RadioListTile<ThemeColorSource>>(entry).enabled,
      isTrue,
    );
    expect(manager.scheduleBackgroundColor, isNull);

    await tester.runAsync(() async {
      await tester.tap(entry);
      await tester.pump();
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .semanticsLabel,
        '正在提取主题色',
      );
      expect(manager.colorSource, ThemeColorSource.system);
      final timeout = Stopwatch()..start();
      while (!tester.widget<RadioListTile<ThemeColorSource>>(entry).enabled! &&
          timeout.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    expect(manager.colorSource, ThemeColorSource.scheduleBackground);
    final color = manager.scheduleBackgroundColor;
    expect(color, isNotNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('schedule_background_theme_color'), color!.toARGB32());

    await tester.tap(find.text('系统自动取色'));
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(manager.colorSource, ThemeColorSource.scheduleBackground);
    expect(manager.scheduleBackgroundColor, color);
    await manager.init();
    expect(manager.colorSource, ThemeColorSource.scheduleBackground);
    expect(manager.scheduleBackgroundColor, color);
  });

  testWidgets('未保存课表背景时取色选项禁用', (tester) async {
    await ThemeManager().init();
    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();

    final entry = find.widgetWithText(
      RadioListTile<ThemeColorSource>,
      '课表背景取色',
    );
    expect(
      tester.widget<RadioListTile<ThemeColorSource>>(entry).enabled,
      isFalse,
    );
    expect(find.text('请先在课表设置中保存背景图片'), findsOneWidget);
  });

  testWidgets('保存的课表背景读不到时保留当前主题且可以重试', (tester) async {
    final missingImage = File('test/missing_schedule_background.png').absolute;
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundImagePathKey: missingImage.path,
      ScheduleSettingsManager.analyzedBackgroundBrightnessKey: 'light',
      'theme_color_source': ThemeColorSource.custom.name,
      'custom_color': Colors.teal.toARGB32(),
    });
    final manager = ThemeManager();
    await manager.init();
    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();

    final entry = find.widgetWithText(
      RadioListTile<ThemeColorSource>,
      '课表背景取色',
    );
    final message = find.text('背景取色失败，请重试');
    await tester.runAsync(() async {
      await tester.tap(entry);
      final timeout = Stopwatch()..start();
      while (message.evaluate().isEmpty &&
          timeout.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();

    expect(message, findsOneWidget);
    expect(manager.colorSource, ThemeColorSource.custom);
    expect(manager.activeSeedColor.toARGB32(), Colors.teal.toARGB32());
    expect(
      tester.widget<RadioListTile<ThemeColorSource>>(entry).enabled,
      isTrue,
    );
  });

  testWidgets('长按手动选择颜色会解锁并应用 Wing', (tester) async {
    await ThemeManager().init();
    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('手动选择颜色'));
    await tester.pumpAndSettle();

    expect(find.text('Wing 已解锁 · #FF98A1'), findsOneWidget);
    expect(find.byTooltip('Wing · #FF98A1'), findsOneWidget);
    expect(ThemeManager().wingColorUnlocked, isTrue);
    expect(ThemeManager().customColor, ThemeManager.wingColor);
    expect(ThemeManager().colorSource, ThemeColorSource.custom);
  });

  testWidgets('预测性返回手势可在外观设置中关闭', (tester) async {
    await ThemeManager().init();
    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭预测性返回手势'));
    await tester.pumpAndSettle();

    expect(ThemeManager().predictiveBackDisabled, isTrue);
  });

  testWidgets('取消字体选择后恢复设置入口并保留默认字体', (tester) async {
    final manager = ThemeManager();
    await manager.init();
    const channel = MethodChannel('cqut/documents');
    final selection = Completer<Object?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'pickCustomFont');
      return selection.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();

    final entry = find.widgetWithText(ListTile, '自定义字体');
    await _ensureSettingsTargetVisible(tester, entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('恢复默认字体'), findsNothing);

    await tester.tap(find.text('选择字体文件'));
    await tester.pump();
    expect(tester.widget<ListTile>(entry).enabled, isFalse);

    selection.complete(null);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(entry).enabled, isTrue);
    expect(find.text('默认字体'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(manager.customFontName, isNull);
  });

  testWidgets('外观页可导入字体并恢复默认字体', (tester) async {
    const fileName = 'MaterialIcons-Regular.otf';
    const documentChannel = MethodChannel('cqut/documents');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final manager = ThemeManager();
    await manager.init();
    final supportDirectory = Directory.systemTemp.createTempSync('cqut-font-');
    addTearDown(() => supportDirectory.deleteSync(recursive: true));
    final fontData = (await tester.runAsync(
      () => rootBundle.load('fonts/$fileName'),
    ))!;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(documentChannel, (call) async {
      expect(call.method, 'pickCustomFont');
      return {'fileName': fileName, 'bytes': Uint8List.sublistView(fontData)};
    });
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      expect(call.method, 'getApplicationSupportDirectory');
      return supportDirectory.path;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(documentChannel, null);
      messenger.setMockMethodCallHandler(pathChannel, null);
    });

    await tester.pumpWidget(
      const MaterialApp(home: AppearanceStartupSettingsPage()),
    );
    await tester.pumpAndSettle();
    final entry = find.widgetWithText(ListTile, '自定义字体');
    await _ensureSettingsTargetVisible(tester, entry);

    Future<void> selectAction(String title) async {
      await tester.tap(entry);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text(title));
        await tester.pump();
        final timeout = Stopwatch()..start();
        while (!tester.widget<ListTile>(entry).enabled &&
            timeout.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(tester.widget<ListTile>(entry).enabled, isTrue);
      await tester.pumpAndSettle();
    }

    await selectAction('选择字体文件');
    expect(find.text(fileName), findsOneWidget);
    expect(manager.customFontFamily, isNotNull);

    await selectAction('恢复默认字体');
    expect(find.text('默认字体'), findsOneWidget);
    expect(manager.customFontFamily, isNull);
  });
}

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/model/class_schedule_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/widgets/schedule_app_bar.dart';
import 'package:cqut_helper/pages/Settings/schedule_courses_settings_page.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('普通字号周次在学期上方紧凑排列且自定义背景透过顶部', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['2'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              transparentBackground: true,
              onRefresh: () {},
              onSettings: () {},
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
            body: const Text('课程网格'),
          ),
        ),
      ),
    );
    final bar = tester.widget<ScheduleAppBar>(find.byType(ScheduleAppBar));
    expect(bar.preferredSize.height, lessThan(112));
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.toolbarHeight, bar.preferredSize.height);
    expect(appBar.backgroundColor, Colors.transparent);
    expect(
      tester.getRect(find.text('第2周')).bottom,
      lessThan(tester.getRect(find.text('2026-2027-1学期')).top),
    );
    for (final label in ['第2周', '2026-2027-1学期']) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byType(TextButton),
      );
      expect(tester.getSize(button).height, greaterThanOrEqualTo(32));
      expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字下周次和学期入口保留48高触控区域', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var weekOpened = false;
    var termOpened = false;

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2), boldText: true),
          child: child!,
        ),
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['1'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              onRefresh: () {},
              onSettings: () {},
              onWeekPicker: () => weekOpened = true,
              onTermPicker: () => termOpened = true,
            ),
          ),
        ),
      ),
    );

    final weekButton = find.ancestor(
      of: find.text('第1周'),
      matching: find.byType(TextButton),
    );
    final termButton = find.ancestor(
      of: find.text('2026-2027-1学期'),
      matching: find.byType(TextButton),
    );
    expect(tester.getSize(weekButton).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(termButton).height, greaterThanOrEqualTo(48));
    final bar = tester.widget<ScheduleAppBar>(find.byType(ScheduleAppBar));
    expect(
      tester.widget<AppBar>(find.byType(AppBar)).toolbarHeight,
      bar.preferredSize.height,
    );
    expect(
      tester.getRect(termButton).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
    );
    expect(find.byTooltip('2026-2027-1学期'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('第1周'));
    await tester.tap(find.text('2026-2027-1学期'));
    expect(weekOpened, isTrue);
    expect(termOpened, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320宽普通字号顶部比旧112高度更紧凑且按钮位于实际边界内', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['2'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              onRefresh: () {},
              onSettings: () {},
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
          ),
        ),
      ),
    );
    final bounds = tester.getRect(find.byType(AppBar));
    expect(bounds.height, lessThan(112));
    for (final label in ['第2周', '2026-2027-1学期']) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byType(TextButton),
      );
      final rect = tester.getRect(button);
      expect(rect.height, greaterThanOrEqualTo(32));
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.left, greaterThanOrEqualTo(bounds.left));
      expect(rect.right, lessThanOrEqualTo(bounds.right));
      expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新按钮下不展示最后更新时间', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['1', '2', '3'],
              currentWeekIndex: 1,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              refreshStatusText: '今天 23:12更新',
              onRefresh: () {},
              onSettings: () {},
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('第2周'), findsOneWidget);
    expect(find.text('2026-2027-1学期'), findsOneWidget);
    expect(find.text('23:12'), findsNothing);
    expect(find.byTooltip('最后更新：今天 23:12更新'), findsOneWidget);
    expect(find.textContaining('2026-2027-1学期 ·'), findsNothing);
  });

  testWidgets('刷新按钮使用无底色普通变体并保留加载与禁用状态', (tester) async {
    var refreshCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['1'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              refreshStatusText: '今天 23:12更新',
              onRefresh: () => refreshCount++,
              onSettings: () {},
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
          ),
        ),
      ),
    );

    final refreshTooltip = find.byTooltip('最后更新：今天 23:12更新');
    final refreshFinder = find
        .ancestor(of: refreshTooltip, matching: find.byType(IconButton))
        .first;
    expect(tester.getSize(refreshFinder).width, greaterThanOrEqualTo(48));
    await tester.tap(refreshTooltip);
    expect(refreshCount, 1);

    await tester.pumpWidget(
      MaterialApp(
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: true,
              weekList: const ['1'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              onRefresh: () => refreshCount++,
              onSettings: () {},
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
          ),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final disabledRefresh = find
        .ancestor(of: find.byTooltip('刷新课表'), matching: find.byType(IconButton))
        .first;
    expect(tester.widget<IconButton>(disabledRefresh).onPressed, isNull);
    await tester.tap(find.byTooltip('刷新课表'), warnIfMissed: false);
    expect(refreshCount, 1);
  });

  testWidgets('窄屏更多网格与完整课表设置共享正向显示选项', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'schedule_card_hide_teacher': true,
    });
    const scope = SettingsScheduleScope(userId: '', yearTerm: '');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5), boldText: true),
          child: child!,
        ),
        home: LayoutBuilder(
          builder: (context, constraints) => Scaffold(
            appBar: ScheduleAppBar(
              context: context,
              availableWidth: constraints.maxWidth,
              loading: false,
              weekList: const ['1'],
              currentWeekIndex: 0,
              currentScheduleData: ScheduleData(yearTerm: '2026-2027-1'),
              onRefresh: () {},
              onSettings: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) =>
                      const ScheduleCoursesSettingsPage(scope: scope),
                ),
              ),
              onWeekPicker: () {},
              onTermPicker: () {},
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('更多课表操作'));
    await tester.pumpAndSettle();
    expect(find.text('更多'), findsOneWidget);
    expect(find.text('全局课前提醒'), findsOneWidget);
    expect(find.text('添加自定义课程'), findsOneWidget);
    expect(find.text('导出 ICS'), findsOneWidget);
    expect(find.text('课表设置'), findsOneWidget);
    final weekend = find.text('周末');
    final time = find.text('节次时间');
    final location = find.text('上课地点');
    final teacher = find.text('授课老师');
    Finder tile(Finder text) => find
        .ancestor(
          of: text,
          matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.button == true,
          ),
        )
        .first;
    final weekendOrigin = tester.getTopLeft(tile(weekend));
    final timeOrigin = tester.getTopLeft(tile(time));
    final locationOrigin = tester.getTopLeft(tile(location));
    final teacherOrigin = tester.getTopLeft(tile(teacher));
    expect(weekendOrigin.dy, timeOrigin.dy);
    expect(locationOrigin.dy, teacherOrigin.dy);
    expect(weekendOrigin.dy, lessThan(locationOrigin.dy));
    expect(weekendOrigin.dx, lessThan(timeOrigin.dx));
    expect(locationOrigin.dx, lessThan(teacherOrigin.dx));
    for (final title in [time, location, teacher]) {
      expect(tester.getSize(title).height, tester.getSize(weekend).height);
    }
    final addAction = find.widgetWithText(TextButton, '添加自定义课程');
    final exportAction = find.widgetWithText(TextButton, '导出 ICS');
    expect(tester.getCenter(addAction).dx, tester.getCenter(exportAction).dx);
    expect(
      tester.getCenter(addAction).dy,
      lessThan(tester.getCenter(exportAction).dy),
    );
    expect(tester.takeException(), isNull);

    bool selected(Finder text) =>
        tester.widget<Semantics>(tile(text)).properties.toggled!;
    expect(find.text('自动'), findsOneWidget);
    await tester.tap(weekend);
    await tester.pumpAndSettle();
    await tester.tap(find.text('始终显示'));
    await tester.pumpAndSettle();
    expect(find.text('始终显示'), findsOneWidget);
    expect(selected(time), isTrue);
    expect(selected(location), isTrue);
    expect(selected(teacher), isFalse);

    await tester.tap(teacher);
    await tester.tap(location);
    await tester.pumpAndSettle();
    expect(selected(teacher), isTrue);
    expect(selected(location), isFalse);

    await tester.tap(find.text('课表设置'));
    await tester.pumpAndSettle();
    final teacherSwitch = find.widgetWithText(SwitchListTile, '授课老师');
    final locationSwitch = find.widgetWithText(SwitchListTile, '上课地点');
    expect(tester.widget<SwitchListTile>(teacherSwitch).value, isTrue);
    expect(tester.widget<SwitchListTile>(locationSwitch).value, isFalse);
    expect(find.text('始终显示'), findsOneWidget);
    await tester.ensureVisible(weekend);
    await tester.tap(weekend);
    await tester.pumpAndSettle();
    await tester.tap(find.text('始终隐藏'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(teacherSwitch);
    await tester.tap(teacherSwitch);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多课表操作'));
    await tester.pumpAndSettle();
    expect(selected(teacher), isFalse);
    expect(selected(location), isFalse);
    expect(find.text('始终隐藏'), findsOneWidget);
    final manager = ScheduleSettingsManager();
    await manager.loadDisplayOptions();
    expect(
      manager.displayOptionEnabled(ScheduleDisplayOption.teacher),
      isFalse,
    );
    expect(
      manager.displayOptionEnabled(ScheduleDisplayOption.location),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });
}

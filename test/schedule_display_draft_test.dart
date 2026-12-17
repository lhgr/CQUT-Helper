import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/pages/Settings/schedule_courses_settings_page.dart';
import 'package:cqut_helper/pages/Settings/settings_schedule_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Uses the test store shipped with shared_preferences.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _DisplayPreferenceStore extends InMemorySharedPreferencesStore {
  _DisplayPreferenceStore() : super.withData({});

  String? failNextKey;
  Object? failOnlyValue;
  final successfulWrites = <String, int>{};

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == failNextKey &&
        (failOnlyValue == null || failOnlyValue == value)) {
      failNextKey = null;
      return false;
    }
    successfulWrites.update(key, (count) => count + 1, ifAbsent: () => 1);
    return super.setValue(type, key, value);
  }
}

void main() {
  const weekendKey = 'flutter.${ScheduleSettingsManager.weekendModeKey}';
  const gridLinesKey = 'flutter.schedule_show_grid_lines';
  late _DisplayPreferenceStore store;

  setUp(() {
    store = _DisplayPreferenceStore();
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
  });

  tearDown(() => SharedPreferences.setMockInitialValues({}));

  test(
    'a failed latest weekend write restores the last successful shared mode',
    () async {
      final quick = ScheduleSettingsManager();
      final settings = ScheduleSettingsManager();
      await quick.loadDisplayOptions();
      await settings.loadDisplayOptions();
      expect(quick.weekendMode, ScheduleWeekendMode.automatic);

      store.failNextKey = weekendKey;
      store.failOnlyValue = ScheduleWeekendMode.alwaysHide.name;
      final first = quick.setWeekendMode(ScheduleWeekendMode.alwaysShow);
      expect(settings.weekendMode, ScheduleWeekendMode.alwaysShow);
      final second = settings.setWeekendMode(ScheduleWeekendMode.alwaysHide);
      expect(quick.weekendMode, ScheduleWeekendMode.alwaysHide);
      await first;
      await expectLater(second, throwsStateError);

      expect(quick.weekendMode, ScheduleWeekendMode.alwaysShow);
      final reopened = ScheduleSettingsManager();
      await reopened.load();
      expect(reopened.weekendMode, ScheduleWeekendMode.alwaysShow);
      await reopened.setWeekendMode(ScheduleWeekendMode.alwaysHide);
      expect(quick.weekendMode, ScheduleWeekendMode.alwaysHide);
      expect(settings.weekendMode, ScheduleWeekendMode.alwaysHide);
    },
  );

  Future<Finder> openLayout(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ScheduleCoursesSettingsPage(
          scope: SettingsScheduleScope(userId: '', yearTerm: ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('schedule-layout-settings-entry'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final gridLines = find.widgetWithText(SwitchListTile, '显示网格线');
    await tester.ensureVisible(gridLines);
    await tester.pumpAndSettle();
    return gridLines;
  }

  testWidgets('reverting a layout option allows back without asking', (
    tester,
  ) async {
    final gridLines = await openLayout(tester);
    await tester.tap(gridLines);
    await tester.pumpAndSettle();
    await tester.ensureVisible(gridLines);
    await tester.pumpAndSettle();
    await tester.tap(gridLines);
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('修改尚未保存'), findsNothing);
    expect(find.text('课表设置'), findsOneWidget);
    expect((await store.getAll())[gridLinesKey], isNull);
  });

  testWidgets('failed layout write keeps the draft, retry saves and closes', (
    tester,
  ) async {
    final gridLines = await openLayout(tester);
    await tester.tap(gridLines);
    await tester.pump();

    store.failNextKey = gridLinesKey;
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '保存'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('布局与外观保存失败，请重试'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(gridLines).value, isFalse);
    expect((await store.getAll())[gridLinesKey], isNull);
    expect((await store.getAll())['flutter.schedule_grid_cell_width'], isNull);

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('课表设置'), findsOneWidget);
    expect(find.text('布局与外观已保存'), findsOneWidget);
    expect((await store.getAll())[gridLinesKey], isFalse);
    expect(store.successfulWrites[gridLinesKey], 1);
  });
}

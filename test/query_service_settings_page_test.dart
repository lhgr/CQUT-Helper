import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/pages/Settings/query_service_settings_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _exams = '考试查询';
const _notices = '调课通知增强';

Future<void> _pumpPage(WidgetTester tester, {double textScale = 1}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: const QueryServiceSettingsPage(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapText(WidgetTester tester, String text) async {
  final target = find.text(text);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

bool _isOn(WidgetTester tester, String feature) => tester
    .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, feature))
    .value;

void main() {
  testWidgets('已启用功能升级后仍开启，页面不展示服务端配置或授权流程', (tester) async {
    tester.view.physicalSize = const Size(320, 530);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.examQueryEnabledKey: true,
      ScheduleSettingsManager.backgroundPollingEnabledKey: true,
    });
    await _pumpPage(tester, textScale: 2);
    expect(find.text('教务查询'), findsOneWidget);
    expect(_isOn(tester, _exams), isTrue);
    expect(_isOn(tester, _notices), isTrue);
    expect(find.text('撤回同意'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('两个查询开关互相独立持久化', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpPage(tester);

    await _tapText(tester, _exams);
    expect(_isOn(tester, _exams), isTrue);
    expect(_isOn(tester, _notices), isFalse);

    await _tapText(tester, _notices);
    expect(_isOn(tester, _exams), isTrue);
    expect(_isOn(tester, _notices), isTrue);

    await _tapText(tester, _exams);
    expect(_isOn(tester, _exams), isFalse);
    expect(_isOn(tester, _notices), isTrue);
    final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.canQueryExams, isFalse);
    expect(settings.canQueryNotices, isTrue);
    expect(tester.takeException(), isNull);
  });
}

import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/pages/Settings/query_service_settings_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _defaultUrl = ScheduleSettingsManager.officialNoticeApiBaseUrl;
const _exams = '考试安排';
const _notices = '调课通知增强';
const _privacyTitle = '教务查询服务隐私说明';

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

Future<void> _readToEnd(WidgetTester tester) async {
  final scroll = find
      .descendant(
        of: find.byType(ListView).first,
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(find.text('确认同意'), 180, scrollable: scroll);
  await tester.drag(find.byType(ListView).first, const Offset(0, -140));
  await tester.pumpAndSettle();
}

Future<void> _acceptPrivacy(WidgetTester tester) async {
  await _readToEnd(tester);
  await tester.tap(find.byType(CheckboxListTile));
  await tester.pumpAndSettle();
  await _tapText(tester, '确认同意');
}

bool _isOn(WidgetTester tester, String feature) => tester
    .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, feature))
    .value;

Future<void> _editCustomAddress(
  WidgetTester tester, {
  required String currentAddressLabel,
  required String draft,
}) async {
  await _tapText(tester, currentAddressLabel);
  await _tapText(tester, '自定义服务');
  await tester.enterText(find.byType(TextField), draft);
  await _tapText(tester, '保存地址');
}

void main() {
  testWidgets('小屏大字体下拒绝后保持关闭，读到末尾并勾选才能开启', (tester) async {
    tester.view.physicalSize = const Size(320, 530);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.examQueryEnabledKey: true,
      ScheduleSettingsManager.backgroundPollingEnabledKey: true,
      ScheduleSettingsManager.noticePrivacyConsentVersionKey:
          ScheduleSettingsManager.currentNoticePrivacyConsentVersion - 1,
    });
    await _pumpPage(tester, textScale: 2);
    expect(_isOn(tester, _exams), isFalse);
    expect(_isOn(tester, _notices), isFalse);

    await _tapText(tester, _exams);
    expect(find.text(_privacyTitle), findsOneWidget);
    expect(find.text(_defaultUrl), findsOneWidget);
    expect(find.byType(CheckboxListTile).hitTestable(), findsNothing);
    await _readToEnd(tester);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认同意'))
          .onPressed,
      isNull,
    );
    expect(
      (await ScheduleSettingsManager.loadQueryServiceSettings()).consented,
      isFalse,
    );
    await _tapText(tester, '取消');
    expect(_isOn(tester, _exams), isFalse);

    await _tapText(tester, _exams);
    await _acceptPrivacy(tester);
    final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.consented, isTrue);
    expect(settings.canQueryExams, isTrue);
    expect(settings.canQueryNotices, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('两项独立开关，撤回会关闭两项并在重新开启时要求同意', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpPage(tester);
    await _tapText(tester, _exams);
    await _acceptPrivacy(tester);
    expect(_isOn(tester, _exams), isTrue);
    expect(_isOn(tester, _notices), isFalse);
    expect(find.text('检查调课服务可用性'), findsNothing);

    await _tapText(tester, _notices);
    expect(find.text(_privacyTitle), findsNothing);
    expect(_isOn(tester, _notices), isTrue);
    expect(find.text('检查调课服务可用性'), findsOneWidget);

    await _tapText(tester, _exams);
    expect(_isOn(tester, _exams), isFalse);
    expect(_isOn(tester, _notices), isTrue);
    expect(
      (await ScheduleSettingsManager.loadQueryServiceSettings()).consented,
      isTrue,
    );

    await _tapText(tester, _exams);
    await _tapText(tester, '撤回同意');
    final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.consented, isFalse);
    expect(settings.canQueryNotices, isFalse);
    expect(settings.canQueryExams, isFalse);
    expect(find.text('检查调课服务可用性'), findsNothing);
    await _tapText(tester, _notices);
    expect(find.text(_privacyTitle), findsOneWidget);
  });

  testWidgets('未同意可保存地址，查看隐私说明不会授予同意', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpPage(tester);
    await _editCustomAddress(
      tester,
      currentAddressLabel: '默认服务地址',
      draft: 'https://query.example/',
    );
    expect(find.text('https://query.example'), findsOneWidget);
    expect(find.text(_privacyTitle), findsNothing);

    await _tapText(tester, '查看隐私说明');
    expect(find.text(_privacyTitle), findsOneWidget);
    expect(find.text('https://query.example'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.baseUrl, 'https://query.example');
    expect(settings.consented, isFalse);
    expect(settings.canQueryNotices, isFalse);
    expect(settings.canQueryExams, isFalse);
  });

  testWidgets('已同意后更换默认或自定义服务都需同意新的接收方', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpPage(tester);
    await _tapText(tester, _exams);
    await _acceptPrivacy(tester);
    await _editCustomAddress(
      tester,
      currentAddressLabel: '默认服务地址',
      draft: 'https://query.example/',
    );
    expect(find.text(_privacyTitle), findsOneWidget);
    expect(find.text('https://query.example'), findsOneWidget);
    expect(
      (await ScheduleSettingsManager.loadQueryServiceSettings()).baseUrl,
      _defaultUrl,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(_isOn(tester, _exams), isTrue);
    expect(
      (await ScheduleSettingsManager.loadQueryServiceSettings()).baseUrl,
      _defaultUrl,
    );

    await _editCustomAddress(
      tester,
      currentAddressLabel: '默认服务地址',
      draft: 'https://query.example/',
    );
    await _acceptPrivacy(tester);
    var settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.baseUrl, 'https://query.example');
    expect(settings.canQueryExams, isTrue);
    expect(settings.canQueryNotices, isFalse);

    await _tapText(tester, '自定义服务地址');
    await _tapText(tester, '默认服务');
    await _tapText(tester, '保存地址');
    expect(find.text(_privacyTitle), findsOneWidget);
    expect(find.text(_defaultUrl), findsOneWidget);
    await _acceptPrivacy(tester);
    settings = await ScheduleSettingsManager.loadQueryServiceSettings();
    expect(settings.baseUrl, _defaultUrl);
    expect(settings.canQueryExams, isTrue);
    expect(settings.canQueryNotices, isFalse);
  });

  testWidgets('空地址、非 HTTPS 地址和含路径地址无法保存', (tester) async {
    SharedPreferences.setMockInitialValues({
      'schedule_notice_api_base_url': 'https://saved.example/',
    });
    await _pumpPage(tester);
    await _tapText(tester, '自定义服务地址');
    for (final value in [
      '',
      'http://insecure.example',
      'https://path.example/api',
    ]) {
      await tester.enterText(find.byType(TextField), value);
      await _tapText(tester, '保存地址');
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.errorText,
        isNotNull,
      );
      expect(
        (await ScheduleSettingsManager.loadQueryServiceSettings()).baseUrl,
        'https://saved.example',
      );
    }
  });
}

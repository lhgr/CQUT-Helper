import 'package:cqut_helper/pages/Academic/academic_services_page.dart';
import 'package:cqut_helper/pages/Mine/mine_menu_section.dart';
import 'package:cqut_helper/pages/Academic/grades_page.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('我的通过教务服务进入成绩查询', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ListView(children: const [MineMenuSection()])),
      ),
    );
    expect(find.text('教务服务'), findsOneWidget);
    expect(find.text('消息中心'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('考试安排'), findsNothing);

    await tester.tap(find.text('教务服务'));
    await tester.pumpAndSettle();
    expect(find.byType(AcademicServicesPage), findsOneWidget);
    expect(find.text('教务服务'), findsOneWidget);
    for (final title in ['考试安排', '成绩查询', '空闲教室', '课程预选', '学业情况']) {
      expect(find.text(title).hitTestable(), findsOneWidget);
    }

    await tester.tap(find.text('成绩查询').last);
    await tester.pumpAndSettle();
    expect(find.byType(GradesPage), findsOneWidget);
    expect(find.text('成绩查询'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏暗色大字号下教务服务列表可滚动访问', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(
          ColorScheme.fromSeed(
            seedColor: const Color(0xff4c7192),
            brightness: Brightness.dark,
          ),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.8)),
          child: child!,
        ),
        home: const Scaffold(body: MineMenuSection()),
      ),
    );

    await tester.tap(find.text('教务服务'));
    await tester.pumpAndSettle();
    expect(find.byType(AcademicServicesPage), findsOneWidget);
    for (final title in ['考试安排', '成绩查询', '空闲教室', '课程预选', '学业情况']) {
      final entry = find.text(title);
      await tester.ensureVisible(entry);
      expect(entry, findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}

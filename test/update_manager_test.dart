import 'dart:async';

import 'package:cqut_helper/api/update/update_api.dart';
import 'package:cqut_helper/manager/update_manager.dart';
import 'package:cqut_helper/model/update_model.dart';
import 'package:cqut_helper/pages/Settings/about_settings_page.dart';
import 'package:cqut_helper/widgets/release_notes_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

UpdateFetchResult _result({Object? failure}) => UpdateFetchResult(
  info: UpdateModel(
    tagName: 'v2.0.0',
    downloadUrl: 'https://example.com/app.apk',
    htmlUrl: 'https://example.com/release',
  ),
  fromCache: failure != null,
  validatedAt: DateTime(2026, 11, 5, 10, 30),
  failure: failure,
);

void main() {
  late BuildContext pageContext;

  Future<void> openPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            pageContext = context;
            return const Scaffold(body: Text('检查入口'));
          },
        ),
      ),
    );
  }

  UpdateManager managerFor(UpdateFetchResult result, {String? changelog}) =>
      UpdateManager.forTesting(
        fetchLatest: ({bool forceRefresh = false}) async => result,
        currentVersion: () async => '1.0.0',
        fetchChangelog: (_, {required bool cacheOnly}) async => changelog,
      );

  testWidgets('关于页手动强制刷新，结果弹窗打开时停止转圈', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'CQUT Helper',
      packageName: 'top.dawndrizzle.cqut',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    final requests = <bool>[];
    final result = _result();
    final pending = Completer<UpdateFetchResult>();
    final manager = UpdateManager.forTesting(
      fetchLatest: ({bool forceRefresh = false}) {
        requests.add(forceRefresh);
        return pending.future;
      },
      currentVersion: () async => '1.0.0',
    );
    await tester.pumpWidget(
      MaterialApp(home: AboutSettingsPage(updateManager: manager)),
    );
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(requests, [true]);
    expect(find.text('检查中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    pending.complete(result);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('发现新版本 v2.0.0'), findsOneWidget);
    expect(find.text('暂无更新说明'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    final aboutContext = tester.element(find.byType(AboutSettingsPage));
    expect(await manager.showFetchedUpdate(aboutContext, result), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 v2.0.0'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    expect(requests, [true, true]);
  });

  testWidgets('刷新失败自动静默，手动缓存明确说明获取时间与刷新失败', (tester) async {
    await openPage(tester);
    final result = _result(failure: StateError('offline'));
    final requests = <(String, bool)>[];
    final manager = UpdateManager.forTesting(
      fetchLatest: ({bool forceRefresh = false}) async => result,
      currentVersion: () async => '1.0.0',
      fetchChangelog: (tag, {required bool cacheOnly}) async {
        requests.add((tag, cacheOnly));
        return '已缓存的专用日志';
      },
    );
    await manager.showFetchedUpdate(pageContext, result);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(requests, isEmpty);
    final showing = manager.showFetchedUpdate(
      pageContext,
      result,
      manual: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('上次获取的版本信息 v2.0.0'), findsOneWidget);
    expect(find.textContaining('本次刷新失败'), findsOneWidget);
    expect(find.text('上次获取时间 2026-11-05 10:30'), findsOneWidget);
    expect(find.textContaining('最新版本'), findsNothing);
    expect(requests, [('v2.0.0', true)]);
    expect(
      tester
          .widget<ReleaseNotesMarkdown>(find.byType(ReleaseNotesMarkdown))
          .data,
      '已缓存的专用日志',
    );
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    await showing;
  });

  testWidgets('手动失败没有缓存时显示失败提示', (tester) async {
    await openPage(tester);
    const result = UpdateFetchResult(
      info: null,
      fromCache: false,
      failure: 'offline',
    );
    await managerFor(result)
        .showFetchedUpdate(pageContext, result, manual: true);
    await tester.pump();
    expect(find.text('检查更新失败，请稍后重试'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('读取当前版本期间路由被覆盖则延后且不消耗去重记录', (tester) async {
    await openPage(tester);
    final version = Completer<String>();
    final result = _result();
    final changelog = Completer<String?>();
    final requests = <(String, bool)>[];
    final manager = UpdateManager.forTesting(
      fetchLatest: ({bool forceRefresh = false}) async => result,
      currentVersion: () => version.future,
      fetchChangelog: (tag, {required bool cacheOnly}) {
        requests.add((tag, cacheOnly));
        return changelog.future;
      },
    );
    final showing = manager.showFetchedUpdate(pageContext, result);
    unawaited(
      Navigator.of(pageContext).push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面'))),
      ),
    );
    await tester.pumpAndSettle();
    version.complete('1.0.0');
    await tester.pumpAndSettle();
    expect(await showing, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
    expect(requests, isEmpty);
    Navigator.of(pageContext).pop();
    await tester.pumpAndSettle();
    final retry = manager.showFetchedUpdate(pageContext, result);
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 v2.0.0'), findsOneWidget);
    expect(requests, [('v2.0.0', false)]);
    final notes = find.byType(ReleaseNotesMarkdown);
    expect(find.text('正在获取更新日志…'), findsOneWidget);
    expect(notes, findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '立即更新'))
          .onPressed,
      isNotNull,
    );
    changelog.complete('仓库文件正文');
    await tester.pumpAndSettle();
    expect(tester.widget<ReleaseNotesMarkdown>(notes).data, '仓库文件正文');
    expect(find.text('正在获取更新日志…'), findsNothing);
    expect(requests, [('v2.0.0', false)]);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    expect(await retry, isTrue);
  });

  testWidgets('自动检测已是最新版本不获取日志，手动检测缺少日志时正常显示版本', (tester) async {
    await openPage(tester);
    final result = _result();
    final changelog = Completer<String?>();
    final tags = <String>[];
    final manager = UpdateManager.forTesting(
      fetchLatest: ({bool forceRefresh = false}) async => result,
      currentVersion: () async => '2.0.0',
      fetchChangelog: (tag, {required bool cacheOnly}) {
        tags.add(tag);
        return changelog.future;
      },
    );
    expect(await manager.showFetchedUpdate(pageContext, result), isTrue);
    expect(tags, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);

    final showing = manager.showFetchedUpdate(
      pageContext,
      result,
      manual: true,
    );
    await tester.pumpAndSettle();
    expect(tags, ['v2.0.0']);
    expect(find.text('当前已是最新版本 v2.0.0'), findsOneWidget);
    expect(find.text('正在获取更新日志…'), findsOneWidget);
    expect(find.text('立即更新'), findsNothing);
    changelog.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('暂无更新说明'), findsOneWidget);
    expect(find.byType(ReleaseNotesMarkdown), findsNothing);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(await showing, isTrue);
  });

  testWidgets('日志加载时重复触发关闭只关闭更新弹窗', (tester) async {
    await openPage(tester);
    final result = _result();
    final changelog = Completer<String?>();
    final manager = UpdateManager.forTesting(
      fetchLatest: ({bool forceRefresh = false}) async => result,
      currentVersion: () async => '1.0.0',
      fetchChangelog: (_, {required bool cacheOnly}) => changelog.future,
    );
    final showing = manager.showFetchedUpdate(pageContext, result);
    await tester.pumpAndSettle();
    final dismiss = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '稍后'),
    );
    dismiss.onPressed!();
    dismiss.onPressed!();
    await tester.pumpAndSettle();
    await showing;
    changelog.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text('检查入口'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长日志小屏大字号保留固定操作按钮', (tester) async {
    tester.view.physicalSize = const Size(360, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) {
            pageContext = context;
            return const Scaffold(body: Text('检查入口'));
          },
        ),
      ),
    );
    final result = _result();
    final manager = managerFor(
      result,
      changelog: List.filled(60, '更新内容说明。').join('\n\n'),
    );
    final showing = manager.showFetchedUpdate(pageContext, result);
    await tester.pumpAndSettle();
    expect(
      tester.widget<AlertDialog>(find.byType(AlertDialog)).scrollable,
      isTrue,
    );
    expect(tester.getRect(find.text('稍后')).bottom, lessThan(520));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    await showing;
  });
}

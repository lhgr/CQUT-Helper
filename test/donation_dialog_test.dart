import 'dart:io';

import 'package:cqut_helper/widgets/donation_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const donation = MethodChannel('cqut/donation');
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const disabledKey = 'donation_reminder_disabled';

  late List<MethodCall> saves;
  late List<String> launches;
  late List<String> nativeAlipayLaunches;
  late List<MethodCall> nativeWeChatLaunches;
  late Set<String> rejectedSchemes;
  late bool canSave;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    saves = [];
    launches = [];
    nativeAlipayLaunches = [];
    nativeWeChatLaunches = [];
    rejectedSchemes = {};
    canSave = true;
    final alipayBytes = File('lib/assets/AliPay.jpg').readAsBytesSync();
    final weChatBytes = File('lib/assets/WeChat.png').readAsBytesSync();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'flutter/assets',
      (message) async => ByteData.sublistView(
        const StringCodec().decodeMessage(message) == 'lib/assets/AliPay.jpg'
            ? alipayBytes
            : weChatBytes,
      ),
    );
    messenger.setMockMethodCallHandler(donation, (call) async {
      if (call.method == 'openAlipay') {
        final url = (call.arguments as Map)['url'] as String;
        nativeAlipayLaunches.add(url);
        return !rejectedSchemes.contains(Uri.parse(url).scheme);
      }
      if (call.method == 'openWeChatScanner') {
        nativeWeChatLaunches.add(call);
        return !rejectedSchemes.contains('weixin');
      }
      saves.add(call);
      if (!canSave) throw PlatformException(code: 'permission_denied');
      return true;
    });
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == 'launch') {
        final url = (call.arguments as Map)['url'] as String;
        launches.add(url);
        return !rejectedSchemes.contains(Uri.parse(url).scheme);
      }
      return true;
    });
    addTearDown(() {
      messenger.setMockMessageHandler('flutter/assets', null);
      messenger.setMockMethodCallHandler(donation, null);
      messenger.setMockMethodCallHandler(launcher, null);
    });
  });

  Future<void> openDialog(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDonationDialog(context),
              child: const Text('打开赞赏'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开赞赏'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    '支付宝优先打开扫码收款链接',
    (tester) async {
      await openDialog(tester);
      await tester.tap(find.text('支付宝'));
      await tester.pumpAndSettle();
      expect(saves, isEmpty);
      final isAndroid = defaultTargetPlatform == TargetPlatform.android;
      final url = Uri.parse(
        isAndroid ? nativeAlipayLaunches.single : launches.single,
      );
      expect(isAndroid ? launches : nativeAlipayLaunches, isEmpty);
      expect(url.scheme, 'alipayqr');
      expect(url.queryParameters['saId'], '10000007');
      expect(
        url.queryParameters['qrcode'],
        'https://qr.alipay.com/fkx17340ieeg6jozroyjpbe',
      );
      expect(
        (await SharedPreferences.getInstance()).getBool(disabledKey),
        true,
      );
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('长按支付宝查看收款码并可保存到相册', (tester) async {
    await openDialog(tester);
    await tester.longPress(find.text('支付宝'));
    await tester.pumpAndSettle();
    expect(find.text('支付宝收款码'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(saves, isEmpty);
    expect(nativeAlipayLaunches, isEmpty);
    await tester.tap(find.text('保存到相册'));
    await tester.pumpAndSettle();
    expect(saves.single.method, 'saveImage');
    expect(saves.single.arguments['fileName'], 'AliPay.jpg');
    expect(
      saves.single.arguments['bytes'],
      File('lib/assets/AliPay.jpg').readAsBytesSync(),
    );
    expect(launches, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    expect(
      nativeAlipayLaunches.single,
      'alipays://platformapi/startapp?appId=10000007',
    );
  });

  testWidgets('支付宝扫码链接失败后尝试在支付宝内打开收款链接', (tester) async {
    rejectedSchemes.add('alipayqr');
    await openDialog(tester);
    await tester.tap(find.text('支付宝'));
    await tester.pumpAndSettle();
    expect(nativeAlipayLaunches, hasLength(2));
    final url = Uri.parse(nativeAlipayLaunches.last);
    expect(url.scheme, 'alipays');
    expect(url.queryParameters['appId'], '20000067');
    expect(
      url.queryParameters['url'],
      'https://qr.alipay.com/fkx17340ieeg6jozroyjpbe',
    );
    expect(saves, isEmpty);
    expect(find.text('支付宝收款码'), findsNothing);
  });

  testWidgets('支付宝两种链接都失败时展示收款码，关闭不保存', (tester) async {
    rejectedSchemes.addAll(['alipayqr', 'alipays']);
    await openDialog(tester);
    await tester.tap(find.text('支付宝'));
    await tester.pumpAndSettle();
    expect(nativeAlipayLaunches, hasLength(2));
    expect(find.text('支付宝收款码'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(saves, isEmpty);
    expect(find.text('支付宝收款码'), findsNothing);
  });

  testWidgets(
    '微信保存后提示并尝试跳转',
    (tester) async {
      await openDialog(tester);
      await tester.tap(find.text('微信'));
      await tester.pumpAndSettle();
      expect(saves.single.arguments, {
        'fileName': 'WeChat.png',
        'bytes': File('lib/assets/WeChat.png').readAsBytesSync(),
      });
      expect(find.text('赞赏码已保存，请从微信扫一扫的相册中选择'), findsOneWidget);
      expect(launches, isEmpty);
      expect(nativeWeChatLaunches, isEmpty);
      expect(
        (await SharedPreferences.getInstance()).getBool(disabledKey),
        true,
      );
      await tester.pump(const Duration(seconds: 2));
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(nativeWeChatLaunches.single.arguments, isNull);
        expect(launches, isEmpty);
      } else {
        expect(nativeWeChatLaunches, isEmpty);
        expect(launches.single, 'weixin://dl/scan');
      }
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('微信保存失败时预览赞赏码并可重试', (tester) async {
    canSave = false;
    await openDialog(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    expect(find.text('请在系统设置中允许访问相册，再保存赞赏码。'), findsOneWidget);
    expect(find.text('微信赞赏码'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool(disabledKey),
      isNull,
    );
    canSave = true;
    await tester.tap(find.text('保存到相册'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(saves, hasLength(2));
    expect(find.text('赞赏码已保存，请从微信扫一扫的相册中选择'), findsOneWidget);
    expect(nativeWeChatLaunches, isEmpty);
  });

  testWidgets('微信扫码打开失败时，预览内手动保存不再跳转', (tester) async {
    rejectedSchemes.add('weixin');
    await openDialog(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('微信赞赏码'), findsOneWidget);
    expect(nativeWeChatLaunches, hasLength(1));
    await tester.tap(find.text('保存到相册'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(saves, hasLength(2));
    expect(nativeWeChatLaunches, hasLength(1));
    expect(find.text('微信赞赏码'), findsNothing);
  });

  testWidgets('长按微信可直接预览赞赏码', (tester) async {
    await openDialog(tester);
    await tester.longPress(find.text('微信'));
    await tester.pumpAndSettle();
    expect(find.text('微信赞赏码'), findsOneWidget);
    expect(saves, isEmpty);
    expect(nativeWeChatLaunches, isEmpty);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });
}

import 'package:cqut_helper/manager/donation_reminder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

const _channel = MethodChannel('cqut/donation');
const _launchDelay = Duration(seconds: 2);
const _alipayPaymentCode = 'https://qr.alipay.com/fkx17340ieeg6jozroyjpbe';
const _alipayScanner = 'alipays://platformapi/startapp?appId=10000007';
const _alipayFileName = 'AliPay.jpg';

enum _DonationChoice { disable, alipay, alipaySave, wechat }

Future<void> showDonationDialog(BuildContext context) async {
  final sourceRoute = ModalRoute.of(context);
  final choice = await showDialog<_DonationChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('赞赏开发者'),
      content: const Text(
        '如果这个应用帮到了你，欢迎赞赏支持。点按支付宝尝试打开付款页，长按可查看收款码。点按微信可保存赞赏码到相册。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _DonationChoice.disable),
          child: const Text('不再提醒'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.pop(context, _DonationChoice.alipay),
          onLongPress: () => Navigator.pop(context, _DonationChoice.alipaySave),
          child: const Text('支付宝'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.pop(context, _DonationChoice.wechat),
          child: const Text('微信'),
        ),
      ],
    ),
  );
  if (choice == null) return;
  if (choice == _DonationChoice.disable) {
    await DonationReminder.disable();
    return;
  }

  if (choice == _DonationChoice.alipay && await _openAlipayPayment()) {
    await DonationReminder.disable();
    return;
  }

  final isWeChat = choice == _DonationChoice.wechat;
  if (!context.mounted || (!isWeChat && !await _showAlipayCode(context))) {
    return;
  }
  final (appName, fileName) = isWeChat
      ? ('微信', 'WeChat.png')
      : ('支付宝', _alipayFileName);

  final saveError = await _saveDonationImage(fileName);
  if (saveError != null) {
    if (context.mounted) _showMessage(context, saveError);
    return;
  }

  await DonationReminder.disable();
  if (!context.mounted) return;
  _showMessage(context, '赞赏码已保存，请在$appName扫一扫中从相册选择。');
  await Future<void>.delayed(_launchDelay);
  if (!context.mounted ||
      sourceRoute?.isCurrent == false ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    return;
  }
  final opened = isWeChat
      ? await _openExternal('weixin://dl/scan')
      : await _openAlipay(_alipayScanner);
  if (opened || !context.mounted) return;
  _showMessage(context, '请手动打开$appName的扫一扫，从相册选择赞赏码。');
}

Future<bool> _showAlipayCode(BuildContext context) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('支付宝收款码'),
          content: const ColoredBox(
            color: Colors.white,
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Image(
                image: ExactAssetImage('lib/assets/$_alipayFileName'),
                width: 272,
                semanticLabel: '支付宝收款二维码',
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('保存到相册'),
            ),
          ],
        ),
      ) ??
      false;
}

Future<bool> _openAlipayPayment() async {
  final code = Uri.encodeComponent(_alipayPaymentCode);
  return await _openAlipay(
        'alipayqr://platformapi/startapp?saId=10000007&qrcode=$code',
      ) ||
      await _openAlipay(
        'alipays://platformapi/startapp?appId=20000067&url=$code',
      );
}

Future<bool> _openAlipay(String url) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return _openExternal(url);
  }
  try {
    return await _channel.invokeMethod<bool>('openAlipay', {'url': url}) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<String?> _saveDonationImage(String fileName) async {
  try {
    final data = await rootBundle.load('lib/assets/$fileName');
    final saved = await _channel.invokeMethod<bool>('saveImage', {
      'bytes': data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      'fileName': fileName,
    });
    if (saved == true) return null;
  } on PlatformException catch (error) {
    if (error.code == 'permission_denied') {
      return '请在系统设置中允许访问相册，再保存赞赏码。';
    }
  } on MissingPluginException {
    return '当前设备无法保存赞赏码。';
  } on FlutterError {
    return '无法读取赞赏码，请稍后重试。';
  }
  return '保存赞赏码失败，请重试。';
}

Future<bool> _openExternal(String url) async {
  try {
    return await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

void _showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 5)),
    );
}

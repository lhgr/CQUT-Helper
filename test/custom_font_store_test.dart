import 'dart:io';

import 'package:cqut_helper/manager/custom_font_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late SharedPreferences prefs;
  late Uint8List fontBytes;
  CustomFontStore newStore() => CustomFontStore.inDirectory(support);
  Directory fontDirectory() => Directory(p.join(support.path, 'custom_fonts'));

  setUp(() async {
    support = await Directory.systemTemp.createTemp('cqut-custom-font-');
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final data = await rootBundle.load('fonts/MaterialIcons-Regular.otf');
    fontBytes = Uint8List.sublistView(data);
  });

  tearDown(() async => support.delete(recursive: true));

  test(
    'registers the font, persists its selection, and restores the default',
    () async {
      final store = newStore();
      final installed = await store.install(
        prefs,
        fileName: r'C:\fonts\本地字体.OTF',
        bytes: fontBytes,
      );

      expect(installed.name, '本地字体.OTF');
      expect(_iconAscent(installed.family), isNot(_iconAscent('Ahem')));
      final damaged = Uint8List.fromList(fontBytes);
      final firstTable = ByteData.sublistView(damaged).getUint32(20);
      damaged[firstTable] ^= 1;
      await expectLater(
        store.install(prefs, fileName: 'broken.otf', bytes: damaged),
        throwsFormatException,
      );

      await prefs.reload();
      final reopened = newStore();
      final restored = await reopened.restore(prefs);
      expect(restored?.name, installed.name);
      expect(restored?.family, installed.family);
      expect(await fontDirectory().list().length, 1);

      await reopened.reset(prefs);
      await prefs.reload();
      expect(await newStore().restore(prefs), isNull);
      expect(await fontDirectory().list().length, 0);
    },
  );

  for (final missing in [true, false]) {
    test(
      'starts with the default when the saved font is ${missing ? 'missing' : 'corrupt'}',
      () async {
        await newStore().install(
          prefs,
          fileName: 'custom.otf',
          bytes: fontBytes,
        );
        final copy = await fontDirectory().list().cast<File>().single;
        if (missing) {
          await copy.delete();
        } else {
          await copy.writeAsBytes([0]);
        }

        await prefs.reload();
        expect(await newStore().restore(prefs), isNull);
        expect(prefs.getKeys(), isEmpty);
      },
    );
  }
}

double _iconAscent(String family) {
  final painter = TextPainter(
    text: TextSpan(
      text: '\uE145',
      style: TextStyle(fontFamily: family, fontSize: 20),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final ascent = painter.computeLineMetrics().single.ascent;
  painter.dispose();
  return ascent;
}

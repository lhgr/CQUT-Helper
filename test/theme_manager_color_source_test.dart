import 'package:cqut_helper/manager/schedule_settings_manager.dart';
import 'package:cqut_helper/manager/theme_manager.dart';
import 'package:cqut_helper/utils/widget_updater.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Uses the test store shipped with shared_preferences.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _FailingWallpaperPreferenceStore extends InMemorySharedPreferencesStore {
  _FailingWallpaperPreferenceStore(super.data) : super.withData();

  bool failNextColorWrite = true;

  @override
  Future<bool> setValue(String type, String key, Object value) {
    if (failNextColorWrite &&
        key == 'flutter.schedule_background_theme_color') {
      failNextColorWrite = false;
      return Future.value(false);
    }
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(WidgetUpdater.resetDebugOverrides);

  test('initial theme is ready before explicit widget publication', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    WidgetUpdater.debugIsAndroidOverride = true;
    WidgetUpdater.debugIsIOSOverride = false;
    final publications = <Map<String, Object?>>[];
    WidgetUpdater.debugMethodInvoker = (method, arguments) async {
      publications.add(arguments);
    };
    final manager = ThemeManager();

    await manager.init();

    expect(manager.themeMode, ThemeMode.dark);
    expect(publications, isEmpty);
    expect(await manager.syncWidgetTheme(), WidgetUpdateResult.accepted);
    expect(publications.single['themeMode'], 'dark');
    expect(publications.single['trigger'], 'init');

    await manager.setThemeMode(ThemeMode.light);

    expect(publications.last['themeMode'], 'light');
    expect(publications.last['trigger'], 'app_theme_changed');
    expect(publications, hasLength(2));
  });

  test('removing the timetable background switches to system colors', () async {
    SharedPreferences.setMockInitialValues({
      ScheduleSettingsManager.backgroundImagePathKey: 'background.jpg',
    });
    final manager = ThemeManager();
    await manager.init();

    await manager.applyScheduleBackgroundColor(Colors.deepPurple);
    expect(manager.colorSource, ThemeColorSource.scheduleBackground);
    expect(manager.canUseScheduleBackgroundColor, isTrue);

    await manager.clearScheduleBackgroundColor();

    expect(manager.colorSource, ThemeColorSource.system);
    expect(manager.scheduleBackgroundColor, isNull);
    expect(manager.canUseScheduleBackgroundColor, isFalse);
  });

  test('a missing background repairs a stale extracted-color source', () async {
    SharedPreferences.setMockInitialValues({
      'theme_color_source': ThemeColorSource.scheduleBackground.name,
      'schedule_background_theme_color': Colors.orange.toARGB32(),
    });
    final manager = ThemeManager();

    await manager.init();

    expect(manager.colorSource, ThemeColorSource.system);
    expect(manager.scheduleBackgroundColor, isNull);
    expect(manager.canUseScheduleBackgroundColor, isFalse);
  });

  test(
    'replacement follows an active wallpaper source across restart',
    () async {
      SharedPreferences.setMockInitialValues({
        ScheduleSettingsManager.backgroundImagePathKey: 'background.jpg',
        'theme_color_source': ThemeColorSource.scheduleBackground.name,
        'schedule_background_theme_color': Colors.orange.toARGB32(),
      });
      final manager = ThemeManager();
      await manager.init();

      await manager.updateScheduleBackgroundColor(null);
      expect(manager.activeSeedColor.toARGB32(), Colors.orange.toARGB32());

      await manager.updateScheduleBackgroundColor(Colors.teal);
      expect(manager.colorSource, ThemeColorSource.scheduleBackground);
      expect(manager.activeSeedColor.toARGB32(), Colors.teal.toARGB32());

      await manager.init();
      expect(manager.colorSource, ThemeColorSource.scheduleBackground);
      expect(manager.activeSeedColor.toARGB32(), Colors.teal.toARGB32());
    },
  );

  test(
    'replacing or removing a wallpaper preserves manual and system sources',
    () async {
      for (final source in [ThemeColorSource.custom, ThemeColorSource.system]) {
        SharedPreferences.setMockInitialValues({
          ScheduleSettingsManager.backgroundImagePathKey: 'background.jpg',
          'theme_color_source': source.name,
          'custom_color': Colors.teal.toARGB32(),
          'schedule_background_theme_color': Colors.orange.toARGB32(),
        });
        final manager = ThemeManager();
        await manager.init();

        await manager.updateScheduleBackgroundColor(Colors.blue);
        expect(manager.colorSource, source);
        expect(manager.canUseScheduleBackgroundColor, isFalse);
        await manager.clearScheduleBackgroundColor();
        expect(manager.colorSource, source);
        expect(manager.customColor.toARGB32(), Colors.teal.toARGB32());

        await manager.init();
        expect(manager.colorSource, source);
        expect(manager.customColor.toARGB32(), Colors.teal.toARGB32());
      }
    },
  );

  test('Wing color unlock is persisted', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ThemeManager();
    await manager.init();
    expect(manager.wingColorUnlocked, isFalse);

    expect(await manager.unlockWingColor(), isTrue);
    await manager.setCustomColor(ThemeManager.wingColor);

    expect(manager.wingColorUnlocked, isTrue);
    expect(manager.customColor, const Color(0xFFFF98A1));
    expect(manager.colorSource, ThemeColorSource.custom);

    await manager.init();
    expect(manager.wingColorUnlocked, isTrue);
    expect(manager.customColor, ThemeManager.wingColor);
  });

  test(
    'failed wallpaper preference write retains the saved seed until retry',
    () async {
      final manager = ThemeManager();
      final store = _FailingWallpaperPreferenceStore({
        'flutter.${ScheduleSettingsManager.backgroundImagePathKey}':
            'background.jpg',
        'flutter.theme_color_source': ThemeColorSource.scheduleBackground.name,
        'flutter.schedule_background_theme_color': Colors.orange.toARGB32(),
      });
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      await manager.init();

      await expectLater(
        manager.updateScheduleBackgroundColor(Colors.teal),
        throwsStateError,
      );
      expect(manager.activeSeedColor.toARGB32(), Colors.orange.toARGB32());
      await manager.init();
      expect(manager.activeSeedColor.toARGB32(), Colors.orange.toARGB32());

      await manager.updateScheduleBackgroundColor(Colors.teal);
      expect(manager.activeSeedColor.toARGB32(), Colors.teal.toARGB32());
    },
  );

  test('predictive back preference is persisted', () async {
    SharedPreferences.setMockInitialValues({});
    final manager = ThemeManager();
    await manager.init();
    expect(manager.predictiveBackDisabled, isFalse);

    await manager.setPredictiveBackDisabled(true);
    await manager.init();

    expect(manager.predictiveBackDisabled, isTrue);
  });
}

import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/theme/schedule_course_card_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Makes both fully-built application themes available below [MaterialApp].
///
/// The schedule can therefore choose a local brightness without losing the
/// current dynamic or custom color palette.
class AppThemeCatalog extends InheritedWidget {
  final ThemeData lightTheme;
  final ThemeData darkTheme;

  const AppThemeCatalog({
    super.key,
    required this.lightTheme,
    required this.darkTheme,
    required super.child,
  });

  static AppThemeCatalog? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppThemeCatalog>();

  ThemeData themeFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkTheme : lightTheme;

  @override
  bool updateShouldNotify(AppThemeCatalog oldWidget) =>
      lightTheme != oldWidget.lightTheme || darkTheme != oldWidget.darkTheme;
}

/// Uses [brightness] for schedule chrome while keeping course-card colors
/// tied to the application's active light/dark theme.
ThemeData scheduleInterfaceTheme(BuildContext context, Brightness brightness) {
  final appTheme = Theme.of(context);
  final catalog = AppThemeCatalog.maybeOf(context);
  final interfaceTheme =
      catalog?.themeFor(brightness) ??
      (brightness == appTheme.brightness
          ? appTheme
          : _scheduleThemeWithoutCatalog(appTheme, brightness));
  return withAppScheduleCourseCardTheme(
    interfaceTheme: interfaceTheme,
    appTheme: appTheme,
  );
}

ThemeData withAppScheduleCourseCardTheme({
  required ThemeData interfaceTheme,
  required ThemeData appTheme,
}) {
  final appCourseCardTheme =
      appTheme.extension<ScheduleCourseCardTheme>() ??
      (appTheme.brightness == Brightness.dark
          ? ScheduleCourseCardTheme.dark()
          : ScheduleCourseCardTheme.light());
  return interfaceTheme.copyWith(
    extensions: [
      ...interfaceTheme.extensions.values.where(
        (extension) => extension is! ScheduleCourseCardTheme,
      ),
      appCourseCardTheme,
    ],
  );
}

ThemeData _scheduleThemeWithoutCatalog(
  ThemeData appTheme,
  Brightness brightness,
) {
  final scheme = ColorScheme.fromSeed(
    seedColor: appTheme.colorScheme.primary,
    brightness: brightness,
  );
  final body = appTheme.textTheme.bodyMedium;
  final theme = brightness == Brightness.dark
      ? AppTheme.dark(scheme, fontFamily: body?.fontFamily)
      : AppTheme.light(scheme, fontFamily: body?.fontFamily);
  return theme.copyWith(
    textTheme: theme.textTheme.apply(
      fontFamilyFallback: body?.fontFamilyFallback,
    ),
    primaryTextTheme: theme.primaryTextTheme.apply(
      fontFamilyFallback: body?.fontFamilyFallback,
    ),
  );
}

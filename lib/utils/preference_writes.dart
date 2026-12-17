import 'package:shared_preferences/shared_preferences.dart';

Future<void> writePreferences(
  SharedPreferences prefs,
  Map<String, Object?> changes,
) async {
  Future<bool> write(String key, Object? value) => switch (value) {
    final bool value => prefs.setBool(key, value),
    final int value => prefs.setInt(key, value),
    final double value => prefs.setDouble(key, value),
    final String value => prefs.setString(key, value),
    final List<String> value => prefs.setStringList(key, value),
    null => prefs.remove(key),
    _ => throw ArgumentError.value(value, key),
  };

  final previous = <String, Object?>{};
  try {
    for (final MapEntry(key: key, value: value) in changes.entries) {
      final current = prefs.get(key);
      if (current == value) continue;
      previous[key] = current;
      if (!await write(key, value)) {
        throw StateError('Could not save $key');
      }
    }
  } catch (_) {
    for (final MapEntry(key: key, value: value) in previous.entries) {
      try {
        await write(key, value);
      } catch (_) {
        // SharedPreferences also updates its cache when a platform write fails.
      }
    }
    rethrow;
  }
}

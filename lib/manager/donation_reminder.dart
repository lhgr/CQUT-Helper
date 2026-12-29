import 'package:shared_preferences/shared_preferences.dart';

class DonationReminder {
  static const _initialDaysKey = 'donation_reminder_initial_days';
  static const _daysSincePromptKey = 'donation_reminder_days_since_prompt';
  static const _disabledKey = 'donation_reminder_disabled';

  static Future<void> recordUse(DateTime time) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_disabledKey) ?? false) return;
    final key = prefs.containsKey(_daysSincePromptKey)
        ? _daysSincePromptKey
        : _initialDaysKey;
    final days = prefs.getStringList(key) ?? [];
    final day = _localDay(time);
    if (days.contains(day)) return;
    await prefs.setStringList(key, [...days, day]);
  }

  static Future<bool> isDue() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_disabledKey) ?? false) return false;
    final daysSincePrompt = prefs.getStringList(_daysSincePromptKey);
    if (daysSincePrompt != null) {
      // The first entry is the day the prompt appeared.
      return daysSincePrompt.length > 30;
    }
    return (prefs.getStringList(_initialDaysKey)?.length ?? 0) >= 7;
  }

  static Future<void> markShown(DateTime time) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_daysSincePromptKey, [_localDay(time)]);
  }

  static Future<void> disable() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_disabledKey, true);
  }

  static String _localDay(DateTime time) {
    final local = time.toLocal();
    return '${local.year}-${local.month}-${local.day}';
  }
}

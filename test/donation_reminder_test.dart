import 'package:cqut_helper/manager/donation_reminder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('累计七个不同的本地日期才触发首次提醒', () async {
    for (var day = 1; day <= 6; day++) {
      await DonationReminder.recordUse(DateTime(2026, 1, day * 2, 8));
      await DonationReminder.recordUse(DateTime(2026, 1, day * 2, 20));
    }
    expect(await DonationReminder.isDue(), isFalse);

    await DonationReminder.recordUse(DateTime(2026, 2, 1));
    expect(await DonationReminder.isDue(), isTrue);
  });

  test('提醒当天不计入下一轮，之后累计三十个使用日再次提醒', () async {
    await DonationReminder.markShown(DateTime(2026, 1, 1, 8));
    await DonationReminder.recordUse(DateTime(2026, 1, 1, 20));
    for (var day = 1; day <= 29; day++) {
      await DonationReminder.recordUse(DateTime(2026, 1, day * 2));
    }
    expect(await DonationReminder.isDue(), isFalse);

    await DonationReminder.recordUse(DateTime(2026, 4, 1));
    expect(await DonationReminder.isDue(), isTrue);
  });

  test('永久关闭已经符合条件的提醒', () async {
    for (var day = 1; day <= 7; day++) {
      await DonationReminder.recordUse(DateTime(2026, 1, day));
    }
    expect(await DonationReminder.isDue(), isTrue);

    await DonationReminder.disable();
    await DonationReminder.recordUse(DateTime(2026, 5, 1));
    expect(await DonationReminder.isDue(), isFalse);
  });
}

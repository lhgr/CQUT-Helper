import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_jwxt_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('upstream query failure is not retried', () async {
    var requests = 0;
    final api = NoticeApi(
      accessEnabled: () async => true,
      sessionFactory: () => FakeJwxtSession(
        pageHandler: (options) {
          requests++;
          throw DioException.connectionTimeout(
            requestOptions: options,
            timeout: const Duration(seconds: 10),
          );
        },
      ),
    );

    await expectLater(
      api.fetchTermScheduleNotices(
        username: 'u',
        encryptedPassword: 'p',
        yearTerm: '2026-2027-1',
      ),
      throwsA(isA<DioException>()),
    );
    expect(requests, 1);
  });
}

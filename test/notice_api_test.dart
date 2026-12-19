import 'package:cqut_helper/api/notice/notice_api.dart';
import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_jwxt_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'queries both notice folders, filters by term and parses fields',
    () async {
      final sessions = <FakeJwxtSession>[];
      final seen = <RequestOptions>[];
      final api = NoticeApi(
        accessEnabled: () async => true,
        sessionFactory: () {
          final session = FakeJwxtSession(
            pageHandler: (options) {
              seen.add(options);
              final index = seen.length;
              if (index == 1) {
                return {
                  'totalResult': 2,
                  'items': [
                    {
                      'id': 'notice-1',
                      'clzt': 1,
                      'cjsj': '2026-10-09 10:00:00',
                      'xxbt': '调课提醒',
                      'xxnr': '调课提醒:张老师于第3周星期一第1节在A101上的高等数学课程调课到由张老师在第3周星期二第2节B202上课',
                    },
                    {
                      'id': 'old',
                      'clzt': 2,
                      'cjsj': '2026-08-31 23:59:59',
                      'xxbt': '调课提醒',
                      'xxnr': '旧学期通知',
                    },
                  ],
                };
              }
              return {'totalResult': 0, 'items': <Object>[]};
            },
          );
          sessions.add(session);
          return session;
        },
      );

      final result = await api.fetchTermScheduleNotices(
        username: 'student-id',
        encryptedPassword: 'encrypted-password',
        yearTerm: '2026-2027-1',
      );

      expect(result.notices, hasLength(1));
      final notice = result.notices.single;
      expect(notice.noticeId, 'notice-1');
      expect(notice.status, '待阅');
      expect(notice.courseName, '高等数学');
      expect(notice.teacher, '张');
      expect(notice.originalTime, '第3周星期一第1节');
      expect(notice.originalClassroom, 'A101');
      expect(notice.adjustedTime, '第3周星期二第2节');
      expect(notice.adjustedClassroom, 'B202');
      expect(result.yearTerm, '2026-2027-1');
      expect(sessions.single.username, 'student-id');
      expect(sessions.single.encryptedPassword, 'encrypted-password');
      expect(sessions.single.closed, isTrue);
      expect(seen, hasLength(2));
      expect(seen.every((request) => request.method == 'POST'), isTrue);
      expect(
        seen.every((request) => request.uri.path.endsWith('index_cxDbsy.html')),
        isTrue,
      );
      expect(seen.first.headers['X-Requested-With'], 'XMLHttpRequest');
      expect(seen.first.headers['Referer'], JwxtSession.dbsyPage);
    },
  );

  test('fetches all pages and rejects incomplete pagination', () async {
    var requestCount = 0;
    final api = NoticeApi(
      accessEnabled: () async => true,
      sessionFactory: () => FakeJwxtSession(
        pageHandler: (_) {
          requestCount++;
          if (requestCount == 1) {
            return {
              'totalResult': 16,
              'items': List.generate(
                15,
                (index) => {
                  'id': '$index',
                  'clzt': 1,
                  'cjsj': '2026-10-09 10:00:00',
                  'xxbt': '普通通知',
                  'xxnr': '',
                },
              ),
            };
          }
          return {'totalResult': 16, 'items': <Object>[]};
        },
      ),
    );

    await expectLater(
      api.fetchTermScheduleNotices(
        username: 'student',
        encryptedPassword: 'encrypted',
        yearTerm: '2026-2027-1',
      ),
      throwsA(isA<NoticeApiResponseException>()),
    );
    expect(requestCount, 2);
  });

  test('availability check reports count and validates missing credentials locally', () async {
    var sessionCreated = false;
    final api = NoticeApi(
      accessEnabled: () async => true,
      sessionFactory: () {
        sessionCreated = true;
        return FakeJwxtSession(
          pageHandler: (_) => {'totalResult': 0, 'items': <Object>[]},
        );
      },
    );
    final missing = await api.testAvailability(
      username: '',
      encryptedPassword: '',
      yearTerm: '2026-2027-1',
    );
    expect(missing.success, isFalse);
    expect(sessionCreated, isFalse);

    final result = await api.testAvailability(
      username: 'student',
      encryptedPassword: 'encrypted',
      yearTerm: '2026-2027-1',
    );
    expect(result.success, isTrue);
    expect(result.noticeCount, 0);
  });

  test('disabled enhancement prevents session creation', () async {
    var sessionCreated = false;
    final api = NoticeApi(
      accessEnabled: () async => false,
      sessionFactory: () {
        sessionCreated = true;
        throw StateError('unexpected session construction');
      },
    );
    await expectLater(
      api.fetchTermScheduleNotices(
        username: 'student',
        encryptedPassword: 'encrypted',
        yearTerm: '2026-2027-1',
      ),
      throwsA(isA<NoticeApiForbiddenException>()),
    );
    expect(sessionCreated, isFalse);
  });
}

import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('logs in once, reuses the session, and closes it', () async {
    SharedPreferences.setMockInitialValues({'account': 'student'});
    final session = _FakeSession();
    final runner = _runner(session);

    final value = await runner.run((session) async => 'result');

    expect(value, 'result');
    expect(session.loginCalls, 1);
    expect(session.username, 'student');
    expect(session.password, 'encrypted');
    expect(session.closed, isTrue);
  });

  test('drops the result when the account changes during the query', () async {
    SharedPreferences.setMockInitialValues({'account': 'student'});
    final session = _FakeSession();
    final runner = _runner(session);

    await expectLater(
      runner.run((session) async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('account', 'another-student');
        return 'stale result';
      }),
      throwsA(isA<AcademicQueryAccountChangedException>()),
    );
    expect(session.closed, isTrue);
  });

  test('maps authentication failures from a query', () async {
    SharedPreferences.setMockInitialValues({'account': 'student'});
    final session = _FakeSession();

    await expectLater(
      _runner(session).run((session) async {
        throw const JwxtAuthenticationException();
      }),
      throwsA(isA<AcademicQueryAuthenticationException>()),
    );
    expect(session.closed, isTrue);
  });

  test(
    'retained session shares one login and closes when its owner closes',
    () async {
      SharedPreferences.setMockInitialValues({'account': 'student'});
      final session = _FakeSession();
      final runner = _retainedRunner(() => session);

      final results = await Future.wait([
        runner.run((current) async => current),
        runner.run((current) async => current),
      ]);

      expect(results, [session, session]);
      expect(session.loginCalls, 1);
      expect(session.closed, isFalse);
      runner.close();
      expect(session.closed, isTrue);
      await expectLater(runner.run((_) async => null), throwsStateError);
    },
  );

  test('retained session renews expired authentication once', () async {
    SharedPreferences.setMockInitialValues({'account': 'student'});
    final sessions = <_FakeSession>[];
    final runner = _retainedRunner(() {
      final session = _FakeSession();
      sessions.add(session);
      return session;
    });
    final expired = await runner.run((current) async => current);
    final renewed = await runner.run((current) async {
      if (identical(current, expired)) {
        throw const JwxtAuthenticationException();
      }
      return current;
    });

    expect(sessions, [expired, renewed]);
    expect(sessions.first.closed, isTrue);
    expect(sessions.map((session) => session.loginCalls), [1, 1]);
    await expectLater(
      runner.run((_) async => throw const JwxtAuthenticationException()),
      throwsA(isA<AcademicQueryAuthenticationException>()),
    );
    expect(sessions.length, 3);
    expect(sessions.every((session) => session.closed), isTrue);
    runner.close();
  });

  test(
    'retained session never runs a queued query for a different account',
    () async {
      SharedPreferences.setMockInitialValues({'account': 'student'});
      final session = _FakeSession();
      final runner = _retainedRunner(() => session);
      await runner.run((_) async {});
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('account', 'another-student');

      await expectLater(
        runner.run(
          (_) async => fail('The old page must reload its account data'),
        ),
        throwsA(isA<AcademicQueryAccountChangedException>()),
      );
      expect(session.closed, isTrue);
      runner.close();
    },
  );
}

AcademicQuerySession _runner(_FakeSession session) => AcademicQuerySession(
  credentials: CredentialStore(
    secureStore: _FakeSecretStore(),
    prefsProvider: SharedPreferences.getInstance,
  ),
  sessionFactory: () => session,
  prefsProvider: SharedPreferences.getInstance,
);

AcademicQuerySession _retainedRunner(JwxtSession Function() sessionFactory) =>
    AcademicQuerySession(
      reuseSession: true,
      credentials: CredentialStore(secureStore: _FakeSecretStore()),
      sessionFactory: sessionFactory,
    );

class _FakeSecretStore implements SecureSecretStore {
  @override
  Future<String?> read(String key) async => 'encrypted';

  @override
  Future<void> write({required String key, required String value}) async {}

  @override
  Future<void> delete(String key) async {}
}

class _FakeSession extends JwxtSession {
  var loginCalls = 0;
  var closed = false;
  String? username;
  String? password;

  @override
  Future<void> login(String username, String encryptedPassword) async {
    loginCalls++;
    this.username = username;
    password = encryptedPassword;
  }

  @override
  void close() {
    closed = true;
  }
}

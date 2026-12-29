import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:cqut_helper/manager/credential_store.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef AcademicQueryCallback<T> = Future<T> Function(JwxtSession session);

class AcademicQueryAuthenticationException implements Exception {
  const AcademicQueryAuthenticationException();

  @override
  String toString() => '登录凭据已失效，请重新登录';
}

class AcademicQueryAccountChangedException implements Exception {
  const AcademicQueryAccountChangedException();

  @override
  String toString() => '查询期间账号已切换，请重新查询';
}

class AcademicQuerySession {
  AcademicQuerySession({
    CredentialStore? credentials,
    JwxtSession Function()? sessionFactory,
    Future<SharedPreferences> Function()? prefsProvider,
    this._reuseSession = false,
  }) : _credentials = credentials ?? CredentialStore(),
       _sessionFactory = sessionFactory ?? JwxtSession.new,
       _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  final CredentialStore _credentials;
  final JwxtSession Function() _sessionFactory;
  final Future<SharedPreferences> Function() _prefsProvider;
  final bool _reuseSession;
  Future<void> _pending = Future<void>.value();
  JwxtSession? _session;
  String? _account;
  String? _password;
  bool _closed = false;

  Future<T> run<T>(AcademicQueryCallback<T> query, {String name = 'query'}) =>
      runDiagnosticOperation('academic', name, () => _runOrdered(query));

  Future<T> _runOrdered<T>(AcademicQueryCallback<T> query) {
    if (!_reuseSession) return _run(query);
    // Keep retained-session authentication and renewal ordered.
    final result = _pending.then((_) => _run(query));
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void close() {
    _closed = true;
    _forgetSession();
  }

  Future<T> _run<T>(AcademicQueryCallback<T> query) async {
    _ensureOpen();
    final prefs = await _prefsProvider();
    await prefs.reload();
    final account = (prefs.getString('account') ?? '').trim();
    if (_account != null && account != _account) {
      _forgetSession();
      throw const AcademicQueryAccountChangedException();
    }
    if (account.isEmpty) {
      AppLogger.I.step(
        'academic.credentials',
        outcome: 'skipped',
        reason: 'no_account',
      );
      throw const AcademicQueryAuthenticationException();
    }
    final password = await _credentials.readEncryptedPassword();
    if (password == null || password.trim().isEmpty) {
      _forgetSession();
      AppLogger.I.step(
        'academic.credentials',
        outcome: 'skipped',
        reason: 'missing_credentials',
      );
      throw const AcademicQueryAuthenticationException();
    }
    await _ensureAccountUnchanged(prefs, account);
    if (_reuseSession) {
      _account = account;
      if (password != _password) _forgetSession();
    }

    for (var retried = false; ; retried = true) {
      _ensureOpen();
      var authenticated = _session != null;
      final session = _session ?? _sessionFactory();
      if (_reuseSession) {
        _session = session;
        _password = password;
      }
      try {
        if (!authenticated) {
          await session.login(account, password);
          authenticated = true;
          AppLogger.I.step(
            'academic.session',
            outcome: 'succeeded',
            fields: {'source': 'network', 'renewed': retried},
          );
        } else {
          AppLogger.I.step(
            'academic.session',
            outcome: 'succeeded',
            fields: {'source': 'retained'},
          );
        }
        await _ensureAccountUnchanged(prefs, account);
        _ensureOpen();
        final result = await query(session);
        await _ensureAccountUnchanged(prefs, account);
        _ensureOpen();
        return result;
      } on JwxtAuthenticationException {
        _forgetSession();
        if (!_reuseSession || !authenticated || retried) {
          throw const AcademicQueryAuthenticationException();
        }
        AppLogger.I.step(
          'academic.sessionRetry',
          outcome: 'started',
          reason: 'session_expired',
        );
        await _ensureAccountUnchanged(prefs, account);
      } catch (_) {
        if (!authenticated) _forgetSession();
        rethrow;
      } finally {
        if (!_reuseSession) session.close();
      }
    }
  }

  void _ensureOpen() {
    if (_closed) throw StateError('Academic query session is closed');
  }

  void _forgetSession() {
    _session?.close();
    _session = null;
    _password = null;
  }

  Future<void> _ensureAccountUnchanged(
    SharedPreferences prefs,
    String account,
  ) async {
    await prefs.reload();
    if ((prefs.getString('account') ?? '').trim() != account) {
      _forgetSession();
      throw const AcademicQueryAccountChangedException();
    }
  }
}

/// Runs a query with one authenticated school session for the current account.
Future<T> runAcademicQuery<T>(
  AcademicQueryCallback<T> query, {
  String name = 'query',
}) => AcademicQuerySession().run(query, name: name);

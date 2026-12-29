import 'dart:convert';

import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

class JwxtAuthenticationException implements Exception {
  const JwxtAuthenticationException();

  @override
  String toString() => '教务系统认证失败，请检查登录信息';
}

class JwxtSession {
  JwxtSession({Dio? dio, CookieJar? cookieJar})
    : _dio = dio ?? Dio(),
      cookieJar = cookieJar ?? CookieJar() {
    _dio.options = _dio.options.copyWith(
      connectTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
      followRedirects: false,
      validateStatus: (status) => status != null,
      responseType: ResponseType.plain,
      headers: {
        ..._dio.options.headers,
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36',
        'Accept': 'application/json, text/javascript, */*; q=0.01',
      },
    );
    if (!_dio.interceptors.any((interceptor) => interceptor is CookieManager)) {
      _dio.interceptors.add(CookieManager(this.cookieJar));
    }
    AppLogger.I.attachToDio(_dio, tag: 'JwxtSession');
  }

  static const String casLoginPage =
      'https://uis.cqut.edu.cn/center-auth-server/officeHallApplicationCode/cas/login?service=https%3A%2F%2Fuis.cqut.edu.cn%2Fump%2Fcommon%2Flogin%2FauthSourceAuth%2Fauth%3FapplicationCode%3Dzc6v439';
  static const String casDoLogin =
      'https://uis.cqut.edu.cn/center-auth-server/sso/doLogin';
  static const String dbsyPage =
      'https://jwxt.cqut.edu.cn/jwglxt/xtgl/index_cxDbsy.html?flag=1';

  final Dio _dio;
  final CookieJar cookieJar;
  Dio get dio => _dio;

  Future<void> login(String username, String encryptedPassword) async {
    await _requestFollowingRedirects(Uri.parse(casLoginPage));
    final response = await _dio.post<dynamic>(
      casDoLogin,
      data: <String, dynamic>{
        'name': username,
        'pwd': encryptedPassword,
        'verifyCode': null,
        'universityId': '100005',
        'loginType': 'login',
      },
      options: Options(
        followRedirects: false,
        validateStatus: (status) => status != null,
        contentType: Headers.jsonContentType,
        responseType: ResponseType.json,
        headers: {'Referer': casLoginPage, 'Origin': 'https://uis.cqut.edu.cn'},
      ),
    );
    _throwForHttpError(response);
    final body = _decodeJson(response.data);
    if (body is! Map) {
      throw const FormatException('统一认证返回格式无效');
    }
    if (body['code'] != 200) {
      throw const JwxtAuthenticationException();
    }
    await _requestFollowingRedirects(Uri.parse(casLoginPage));
    final landing = await _requestFollowingRedirects(Uri.parse(dbsyPage));
    _throwForHttpError(landing);
    if (_isLoginUri(landing.realUri)) {
      throw const JwxtAuthenticationException();
    }
  }

  Future<Response<dynamic>> getFollowingRedirects(
    String url, {
    Options? options,
    CancelToken? cancelToken,
  }) => _requestFollowingRedirects(
    Uri.parse(url),
    options: options,
    cancelToken: cancelToken,
  );

  Future<Response<dynamic>> _requestFollowingRedirects(
    Uri uri, {
    Options? options,
    CancelToken? cancelToken,
  }) async {
    var current = uri;
    for (var redirectCount = 0; redirectCount <= 10; redirectCount++) {
      final response = await _dio.getUri<dynamic>(
        current,
        cancelToken: cancelToken,
        options: (options ?? Options()).copyWith(
          followRedirects: false,
          validateStatus: (status) => status != null,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status != 301 &&
          status != 302 &&
          status != 303 &&
          status != 307 &&
          status != 308) {
        return response;
      }
      final location = response.headers.value('location');
      if (location == null || location.isEmpty) return response;
      if (redirectCount == 10) {
        throw const FormatException('教务系统重定向次数过多');
      }
      current = _secureSchoolRedirect(current.resolve(location));
    }
    throw const FormatException('教务系统重定向次数过多');
  }

  static Uri _secureSchoolRedirect(Uri uri) {
    if (uri.scheme == 'http' && uri.host == 'jwxt.cqut.edu.cn') {
      return uri.replace(scheme: 'https', port: 443);
    }
    return uri;
  }

  void close() => _dio.close(force: true);

  static dynamic _decodeJson(dynamic value) {
    if (value is String) {
      return jsonDecode(value);
    }
    return value;
  }

  static bool _isLoginUri(Uri uri) =>
      uri.host == Uri.parse(casLoginPage).host ||
      (uri.host == Uri.parse(dbsyPage).host &&
          uri.path.startsWith('/jwglxt/xtgl/login_'));

  static void _throwForHttpError(Response<dynamic> response) {
    final status = response.statusCode;
    if (status == null || status < 400) return;
    throw DioException.badResponse(
      statusCode: status,
      requestOptions: response.requestOptions,
      response: response,
    );
  }
}

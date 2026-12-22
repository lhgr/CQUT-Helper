import 'dart:typed_data';

import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('upgrades HTTP jwxt redirects to HTTPS', () async {
    final adapter = _RedirectAdapter();
    final session = JwxtSession(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(session.close);

    await session.login('student', 'encrypted');

    expect(adapter.schoolUris, isNotEmpty);
    expect(adapter.schoolUris.every((uri) => uri.scheme == 'https'), isTrue);
    expect(
      adapter.schoolUris.map((uri) => uri.path),
      containsAll([
        '/jwglxt/xtgl/login_slogin.html',
        '/jwglxt/xtgl/index_initMenu.html',
      ]),
    );
  });
}

class _RedirectAdapter implements HttpClientAdapter {
  final schoolUris = <Uri>[];
  var casGets = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    if (uri.host == 'uis.cqut.edu.cn' && uri.path.endsWith('/cas/login')) {
      casGets++;
      if (casGets == 2) {
        return _response(
          '',
          302,
          location: 'http://jwxt.cqut.edu.cn/jwglxt/xtgl/login_slogin.html',
        );
      }
      return _response('<html>login</html>', 200);
    }
    if (uri.path.endsWith('/sso/doLogin')) {
      return _response('{"code":200}', 200, contentType: 'application/json');
    }
    if (uri.host == 'jwxt.cqut.edu.cn') {
      schoolUris.add(uri);
      if (uri.path.endsWith('/login_slogin.html')) {
        return _response(
          '',
          302,
          location: 'http://jwxt.cqut.edu.cn/jwglxt/xtgl/index_initMenu.html',
        );
      }
      if (uri.path.endsWith('/index_cxDbsy.html')) {
        return _response('<html>home</html>', 200);
      }
      if (uri.path.endsWith('/index_initMenu.html')) {
        return _response('<html>menu</html>', 200);
      }
    }
    return _response('not found', 404);
  }

  static ResponseBody _response(
    String body,
    int status, {
    String? location,
    String? contentType,
  }) => ResponseBody.fromString(
    body,
    status,
    headers: {
      if (location != null) 'location': [location],
      if (contentType != null) 'content-type': [contentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cqut_helper/api/jwxt/jwxt_session.dart';
import 'package:dio/dio.dart';

class FakeJwxtSession extends JwxtSession {
  factory FakeJwxtSession({
    required FutureOr<Map<String, dynamic>> Function(RequestOptions options)
    pageHandler,
    Dio? dio,
    bool interceptRequests = true,
  }) => FakeJwxtSession._(
    pageHandler: pageHandler,
    dio: dio ?? Dio(),
    interceptRequests: interceptRequests,
  );

  FakeJwxtSession._({
    required this.pageHandler,
    required Dio dio,
    required bool interceptRequests,
  }) : _dio = dio,
       super(dio: dio) {
    if (interceptRequests) {
      _dio.httpClientAdapter = _FakePageAdapter(pageHandler);
    }
  }

  final FutureOr<Map<String, dynamic>> Function(RequestOptions options)
  pageHandler;
  String? username;
  String? encryptedPassword;
  bool closed = false;

  @override
  Future<void> login(String username, String encryptedPassword) async {
    this.username = username;
    this.encryptedPassword = encryptedPassword;
  }

  @override
  Dio get dio => _dio;
  final Dio _dio;

  @override
  void close() => closed = true;
}

class _FakePageAdapter implements HttpClientAdapter {
  _FakePageAdapter(this.pageHandler);

  final FutureOr<Map<String, dynamic>> Function(RequestOptions options)
  pageHandler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    try {
      final data = await pageHandler(options);
      return ResponseBody.fromString(
        jsonEncode(data),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    } catch (error) {
      if (error is DioException) rethrow;
      throw DioException(requestOptions: options, error: error);
    }
  }

  @override
  void close({bool force = false}) {}
}

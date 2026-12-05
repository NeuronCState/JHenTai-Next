import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/isolate_service.dart';

class _RecordingAdapter implements HttpClientAdapter {
  late RequestOptions request;
  late String body;
  int status = 200;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    body = await utf8.decoder.bind(requestStream!).join();
    return ResponseBody.fromString('response', status);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  const url = 'https://example.test/archiver';
  late _RecordingAdapter adapter;
  late EHRequest request;

  setUp(() {
    adapter = _RecordingAdapter();
    request = EHRequest.withDio(Dio()..httpClientAdapter = adapter);
  });

  void expectForm(Map<String, String> fields) {
    expect(adapter.request.contentType, Headers.formUrlEncodedContentType);
    expect(Uri.splitQueryString(adapter.body), fields);
  }

  test('archive cancellation sends a URL-encoded form', () async {
    await request.requestCancelArchive<Response>(url: url);
    expectForm({'invalidate_sessions': '1'});
  });

  test('H@H download URL-encodes the resolution', () async {
    await request.requestHHDownload<Response>(
      url: url,
      resolution: 'sample + size',
    );
    expectForm({'hathdl_xres': 'sample + size'});
  });

  test('image limit reset sends a URL-encoded form', () async {
    await request.requestResetImageLimit<Response>();
    expectForm({'reset_imagelimit': 'Reset Limit'});
  });

  test(
    'image lookup sends a multipart file and inspects the redirect',
    () async {
      final directory = await Directory.systemTemp.createTemp('lookup-form');
      addTearDown(() => directory.delete(recursive: true));
      await isolateService.doInitBean();
      addTearDown(isolateService.dispose);
      final image = await File(
        '${directory.path}/lookup.png',
      ).writeAsString('image bytes');
      adapter.status = 302;

      await request.requestLookup<String>(
        imagePath: image.path,
        imageName: 'lookup.png',
        parser: (_, data) => data as String,
      );

      expect(adapter.request.followRedirects, isFalse);
      final type = adapter.request.contentType!;
      expect(type, startsWith('multipart/form-data; boundary='));
      expect(adapter.body, contains('--${type.split('boundary=').last}'));
      expect(adapter.body, contains('name="sfile"; filename="lookup.png"'));
      expect(adapter.body, contains('image bytes'));
      for (final field in ['f_sfile', 'fs_similar', 'fs_exp']) {
        expect(adapter.body, contains('name="$field"'));
      }
    },
  );
}

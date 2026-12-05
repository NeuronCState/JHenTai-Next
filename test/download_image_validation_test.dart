import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_image_validation.dart';

class _EmptyImageAdapter implements HttpClientAdapter {
  _EmptyImageAdapter(this.headers);

  final Map<String, List<String>> headers;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody(const Stream.empty(), 200, headers: headers);

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory directory;

  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('download-file'),
  );
  tearDown(() => directory.delete(recursive: true));

  for (final declaredLength in [true, false]) {
    test(
      'rejects empty Dio download ${declaredLength ? 'with Content-Length: 0' : 'at EOF'}',
      () async {
        final headers = {
          Headers.contentTypeHeader: ['image/jpeg'],
          if (declaredLength) Headers.contentLengthHeader: ['0'],
        };
        final request = EHRequest.withDio(
          Dio()..httpClientAdapter = _EmptyImageAdapter(headers),
        );
        final file = File('${directory.path}/page.jpg.download');
        final response = await request.download<Response>(
          url: 'https://example.test/page.jpg',
          path: file.path,
        );
        expect(
          await hasDownloadedImageBytes(file, headers: response.headers),
          isFalse,
        );
      },
    );
  }

  test(
    'rejects empty cache files and accepts nonempty file candidates',
    () async {
      final cache = await File('${directory.path}/cached-image').create();
      expect(await hasDownloadedImageBytes(cache), isFalse);
      await cache.writeAsBytes([1, 2, 3]);
      expect(await hasDownloadedImageBytes(cache), isTrue);
    },
  );

  test('rejects mixed-case HTML and non-image error responses', () async {
    final file = await File(
      '${directory.path}/page.jpg.download',
    ).writeAsString('<html>error</html>');
    for (final type in [
      'TEXT/HTML',
      'Text/Html; Charset=iso-8859-1',
      'application/json',
    ]) {
      expect(
        await hasDownloadedImageBytes(
          file,
          headers: Headers.fromMap({
            Headers.contentTypeHeader: [type],
          }),
        ),
        isFalse,
      );
    }
  });

  test('repair detection rejects unreadable image data', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final file = await File(
      '${directory.path}/bad.jpg',
    ).writeAsString('damaged');
    expect(await canDecodeDownloadedImage(file), isFalse);
  });

  test('upgrade reuse rejects corrupt nonempty pages without replacing the destination', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final source = File('${directory.path}/old.png');
    final destination = File('${directory.path}/new.png');
    await source.writeAsBytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2]);
    await destination.writeAsString('existing file');
    expect(await hasDownloadedImageBytes(source), isTrue);
    expect(await copyVerifiedDownloadedImage(source, destination.path), isFalse);
    expect(await destination.readAsString(), 'existing file');
    expect(await directory.list().where((entry) => entry is Directory).isEmpty, isTrue);

    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawPaint(ui.Paint()..color = const ui.Color(0xff0000ff));
    final picture = recorder.endRecording();
    final image = await picture.toImage(2, 2);
    picture.dispose();
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    image.dispose();
    await source.writeAsBytes(bytes);
    expect(await copyVerifiedDownloadedImage(source, destination.path), isTrue);
    expect(await destination.readAsBytes(), bytes);
  });
}

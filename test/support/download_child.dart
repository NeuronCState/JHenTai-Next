// A plain Dart process that downloads with one engine, for the app-kill test.
// Usage: dart download_child.dart <dart|aria2> <url> <target> <size> <sha256>
import 'dart:io';

import 'package:jhentai/src/service/engine/aria2_downloader.dart';
import 'package:jhentai/src/service/engine/download/dart_download_engine.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';

Future<void> main(List<String> args) async {
  final Aria2DownloadEngine? aria2 =
      args[0] == 'aria2' ? Aria2DownloadEngine() : null;
  final DownloadEngine engine = aria2 ?? DartDownloadEngine();
  final DownloadHandle handle = engine.start(
    DownloadRequest(
      uris: <Uri>[Uri.parse(args[1])],
      targetFile: File(args[2]),
      expectedSize: int.parse(args[3]),
      sha256: args[4],
      proxy: const DownloadProxy.direct(),
      minSegmentSize: 1 << 20,
      headers: const <String, String>{
        'Cookie': 'session=cookie-secret-value',
        'X-Test-Secret': 'header-secret-value',
      },
    ),
  );
  handle.progress.listen((DownloadProgress progress) {
    stdout.writeln(
      'PROGRESS ${progress.receivedBytes} ${aria2?.processId ?? 0}',
    );
  });
  await handle.result;
  stdout.writeln('DONE');
  await engine.dispose();
}

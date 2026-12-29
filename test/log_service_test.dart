import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';

void main() {
  test('logging recreates its directory after logs are cleared', () async {
    final Directory temp = await Directory.systemTemp.createTemp(
      'jh-log-service',
    );
    final Directory logDirectory = Directory('${temp.path}/nested/logs');
    final LogService service = LogService()..logDirPath = logDirectory.path;

    try {
      await service.info('first');
      expect(await logDirectory.exists(), isTrue);

      await service.clear();
      expect(await logDirectory.exists(), isFalse);

      await service.info('second');
      expect(await logDirectory.exists(), isTrue);

      await service.perf('FRAME_HITCH test=true');
      final List<File> files =
          logDirectory.listSync().whereType<File>().toList();
      final File perfFile = files.firstWhere(
        (File f) => f.path.endsWith('_flutter_perf.log'),
      );
      final String perfContent = await perfFile.readAsString();
      expect(perfContent, contains('pid:$pid'));
      expect(perfContent, contains('iso:'));
      expect(perfContent, contains('FRAME_HITCH test=true'));

      await service.clear();
      expect(await logDirectory.exists(), isFalse);
    } finally {
      await service.clear();
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    }
  });
}

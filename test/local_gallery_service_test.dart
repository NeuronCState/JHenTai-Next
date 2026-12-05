import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'an unreadable child cannot prevent readable sibling galleries from loading',
    () async {
      final root = await Directory.systemTemp.createTemp('local-gallery-scan');
      addTearDown(() => root.delete(recursive: true));
      final priorSettings = downloadSetting;
      final priorPaths = pathService;
      final priorLog = log;
      addTearDown(() {
        downloadSetting = priorSettings;
        pathService = priorPaths;
        log = priorLog;
      });
      downloadSetting =
          DownloadSetting()..extraGalleryScanPath = [root.path].obs;
      pathService = _TestPathService(root)..tempDir = root;
      log = LogService();
      final denied = await Directory(p.join(root.path, 'denied')).create();
      final readable = await Directory(p.join(root.path, 'readable')).create();
      await File(p.join(readable.path, '10.jpg')).create();
      await File(p.join(readable.path, '2.jpg')).create();

      final service = LocalGalleryService(
        listDirectory: (directory) {
          if (directory.path == denied.path) {
            return Stream.error(
              FileSystemException(
                'Permission denied',
                denied.path,
                const OSError('Permission denied', 13),
              ),
            );
          }
          return directory.list();
        },
      );

      await service.refreshLocalGalleries().timeout(const Duration(seconds: 3));
      expect(service.loadingState, LoadingState.success);
      expect(service.allGalleries.map((gallery) => gallery.title), [
        'readable',
      ]);
      expect(p.basename(service.allGalleries.single.cover.path!), '2.jpg');
    },
  );
}

class _TestPathService extends PathService {
  _TestPathService(this.root);
  final Directory root;

  @override
  Directory getVisibleDir() => root;
}

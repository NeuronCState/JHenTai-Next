import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart';

import '../model/gallery_image.dart';
import '../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import '../setting/download_setting.dart';
import 'jh_service.dart';
import 'path_service.dart';
import 'log.dart';
import '../widget/loading_state_indicator.dart';
import 'archive_download_service.dart';

/// Load galleries in download directory but is not downloaded by JHenTai
LocalGalleryService localGalleryService = LocalGalleryService();

class LocalGalleryService extends GetxController with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String rootPath = '';

  // _loadGalleriesFromDisk reads downloadSetting.extraGalleryScanPath. Keep
  // this bean behind DownloadSetting when startup initialization is parallel;
  // otherwise the late field can be read before its config is initialized.
  @override
  List<JHLifeCircleBean> get initDependencies => [
    pathService,
    log,
    downloadSetting,
  ];

  LocalGalleryService({
    @visibleForTesting
    Stream<FileSystemEntity> Function(Directory)? listDirectory,
  }) : _listDirectory = listDirectory ?? ((directory) => directory.list());

  final Stream<FileSystemEntity> Function(Directory) _listDirectory;

  LocalGallerySort localGallerySort = LocalGallerySort.name;

  void setSort(LocalGallerySort sort) {
    localGallerySort = sort;
    _sortGalleries();
    update([galleryCountChangedId]);
  }

  void _sortGalleries() {
    int compare(LocalGallery a, LocalGallery b) {
      if (localGallerySort == LocalGallerySort.lastModified) {
        final byTime = b.modified.compareTo(a.modified);
        if (byTime != 0) return byTime;
      }
      return FileUtil.naturalCompare(a.title, b.title);
    }

    allGalleries.sort(compare);
    for (final galleries in path2GalleryDir.values) {
      galleries.sort(compare);
    }
  }

  LoadingState loadingState = LoadingState.idle;

  List<LocalGallery> allGalleries = [];
  Map<String, List<LocalGallery>> path2GalleryDir = {};
  Map<String, List<String>> path2SubDir = {};

  Map<int, LocalGallery> gid2EHViewerGallery = {};

  List<String> get rootDirectories => path2SubDir[rootPath] ?? [];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);

    await refreshLocalGalleries();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> refreshLocalGalleries() {
    if (loadingState == LoadingState.loading) {
      return Future.value();
    }
    loadingState = LoadingState.loading;

    int preCount = allGalleries.length;

    allGalleries.clear();
    path2GalleryDir.clear();
    path2SubDir.clear();
    update([galleryCountChangedId]);

    DateTime start = DateTime.now();
    return _loadGalleriesFromDisk().whenComplete(() {
      log.info(
        'Refresh local galleries, preCount:$preCount, newCount: ${allGalleries.length}, timeCost: ${DateTime.now().difference(start).inMilliseconds}ms',
      );
      loadingState = LoadingState.success;
      update([galleryCountChangedId]);
    });
  }

  List<GalleryImage> getGalleryImages(LocalGallery gallery) {
    List<File> imageFiles = Directory(gallery.path).listSync().whereType<File>().where((image) => FileUtil.isImageExtension(image.path)).toList()
      ..sort(FileUtil.naturalCompareFile);

    return imageFiles
        .map(
          (file) => GalleryImage(
            url: '',
            path: relative(file.path, from: pathService.getVisibleDir().path),
            downloadStatus: DownloadStatus.downloaded,
          ),
        )
        .toList();
  }

  void deleteGallery(LocalGallery gallery, String parentPath) {
    log.info('Delete local gallery: ${gallery.title}');

    Directory dir = Directory(gallery.path);

    List<File> allFiles = dir.listSync().whereType<File>().toList();
    List<File> imageFiles = dir.listSync().whereType<File>().where((image) => FileUtil.isImageExtension(image.path)).toList();
    if (allFiles.length == imageFiles.length) {
      dir.delete(recursive: true).catchError((e) {
        log.error('Delete local gallery error!', e);
        log.uploadError(e);
      });
    } else {
      for (File file in imageFiles) {
        file.delete().catchError((e) {
          log.error('Delete local gallery error!', e);
          log.uploadError(e);
        });
      }
    }

    allGalleries.removeWhere((g) => g.title == gallery.title);
    path2GalleryDir[parentPath]?.removeWhere((g) => g.title == gallery.title);

    update([galleryCountChangedId]);
  }

  Future<void> _loadGalleriesFromDisk() async {
    await Future.wait(
      downloadSetting.extraGalleryScanPath.map(
        (path) => _parseDirectory(Directory(path), true, const {}),
      ),
    );
    _sortGalleries();
  }

  Future<LocalGalleryParseResult> _parseDirectory(
    Directory directory,
    bool isRootDir,
    Set<String> ancestors,
  ) async {
    final result = LocalGalleryParseResult();
    final List<Future<LocalGalleryParseResult>> children = [];
    File? cover;
    final parentPath = isRootDir ? rootPath : directory.parent.path;

    try {
      if (!await directory.exists() ||
          await File(
            join(directory.path, GalleryDownloadService.metadataFileName),
          ).exists() ||
          await File(
            join(directory.path, ArchiveDownloadService.metadataFileName),
          ).exists()) {
        return result;
      }

      final resolvedPath = await directory.resolveSymbolicLinks();
      if (ancestors.contains(resolvedPath)) {
        return result;
      }
      final childAncestors = {...ancestors, resolvedPath};
      await for (final entity in _listDirectory(directory)) {
        if (entity is Directory) {
          children.add(_parseDirectory(entity, false, childAncestors));
        } else if (entity is File &&
            FileUtil.isImageExtension(entity.path) &&
            (cover == null || FileUtil.naturalCompareFile(entity, cover) < 0)) {
          cover = entity;
        }
      }

      if (cover != null) {
        final modified = (await directory.stat()).modified;
        _initGalleryInfoInMemory(directory, cover, parentPath, modified);
        result.isLegalGalleryDir = true;
      }
    } on FileSystemException catch (error, stackTrace) {
      await log.error(
        'Could not scan local gallery directory ${directory.path}',
        error,
        stackTrace,
      );
    }

    final subResults = await Future.wait(children);
    if (subResults.any(
      (child) => child.isLegalGalleryDir || child.isLegalNestedGalleryDir,
    )) {
      result.isLegalNestedGalleryDir = true;
      (path2SubDir[parentPath] ??= []).addIfNotExists(directory.path);
      path2SubDir[parentPath]!.sort(
        (a, b) => FileUtil.naturalCompare(
          basenameWithoutExtension(a),
          basenameWithoutExtension(b),
        ),
      );
    }
    return result;
  }

  void _initGalleryInfoInMemory(
    Directory galleryDir,
    File coverImage,
    String parentPath,
    DateTime modified,
  ) {
    LocalGallery gallery = LocalGallery(
      title: basename(galleryDir.path),
      path: galleryDir.path,
      modified: modified,
      cover: GalleryImage(
        url: '',
        path: relative(coverImage.path, from: pathService.getVisibleDir().path),
        downloadStatus: DownloadStatus.downloaded,
      ),
    );

    allGalleries.add(gallery);
    (path2GalleryDir[parentPath] ??= []).add(gallery);
  }
}

enum LocalGallerySort { name, lastModified }

class LocalGallery {
  String title;
  String path;
  GalleryImage cover;
  final DateTime modified;

  LocalGallery({
    required this.title,
    required this.path,
    required this.cover,
    DateTime? modified,
  }) : modified = modified ?? DateTime.fromMillisecondsSinceEpoch(0);
}

class LocalGalleryParseResult {
  /// has images
  bool isLegalGalleryDir = false;

  /// has subDirectory that has images
  bool isLegalNestedGalleryDir = false;
}

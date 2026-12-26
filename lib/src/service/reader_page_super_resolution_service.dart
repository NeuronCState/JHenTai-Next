import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:extended_image/extended_image.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/engine/engine.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart'
    hide SuperResolutionEngine;
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as path;

typedef ReaderPageUpscaleRunner =
    Future<String> Function(String inputPath, String outputPath);
typedef ReaderPageSourceResolver =
    Future<String?> Function(
      ReadMode mode,
      GalleryImage image,
      String galleryKey,
    );
typedef ReaderPageWholeGalleryPauser =
    Future<SuperResolutionPauseLease> Function();

/// Reader-owned single-page orchestration. It uses the existing engine
/// contract and pauses queued whole-gallery work before scheduling a page at a
/// higher priority; model loading/inference stays inside the existing adapter.
class ReaderPageSuperResolutionService {
  ReaderPageSuperResolutionService({
    ReaderPageUpscaleRunner? runner,
    ReaderPageSourceResolver? sourceResolver,
    ReaderPageWholeGalleryPauser? wholeGalleryPauser,
    String? cacheDirectoryPath,
  }) : _runner = runner ?? _runWithRegisteredEngine,
       _sourceResolver = sourceResolver,
       _wholeGalleryPauser =
           wholeGalleryPauser ??
           (() => superResolutionService.pauseAllForReaderPage()),
       _cacheDirectoryPath = cacheDirectoryPath;

  final ReaderPageUpscaleRunner _runner;
  final ReaderPageSourceResolver? _sourceResolver;
  final ReaderPageWholeGalleryPauser _wholeGalleryPauser;
  final String? _cacheDirectoryPath;
  final EHExecutor _executor = EHExecutor(concurrency: 1);
  Future<SuperResolutionPauseLease>? _wholeGalleryPauseFuture;
  int _wholeGalleryPauseUsers = 0;

  Future<String?> upscale({
    required String galleryKey,
    required int pageIndex,
    required ReadMode mode,
    required GalleryImage image,
  }) async {
    final String outputPath = outputPathFor(
      galleryKey: galleryKey,
      pageIndex: pageIndex,
      image: image,
    );
    final File output = File(outputPath);
    if (await output.exists() && await output.length() > 0) {
      return outputPath;
    }

    final String? inputPath = await (_sourceResolver ?? _resolveSource)(
      mode,
      image,
      galleryKey,
    );
    if (inputPath == null) {
      return null;
    }

    bool pauseAcquired = false;
    try {
      await _acquireWholeGalleryPause();
      pauseAcquired = true;
      return await _executor.scheduleTask(
        -100,
        () => _runner(inputPath, outputPath),
      );
    } on Object catch (error) {
      _warnSafely('Reader page super-resolution failed: $error');
      return null;
    } finally {
      if (pauseAcquired) {
        try {
          await _releaseWholeGalleryPause();
        } on Object catch (error, stack) {
          _warnSafely(
            'Failed to resume whole-gallery super-resolution after reader task\n$stack',
            error,
          );
        }
      }
    }
  }

  /// A logger that is not initialised (or whose disk is full) must not turn a
  /// handled failure into an uncaught one or skip releasing the pause lease.
  static void _warnSafely(String message, [Object? error]) {
    unawaited(
      Future<void>.sync(
        () => log.warning(message, error, error != null),
      ).catchError((Object _) {}),
    );
  }

  Future<void> _acquireWholeGalleryPause() async {
    _wholeGalleryPauseUsers++;
    _wholeGalleryPauseFuture ??= _wholeGalleryPauser();
    try {
      await _wholeGalleryPauseFuture;
    } on Object {
      _wholeGalleryPauseUsers--;
      if (_wholeGalleryPauseUsers == 0) {
        _wholeGalleryPauseFuture = null;
      }
      rethrow;
    }
  }

  Future<void> _releaseWholeGalleryPause() async {
    if (_wholeGalleryPauseUsers == 0) {
      return;
    }
    _wholeGalleryPauseUsers--;
    if (_wholeGalleryPauseUsers > 0) {
      return;
    }
    final Future<SuperResolutionPauseLease>? pauseFuture =
        _wholeGalleryPauseFuture;
    _wholeGalleryPauseFuture = null;
    final SuperResolutionPauseLease? pauseLease = await pauseFuture;
    await pauseLease?.resume();
  }

  Future<void> dispose() => _executor.close();

  String outputPathFor({
    required String galleryKey,
    required int pageIndex,
    required GalleryImage image,
    String extension = 'webp',
  }) {
    final String sourceIdentity =
        '${image.imageHash ?? image.url}|${image.path ?? ''}|${superResolutionSetting.onnxModelId.value}';
    final String key =
        sha256
            .convert('$galleryKey|$pageIndex|$sourceIdentity'.codeUnits)
            .toString();
    return path.join(
      _cacheDirectoryPath ?? pathService.tempDir.path,
      'reader-super-resolution',
      '$key.$extension',
    );
  }

  Future<String?> _resolveSource(
    ReadMode mode,
    GalleryImage image,
    String galleryKey,
  ) async {
    if (image.path != null) {
      final String sourcePath = switch (mode) {
        ReadMode.downloaded =>
          DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
            image.path!,
          ),
        ReadMode.archive || ReadMode.local => path.join(
          pathService.getVisibleDir().path,
          image.path!,
        ),
        ReadMode.online => image.path!,
      };
      if (await File(sourcePath).exists()) {
        return sourcePath;
      }
    }
    if (mode != ReadMode.online || image.url.isEmpty) {
      return null;
    }

    final bytes = await getNetworkImageData(effectiveEHImageUrl(image.url));
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    final String inputPath = path.join(
      _cacheDirectoryPath ?? pathService.tempDir.path,
      'reader-super-resolution',
      'inputs',
      '${sha256.convert('$galleryKey|${image.url}'.codeUnits)}.input',
    );
    final File input = File(inputPath);
    await input.parent.create(recursive: true);
    if (!await input.exists()) {
      await input.writeAsBytes(bytes, flush: true);
    }
    return input.path;
  }

  static Future<String> _runWithRegisteredEngine(
    String inputPath,
    String outputPath,
  ) async {
    final SuperResolutionEngine? engine = engineRegistry.findSuperResolution(
      'onnx-super-resolution',
    );
    if (engine == null || !engine.isReady) {
      throw StateError('Reader page super-resolution engine is unavailable');
    }
    final int scale = OnnxModelStore.instance.superResolutionScaleFor(
      superResolutionSetting.onnxModelId.value,
    );
    final EngineTask<String> task = engine.upscale(
      ImageProcessingRequest(
        imagePath: inputPath,
        outputPath: outputPath,
        configuration: <String, dynamic>{
          'maxOutputLongEdge':
              (Platform.isIOS || Platform.isAndroid) ? 4200 : 5600,
        },
      ),
      scale: scale,
    );
    return task.future;
  }
}

ReaderPageSuperResolutionService readerPageSuperResolutionService =
    ReaderPageSuperResolutionService();

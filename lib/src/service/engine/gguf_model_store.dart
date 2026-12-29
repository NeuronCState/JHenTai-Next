import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../path_service.dart';
import 'download/app_download_proxy.dart';
import 'download/dart_download_engine.dart';
import 'download/download_engine.dart';
import 'download/download_files.dart';
import 'download/selecting_download_engine.dart';
import 'engine_contract.dart';
import 'local_translation_model_catalog.dart';
import 'model_catalog.dart';

typedef GgufDiskSpaceProbe = Future<int?> Function(String path);

class GgufDownloadProgress {
  const GgufDownloadProgress({
    required this.artifactId,
    required this.receivedBytes,
    required this.artifactTotalBytes,
    required this.totalReceivedBytes,
    required this.totalBytes,
    this.speedBytesPerSecond = 0,
  });

  final String artifactId;
  final int receivedBytes;
  final int artifactTotalBytes;
  final int totalReceivedBytes;
  final int totalBytes;

  /// Smoothed transfer rate in bytes/second, 0 until the first delta is known.
  final double speedBytesPerSecond;
}

/// Thrown by [GgufModelStore.download] after [GgufModelStore.cancel].
class GgufModelDownloadCancelled implements Exception {
  const GgufModelDownloadCancelled();

  @override
  String toString() => 'GGUF model download cancelled';
}

/// Resumable, hash-checked storage for the GGUF translation catalog.
///
/// A failed or cancelled request intentionally leaves partial data under
/// `.partial/<model>/` in place.
/// A successful set is moved into the final model directory in one rename, so
/// an update cannot expose a half-installed model to an engine process.
class GgufModelStore {
  GgufModelStore({
    ModelCatalog? catalog,
    Directory? rootDirectory,
    HttpClient? client,
    GgufDiskSpaceProbe? diskSpaceProbe,
    DownloadEngine? engine,
  }) : catalog = catalog ?? LocalTranslationModelCatalog(),
       _rootDirectory = rootDirectory,
       _usesInjectedClient = client != null,
       _client = client ?? HttpClient(),
       _engine =
           engine ??
           (client == null
               ? SelectingDownloadEngine.shared
               : DartDownloadEngine(
                 clientFactory: (_) => client,
                 closesClients: false,
               )),
       _diskSpaceProbe = diskSpaceProbe ?? _defaultDiskSpaceProbe;

  static GgufModelStore? _instance;

  static GgufModelStore get instance =>
      _instance ??= GgufModelStore(catalog: LocalTranslationModelCatalog());

  final ModelCatalog catalog;
  final Directory? _rootDirectory;
  final bool _usesInjectedClient;
  final HttpClient _client;
  final DownloadEngine _engine;
  HttpClient? _directClient;
  final GgufDiskSpaceProbe _diskSpaceProbe;

  HttpClient _clientForUrl(String url) {
    if (_usesInjectedClient) {
      return _client;
    }
    final Uri? uri = Uri.tryParse(url);
    if (uri != null && uri.host.toLowerCase().contains('modelscope.cn')) {
      return _directClient ??=
          (HttpClient()..findProxy = (Uri _) => 'DIRECT');
    }
    return _client;
  }
  final Map<String, DownloadHandle> _activeDownloads =
      <String, DownloadHandle>{};
  final Set<String> _cancelledModels = <String>{};

  /// Maximum parallel range connections per artifact. Small files use fewer so
  /// short downloads stay simple.
  static const int _parallelChunks = 4;
  static const int _minChunkBytes = 16 * 1024 * 1024;

  Directory get rootDirectory {
    final Directory? explicit = _rootDirectory;
    if (explicit != null) return explicit;
    try {
      return Directory(p.join(pathService.jhTranslationModelDir.path, 'gguf'));
    } on Object {
      throw StateError(
        'PathService must be initialized before using the GGUF model store.',
      );
    }
  }

  Future<ModelInstallState> installState(String modelId) async {
    final ModelDescriptor model = _model(modelId);
    final Directory directory = _finalDirectory(model.id);
    final File marker = File(p.join(directory.path, 'install.json'));
    if (!await marker.exists()) return ModelInstallState.notInstalled;
    try {
      final Map<dynamic, dynamic> record =
          jsonDecode(await marker.readAsString()) as Map<dynamic, dynamic>;
      if (record['fingerprint'] != model.fingerprint) {
        return ModelInstallState.invalid;
      }
      final List<dynamic> files = record['files'] as List<dynamic>? ?? const [];
      for (final ModelArtifactDescriptor artifact in model.artifacts) {
        final File file = File(p.join(directory.path, artifact.fileName));
        final Map<dynamic, dynamic>? saved = files
            .whereType<Map>()
            .cast<Map<dynamic, dynamic>?>()
            .firstWhere(
              (Map<dynamic, dynamic>? item) =>
                  item?['id']?.toString() == artifact.id,
              orElse: () => null,
            );
        if (saved == null || !await file.exists()) {
          return ModelInstallState.invalid;
        }
        final int expected = (saved['sizeBytes'] as num?)?.toInt() ?? -1;
        if (expected <= 0 || await file.length() != expected) {
          return ModelInstallState.invalid;
        }
      }
      return ModelInstallState.ready;
    } on Object {
      return ModelInstallState.invalid;
    }
  }

  /// Validates a model immediately before a runtime loads it. The files are
  /// hashed only when they changed since the last successful check. The fast [installState] check is suitable for UI.
  Future<void> validateInstalled(String modelId) async {
    final ModelDescriptor model = _model(modelId);
    if (await installState(modelId) != ModelInstallState.ready) {
      throw StateError('GGUF model is not installed: $modelId');
    }
    final Directory directory = _finalDirectory(model.id);
    final File record = File(p.join(directory.path, _verifiedFileName));
    final Map<String, dynamic> verified =
        await readJsonFile(record) ?? <String, dynamic>{};
    bool changed = false;
    for (final ModelArtifactDescriptor artifact in model.artifacts) {
      final File file = File(p.join(directory.path, artifact.fileName));
      final String expected = artifact.sha256.toLowerCase();
      final String entry = '${await fileStamp(file)}:$expected';
      if (verified[artifact.id] == entry) {
        continue;
      }
      if (await fileSha256(file.path) != expected) {
        throw StateError('SHA-256 mismatch for ${artifact.fileName}.');
      }
      verified[artifact.id] = entry;
      changed = true;
    }
    if (changed) {
      await _saveVerified(record, verified);
    }
  }

  static const String _verifiedFileName = 'verified.json';

  Future<void> _saveVerified(File record, Map<String, dynamic> value) async {
    try {
      await writeJsonFile(record, value);
    } on FileSystemException {
      // Only costs another hash next time.
    }
  }

  bool isInstalledSync(String modelId) {
    try {
      final ModelDescriptor model = _model(modelId);
      final Directory directory = _finalDirectory(model.id);
      final File marker = File(p.join(directory.path, 'install.json'));
      if (!marker.existsSync()) return false;
      final Map<dynamic, dynamic> record =
          jsonDecode(marker.readAsStringSync()) as Map<dynamic, dynamic>;
      if (record['fingerprint'] != model.fingerprint) return false;
      for (final ModelArtifactDescriptor artifact in model.artifacts) {
        if (!File(p.join(directory.path, artifact.fileName)).existsSync()) {
          return false;
        }
      }
      return true;
    } on Object {
      return false;
    }
  }

  String artifactPath(String modelId, String artifactId) {
    final ModelDescriptor model = _model(modelId);
    final ModelArtifactDescriptor artifact = model.artifacts.firstWhere(
      (ModelArtifactDescriptor item) => item.id == artifactId,
      orElse: () => throw ArgumentError.value(artifactId, 'artifactId'),
    );
    return p.join(_finalDirectory(model.id).path, artifact.fileName);
  }

  Future<void> download(
    String modelId, {
    String? sourceId,
    bool forceUpdate = false,
    void Function(GgufDownloadProgress progress)? onProgress,
    void Function()? onVerifying,
  }) async {
    final ModelDescriptor model = _model(modelId);
    _cancelledModels.remove(modelId);
    if (!forceUpdate &&
        await installState(modelId) == ModelInstallState.ready) {
      return;
    }
    final Directory partial = _partialDirectory(model.id);
    await partial.create(recursive: true);
    final List<_ArtifactPlan> plans = <_ArtifactPlan>[];
    for (final ModelArtifactDescriptor artifact in model.artifacts) {
      final List<ModelSourceDescriptor> candidates = _candidateSources(
        artifact,
        sourceId,
      );
      ModelSourceDescriptor? selectedSource;
      int total = artifact.sizeBytes;
      if (total > 0) {
        selectedSource = candidates.first;
      } else {
        Object? lastError;
        for (final ModelSourceDescriptor candidate in candidates) {
          try {
            final int length = await _resolveRemoteLength(candidate.url);
            if (length > 0) {
              selectedSource = candidate;
              total = length;
              break;
            }
          } on Object catch (error) {
            lastError = error;
          }
        }
        if (selectedSource == null) {
          if (lastError != null) {
            throw lastError;
          }
          throw StateError(
            'The source did not expose a usable Content-Length: ${candidates.first.url}',
          );
        }
      }
      final File target = File(p.join(partial.path, artifact.fileName));
      final List<DownloadSeed> seeds = await _legacySeeds(target, total);
      int existing = 0;
      if (await target.exists() && await target.length() == total) {
        existing = total;
      } else {
        existing = await _engine.partialBytes(target);
        for (final DownloadSeed seed in seeds) {
          existing += await seed.file.length();
        }
      }
      plans.add(
        _ArtifactPlan(
          artifact: artifact,
          source: selectedSource,
          target: target,
          seeds: seeds,
          existingBytes: existing > total ? total : existing,
          totalBytes: total,
        ),
      );
    }

    final int requiredBytes = plans.fold<int>(
      0,
      (int total, _ArtifactPlan plan) =>
          total + plan.totalBytes - plan.existingBytes,
    );
    final int? freeBytes = await _diskSpaceProbe(rootDirectory.path);
    if (freeBytes != null && freeBytes < requiredBytes + _safetyReserveBytes) {
      throw StateError(
        'Insufficient disk space: need $requiredBytes bytes plus reserve, have $freeBytes bytes.',
      );
    }

    final Map<String, int> received = <String, int>{
      for (final _ArtifactPlan plan in plans)
        plan.artifact.id: plan.existingBytes,
    };
    final int totalBytes = plans.fold<int>(
      0,
      (int total, _ArtifactPlan plan) => total + plan.totalBytes,
    );
    DateTime? lastSpeedTime;
    int lastSpeedBytes = 0;
    double speedBytesPerSecond = 0;
    for (final _ArtifactPlan plan in plans) {
      await _downloadArtifact(
        modelId,
        plan,
        onProgress: (int value) {
          received[plan.artifact.id] = value;
          final int totalReceived = received.values.fold<int>(
            0,
            (int sum, int item) => sum + item,
          );
          // Smooth instantaneous rate so the label isn't jittery: EMA of the
          // byte delta over the wall-clock time since the previous callback.
          final DateTime now = DateTime.now();
          if (lastSpeedTime != null) {
            final double elapsed =
                now.difference(lastSpeedTime!).inMilliseconds / 1000.0;
            if (elapsed > 0) {
              final double instant = (totalReceived - lastSpeedBytes) / elapsed;
              speedBytesPerSecond = speedBytesPerSecond == 0
                  ? instant
                  : speedBytesPerSecond * 0.7 + instant * 0.3;
            }
          }
          lastSpeedTime = now;
          lastSpeedBytes = totalReceived;
          onProgress?.call(
            GgufDownloadProgress(
              artifactId: plan.artifact.id,
              receivedBytes: value,
              artifactTotalBytes: plan.totalBytes,
              totalReceivedBytes: totalReceived,
              totalBytes: totalBytes,
              speedBytesPerSecond: speedBytesPerSecond,
            ),
          );
        },
        onVerifying: onVerifying,
      );
    }

    await File(p.join(partial.path, 'install.json')).writeAsString(
      jsonEncode(<String, dynamic>{
        'fingerprint': model.fingerprint,
        'files': plans
            .map(
              (_ArtifactPlan plan) => <String, dynamic>{
                'id': plan.artifact.id,
                'fileName': plan.artifact.fileName,
                'sizeBytes': plan.totalBytes,
                'sha256': plan.artifact.sha256,
              },
            )
            .toList(growable: false),
      }),
      flush: true,
    );
    // The downloads were hashed just now; the first use need not repeat it.
    await _saveVerified(
      File(p.join(partial.path, _verifiedFileName)),
      <String, dynamic>{
        for (final _ArtifactPlan plan in plans)
          plan.artifact.id:
              '${await fileStamp(plan.target)}:'
              '${plan.artifact.sha256.toLowerCase()}',
      },
    );
    await _promote(partial, _finalDirectory(model.id));
  }

  Future<void> cancel(String modelId) async {
    _cancelledModels.add(modelId);
    await _activeDownloads[modelId]?.cancel(keepPartial: true);
  }

  Future<void> delete(String modelId) async {
    final ModelDescriptor model = _model(modelId);
    await cancel(modelId);
    final Directory finalDirectory = _finalDirectory(model.id);
    final Directory partialDirectory = _partialDirectory(model.id);
    if (await finalDirectory.exists())
      await finalDirectory.delete(recursive: true);
    if (await partialDirectory.exists()) {
      await partialDirectory.delete(recursive: true);
    }
  }

  Future<void> _downloadArtifact(
    String modelId,
    _ArtifactPlan plan, {
    required void Function(int receivedBytes) onProgress,
    void Function()? onVerifying,
  }) async {
    if (_cancelledModels.contains(modelId)) {
      throw const GgufModelDownloadCancelled();
    }
    final Uri uri = Uri.parse(plan.source.url);
    final DownloadHandle handle = _engine.start(
      DownloadRequest(
        uris: <Uri>[uri],
        targetFile: plan.target,
        proxy: appDownloadProxyFor(
          uri,
          bypassProxy: uri.host.toLowerCase().contains('modelscope.cn'),
        ),
        expectedSize: plan.totalBytes,
        sha256: plan.artifact.sha256,
        maxConnections: _parallelChunks,
        minSegmentSize: _minChunkBytes,
        seeds: plan.seeds,
      ),
    );
    _activeDownloads[modelId] = handle;
    final StreamSubscription<DownloadProgress> subscription = handle.progress
        .listen((DownloadProgress progress) {
          onProgress(progress.receivedBytes);
          if (progress.status == DownloadStatus.verifying) {
            onVerifying?.call();
          }
        });
    try {
      await handle.result;
      onProgress(plan.totalBytes);
    } on DownloadCancelledException {
      throw const GgufModelDownloadCancelled();
    } on DownloadChecksumException catch (error) {
      throw StateError(
        'Integrity check failed for ${plan.artifact.fileName}: ${error.message}',
      );
    } on DownloadException catch (error) {
      throw StateError(
        'Failed to download ${plan.artifact.fileName}: ${error.message}',
      );
    } finally {
      await subscription.cancel();
      _activeDownloads.remove(modelId);
    }
  }

  /// Partial files written by the previous downloader: per-range
  /// `.part.<i>` chunks, or a whole `.part`.
  Future<List<DownloadSeed>> _legacySeeds(File target, int total) async {
    final File part = File('${target.path}.part');
    final File control = File('${part.path}.aria2');
    if (await control.exists()) {
      // A sparse aria2 file: its length says nothing about its content.
      await control.delete();
      if (await part.exists()) await part.delete();
    }
    final int count = (total ~/ _minChunkBytes).clamp(1, _parallelChunks);
    final int chunkSize = (total / count).ceil();
    final List<DownloadSeed> seeds = <DownloadSeed>[];
    for (int index = 0; index < count; index++) {
      final File chunk = File('${part.path}.$index');
      if (await chunk.exists()) {
        seeds.add(DownloadSeed(file: chunk, offset: index * chunkSize));
      }
    }
    if (seeds.isEmpty && await part.exists() && await part.length() == total) {
      seeds.add(DownloadSeed(file: part, offset: 0));
    }
    return seeds;
  }

  Future<int> _resolveRemoteLength(String url) async {
    final HttpClient client = _clientForUrl(url);
    final HttpClientRequest head = await client.openUrl(
      'HEAD',
      Uri.parse(url),
    );
    final HttpClientResponse headResponse = await head.close();
    final int headLength = headResponse.contentLength;
    await headResponse.drain<void>();
    if (headResponse.statusCode >= 200 &&
        headResponse.statusCode < 400 &&
        headLength > 0) {
      return headLength;
    }
    final HttpClientRequest probe = await client.getUrl(Uri.parse(url));
    probe.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final HttpClientResponse probeResponse = await probe.close();
    final int? fromRange = _contentRangeTotal(
      probeResponse.headers.value(HttpHeaders.contentRangeHeader),
    );
    await probeResponse.drain<void>();
    if (fromRange != null && fromRange > 0) return fromRange;
    if (probeResponse.contentLength > 0) return probeResponse.contentLength;
    throw StateError('Unable to resolve remote file length: $url');
  }

  Future<void> _promote(Directory partial, Directory destination) async {
    final Directory root = rootDirectory;
    final Directory? backup =
        await destination.exists()
            ? Directory(
              p.join(
                root.path,
                '.backup-${p.basename(destination.path)}-${DateTime.now().microsecondsSinceEpoch}',
              ),
            )
            : null;
    if (backup != null) await destination.rename(backup.path);
    try {
      await partial.rename(destination.path);
      if (backup != null && await backup.exists()) {
        await backup.delete(recursive: true);
      }
    } catch (_) {
      if (backup != null &&
          await backup.exists() &&
          !await destination.exists()) {
        await backup.rename(destination.path);
      }
      rethrow;
    }
  }

  ModelDescriptor _model(String modelId) =>
      catalog.find(modelId) ??
      (throw ArgumentError.value(modelId, 'modelId', 'Unknown GGUF model.'));

  List<ModelSourceDescriptor> _candidateSources(
    ModelArtifactDescriptor artifact,
    String? sourceId,
  ) {
    if (artifact.sources.isEmpty) {
      throw StateError('No verified source for ${artifact.fileName}.');
    }
    if (sourceId != null) {
      return <ModelSourceDescriptor>[
        artifact.sources.firstWhere(
          (ModelSourceDescriptor source) => source.id == sourceId,
          orElse:
              () =>
                  throw StateError(
                    'Unknown source $sourceId for ${artifact.fileName}.',
                  ),
        ),
      ];
    }
    final List<ModelSourceDescriptor> modelScopeSources =
        <ModelSourceDescriptor>[];
    final List<ModelSourceDescriptor> otherSources = <ModelSourceDescriptor>[];
    for (final ModelSourceDescriptor source in artifact.sources) {
      if (source.id == 'modelscope' || source.url.contains('modelscope.cn')) {
        modelScopeSources.add(source);
      } else {
        otherSources.add(source);
      }
    }
    return <ModelSourceDescriptor>[...modelScopeSources, ...otherSources];
  }

  Directory _finalDirectory(String modelId) =>
      Directory(p.join(rootDirectory.path, modelId));

  Directory _partialDirectory(String modelId) =>
      Directory(p.join(rootDirectory.path, '.partial', modelId));

  static int? _contentRangeTotal(String? value) {
    if (value == null) return null;
    final RegExpMatch? match = RegExp(r'/([0-9]+)$').firstMatch(value);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static Future<int?> _defaultDiskSpaceProbe(String path) async {
    if (Platform.isAndroid || Platform.isIOS) return null;
    try {
      final ProcessResult result = await Process.run('df', <String>[
        '-Pk',
        path,
      ]);
      if (result.exitCode != 0) return null;
      final List<String> lines = result.stdout.toString().trim().split('\n');
      if (lines.length < 2) return null;
      final List<String> fields = lines.last.trim().split(RegExp(r'\s+'));
      if (fields.length < 4) return null;
      final int? availableKiB = int.tryParse(fields[3]);
      return availableKiB == null ? null : availableKiB * 1024;
    } on Object {
      return null;
    }
  }

  static const int _safetyReserveBytes = 64 * 1024 * 1024;
}

class _ArtifactPlan {
  const _ArtifactPlan({
    required this.artifact,
    required this.source,
    required this.target,
    required this.seeds,
    required this.existingBytes,
    required this.totalBytes,
  });

  final ModelArtifactDescriptor artifact;
  final ModelSourceDescriptor source;
  final File target;
  final List<DownloadSeed> seeds;
  final int existingBytes;
  final int totalBytes;
}

class GgufModelDownloadManager implements ModelDownloadManager {
  GgufModelDownloadManager({GgufModelStore? store})
    : _store = store ?? GgufModelStore.instance;

  final GgufModelStore _store;
  final Map<String, String> _taskModels = <String, String>{};

  @override
  EngineTask<ModelInstallResult> download(String modelId, {String? sourceId}) =>
      _start(modelId, sourceId: sourceId, forceUpdate: false);

  @override
  EngineTask<ModelInstallResult> update(String modelId, {String? sourceId}) =>
      _start(modelId, sourceId: sourceId, forceUpdate: true);

  EngineTask<ModelInstallResult> _start(
    String modelId, {
    required String? sourceId,
    required bool forceUpdate,
  }) {
    final EngineTask<ModelInstallResult> task = EngineTask.start(
      operation: (EngineTaskContext context) async {
        final subscription = context.cancellation.onCancel.listen(
          (_) => _store.cancel(modelId),
        );
        try {
          await _store.download(
            modelId,
            sourceId: sourceId,
            forceUpdate: forceUpdate,
            onProgress: (GgufDownloadProgress progress) {
              final double fraction =
                  progress.totalBytes == 0
                      ? 0
                      : progress.totalReceivedBytes / progress.totalBytes;
              context.report(
                EngineTaskStage.processing,
                fraction,
                message: progress.artifactId,
                speedBytesPerSecond: progress.speedBytesPerSecond,
              );
            },
          );
          context.report(EngineTaskStage.finalizing, 1);
          return ModelInstallResult(
            modelId: modelId,
            state: ModelInstallState.ready,
          );
        } on StateError catch (error) {
          throw EngineException(
            code: 'download_failed',
            message: error.message,
            engineId: 'gguf-model-download',
            cause: error,
          );
        } finally {
          await subscription.cancel();
        }
      },
    );
    _taskModels[task.id] = modelId;
    task.future.then<void>(
      (_) => _taskModels.remove(task.id),
      onError: (Object _, StackTrace __) => _taskModels.remove(task.id),
    );
    return task;
  }

  @override
  Future<void> cancel(String taskId) async {
    final String? modelId = _taskModels[taskId];
    if (modelId != null) await _store.cancel(modelId);
  }

  @override
  Future<void> delete(String modelId) => _store.delete(modelId);
}

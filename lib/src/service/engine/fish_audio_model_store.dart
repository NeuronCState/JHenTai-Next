import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../path_service.dart';
import 'aria2_downloader.dart';
import 'fish_audio_model_catalog.dart';
import 'model_catalog.dart';

typedef FishAudioHttpClientFactory =
    HttpClient Function({required bool bypassProxy});

typedef FishAudioDiskSpaceProbe = Future<int?> Function(String path);

class FishAudioDownloadProgress {
  const FishAudioDownloadProgress({
    required this.modelId,
    required this.receivedBytes,
    required this.totalBytes,
    required this.speedBytesPerSecond,
    required this.currentFile,
    required this.usingMirror,
    required this.activeHost,
    required this.threads,
    required this.completedFiles,
    required this.totalFiles,
  });

  final String modelId;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSecond;
  final String currentFile;
  final bool usingMirror;
  final String activeHost;
  final int threads;
  final int completedFiles;
  final int totalFiles;

  double get fraction =>
      totalBytes <= 0 ? 0 : (receivedBytes / totalBytes).clamp(0.0, 1.0);
}

class FishAudioModelDownloadCancelled implements Exception {
  const FishAudioModelDownloadCancelled();

  @override
  String toString() => 'Fish Audio model download cancelled';
}

class _RepoFileEntry {
  const _RepoFileEntry({
    required this.relativePath,
    required this.sizeBytes,
    this.sha256,
  });

  final String relativePath;
  final int sizeBytes;
  final String? sha256;
}

enum _FishSourceKind { modelScope, hfMirror, huggingFace }

class _ResolvedSource {
  const _ResolvedSource({
    required this.kind,
    required this.usingMirror,
    required this.bypassProxy,
    required this.host,
    required this.baseUrlOverride,
    required this.files,
  });

  final _FishSourceKind kind;
  final bool usingMirror;
  final bool bypassProxy;
  final String host;
  final String? baseUrlOverride;
  final List<_RepoFileEntry> files;

  String fileUrlFor(FishAudioModelDescriptor model, String relativePath) =>
      switch (kind) {
        _FishSourceKind.modelScope => model.resolveModelScopeFileUrl(
          relativePath,
          baseUrlOverride: baseUrlOverride,
        ),
        _FishSourceKind.hfMirror => model.resolveFileUrl(
          relativePath,
          useMirror: true,
          baseUrlOverride: baseUrlOverride,
        ),
        _FishSourceKind.huggingFace => model.resolveFileUrl(
          relativePath,
          useMirror: false,
          baseUrlOverride: baseUrlOverride,
        ),
      };
}

/// Multi-threaded, resumable, mirror-first downloader and configuration store
/// for Fish Audio 3 (Drama 3) and Fish Audio 2 (S2-Pro) repositories.
///
/// When fetching from domestic mirrors (`hf-mirror.com`) and
/// [bypassProxyForMirror] is enabled, the created [HttpClient] explicitly sets
/// `findProxy = (uri) => 'DIRECT'` so system and app proxies are bypassed.
class FishAudioModelStore {
  FishAudioModelStore({
    Directory? rootDirectory,
    FishAudioHttpClientFactory? clientFactory,
    FishAudioDiskSpaceProbe? diskSpaceProbe,
    this.modelScopeBaseUrlOverride,
    this.mirrorBaseUrlOverride,
    this.upstreamBaseUrlOverride,
    this.minChunkBytes = defaultMinChunkBytes,
    this.safetyReserveBytes = defaultSafetyReserveBytes,
  }) : _rootDirectory = rootDirectory,
       _usesInjectedClientFactory = clientFactory != null,
       _clientFactory = clientFactory ?? defaultHttpClientFactory,
       _diskSpaceProbe = diskSpaceProbe ?? _defaultDiskSpaceProbe;

  static FishAudioModelStore? _instance;

  static FishAudioModelStore get instance => _instance ??= FishAudioModelStore();

  static const int defaultMinChunkBytes = 16 * 1024 * 1024;
  static const int defaultSafetyReserveBytes = 256 * 1024 * 1024;
  static const String installMarkerFileName = 'install.json';
  static const String runtimeConfigFileName = 'fish_audio_config.json';

  final Directory? _rootDirectory;
  final bool _usesInjectedClientFactory;
  final FishAudioHttpClientFactory _clientFactory;
  final FishAudioDiskSpaceProbe _diskSpaceProbe;
  final String? modelScopeBaseUrlOverride;
  final String? mirrorBaseUrlOverride;
  final String? upstreamBaseUrlOverride;
  final int minChunkBytes;
  final int safetyReserveBytes;

  final Map<String, Set<HttpClientRequest>> _activeRequests =
      <String, Set<HttpClientRequest>>{};
  final Map<String, Set<Process>> _activeProcesses = <String, Set<Process>>{};
  final Set<String> _cancelledModels = <String>{};

  static HttpClient defaultHttpClientFactory({required bool bypassProxy}) {
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    if (bypassProxy) {
      client.findProxy = (Uri uri) => 'DIRECT';
    }
    return client;
  }

  Directory get rootDirectory {
    final Directory? explicit = _rootDirectory;
    if (explicit != null) return explicit;
    try {
      return pathService.jhFishAudioModelDir;
    } on Object {
      throw StateError(
        'PathService must be initialized before using FishAudioModelStore.',
      );
    }
  }

  Directory modelDirectory(String modelId) =>
      Directory(p.join(rootDirectory.path, modelId));

  Directory _partialDirectory(String modelId) =>
      Directory(p.join(rootDirectory.path, '.partial', modelId));

  File configFile(String modelId) =>
      File(p.join(modelDirectory(modelId).path, runtimeConfigFileName));

  Future<ModelInstallState> installState(String modelId) async {
    final FishAudioModelDescriptor? model = FishAudioModelCatalog.find(modelId);
    if (model == null) return ModelInstallState.notInstalled;
    final Directory dir = modelDirectory(modelId);
    final File marker = File(p.join(dir.path, installMarkerFileName));
    if (!await marker.exists()) return ModelInstallState.notInstalled;
    try {
      final Map<String, dynamic> record =
          jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
      if (record['modelId'] != modelId || record['repoId'] != model.repoId) {
        return ModelInstallState.invalid;
      }
      final List<dynamic> files =
          record['files'] as List<dynamic>? ?? const <dynamic>[];
      if (files.isEmpty) return ModelInstallState.invalid;
      for (final dynamic item in files) {
        if (item is! Map) return ModelInstallState.invalid;
        final String relPath = item['path']?.toString() ?? '';
        final int expectedSize = (item['sizeBytes'] as num?)?.toInt() ?? -1;
        if (relPath.isEmpty || _isUnsafeRelativePath(relPath)) {
          return ModelInstallState.invalid;
        }
        final File target = File(
          p.joinAll(<String>[dir.path, ...relPath.split('/')]),
        );
        if (!await target.exists()) return ModelInstallState.invalid;
        if (expectedSize >= 0 && await target.length() != expectedSize) {
          return ModelInstallState.invalid;
        }
      }
      return ModelInstallState.ready;
    } on Object {
      return ModelInstallState.invalid;
    }
  }

  Future<Map<String, dynamic>?> readInstallRecord(String modelId) async {
    final File marker = File(
      p.join(modelDirectory(modelId).path, installMarkerFileName),
    );
    if (!await marker.exists()) return null;
    try {
      return jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
    } on Object {
      return null;
    }
  }

  Future<File> writeRuntimeConfig(
    FishAudioModelDescriptor model, {
    required String endpointUrl,
  }) async {
    final Directory dir = modelDirectory(model.id);
    await dir.create(recursive: true);
    final Uri? parsed = Uri.tryParse(endpointUrl);
    final int port =
        parsed != null && parsed.hasPort ? parsed.port : 8080;
    final File file = configFile(model.id);
    final Map<String, dynamic> config = <String, dynamic>{
      'modelId': model.id,
      'displayName': model.displayName,
      'generation': model.generation.name,
      'runtime': model.runtimeKind.name,
      'repoId': model.repoId,
      'modelDir': dir.path,
      'endpointUrl': endpointUrl,
      'launchCommand': model.buildLaunchCommand(modelDir: dir.path, port: port),
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    };
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(config),
      flush: true,
    );
    return file;
  }

  Future<void> download(
    String modelId, {
    bool preferDomesticMirror = true,
    bool bypassProxyForMirror = true,
    int threads = 6,
    bool autoConfigure = true,
    String endpointUrl = 'http://127.0.0.1:8080',
    void Function(FishAudioDownloadProgress progress)? onProgress,
  }) async {
    final FishAudioModelDescriptor model =
        FishAudioModelCatalog.find(modelId) ??
        (throw ArgumentError.value(
          modelId,
          'modelId',
          'Unknown Fish Audio model.',
        ));
    final int effectiveThreads = threads.clamp(1, 16);
    _cancelledModels.remove(modelId);

    final _ResolvedSource resolved = await _resolveSourceAndFiles(
      model,
      preferDomesticMirror: preferDomesticMirror,
      bypassProxyForMirror: bypassProxyForMirror,
      threads: effectiveThreads,
    );

    final Directory partial = _partialDirectory(modelId);
    await partial.create(recursive: true);

    final int totalBytes = resolved.files.fold<int>(
      0,
      (int sum, _RepoFileEntry f) => sum + f.sizeBytes,
    );

    int existingBytes = 0;
    for (final _RepoFileEntry entry in resolved.files) {
      existingBytes += await _existingBytesForFile(
        partial,
        entry,
        effectiveThreads,
      );
    }

    final int remainingBytes = math.max(0, totalBytes - existingBytes);
    final int? freeBytes = await _diskSpaceProbe(rootDirectory.path);
    if (freeBytes != null &&
        freeBytes < remainingBytes + safetyReserveBytes) {
      throw StateError(
        'Insufficient disk space: need $remainingBytes bytes plus reserve, have $freeBytes bytes.',
      );
    }

    final HttpClient client = _clientFactory(
      bypassProxy: resolved.bypassProxy,
    );
    client.maxConnectionsPerHost = math.max(effectiveThreads, 4);

    int receivedTotal = existingBytes;
    int completedFiles = 0;
    String currentFile = resolved.files.first.relativePath;
    DateTime? lastSpeedTime;
    DateTime lastEmitTime = DateTime.fromMillisecondsSinceEpoch(0);
    int lastSpeedBytes = existingBytes;
    double speedBps = 0;

    void emitProgress({
      String? fileName,
      double? speedOverride,
      bool force = false,
    }) {
      if (fileName != null) {
        currentFile = fileName;
      }
      final DateTime now = DateTime.now();
      if (!force && now.difference(lastEmitTime).inMilliseconds < 250) {
        return;
      }
      lastEmitTime = now;
      if (speedOverride != null && speedOverride >= 0) {
        speedBps =
            speedBps == 0 ? speedOverride : speedBps * 0.6 + speedOverride * 0.4;
        lastSpeedTime = now;
        lastSpeedBytes = receivedTotal;
      } else if (lastSpeedTime != null) {
        final double elapsed =
            now.difference(lastSpeedTime!).inMilliseconds / 1000.0;
        if (elapsed >= 0.08) {
          final double instant = (receivedTotal - lastSpeedBytes) / elapsed;
          if (instant >= 0) {
            speedBps =
                speedBps == 0 ? instant : speedBps * 0.7 + instant * 0.3;
          }
          lastSpeedTime = now;
          lastSpeedBytes = receivedTotal;
        }
      } else {
        lastSpeedTime = now;
        lastSpeedBytes = receivedTotal;
      }
      onProgress?.call(
        FishAudioDownloadProgress(
          modelId: modelId,
          receivedBytes: math.min(receivedTotal, totalBytes),
          totalBytes: totalBytes,
          speedBytesPerSecond: speedBps,
          currentFile: currentFile,
          usingMirror: resolved.usingMirror,
          activeHost: resolved.host,
          threads: effectiveThreads,
          completedFiles: completedFiles,
          totalFiles: resolved.files.length,
        ),
      );
    }

    emitProgress(force: true);

    try {
      final List<_RepoFileEntry> smallFiles = <_RepoFileEntry>[];
      final List<_RepoFileEntry> largeFiles = <_RepoFileEntry>[];
      for (final _RepoFileEntry entry in resolved.files) {
        if (entry.sizeBytes >= minChunkBytes) {
          largeFiles.add(entry);
        } else {
          smallFiles.add(entry);
        }
      }

      // 1. Download small files concurrently with a bounded worker pool.
      if (smallFiles.isNotEmpty) {
        final int workerCount = math.min(
          math.min(effectiveThreads, 4),
          smallFiles.length,
        );
        int cursor = 0;
        Future<void> runWorker() async {
          while (true) {
            if (_cancelledModels.contains(modelId)) {
              throw const FishAudioModelDownloadCancelled();
            }
            if (cursor >= smallFiles.length) return;
            final _RepoFileEntry entry = smallFiles[cursor++];
            await _downloadSingleStreamFile(
              modelId: modelId,
              client: client,
              model: model,
              resolved: resolved,
              partial: partial,
              entry: entry,
              onDeltaBytes: (int delta) {
                receivedTotal += delta;
                emitProgress(fileName: entry.relativePath);
              },
            );
            completedFiles++;
            emitProgress(fileName: entry.relativePath, force: true);
          }
        }

        await Future.wait(
          List<Future<void>>.generate(workerCount, (_) => runWorker()),
        );
      }

      // 2. Download large files using aria2c (when available) or concurrent HTTP Range chunks.
      for (final _RepoFileEntry entry in largeFiles) {
        if (_cancelledModels.contains(modelId)) {
          throw const FishAudioModelDownloadCancelled();
        }
        await _downloadChunkedFile(
          modelId: modelId,
          client: client,
          model: model,
          resolved: resolved,
          partial: partial,
          entry: entry,
          threads: effectiveThreads,
          onDeltaBytes: (int delta, {double? speedOverride}) {
            receivedTotal += delta;
            emitProgress(
              fileName: entry.relativePath,
              speedOverride: speedOverride,
            );
          },
        );
        completedFiles++;
        emitProgress(fileName: entry.relativePath, force: true);
      }

      if (_cancelledModels.contains(modelId)) {
        throw const FishAudioModelDownloadCancelled();
      }

      // Write install marker before atomic directory promotion.
      await File(p.join(partial.path, installMarkerFileName)).writeAsString(
        const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'modelId': model.id,
          'repoId': model.repoId,
          'sourceHost': resolved.host,
          'usedMirror': resolved.usingMirror,
          'bypassedProxy': resolved.bypassProxy,
          'installedAt': DateTime.now().toUtc().toIso8601String(),
          'files': resolved.files
              .map(
                (_RepoFileEntry f) => <String, dynamic>{
                  'path': f.relativePath,
                  'sizeBytes': f.sizeBytes,
                  if (f.sha256 != null) 'sha256': f.sha256,
                },
              )
              .toList(growable: false),
        }),
        flush: true,
      );

      await _promote(partial, modelDirectory(modelId));

      if (autoConfigure) {
        await writeRuntimeConfig(model, endpointUrl: endpointUrl);
      }
      emitProgress(force: true);
    } finally {
      _activeRequests.remove(modelId);
      _activeProcesses.remove(modelId);
      client.close(force: true);
    }
  }

  Future<void> cancel(String modelId) async {
    _cancelledModels.add(modelId);
    final Set<HttpClientRequest>? requests = _activeRequests.remove(modelId);
    if (requests != null) {
      for (final HttpClientRequest request in requests.toList()) {
        request.abort('fish audio download cancelled');
      }
    }
    final Set<Process>? processes = _activeProcesses.remove(modelId);
    if (processes != null) {
      for (final Process proc in processes.toList()) {
        try {
          proc.kill(ProcessSignal.sigterm);
        } on Object {
          // Ignore already-exited processes.
        }
      }
    }
  }

  Future<void> delete(String modelId) async {
    await cancel(modelId);
    final Directory finalDir = modelDirectory(modelId);
    final Directory partialDir = _partialDirectory(modelId);
    if (await finalDir.exists()) {
      await finalDir.delete(recursive: true);
    }
    if (await partialDir.exists()) {
      await partialDir.delete(recursive: true);
    }
  }

  Future<_ResolvedSource> _resolveSourceAndFiles(
    FishAudioModelDescriptor model, {
    required bool preferDomesticMirror,
    required bool bypassProxyForMirror,
    required int threads,
  }) async {
    final List<
      ({
        _FishSourceKind kind,
        bool useMirror,
        bool bypassProxy,
        String host,
        String? base,
      })
    >
    candidates =
        preferDomesticMirror
            ? <
              ({
                _FishSourceKind kind,
                bool useMirror,
                bool bypassProxy,
                String host,
                String? base,
              })
            >[
              (
                kind: _FishSourceKind.modelScope,
                useMirror: true,
                bypassProxy: bypassProxyForMirror,
                host: _hostLabel(
                  modelScopeBaseUrlOverride,
                  FishAudioModelDescriptor.modelScopeHost,
                ),
                base: modelScopeBaseUrlOverride,
              ),
              (
                kind: _FishSourceKind.huggingFace,
                useMirror: false,
                bypassProxy: false,
                host: _hostLabel(
                  upstreamBaseUrlOverride,
                  FishAudioModelDescriptor.upstreamHost,
                ),
                base: upstreamBaseUrlOverride,
              ),
            ]
            : <
              ({
                _FishSourceKind kind,
                bool useMirror,
                bool bypassProxy,
                String host,
                String? base,
              })
            >[
              (
                kind: _FishSourceKind.huggingFace,
                useMirror: false,
                bypassProxy: false,
                host: _hostLabel(
                  upstreamBaseUrlOverride,
                  FishAudioModelDescriptor.upstreamHost,
                ),
                base: upstreamBaseUrlOverride,
              ),
            ];

    Object? lastError;
    for (final candidate in candidates) {
      final HttpClient client = _clientFactory(
        bypassProxy: candidate.bypassProxy,
      );
      try {
        final String apiUrl = switch (candidate.kind) {
          _FishSourceKind.modelScope => model.resolveModelScopeTreeApiUrl(
            baseUrlOverride: candidate.base,
          ),
          _FishSourceKind.hfMirror => model.resolveTreeApiUrl(
            useMirror: true,
            baseUrlOverride: candidate.base,
          ),
          _FishSourceKind.huggingFace => model.resolveTreeApiUrl(
            useMirror: false,
            baseUrlOverride: candidate.base,
          ),
        };
        final List<_RepoFileEntry> files = await _fetchTreeFiles(
          client,
          apiUrl,
          kind: candidate.kind,
        );
        if (files.isNotEmpty) {
          return _ResolvedSource(
            kind: candidate.kind,
            usingMirror: candidate.useMirror,
            bypassProxy: candidate.bypassProxy,
            host: candidate.host,
            baseUrlOverride: candidate.base,
            files: files,
          );
        }
        lastError = StateError('Empty repository listing from $apiUrl');
      } on Object catch (error) {
        lastError = error;
      } finally {
        client.close(force: true);
      }
    }
    throw StateError(
      'Failed to query Fish Audio repository ${model.repoId}: $lastError',
    );
  }

  Future<List<_RepoFileEntry>> _fetchTreeFiles(
    HttpClient client,
    String apiUrl, {
    required _FishSourceKind kind,
  }) async {
    final HttpClientRequest request = await client.getUrl(Uri.parse(apiUrl));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (kind == _FishSourceKind.hfMirror) {
      // Do not silently follow 301/302/307/308 redirects from hf-mirror back to huggingface.co.
      request.followRedirects = false;
    }
    final HttpClientResponse response = await request.close();
    if (kind == _FishSourceKind.hfMirror &&
        response.statusCode >= 300 &&
        response.statusCode < 400) {
      final String loc =
          response.headers.value(HttpHeaders.locationHeader) ?? '';
      await response.drain<void>();
      throw StateError(
        'Domestic mirror redirected (${response.statusCode}) to $loc',
      );
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw StateError('HTTP ${response.statusCode} querying $apiUrl');
    }
    final String body = await utf8.decodeStream(response);
    final Object? decoded = jsonDecode(body);

    if (kind == _FishSourceKind.modelScope) {
      if (decoded is! Map) {
        throw const FormatException('Expected JSON object from ModelScope API');
      }
      final Object? data = decoded['Data'];
      final Object? rawFiles = data is Map ? data['Files'] : null;
      if (rawFiles is! List) {
        throw const FormatException('Expected Data.Files array from ModelScope API');
      }
      final List<_RepoFileEntry> result = <_RepoFileEntry>[];
      for (final Object? raw in rawFiles) {
        if (raw is! Map) continue;
        final String type = raw['Type']?.toString().toLowerCase() ?? 'blob';
        if (type != 'blob') continue;
        final String relPath = raw['Path']?.toString() ?? '';
        if (relPath.isEmpty ||
            _isUnsafeRelativePath(relPath) ||
            _shouldSkipFile(relPath)) {
          continue;
        }
        final int sizeBytes = (raw['Size'] as num?)?.toInt() ?? 0;
        final String? sha256 = raw['Sha256']?.toString();
        result.add(
          _RepoFileEntry(
            relativePath: relPath,
            sizeBytes: sizeBytes,
            sha256: sha256,
          ),
        );
      }
      return result;
    }

    if (decoded is! List) {
      throw const FormatException('Expected JSON array from HF tree API');
    }
    final List<_RepoFileEntry> result = <_RepoFileEntry>[];
    for (final Object? raw in decoded) {
      if (raw is! Map) continue;
      if (raw['type']?.toString() != 'file') continue;
      final String relPath = raw['path']?.toString() ?? '';
      if (relPath.isEmpty ||
          _isUnsafeRelativePath(relPath) ||
          _shouldSkipFile(relPath)) {
        continue;
      }
      final Object? lfs = raw['lfs'];
      final int sizeBytes =
          (lfs is Map ? (lfs['size'] as num?)?.toInt() : null) ??
          (raw['size'] as num?)?.toInt() ??
          0;
      final String? sha256 =
          lfs is Map ? lfs['oid']?.toString() : raw['oid']?.toString();
      result.add(
        _RepoFileEntry(
          relativePath: relPath,
          sizeBytes: sizeBytes,
          sha256: sha256,
        ),
      );
    }
    return result;
  }

  static const int _maxRetryAttempts = 12;
  static const Duration _stallTimeout = Duration(seconds: 20);

  Duration _backoffForAttempt(int attempt) =>
      Duration(seconds: math.min(10, 1 << math.min(attempt, 3)));

  Future<void> _downloadSingleStreamFile({
    required String modelId,
    required HttpClient client,
    required FishAudioModelDescriptor model,
    required _ResolvedSource resolved,
    required Directory partial,
    required _RepoFileEntry entry,
    required void Function(int delta) onDeltaBytes,
  }) async {
    final File target = _resolvePartialFile(partial, entry.relativePath);
    await target.parent.create(recursive: true);
    if (await target.exists() &&
        entry.sizeBytes > 0 &&
        await target.length() == entry.sizeBytes) {
      return;
    }

    final Uri uri = Uri.parse(resolved.fileUrlFor(model, entry.relativePath));
    final Set<HttpClientRequest> pool = _activeRequests.putIfAbsent(
      modelId,
      () => <HttpClientRequest>{},
    );

    Object? lastError;
    for (int attempt = 0; attempt < _maxRetryAttempts; attempt++) {
      if (_cancelledModels.contains(modelId)) {
        throw const FishAudioModelDownloadCancelled();
      }
      final int existing =
          await target.exists() ? await target.length() : 0;
      if (entry.sizeBytes > 0 && existing >= entry.sizeBytes) {
        return;
      }
      HttpClientRequest? request;
      try {
        request = await client.getUrl(uri).timeout(_stallTimeout);
        if (existing > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
        }
        pool.add(request);
        final HttpClientResponse response = await request.close().timeout(
          _stallTimeout,
        );
        if (response.statusCode == HttpStatus.unauthorized ||
            response.statusCode == HttpStatus.forbidden ||
            response.statusCode == HttpStatus.notFound) {
          await response.drain<void>();
          throw StateError(
            'HTTP ${response.statusCode} downloading ${entry.relativePath}',
          );
        }
        if (response.statusCode != HttpStatus.ok &&
            response.statusCode != HttpStatus.partialContent) {
          await response.drain<void>();
          throw _RetryableHttpException(
            'HTTP ${response.statusCode} downloading ${entry.relativePath}',
          );
        }
        final bool appending =
            existing > 0 && response.statusCode == HttpStatus.partialContent;
        final IOSink sink = target.openWrite(
          mode: appending ? FileMode.append : FileMode.writeOnly,
        );
        int received = appending ? existing : 0;
        try {
          await for (final List<int> data in response.timeout(_stallTimeout)) {
            if (_cancelledModels.contains(modelId)) {
              throw const FishAudioModelDownloadCancelled();
            }
            sink.add(data);
            received += data.length;
            onDeltaBytes(data.length);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (entry.sizeBytes > 0 && received < entry.sizeBytes) {
          throw _RetryableHttpException(
            'Incomplete download ${entry.relativePath}: $received/${entry.sizeBytes}',
          );
        }
        return;
      } on FishAudioModelDownloadCancelled {
        rethrow;
      } on StateError {
        rethrow;
      } on Object catch (error) {
        lastError = error;
        if (attempt + 1 >= _maxRetryAttempts ||
            _cancelledModels.contains(modelId)) {
          break;
        }
        await Future<void>.delayed(_backoffForAttempt(attempt));
      } finally {
        if (request != null) {
          pool.remove(request);
        }
      }
    }
    throw StateError(
      'Failed to download ${entry.relativePath} after $_maxRetryAttempts attempts: $lastError',
    );
  }

  Future<void> _downloadChunkedFile({
    required String modelId,
    required HttpClient client,
    required FishAudioModelDescriptor model,
    required _ResolvedSource resolved,
    required Directory partial,
    required _RepoFileEntry entry,
    required int threads,
    required void Function(int delta, {double? speedOverride}) onDeltaBytes,
  }) async {
    final File target = _resolvePartialFile(partial, entry.relativePath);
    await target.parent.create(recursive: true);
    if (await target.exists() && await target.length() == entry.sizeBytes) {
      return;
    }

    final Uri uri = Uri.parse(resolved.fileUrlFor(model, entry.relativePath));

    if (!_usesInjectedClientFactory &&
        await Aria2Downloader.resolveBinaryPath() != null) {
      int lastReported =
          await target.exists() ? await target.length() : 0;
      Process? startedProc;
      try {
        await Aria2Downloader.downloadFile(
          uri: uri,
          targetFile: target,
          threads: threads,
          bypassProxy: resolved.bypassProxy,
          expectedTotalBytes: entry.sizeBytes,
          isCancelled: () => _cancelledModels.contains(modelId),
          onProcessStarted: (Process proc) {
            startedProc = proc;
            _activeProcesses
                .putIfAbsent(modelId, () => <Process>{})
                .add(proc);
          },
          onProgress: (int received, int total, double speedBps) {
            final int delta = math.max(0, received - lastReported);
            if (delta > 0) {
              lastReported = received;
            }
            onDeltaBytes(delta, speedOverride: speedBps);
          },
        );
        return;
      } on Aria2DownloadCancelled {
        throw const FishAudioModelDownloadCancelled();
      } on Object {
        // Fall back seamlessly to built-in resilient Dart Range downloader.
      } finally {
        if (startedProc != null) {
          _activeProcesses[modelId]?.remove(startedProc);
        }
      }
    }

    final int chunkCount = _chunkCountFor(entry.sizeBytes, threads);
    if (chunkCount <= 1) {
      await _downloadSingleStreamFile(
        modelId: modelId,
        client: client,
        model: model,
        resolved: resolved,
        partial: partial,
        entry: entry,
        onDeltaBytes: (int d) => onDeltaBytes(d),
      );
      return;
    }

    final List<_ChunkPlan> chunks = _buildChunks(
      target,
      entry.sizeBytes,
      chunkCount,
    );

    bool rangeUnsupported = false;
    try {
      await Future.wait(
        chunks.map(
          (_ChunkPlan chunk) => _downloadChunk(
            modelId: modelId,
            client: client,
            uri: uri,
            chunk: chunk,
            onDeltaBytes: (int d) => onDeltaBytes(d),
          ),
        ),
      );
    } on _RangeUnsupportedException {
      rangeUnsupported = true;
    }

    if (rangeUnsupported) {
      for (final _ChunkPlan chunk in chunks) {
        if (await chunk.file.exists()) {
          await chunk.file.delete();
        }
      }
      await _downloadSingleStreamFile(
        modelId: modelId,
        client: client,
        model: model,
        resolved: resolved,
        partial: partial,
        entry: entry,
        onDeltaBytes: (int d) => onDeltaBytes(d),
      );
      return;
    }

    await _concatenateChunks(target, chunks);
  }

  Future<void> _downloadChunk({
    required String modelId,
    required HttpClient client,
    required Uri uri,
    required _ChunkPlan chunk,
    required void Function(int delta) onDeltaBytes,
  }) async {
    final Set<HttpClientRequest> pool = _activeRequests.putIfAbsent(
      modelId,
      () => <HttpClientRequest>{},
    );
    Object? lastError;
    for (int attempt = 0; attempt < _maxRetryAttempts; attempt++) {
      if (_cancelledModels.contains(modelId)) {
        throw const FishAudioModelDownloadCancelled();
      }
      final int existing =
          await chunk.file.exists() ? await chunk.file.length() : 0;
      if (existing >= chunk.length) {
        return;
      }
      final int start = chunk.start + existing;
      final int endInclusive = chunk.end - 1;
      HttpClientRequest? request;
      try {
        request = await client.getUrl(uri).timeout(_stallTimeout);
        request.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$start-$endInclusive',
        );
        pool.add(request);
        final HttpClientResponse response = await request.close().timeout(
          _stallTimeout,
        );
        if (response.statusCode == HttpStatus.ok) {
          await response.drain<void>();
          throw const _RangeUnsupportedException();
        }
        if (response.statusCode == HttpStatus.unauthorized ||
            response.statusCode == HttpStatus.forbidden ||
            response.statusCode == HttpStatus.notFound) {
          await response.drain<void>();
          throw StateError(
            'HTTP ${response.statusCode} downloading chunk $start-$endInclusive',
          );
        }
        if (response.statusCode != HttpStatus.partialContent) {
          await response.drain<void>();
          throw _RetryableHttpException(
            'HTTP ${response.statusCode} downloading chunk $start-$endInclusive',
          );
        }
        final IOSink sink = chunk.file.openWrite(mode: FileMode.append);
        int received = existing;
        try {
          await for (final List<int> data in response.timeout(_stallTimeout)) {
            if (_cancelledModels.contains(modelId)) {
              throw const FishAudioModelDownloadCancelled();
            }
            final int take =
                received + data.length <= chunk.length
                    ? data.length
                    : chunk.length - received;
            if (take > 0) {
              sink.add(take == data.length ? data : data.sublist(0, take));
              received += take;
              onDeltaBytes(take);
            }
            if (received >= chunk.length) {
              break;
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (received < chunk.length) {
          throw _RetryableHttpException(
            'Incomplete chunk ${chunk.file.path}: $received/${chunk.length}',
          );
        }
        return;
      } on FishAudioModelDownloadCancelled {
        rethrow;
      } on _RangeUnsupportedException {
        rethrow;
      } on StateError {
        rethrow;
      } on Object catch (error) {
        lastError = error;
        if (attempt + 1 >= _maxRetryAttempts ||
            _cancelledModels.contains(modelId)) {
          break;
        }
        await Future<void>.delayed(_backoffForAttempt(attempt));
      } finally {
        if (request != null) {
          pool.remove(request);
        }
      }
    }
    throw StateError(
      'Failed downloading chunk ${chunk.file.path} after $_maxRetryAttempts attempts: $lastError',
    );
  }

  Future<int> _existingBytesForFile(
    Directory partial,
    _RepoFileEntry entry,
    int threads,
  ) async {
    final File target = _resolvePartialFile(partial, entry.relativePath);
    if (await target.exists() &&
        entry.sizeBytes > 0 &&
        await target.length() == entry.sizeBytes) {
      return entry.sizeBytes;
    }
    int sum = 0;
    final int maxProbe = math.max(threads, 16);
    for (int i = 0; i < maxProbe; i++) {
      final File chunkFile = File('${target.path}.part.$i');
      if (await chunkFile.exists()) {
        sum += await chunkFile.length();
      }
    }
    return math.min(sum, entry.sizeBytes);
  }

  int _chunkCountFor(int totalBytes, int maxThreads) {
    if (totalBytes < minChunkBytes || maxThreads <= 1) return 1;
    final int bySize = (totalBytes / minChunkBytes).floor();
    return math.max(1, math.min(maxThreads, bySize));
  }

  List<_ChunkPlan> _buildChunks(File target, int totalBytes, int chunkCount) {
    final int chunkSize = (totalBytes / chunkCount).ceil();
    final List<_ChunkPlan> chunks = <_ChunkPlan>[];
    for (int i = 0; i < chunkCount; i++) {
      final int start = i * chunkSize;
      if (start >= totalBytes) break;
      final int end = math.min(start + chunkSize, totalBytes);
      chunks.add(
        _ChunkPlan(
          index: i,
          start: start,
          end: end,
          file: File('${target.path}.part.$i'),
        ),
      );
    }
    return chunks;
  }

  Future<void> _concatenateChunks(File target, List<_ChunkPlan> chunks) async {
    final IOSink sink = target.openWrite(mode: FileMode.writeOnly);
    try {
      for (final _ChunkPlan chunk in chunks) {
        await for (final List<int> bytes in chunk.file.openRead()) {
          sink.add(bytes);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    for (final _ChunkPlan chunk in chunks) {
      if (await chunk.file.exists()) {
        await chunk.file.delete();
      }
    }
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
    if (backup != null) {
      await destination.rename(backup.path);
    }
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

  File _resolvePartialFile(Directory partial, String relativePath) {
    return File(p.joinAll(<String>[partial.path, ...relativePath.split('/')]));
  }

  static String _hostLabel(String? baseOverride, String fallback) {
    if (baseOverride == null || baseOverride.isEmpty) return fallback;
    final Uri? uri = Uri.tryParse(baseOverride);
    return uri?.host.isNotEmpty == true ? uri!.host : fallback;
  }

  static bool _isUnsafeRelativePath(String relPath) {
    if (relPath.startsWith('/') || relPath.contains('\\')) return true;
    final List<String> segments = relPath.split('/');
    return segments.any((String s) => s.isEmpty || s == '.' || s == '..');
  }

  static bool _shouldSkipFile(String relPath) {
    final String lower = p.basename(relPath).toLowerCase();
    return lower == '.gitattributes' ||
        lower == '.gitignore' ||
        lower == '.ds_store';
  }

  static Future<int?> _defaultDiskSpaceProbe(String path) async {
    if (Platform.isAndroid || Platform.isIOS) return null;
    try {
      if (Platform.isWindows) {
        final RegExpMatch? match = RegExp(
          r'^([A-Za-z]):',
        ).firstMatch(path.trim());
        final String drive = match?.group(1)?.toUpperCase() ?? 'C';
        final ProcessResult result = await Process.run('powershell', <String>[
          '-NoProfile',
          '-Command',
          "(Get-PSDrive -Name '$drive').Free",
        ]);
        if (result.exitCode != 0) return null;
        final RegExpMatch? numMatch = RegExp(
          r'(\d+)',
        ).firstMatch(result.stdout.toString());
        return numMatch == null ? null : int.tryParse(numMatch.group(1)!);
      }
      final ProcessResult result = await Process.run('df', <String>[
        '-Pk',
        path,
      ]);
      if (result.exitCode != 0) return null;
      final List<String> lines =
          result.stdout
              .toString()
              .trim()
              .split('\n')
              .where((String l) => l.trim().isNotEmpty)
              .toList();
      if (lines.length < 2) return null;
      final List<String> fields = lines.last.trim().split(RegExp(r'\s+'));
      if (fields.length < 4) return null;
      final int? availableKiB = int.tryParse(fields[3]);
      return availableKiB == null ? null : availableKiB * 1024;
    } on Object {
      return null;
    }
  }
}

class _RangeUnsupportedException implements Exception {
  const _RangeUnsupportedException();
}

class _RetryableHttpException implements Exception {
  const _RetryableHttpException(this.message);
  final String message;

  @override
  String toString() => message;
}

class _ChunkPlan {
  const _ChunkPlan({
    required this.index,
    required this.start,
    required this.end,
    required this.file,
  });

  final int index;
  final int start;
  final int end;
  final File file;

  int get length => end - start;
}

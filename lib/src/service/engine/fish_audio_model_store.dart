import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../path_service.dart';
import 'download/app_download_proxy.dart';
import 'download/dart_download_engine.dart';
import 'download/download_engine.dart';
import 'download/selecting_download_engine.dart';
import 'fish_audio_host_probe.dart';
import 'fish_audio_model_catalog.dart';
import 'model_catalog.dart';
import 'voice_runtime_installer.dart';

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

  String fileUrlFor(FishAudioModelDescriptor model, String relativePath) {
    final String? folder = model.repoSubfolder;
    final String repoPath =
        folder == null ? relativePath : '$folder/$relativePath';
    return switch (kind) {
      _FishSourceKind.modelScope => model.resolveModelScopeFileUrl(
        repoPath,
        baseUrlOverride: baseUrlOverride,
      ),
      _FishSourceKind.hfMirror => model.resolveFileUrl(
        repoPath,
        useMirror: true,
        baseUrlOverride: baseUrlOverride,
      ),
      _FishSourceKind.huggingFace => model.resolveFileUrl(
        repoPath,
        useMirror: false,
        baseUrlOverride: baseUrlOverride,
      ),
    };
  }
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
    DownloadEngine? engine,
    FishAudioHostProbe? hostProbe,
    VoiceRuntimeInstaller? runtime,
  }) : _injectedEngine = engine,
       _injectedHostProbe = hostProbe,
       _injectedRuntime = runtime,
       _rootDirectory = rootDirectory,
       _usesInjectedClientFactory = clientFactory != null,
       _clientFactory = clientFactory ?? defaultHttpClientFactory,
       _diskSpaceProbe = diskSpaceProbe ?? _defaultDiskSpaceProbe;

  static FishAudioModelStore? _instance;

  static FishAudioModelStore get instance => _instance ??= FishAudioModelStore();

  static const int defaultMinChunkBytes = 16 * 1024 * 1024;
  static const int defaultSafetyReserveBytes = 256 * 1024 * 1024;
  static const String installMarkerFileName = 'install.json';
  static const String runtimeConfigFileName = 'fish_audio_config.json';
  static const String audioCppConfigFileName = 'server.json';

  final FishAudioHostProbe? _injectedHostProbe;
  final VoiceRuntimeInstaller? _injectedRuntime;

  late final VoiceRuntimeInstaller runtime =
      _injectedRuntime ??
      VoiceRuntimeInstaller(rootDirectory: () => rootDirectory);

  /// The model whose runtime is being installed.
  String? _runtimeInstallModelId;

  final Directory? _rootDirectory;
  final bool _usesInjectedClientFactory;
  final FishAudioHttpClientFactory _clientFactory;
  final FishAudioDiskSpaceProbe _diskSpaceProbe;
  final String? modelScopeBaseUrlOverride;
  final String? mirrorBaseUrlOverride;
  final String? upstreamBaseUrlOverride;
  final int minChunkBytes;
  final int safetyReserveBytes;

  final DownloadEngine? _injectedEngine;
  final Map<String, Set<DownloadHandle>> _activeDownloads =
      <String, Set<DownloadHandle>>{};
  final Set<String> _cancelledModels = <String>{};

  static HttpClient defaultHttpClientFactory({required bool bypassProxy}) {
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    if (bypassProxy) {
      client.findProxy = (Uri uri) => 'DIRECT';
    }
    return client;
  }

  /// Small files and injected client factories stay on the Dart engine.
  late final DownloadEngine _dartEngine = DartDownloadEngine(
    clientFactory:
        _usesInjectedClientFactory
            ? (DownloadProxy proxy) => _clientFactory(
              bypassProxy: proxy.kind == DownloadProxyKind.direct,
            )
            : null,
  );

  DownloadEngine get _largeFileEngine =>
      _injectedEngine ??
      (_usesInjectedClientFactory
          ? _dartEngine
          : SelectingDownloadEngine.shared);

  DownloadEngine get _smallFileEngine => _injectedEngine ?? _dartEngine;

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

  /// Installs what runs [model] unless something already can. Does nothing for
  /// runtimes the app cannot install.
  Future<void> ensureRuntime(
    FishAudioModelDescriptor model, {
    required String endpointUrl,
    bool preferDomesticMirror = true,
    bool bypassProxyForMirror = true,
    VoiceRuntimeProgress? onProgress,
  }) async {
    if (!runtime.canInstall(model.runtimeKind) ||
        await runtimeReady(model, endpointUrl: endpointUrl)) {
      return;
    }
    _runtimeInstallModelId = model.id;
    try {
      await runtime.install(
        model.runtimeKind,
        preferDomesticMirror: preferDomesticMirror,
        bypassProxyForMirror: bypassProxyForMirror,
        onProgress: onProgress,
      );
    } finally {
      _runtimeInstallModelId = null;
    }
  }

  /// Whether something can run [model]: a configured remote server, a runtime
  /// this app starts by itself, or a local server already running.
  Future<bool> runtimeReady(
    FishAudioModelDescriptor model, {
    required String endpointUrl,
  }) async {
    final Uri? uri = Uri.tryParse(endpointUrl);
    if (uri == null || uri.host.isEmpty) {
      return false;
    }
    if (uri.host != '127.0.0.1' && uri.host != 'localhost') {
      return true;
    }
    if (await runtime.executableFor(model.runtimeKind) != null) {
      return true;
    }
    try {
      final Socket socket = await Socket.connect(
        uri.host,
        uri.port,
        timeout: const Duration(milliseconds: 500),
      );
      socket.destroy();
      return true;
    } on Object {
      return false;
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
    if (model.runtimeKind == FishAudioRuntimeKind.audioCpp) {
      await _writeAudioCppConfig(model, port: port);
    }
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

  /// `server.json` for `audiocpp_server`: CUDA when nvidia-smi reports a GPU,
  /// otherwise Vulkan.
  Future<void> _writeAudioCppConfig(
    FishAudioModelDescriptor model, {
    required int port,
  }) async {
    final Directory dir = modelDirectory(model.id);
    final FishAudioHostEnvironment env = await (_injectedHostProbe ??
            FishAudioHostProbe())
        .probe(storagePath: dir.path);
    final Map<String, dynamic> config = <String, dynamic>{
      'host': '127.0.0.1',
      'port': port,
      'backend': env.vramBytes != null ? 'cuda' : 'vulkan',
      'device': 0,
      'threads': 4,
      'lazy_load': true,
      'max_loaded_models': 1,
      'models': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'ming-tts',
          'family': 'ming3_tts',
          'path': p.absolute(dir.path, model.includeFiles!.first),
          'task': 'tts',
          'mode': 'offline',
        },
      ],
    };
    await File(p.join(dir.path, audioCppConfigFileName)).writeAsString(
      const JsonEncoder.withIndent('  ').convert(config),
      flush: true,
    );
  }

  Future<void> download(
    String modelId, {
    bool preferDomesticMirror = true,
    bool bypassProxyForMirror = true,
    int threads = 6,
    bool autoConfigure = true,
    String endpointUrl = 'http://127.0.0.1:8080',
    void Function(FishAudioDownloadProgress progress)? onProgress,
    void Function()? onVerifying,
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
        entry.sizeBytes >= minChunkBytes ? _largeFileEngine : _smallFileEngine,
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
            await _downloadFile(
              modelId: modelId,
              model: model,
              resolved: resolved,
              partial: partial,
              entry: entry,
              engine: _smallFileEngine,
              threads: 1,
              onDeltaBytes: (int delta, {double? speedOverride}) {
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
        await _downloadFile(
          modelId: modelId,
          engine: _largeFileEngine,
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
          onVerifying: onVerifying,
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
      } else if (model.runtimeKind == FishAudioRuntimeKind.audioCpp) {
        // The launch command needs server.json even without auto-configure.
        final Uri? parsed = Uri.tryParse(endpointUrl);
        await _writeAudioCppConfig(
          model,
          port: parsed != null && parsed.hasPort ? parsed.port : 8080,
        );
      }
      emitProgress(force: true);
    } finally {
      _activeDownloads.remove(modelId);
    }
  }

  Future<void> cancel(String modelId) async {
    _cancelledModels.add(modelId);
    if (_runtimeInstallModelId == modelId) {
      runtime.cancel();
    }
    await _cancelActive(modelId);
  }

  Future<void> _cancelActive(String modelId) => Future.wait(<Future<void>>[
    for (final DownloadHandle handle
        in _activeDownloads[modelId]?.toList() ?? const <DownloadHandle>[])
      handle.cancel(keepPartial: true),
  ]);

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
          model: model,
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
    required FishAudioModelDescriptor model,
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
        final String relPath = _localPath(model, raw['Path']?.toString() ?? '');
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
      final String relPath = _localPath(model, raw['path']?.toString() ?? '');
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

  /// Path of a repository file inside the model directory, or '' when the
  /// descriptor does not include it.
  static String _localPath(FishAudioModelDescriptor model, String repoPath) {
    String path = repoPath;
    final String? folder = model.repoSubfolder;
    if (folder != null) {
      if (!path.startsWith('$folder/')) return '';
      path = path.substring(folder.length + 1);
    }
    final Set<String>? only = model.includeFiles;
    return only == null || only.contains(path) ? path : '';
  }

  Future<void> _downloadFile({
    required String modelId,
    required DownloadEngine engine,
    required FishAudioModelDescriptor model,
    required _ResolvedSource resolved,
    required Directory partial,
    required _RepoFileEntry entry,
    required int threads,
    required void Function(int delta, {double? speedOverride}) onDeltaBytes,
    void Function()? onVerifying,
  }) async {
    final File target = _resolvePartialFile(partial, entry.relativePath);
    await target.parent.create(recursive: true);
    if (await _isFetched(target, entry)) {
      return;
    }
    if (_cancelledModels.contains(modelId)) {
      throw const FishAudioModelDownloadCancelled();
    }

    int lastReported = await _existingBytesForFile(
      partial,
      entry,
      threads,
      engine,
    );
    final Uri uri = Uri.parse(resolved.fileUrlFor(model, entry.relativePath));
    final String? digest = entry.sha256?.toLowerCase();
    final DownloadHandle handle = engine.start(
      DownloadRequest(
        uris: <Uri>[uri],
        targetFile: target,
        // An injected factory only understands the bypass flag.
        proxy:
            _usesInjectedClientFactory
                ? (resolved.bypassProxy
                    ? const DownloadProxy.direct()
                    : const DownloadProxy.environment())
                : appDownloadProxyFor(uri, bypassProxy: resolved.bypassProxy),
        expectedSize: entry.sizeBytes > 0 ? entry.sizeBytes : null,
        // Repository trees report git SHA-1 ids for non-LFS files.
        sha256: _isSha256(digest) ? digest : null,
        maxConnections: threads,
        minSegmentSize: math.max(1, minChunkBytes),
        seeds: await _legacySeeds(target, entry, threads),
      ),
    );
    final Set<DownloadHandle> handles = _activeDownloads.putIfAbsent(
      modelId,
      () => <DownloadHandle>{},
    );
    handles.add(handle);
    void advance(int received, double speed) {
      final int delta = received - lastReported;
      lastReported = received;
      onDeltaBytes(delta, speedOverride: speed > 0 ? speed : null);
    }

    final StreamSubscription<DownloadProgress> subscription = handle.progress
        .listen((DownloadProgress progress) {
          if (progress.status == DownloadStatus.running) {
            advance(progress.receivedBytes, progress.bytesPerSecond);
          } else if (progress.status == DownloadStatus.verifying) {
            onVerifying?.call();
          }
        });
    try {
      await handle.result;
      advance(await target.length(), 0);
    } on DownloadCancelledException {
      throw const FishAudioModelDownloadCancelled();
    } on DownloadException catch (error) {
      throw StateError(
        'Failed to download ${entry.relativePath}: ${error.message}',
      );
    } finally {
      await subscription.cancel();
      handles.remove(handle);
    }
  }

  static bool _isSha256(String? value) =>
      value != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

  Future<bool> _isFetched(File target, _RepoFileEntry entry) async =>
      entry.sizeBytes > 0 &&
      await target.exists() &&
      await target.length() == entry.sizeBytes &&
      // A preallocated file left by the previous aria2 downloader.
      !await File('${target.path}.aria2').exists();

  /// Partial files written by the previous downloader: a short file at the
  /// target path itself, or `.part.<i>` range chunks.
  Future<List<DownloadSeed>> _legacySeeds(
    File target,
    _RepoFileEntry entry,
    int threads,
  ) async {
    final File control = File('${target.path}.aria2');
    if (await control.exists()) {
      await control.delete();
      if (await target.exists()) await target.delete();
    }
    if (entry.sizeBytes <= 0) return const <DownloadSeed>[];
    if (await target.exists() && await target.length() < entry.sizeBytes) {
      return <DownloadSeed>[
        DownloadSeed(
          file: await target.rename('${target.path}.legacy-part'),
          offset: 0,
        ),
      ];
    }
    final File legacy = File('${target.path}.legacy-part');
    if (await legacy.exists()) {
      return <DownloadSeed>[DownloadSeed(file: legacy, offset: 0)];
    }
    // Chunk offsets depended on the thread count, so only adopt them when the
    // result can be verified. Others must not end up in the installed model.
    if (!_isSha256(entry.sha256?.toLowerCase())) {
      for (int i = 0; i < 16; i++) {
        final File chunk = File('${target.path}.part.$i');
        if (await chunk.exists()) {
          await chunk.delete();
        }
      }
      return const <DownloadSeed>[];
    }
    final int count = _chunkCountFor(entry.sizeBytes, threads);
    final int chunkSize = (entry.sizeBytes / count).ceil();
    return <DownloadSeed>[
      for (int i = 0; i < count; i++)
        if (await File('${target.path}.part.$i').exists())
          DownloadSeed(
            file: File('${target.path}.part.$i'),
            offset: i * chunkSize,
          ),
    ];
  }

  Future<int> _existingBytesForFile(
    Directory partial,
    _RepoFileEntry entry,
    int threads,
    DownloadEngine engine,
  ) async {
    final File target = _resolvePartialFile(partial, entry.relativePath);
    if (await _isFetched(target, entry)) {
      return entry.sizeBytes;
    }
    int sum = await engine.partialBytes(target);
    for (final DownloadSeed seed in await _legacySeeds(target, entry, threads)) {
      sum += await seed.file.length();
    }
    return math.min(sum, entry.sizeBytes);
  }

  int _chunkCountFor(int totalBytes, int maxThreads) {
    if (totalBytes < minChunkBytes || maxThreads <= 1) return 1;
    final int bySize = (totalBytes / minChunkBytes).floor();
    return math.max(1, math.min(maxThreads, bySize));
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

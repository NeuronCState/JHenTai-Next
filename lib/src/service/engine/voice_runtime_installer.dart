import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../config/edition_config.dart';
import '../../utils/archive_util.dart';
import 'bundled_runtime_locator.dart';
import 'download/app_download_proxy.dart';
import 'download/download_engine.dart';
import 'download/selecting_download_engine.dart';
import 'fish_audio_model_catalog.dart';
import 'llama_runtime_store.dart' show currentLlamaRuntimeArchitecture;

/// A pinned archive that can run voice models without anything else installed.
class VoiceRuntimePackage {
  const VoiceRuntimePackage({
    required this.kind,
    required this.version,
    required this.url,
    required this.sha256,
    required this.sizeBytes,
    required this.executable,
    this.mirrorUrl,
    this.pythonRequirement,
  });

  final FishAudioRuntimeKind kind;
  final String version;
  final String url;

  /// Same file on a host that is fast in mainland China. [sha256] covers it.
  final String? mirrorUrl;
  final String sha256;
  final int sizeBytes;

  /// Relative to the extracted archive.
  final String executable;

  /// Installed with pip into the extracted Python.
  final String? pythonRequirement;

  String get id => '${kind.name}-$version';
}

VoiceRuntimePackage? voiceRuntimePackageFor({
  required FishAudioRuntimeKind kind,
  required String operatingSystem,
  required String architecture,
}) {
  const String audioCpp =
      'https://github.com/0xShug0/audio.cpp/releases/download/v0.9.9';
  const String python =
      'cpython-3.12.16%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz';
  return switch ((kind, operatingSystem, architecture)) {
    (FishAudioRuntimeKind.mlxAudio, 'macos', 'arm64') =>
      const VoiceRuntimePackage(
        kind: FishAudioRuntimeKind.mlxAudio,
        version: '0.6.13-py3.12.16',
        url:
            'https://github.com/astral-sh/python-build-standalone/releases/download/20261215/$python',
        mirrorUrl:
            'https://mirrors.aliyun.com/github/releases/astral-sh/python-build-standalone/20261215/$python',
        sha256:
            '608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255',
        sizeBytes: 22754654,
        executable: 'python/bin/python3',
        pythonRequirement: 'mlx-audio[server,tts]==0.6.13',
      ),
    // Vulkan covers NVIDIA, AMD and Intel; the CUDA package needs over 1 GB.
    (FishAudioRuntimeKind.audioCpp, 'windows', 'x64') =>
      const VoiceRuntimePackage(
        kind: FishAudioRuntimeKind.audioCpp,
        version: '0.9.9-vulkan',
        url: '$audioCpp/audio-v0.9.9-bin-windows-x64-vulkan-portable.zip',
        sha256:
            '99e8a05111441e504b9c3df7a4f8c4a3d79abc3fd2c4ea14e50d09e11718295f',
        sizeBytes: 59411087,
        executable: 'audiocpp_server.exe',
      ),
    (FishAudioRuntimeKind.audioCpp, 'linux', 'x64') =>
      const VoiceRuntimePackage(
        kind: FishAudioRuntimeKind.audioCpp,
        version: '0.9.9-vulkan',
        url: '$audioCpp/audio-v0.9.9-bin-ubuntu-x64-vulkan-portable.tar.gz',
        sha256:
            '6c01ed5f6a6a6add1d15978ed91f4e229f0f10bbaa7f4a7eb1dd98f7ad8a4564',
        sizeBytes: 95517504,
        executable: 'audiocpp_server',
      ),
    _ => null,
  };
}

class VoiceRuntimeInstallCancelled implements Exception {
  const VoiceRuntimeInstallCancelled();

  @override
  String toString() => 'Voice runtime installation cancelled';
}

typedef VoiceRuntimeLaunch =
    ({
      String executable,
      List<String> arguments,
      String? workingDirectory,
      Map<String, String> environment,
    });

/// Null means the download is complete and the runtime is being set up.
typedef VoiceRuntimeProgress = void Function(double? downloadFraction);

/// Installs the servers that run local voice models, so that nobody has to
/// set up Python or audio.cpp by hand. Everything stays below [rootDirectory].
class VoiceRuntimeInstaller {
  VoiceRuntimeInstaller({
    required Directory Function() rootDirectory,
    DownloadEngine? engine,
    VoiceRuntimePackage? Function(FishAudioRuntimeKind kind)? packageFor,
  }) : _rootDirectory = rootDirectory,
       _injectedEngine = engine,
       _packageFor =
           packageFor ??
           ((FishAudioRuntimeKind kind) => voiceRuntimePackageFor(
             kind: kind,
             operatingSystem: Platform.operatingSystem,
             architecture: currentLlamaRuntimeArchitecture(),
           ));

  static const String _markerFileName = 'runtime.json';
  static const String _pypi = 'https://pypi.org/simple';
  static const String _pypiMirror = 'https://mirrors.aliyun.com/pypi/simple';

  final Directory Function() _rootDirectory;
  final DownloadEngine? _injectedEngine;
  final VoiceRuntimePackage? Function(FishAudioRuntimeKind kind) _packageFor;

  Future<void>? _installing;
  DownloadHandle? _activeDownload;
  Process? _activeProcess;
  bool _cancelled = false;

  DownloadEngine get _engine =>
      _injectedEngine ?? SelectingDownloadEngine.shared;

  Directory get _runtimeRoot =>
      Directory(p.join(_rootDirectory().path, '.runtime'));

  Directory _installDirectory(VoiceRuntimePackage package) =>
      Directory(p.join(_runtimeRoot.path, package.id));

  bool canInstall(FishAudioRuntimeKind kind) => _packageFor(kind) != null;

  /// The program that runs models of [kind], or null when none is installed.
  Future<String?> executableFor(FishAudioRuntimeKind kind) async {
    if (kind == FishAudioRuntimeKind.audioCpp) {
      final String? bundled = bundledAudioCppServerPath();
      if (bundled != null) {
        return bundled;
      }
    }
    final VoiceRuntimePackage? package = _packageFor(kind);
    if (package != null) {
      final Directory directory = _installDirectory(package);
      final File executable = File(p.join(directory.path, package.executable));
      if (await File(p.join(directory.path, _markerFileName)).exists() &&
          await executable.exists()) {
        return executable.path;
      }
    }
    if (kind == FishAudioRuntimeKind.mlxAudio && Platform.isMacOS) {
      // An environment the user created before the app could do it.
      final File python = File(
        p.join(_rootDirectory().path, '.venv', 'bin', 'python'),
      );
      if (await python.exists()) {
        return python.path;
      }
    }
    return null;
  }

  Future<void> install(
    FishAudioRuntimeKind kind, {
    bool preferDomesticMirror = true,
    bool bypassProxyForMirror = true,
    VoiceRuntimeProgress? onProgress,
  }) async {
    final VoiceRuntimePackage? package = _packageFor(kind);
    if (package == null) {
      throw UnsupportedError('No ${kind.name} runtime for this computer.');
    }
    if (await executableFor(kind) != null) {
      return;
    }
    // Two models finishing together share one installation.
    await (_installing ??= _install(
      package,
      preferDomesticMirror: preferDomesticMirror,
      bypassProxyForMirror: bypassProxyForMirror,
      onProgress: onProgress,
    ).whenComplete(() => _installing = null));
  }

  void cancel() {
    _cancelled = true;
    unawaited(_activeDownload?.cancel(keepPartial: true));
    _activeProcess?.kill();
  }

  Future<void> _install(
    VoiceRuntimePackage package, {
    required bool preferDomesticMirror,
    required bool bypassProxyForMirror,
    VoiceRuntimeProgress? onProgress,
  }) async {
    _cancelled = false;
    await _runtimeRoot.create(recursive: true);
    final bool isZip = package.url.endsWith('.zip');
    final File archive = File(
      p.join(_runtimeRoot.path, '${package.id}${isZip ? '.zip' : '.tar.gz'}'),
    );
    final Directory staging = Directory(
      '${_installDirectory(package).path}.staging',
    );
    try {
      await _download(
        package,
        archive,
        preferDomesticMirror: preferDomesticMirror,
        bypassProxyForMirror: bypassProxyForMirror,
        onProgress: onProgress,
      );
      _throwIfCancelled();
      onProgress?.call(null);
      await _deleteIfExists(staging);
      if (isZip) {
        if (!await extractZipArchive(archive.path, staging.path)) {
          throw StateError('Unable to extract the voice runtime.');
        }
      } else {
        // The system tar keeps the executable bits; the Dart one does not.
        await staging.create(recursive: true);
        await _run('tar', <String>[
          '-xzf',
          archive.path,
          '-C',
          staging.path,
        ]);
      }
      final String executable = p.join(staging.path, package.executable);
      if (!await File(executable).exists()) {
        throw StateError('${package.executable} is missing in the archive.');
      }
      final String? requirement = package.pythonRequirement;
      if (requirement != null) {
        await _installPythonPackage(
          executable,
          requirement,
          preferDomesticMirror: preferDomesticMirror,
          bypassProxyForMirror: bypassProxyForMirror,
        );
      }
      _throwIfCancelled();
      await File(p.join(staging.path, _markerFileName)).writeAsString(
        jsonEncode(<String, String>{
          'id': package.id,
          'sha256': package.sha256,
        }),
        flush: true,
      );
      final Directory target = _installDirectory(package);
      await _deleteIfExists(target);
      await staging.rename(target.path);
      await _deleteOldVersions(package);
      await _deleteIfExists(archive);
    } finally {
      await _deleteIfExists(staging);
    }
  }

  Future<void> _download(
    VoiceRuntimePackage package,
    File archive, {
    required bool preferDomesticMirror,
    required bool bypassProxyForMirror,
    VoiceRuntimeProgress? onProgress,
  }) async {
    if (await archive.exists()) {
      // Only published after its checksum matched.
      return;
    }
    final Uri origin = Uri.parse(package.url);
    final Uri? mirror =
        package.mirrorUrl == null ? null : Uri.parse(package.mirrorUrl!);
    final List<Uri> sources = <Uri>[
      if (mirror != null && preferDomesticMirror) mirror,
      origin,
      if (mirror != null && !preferDomesticMirror) mirror,
    ];
    onProgress?.call(0);
    for (int index = 0; index < sources.length; index++) {
      final Uri source = sources[index];
      final DownloadHandle handle = _engine.start(
        DownloadRequest(
          uris: <Uri>[source],
          targetFile: archive,
          proxy: appDownloadProxyFor(
            source,
            bypassProxy: source == mirror && bypassProxyForMirror,
          ),
          expectedSize: package.sizeBytes,
          sha256: package.sha256,
        ),
      );
      _activeDownload = handle;
      final StreamSubscription<DownloadProgress> subscription = handle.progress
          .listen((DownloadProgress progress) {
            onProgress?.call(
              (progress.receivedBytes / package.sizeBytes).clamp(0.0, 1.0),
            );
          });
      try {
        _throwIfCancelled();
        await handle.result;
        return;
      } on DownloadCancelledException {
        throw const VoiceRuntimeInstallCancelled();
      } on DownloadException {
        if (index == sources.length - 1) {
          rethrow;
        }
      } finally {
        await subscription.cancel();
        _activeDownload = null;
      }
    }
  }

  Future<void> _installPythonPackage(
    String python,
    String requirement, {
    required bool preferDomesticMirror,
    required bool bypassProxyForMirror,
  }) async {
    final List<String> indexes =
        preferDomesticMirror
            ? const <String>[_pypiMirror, _pypi]
            : const <String>[_pypi, _pypiMirror];
    Object? failure;
    for (final String index in indexes) {
      final DownloadProxy proxy = appDownloadProxyFor(
        Uri.parse(index),
        bypassProxy: index == _pypiMirror && bypassProxyForMirror,
      );
      if (proxy.kind == DownloadProxyKind.socks ||
          proxy.kind == DownloadProxyKind.unavailable) {
        // pip would silently connect without the configured proxy.
        failure ??= StateError(
          'The voice runtime cannot be installed through this proxy. '
          'Use an HTTP proxy or turn on the domestic mirror.',
        );
        continue;
      }
      // -I keeps the user's own Python packages and settings out.
      List<String> pip(List<String> arguments) => <String>[
        '-I',
        '-m',
        'pip',
        'install',
        '--isolated',
        '--disable-pip-version-check',
        '--no-input',
        '--no-cache-dir',
        '--timeout',
        '30',
        '--index-url',
        index,
        '--upgrade',
        ...arguments,
      ];
      try {
        final Map<String, String> environment = _proxyEnvironment(proxy);
        await _run(python, pip(<String>['pip>=26']), environment: environment);
        // Wheels only: building needs compilers most computers do not have.
        await _run(
          python,
          pip(<String>['--only-binary', ':all:', requirement]),
          environment: environment,
        );
        return;
      } on VoiceRuntimeInstallCancelled {
        rethrow;
      } on Object catch (error) {
        failure = error;
      }
    }
    throw failure ?? StateError('No package index is available.');
  }

  static Map<String, String> _proxyEnvironment(DownloadProxy proxy) {
    if (proxy.kind == DownloadProxyKind.direct) {
      return const <String, String>{'NO_PROXY': '*', 'no_proxy': '*'};
    }
    if (proxy.kind != DownloadProxyKind.http) {
      return const <String, String>{};
    }
    final String credentials =
        proxy.hasCredentials
            ? '${Uri.encodeComponent(proxy.username ?? '')}:${Uri.encodeComponent(proxy.password ?? '')}@'
            : '';
    final String url = 'http://$credentials${proxy.address}';
    return <String, String>{
      for (final String name in const <String>['HTTPS_PROXY', 'HTTP_PROXY'])
        ...<String, String>{name: url, name.toLowerCase(): url},
    };
  }

  Future<void> _run(
    String executable,
    List<String> arguments, {
    Map<String, String> environment = const <String, String>{},
  }) async {
    _throwIfCancelled();
    final Process process = await Process.start(
      executable,
      arguments,
      environment: environment,
    );
    _activeProcess = process;
    if (_cancelled) {
      process.kill();
    }
    final List<String> tail = <String>[];
    void keep(String line) {
      if (line.trim().isEmpty) {
        return;
      }
      tail.add(line.trim());
      if (tail.length > 5) {
        tail.removeAt(0);
      }
    }

    const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
    try {
      final List<Object?> results = await Future.wait(<Future<Object?>>[
        process.exitCode,
        process.stdout
            .transform(decoder)
            .transform(const LineSplitter())
            .forEach(keep),
        process.stderr
            .transform(decoder)
            .transform(const LineSplitter())
            .forEach(keep),
      ]);
      _throwIfCancelled();
      if (results.first != 0) {
        throw StateError(
          '${p.basename(executable)} failed (${results.first}): ${tail.join('\n')}',
        );
      }
    } finally {
      _activeProcess = null;
    }
  }

  /// How to serve models of [kind] on `127.0.0.1:[port]`. audio.cpp reads the
  /// address and the model from [configPath].
  Future<VoiceRuntimeLaunch?> launchFor(
    FishAudioRuntimeKind kind, {
    required int port,
    required String configPath,
  }) async {
    final String? executable = await executableFor(kind);
    if (executable == null) {
      return null;
    }
    if (kind == FishAudioRuntimeKind.mlxAudio) {
      return (
        executable: executable,
        arguments: <String>[
          '-m',
          'mlx_audio.server',
          '--host',
          '127.0.0.1',
          '--port',
          '$port',
        ],
        workingDirectory: null,
        environment: const <String, String>{},
      );
    }
    final String directory = p.dirname(executable);
    final Map<String, String> environment = bundledRuntimeLibraryEnvironment(
      directory,
    );
    String devices = '';
    try {
      final ProcessResult result = await Process.run(
        executable,
        const <String>['--list-devices', '--json'],
        workingDirectory: directory,
        environment: environment,
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 15));
      devices = result.stdout.toString();
    } on Object {
      // Falls back to the CPU below.
    }
    final ({String backend, int device})? selected = selectAudioCppDevice(
      devices,
      preferredBackend: kGpuBackend,
    );
    return (
      executable: executable,
      arguments: <String>[
        '--config',
        configPath,
        '--backend',
        if (selected == null)
          'cpu'
        else ...<String>[selected.backend, '--device', '${selected.device}'],
        '--no-ui',
      ],
      workingDirectory: directory,
      environment: environment,
    );
  }

  /// Picks the best GPU backend + device from `audiocpp_server --list-devices --json`,
  /// preferring native backends (`metal` / `cuda` / `rocm`) per [preferredBackend]
  /// and falling back to `vulkan`. Returns null when only CPU is available.
  static ({String backend, int device})? selectAudioCppDevice(
    String json, {
    String preferredBackend = '',
  }) {
    try {
      final Object? rawDevices = (jsonDecode(json) as Map)['devices'];
      if (rawDevices is! List) {
        return null;
      }
      final List<Map<dynamic, dynamic>> all =
          rawDevices.whereType<Map<dynamic, dynamic>>().toList();
      final String pref = preferredBackend.trim().toLowerCase();
      final List<String> order = switch (pref) {
        'metal' => const <String>['metal', 'vulkan'],
        'cuda' => const <String>['cuda', 'rocm', 'vulkan'],
        'rocm' || 'hip' => const <String>['rocm', 'hip', 'cuda', 'vulkan'],
        'vulkan' || 'openvino' => const <String>['vulkan', 'cuda', 'rocm'],
        _ => const <String>['metal', 'cuda', 'rocm', 'hip', 'vulkan'],
      };
      for (final String backend in order) {
        final List<Map<dynamic, dynamic>> matching =
            all
                .where(
                  (Map<dynamic, dynamic> d) =>
                      (d['backend']?.toString().toLowerCase() ?? '') == backend,
                )
                .toList();
        if (matching.isEmpty) {
          continue;
        }
        final Map<dynamic, dynamic> picked = matching.firstWhere(
          (Map<dynamic, dynamic> d) => d['type'] == 'discrete',
          orElse: () => matching.first,
        );
        final Object? index = picked['index'];
        if (index is int) {
          return (backend: backend, device: index);
        }
      }
      return null;
    } on Object {
      return null;
    }
  }

  /// Picks a Vulkan device from `--list-devices --json`, a dedicated GPU
  /// first. Null when there is none.
  static int? selectVulkanDevice(String json) {
    try {
      final Object? devices = (jsonDecode(json) as Map)['devices'];
      final List<Map<dynamic, dynamic>> vulkan =
          (devices as List)
              .whereType<Map<dynamic, dynamic>>()
              .where((Map<dynamic, dynamic> d) => d['backend'] == 'vulkan')
              .toList();
      if (vulkan.isEmpty) {
        return null;
      }
      final Map<dynamic, dynamic> selected = vulkan.firstWhere(
        (Map<dynamic, dynamic> d) => d['type'] == 'gpu',
        orElse: () => vulkan.first,
      );
      return selected['index'] as int?;
    } on Object {
      return null;
    }
  }

  void _throwIfCancelled() {
    if (_cancelled) {
      throw const VoiceRuntimeInstallCancelled();
    }
  }

  Future<void> _deleteOldVersions(VoiceRuntimePackage current) async {
    await for (final FileSystemEntity entity in _runtimeRoot.list()) {
      final String name = p.basename(entity.path);
      if (entity is Directory &&
          name.startsWith('${current.kind.name}-') &&
          name != current.id) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          // Still running; removed by the next installation.
        }
      }
    }
  }

  static Future<void> _deleteIfExists(FileSystemEntity entity) async {
    if (await entity.exists()) {
      await entity.delete(recursive: true);
    }
  }
}

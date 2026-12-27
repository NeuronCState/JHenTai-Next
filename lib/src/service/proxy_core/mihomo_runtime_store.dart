import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../utils/archive_util.dart';
import '../engine/download/app_download_proxy.dart';
import '../engine/download/download_engine.dart';
import '../engine/download/selecting_download_engine.dart';
import '../engine/llama_runtime_store.dart' show currentLlamaRuntimeArchitecture;

const String mihomoVersion = 'v1.19.36';

class MihomoArtifact {
  const MihomoArtifact({
    required this.fileName,
    required this.sizeBytes,
    required this.sha256,
  });

  final String fileName;
  final int sizeBytes;
  final String sha256;

  bool get isZip => fileName.endsWith('.zip');

  Uri get url => Uri.parse(
    'https://github.com/MetaCubeX/mihomo/releases/download/'
    '$mihomoVersion/$fileName',
  );
}

/// Null on platforms where the core cannot run as a child process.
MihomoArtifact? selectMihomoArtifact({
  required String operatingSystem,
  required String architecture,
}) => switch ('$operatingSystem-$architecture') {
  'macos-arm64' => const MihomoArtifact(
    fileName: 'mihomo-darwin-arm64-$mihomoVersion.gz',
    sizeBytes: 22903729,
    sha256: '49ef7ee8877093f645c1c3b233af7846411591fca2c02c95e9626ae558536acb',
  ),
  'macos-x64' => const MihomoArtifact(
    fileName: 'mihomo-darwin-amd64-compatible-$mihomoVersion.gz',
    sizeBytes: 24635401,
    sha256: '36cd7990fe964a73fc17d0cfa7faf95e29e2d4cdfbd7c810bdb395f3e34c3f63',
  ),
  'linux-arm64' => const MihomoArtifact(
    fileName: 'mihomo-linux-arm64-$mihomoVersion.gz',
    sizeBytes: 22864950,
    sha256: '8ded8c0519e8c10cecdc0e41f1317e798c47947f7337c91a562600ab3ce60925',
  ),
  'linux-x64' => const MihomoArtifact(
    fileName: 'mihomo-linux-amd64-compatible-$mihomoVersion.gz',
    sizeBytes: 25160087,
    sha256: 'fd5dffb1d8b3a9428fc63b42dc31c7620165cb46a76e0fe313eb1d41ef4d0f69',
  ),
  'windows-arm64' => const MihomoArtifact(
    fileName: 'mihomo-windows-arm64-$mihomoVersion.zip',
    sizeBytes: 22271766,
    sha256: '814bfafc43d5d5ddc51b7cf9d8c97f8a083a84b8ba9aab1a002d6ca4a69a96ed',
  ),
  'windows-x64' => const MihomoArtifact(
    fileName: 'mihomo-windows-amd64-compatible-$mihomoVersion.zip',
    sizeBytes: 24858510,
    sha256: 'db4f54de11ebc2e8dcfeb1fe5bee722a4cdcafe66c5f79fc652a55ad98911609',
  ),
  _ => null,
};

/// Resolves the mihomo binary bundled inside Full desktop packages, or
/// downloads the official mihomo (Clash.Meta, GPL-3.0) binary on demand for
/// Lite editions (or local dev builds).
class MihomoRuntimeStore {
  MihomoRuntimeStore({
    required this.rootDirectory,
    DownloadEngine? engine,
    MihomoArtifact? artifact,
    File? bundledExecutableOverride,
  }) : _engine = engine ?? SelectingDownloadEngine.shared,
       _bundledExecutableOverride = bundledExecutableOverride,
       artifact =
           artifact ??
           selectMihomoArtifact(
             operatingSystem: Platform.operatingSystem,
             architecture: currentLlamaRuntimeArchitecture(),
           );

  final Directory rootDirectory;
  final MihomoArtifact? artifact;
  final DownloadEngine _engine;
  final File? _bundledExecutableOverride;
  DownloadHandle? _active;

  Directory get _installDirectory =>
      Directory(p.join(rootDirectory.path, mihomoVersion));

  File get executable => File(
    p.join(
      _installDirectory.path,
      Platform.isWindows ? 'mihomo.exe' : 'mihomo',
    ),
  );

  /// Finds a bundled mihomo executable shipped with the Full desktop package.
  static Future<File?> resolveBundledExecutable({
    String? exeDirOverride,
  }) async {
    final String binName = Platform.isWindows ? 'mihomo.exe' : 'mihomo';
    final String exeDir = exeDirOverride ?? p.dirname(Platform.resolvedExecutable);
    final List<String> candidates = <String>[
      if (Platform.isMacOS) p.join(exeDir, '..', 'Resources', binName),
      p.join(exeDir, binName),
      p.join(exeDir, 'bin', binName),
    ];
    for (final String candidate in candidates) {
      final File file = File(p.normalize(candidate));
      if (await file.exists()) {
        return file;
      }
    }
    return null;
  }

  /// Returns the bundled executable (Full edition) if present, otherwise the
  /// downloaded executable (Lite edition / local dev), or null when missing.
  Future<File?> resolveInstalledExecutable() async {
    final File? override = _bundledExecutableOverride;
    if (override != null && await override.exists()) {
      return override;
    }
    final File? bundled = await resolveBundledExecutable();
    if (bundled != null) {
      return bundled;
    }
    if (await executable.exists()) {
      return executable;
    }
    return null;
  }

  Future<bool> isInstalled() async => await resolveInstalledExecutable() != null;

  /// Returns the verified executable, downloading it if needed.
  Future<File> ensureInstalled({void Function(double)? onProgress}) async {
    final File? existing = await resolveInstalledExecutable();
    if (existing != null) {
      return existing;
    }
    final MihomoArtifact? selected = artifact;
    if (selected == null) {
      throw UnsupportedError('No proxy core for this platform');
    }
    await rootDirectory.create(recursive: true);
    final File archive = File(p.join(rootDirectory.path, selected.fileName));
    final DownloadHandle handle = _engine.start(
      DownloadRequest(
        uris: <Uri>[selected.url],
        targetFile: archive,
        proxy: appDownloadProxyFor(selected.url),
        expectedSize: selected.sizeBytes,
        sha256: selected.sha256,
      ),
    );
    _active = handle;
    final StreamSubscription<DownloadProgress> subscription = handle.progress
        .listen(
          (DownloadProgress value) => onProgress?.call(
            (value.receivedBytes / selected.sizeBytes).clamp(0.0, 1.0),
          ),
        );
    try {
      await handle.result;
      await _install(archive, selected);
      return executable;
    } finally {
      _active = null;
      await subscription.cancel();
      if (await archive.exists()) {
        await archive.delete();
      }
    }
  }

  void cancel() => unawaited(_active?.cancel(keepPartial: true));

  /// The executable only appears under its final name once it is complete.
  Future<void> _install(File archive, MihomoArtifact selected) async {
    final Directory staging = Directory('${_installDirectory.path}.staging');
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    try {
      File unpacked = File(p.join(staging.path, 'mihomo'));
      if (selected.isZip) {
        if (!await extractZipArchive(archive.path, staging.path)) {
          throw const FileSystemException('Unable to extract the proxy core');
        }
        unpacked = await staging
            .list(recursive: true)
            .where((FileSystemEntity e) => e is File)
            .cast<File>()
            .firstWhere((File f) => f.path.toLowerCase().endsWith('.exe'));
      } else {
        await staging.create(recursive: true);
        await archive
            .openRead()
            .transform(gzip.decoder)
            .pipe(unpacked.openWrite());
        final ProcessResult chmod = await Process.run('chmod', <String>[
          '700',
          unpacked.path,
        ]);
        if (chmod.exitCode != 0) {
          throw const FileSystemException('Unable to mark core executable');
        }
      }
      await _installDirectory.create(recursive: true);
      await unpacked.rename(executable.path);
    } finally {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }
}

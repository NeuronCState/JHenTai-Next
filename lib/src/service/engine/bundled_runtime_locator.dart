import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolves the directory containing bundled native inference runtimes
/// (`runtime/llama`, `runtime/audiocpp`, `runtime/cuda`) shipped inside Full
/// desktop packages.
Directory? bundledRuntimeRootDirectory({String? resolvedExecutablePath}) {
  final String exe = resolvedExecutablePath ?? Platform.resolvedExecutable;
  if (exe.isEmpty) {
    return null;
  }
  final String exeDir = p.dirname(exe);
  final List<String> candidates = <String>[
    if (Platform.isMacOS)
      p.normalize(p.join(exeDir, '..', 'Resources', 'runtime')),
    p.join(exeDir, 'runtime'),
  ];
  for (final String path in candidates) {
    final Directory dir = Directory(path);
    if (dir.existsSync()) {
      return dir;
    }
  }
  return null;
}

String? bundledLlamaServerPath({String? resolvedExecutablePath}) {
  final Directory? root = bundledRuntimeRootDirectory(
    resolvedExecutablePath: resolvedExecutablePath,
  );
  if (root == null) {
    return null;
  }
  final String bin = Platform.isWindows ? 'llama-server.exe' : 'llama-server';
  final File exe = File(p.join(root.path, 'llama', bin));
  return exe.existsSync() ? exe.path : null;
}

String? bundledAudioCppServerPath({String? resolvedExecutablePath}) {
  final Directory? root = bundledRuntimeRootDirectory(
    resolvedExecutablePath: resolvedExecutablePath,
  );
  if (root == null) {
    return null;
  }
  final String bin =
      Platform.isWindows ? 'audiocpp_server.exe' : 'audiocpp_server';
  final File exe = File(p.join(root.path, 'audiocpp', bin));
  return exe.existsSync() ? exe.path : null;
}

/// Builds process environment variables so bundled `llama-server` and
/// `audiocpp_server` binaries locate sibling libraries and shared CUDA runtime
/// DLLs/SOs in `<runtime>/cuda`.
Map<String, String> bundledRuntimeLibraryEnvironment(
  String executableDirectory, {
  String? resolvedExecutablePath,
}) {
  final Directory? root = bundledRuntimeRootDirectory(
    resolvedExecutablePath: resolvedExecutablePath,
  );
  final List<String> extraDirs = <String>[
    executableDirectory,
    if (root != null && Directory(p.join(root.path, 'cuda')).existsSync())
      p.join(root.path, 'cuda'),
  ];

  if (Platform.isWindows) {
    final String existing = Platform.environment['PATH'] ?? '';
    return <String, String>{
      'PATH': <String>[
        ...extraDirs,
        if (existing.isNotEmpty) existing,
      ].join(';'),
    };
  }
  if (Platform.isLinux) {
    final String existing = Platform.environment['LD_LIBRARY_PATH'] ?? '';
    return <String, String>{
      'LD_LIBRARY_PATH': <String>[
        ...extraDirs,
        if (existing.isNotEmpty) existing,
      ].join(':'),
    };
  }
  if (Platform.isMacOS) {
    final String existing = Platform.environment['DYLD_LIBRARY_PATH'] ?? '';
    return <String, String>{
      'DYLD_LIBRARY_PATH': <String>[
        ...extraDirs,
        if (existing.isNotEmpty) existing,
      ].join(':'),
    };
  }
  return const <String, String>{};
}

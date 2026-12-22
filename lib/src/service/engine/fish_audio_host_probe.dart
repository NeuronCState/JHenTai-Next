import 'dart:async';
import 'dart:io';

enum FishAudioHostOs { macos, windows, linux, mobile, unknown }

typedef FishAudioCommandRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

typedef FishAudioFileReader = Future<String?> Function(String path);

/// Snapshot of host OS, architecture, memory, GPU/VRAM, and model directory
/// free space used to recommend appropriate Fish Audio 3 & 2 model variants.
class FishAudioHostEnvironment {
  const FishAudioHostEnvironment({
    required this.os,
    required this.storagePath,
    this.arch = 'unknown',
    this.isAppleSilicon = false,
    this.totalRamBytes,
    this.freeDiskBytes,
    this.gpuName,
    this.vramBytes,
  });

  static const double _bytesPerGib = 1024 * 1024 * 1024;

  final FishAudioHostOs os;
  final String storagePath;
  final String arch;
  final bool isAppleSilicon;
  final int? totalRamBytes;
  final int? freeDiskBytes;
  final String? gpuName;
  final int? vramBytes;

  double? get totalRamGb =>
      totalRamBytes == null ? null : totalRamBytes! / _bytesPerGib;

  double? get freeDiskGb =>
      freeDiskBytes == null ? null : freeDiskBytes! / _bytesPerGib;

  double? get vramGb => vramBytes == null ? null : vramBytes! / _bytesPerGib;

  bool get isMobile => os == FishAudioHostOs.mobile;

  String get osLabel => switch (os) {
    FishAudioHostOs.macos =>
      isAppleSilicon ? 'macOS (Apple Silicon)' : 'macOS ($arch)',
    FishAudioHostOs.windows => 'Windows ($arch)',
    FishAudioHostOs.linux => 'Linux ($arch)',
    FishAudioHostOs.mobile => 'Mobile',
    FishAudioHostOs.unknown => 'Unknown ($arch)',
  };

  String get recommendedBackendLabel => switch (os) {
    FishAudioHostOs.macos when isAppleSilicon => 'Apple Silicon · MLX',
    FishAudioHostOs.macos => 'macOS · BF16 / CPU',
    FishAudioHostOs.windows =>
      vramBytes != null ? 'Windows · CUDA / INT4' : 'Windows · INT4 / BF16',
    FishAudioHostOs.linux =>
      vramBytes != null ? 'Linux · CUDA / INT4' : 'Linux · INT4 / BF16',
    FishAudioHostOs.mobile => 'Host required',
    FishAudioHostOs.unknown => 'Desktop',
  };

  String get summaryLabel {
    final List<String> parts = <String>[osLabel];
    if (totalRamGb != null) {
      parts.add('RAM ${totalRamGb!.toStringAsFixed(0)} GB');
    }
    if (vramGb != null && !isAppleSilicon) {
      parts.add('VRAM ${vramGb!.toStringAsFixed(0)} GB');
    }
    if (freeDiskGb != null) {
      parts.add('Free ${freeDiskGb!.toStringAsFixed(1)} GB');
    }
    return parts.join(' · ');
  }
}

/// Probes host hardware and disk space with safe fallbacks and timeouts so
/// environment detection never crashes or blocks the UI.
class FishAudioHostProbe {
  FishAudioHostProbe({
    FishAudioCommandRunner? commandRunner,
    FishAudioFileReader? fileReader,
    FishAudioHostOs? osOverride,
    Duration commandTimeout = const Duration(seconds: 6),
  }) : _commandRunner = commandRunner ?? Process.run,
       _fileReader = fileReader ?? _defaultFileReader,
       _osOverride = osOverride,
       _commandTimeout = commandTimeout;

  final FishAudioCommandRunner _commandRunner;
  final FishAudioFileReader _fileReader;
  final FishAudioHostOs? _osOverride;
  final Duration _commandTimeout;

  static FishAudioHostOs detectCurrentOs() {
    if (Platform.isAndroid || Platform.isIOS) return FishAudioHostOs.mobile;
    if (Platform.isMacOS) return FishAudioHostOs.macos;
    if (Platform.isWindows) return FishAudioHostOs.windows;
    if (Platform.isLinux) return FishAudioHostOs.linux;
    return FishAudioHostOs.unknown;
  }

  Future<FishAudioHostEnvironment> probe({required String storagePath}) async {
    final FishAudioHostOs os = _osOverride ?? detectCurrentOs();
    if (os == FishAudioHostOs.mobile) {
      return FishAudioHostEnvironment(
        os: FishAudioHostOs.mobile,
        storagePath: storagePath,
      );
    }
    return switch (os) {
      FishAudioHostOs.macos => _probeMacOs(storagePath),
      FishAudioHostOs.windows => _probeWindows(storagePath),
      FishAudioHostOs.linux => _probeLinux(storagePath),
      _ => FishAudioHostEnvironment(os: os, storagePath: storagePath),
    };
  }

  Future<FishAudioHostEnvironment> _probeMacOs(String storagePath) async {
    final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
      _runStdout('uname', <String>['-m']),
      _runStdout('sysctl', <String>['-n', 'hw.memsize']),
      _probeDfFreeBytes(storagePath),
    ]);
    final String arch = (results[0] as String?)?.trim() ?? 'unknown';
    final bool isAppleSilicon = arch.toLowerCase() == 'arm64';
    final int? ramBytes = int.tryParse((results[1] as String?)?.trim() ?? '');
    final int? freeDiskBytes = results[2] as int?;
    return FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: storagePath,
      arch: arch,
      isAppleSilicon: isAppleSilicon,
      totalRamBytes: ramBytes,
      freeDiskBytes: freeDiskBytes,
      gpuName: isAppleSilicon ? 'Apple Silicon (Unified Memory)' : null,
      vramBytes: isAppleSilicon ? ramBytes : null,
    );
  }

  Future<FishAudioHostEnvironment> _probeWindows(String storagePath) async {
    final String arch =
        Platform.environment['PROCESSOR_ARCHITECTURE'] ?? 'x64';
    final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
      _probeWindowsRamBytes(),
      _probeWindowsFreeDiskBytes(storagePath),
      _probeNvidiaGpu(),
    ]);
    final int? ramBytes = results[0] as int?;
    final int? freeDiskBytes = results[1] as int?;
    final ({String name, int vramBytes})? gpu =
        results[2] as ({String name, int vramBytes})?;
    return FishAudioHostEnvironment(
      os: FishAudioHostOs.windows,
      storagePath: storagePath,
      arch: arch,
      totalRamBytes: ramBytes,
      freeDiskBytes: freeDiskBytes,
      gpuName: gpu?.name,
      vramBytes: gpu?.vramBytes,
    );
  }

  Future<FishAudioHostEnvironment> _probeLinux(String storagePath) async {
    final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
      _runStdout('uname', <String>['-m']),
      _probeLinuxMemInfoBytes(),
      _probeDfFreeBytes(storagePath),
      _probeNvidiaGpu(),
    ]);
    final String arch = (results[0] as String?)?.trim() ?? 'unknown';
    final int? ramBytes = results[1] as int?;
    final int? freeDiskBytes = results[2] as int?;
    final ({String name, int vramBytes})? gpu =
        results[3] as ({String name, int vramBytes})?;
    return FishAudioHostEnvironment(
      os: FishAudioHostOs.linux,
      storagePath: storagePath,
      arch: arch,
      totalRamBytes: ramBytes,
      freeDiskBytes: freeDiskBytes,
      gpuName: gpu?.name,
      vramBytes: gpu?.vramBytes,
    );
  }

  Future<int?> _probeWindowsRamBytes() async {
    final String? psOutput = await _runStdout('powershell', <String>[
      '-NoProfile',
      '-Command',
      '(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory',
    ]);
    final int? fromPs = _parseFirstInt(psOutput);
    if (fromPs != null && fromPs > 0) return fromPs;

    final String? wmicOutput = await _runStdout('wmic', <String>[
      'computersystem',
      'get',
      'TotalPhysicalMemory',
      '/value',
    ]);
    return _parseFirstInt(wmicOutput);
  }

  Future<int?> _probeWindowsFreeDiskBytes(String storagePath) async {
    final RegExpMatch? match = RegExp(
      r'^([A-Za-z]):',
    ).firstMatch(storagePath.trim());
    final String drive = match?.group(1)?.toUpperCase() ?? 'C';
    final String? output = await _runStdout('powershell', <String>[
      '-NoProfile',
      '-Command',
      "(Get-PSDrive -Name '$drive').Free",
    ]);
    return _parseFirstInt(output);
  }

  Future<int?> _probeLinuxMemInfoBytes() async {
    try {
      final String? content = await _fileReader('/proc/meminfo');
      if (content == null) return null;
      final RegExpMatch? match = RegExp(
        r'^MemTotal:\s*(\d+)\s*kB',
        multiLine: true,
      ).firstMatch(content);
      if (match == null) return null;
      final int? kb = int.tryParse(match.group(1)!);
      return kb == null ? null : kb * 1024;
    } on Object {
      return null;
    }
  }

  Future<int?> _probeDfFreeBytes(String storagePath) async {
    final String? output = await _runStdout('df', <String>['-Pk', storagePath]);
    if (output == null) return null;
    final List<String> lines =
        output
            .trim()
            .split('\n')
            .where((String line) => line.trim().isNotEmpty)
            .toList();
    if (lines.length < 2) return null;
    final List<String> fields = lines.last.trim().split(RegExp(r'\s+'));
    if (fields.length < 4) return null;
    final int? availableKiB = int.tryParse(fields[3]);
    return availableKiB == null ? null : availableKiB * 1024;
  }

  Future<({String name, int vramBytes})?> _probeNvidiaGpu() async {
    final String? output = await _runStdout('nvidia-smi', <String>[
      '--query-gpu=name,memory.total',
      '--format=csv,noheader,nounits',
    ]);
    if (output == null) return null;
    final String firstLine =
        output
            .split('\n')
            .map((String line) => line.trim())
            .firstWhere((String line) => line.isNotEmpty, orElse: () => '');
    if (firstLine.isEmpty) return null;
    final List<String> parts = firstLine.split(',');
    if (parts.length < 2) return null;
    final String name = parts[0].trim();
    final double? mib = double.tryParse(parts[1].trim());
    if (name.isEmpty || mib == null || mib <= 0) return null;
    return (name: name, vramBytes: (mib * 1024 * 1024).round());
  }

  Future<String?> _runStdout(String executable, List<String> arguments) async {
    try {
      final ProcessResult result = await _commandRunner(
        executable,
        arguments,
      ).timeout(_commandTimeout);
      if (result.exitCode != 0) return null;
      return result.stdout.toString();
    } on Object {
      return null;
    }
  }

  static int? _parseFirstInt(String? output) {
    if (output == null) return null;
    final RegExpMatch? match = RegExp(r'(\d+)').firstMatch(output);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static Future<String?> _defaultFileReader(String path) async {
    final File file = File(path);
    if (!await file.exists()) return null;
    return file.readAsString();
  }
}

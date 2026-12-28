import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

class SystemResourceSnapshot {
  const SystemResourceSnapshot({
    required this.cpuUsage,
    required this.cpuCores,
    required this.memoryUsage,
    required this.memoryUsedBytes,
    required this.memoryTotalBytes,
  });

  final double? cpuUsage; // 0.0 ... 1.0 (null until second sample or unsupported)
  final int cpuCores;
  final double? memoryUsage; // 0.0 ... 1.0
  final int memoryUsedBytes;
  final int memoryTotalBytes;
}

/// Lightweight, zero-subprocess system CPU & memory sampler for the Flutter
/// host silent-mode dashboard (Windows via kernel32 FFI, Linux via /proc).
class SystemResourceSampler {
  int? _prevIdle;
  int? _prevTotal;

  SystemResourceSnapshot sample() {
    final int cores = Platform.numberOfProcessors;
    if (Platform.isWindows) {
      return _sampleWindows(cores);
    }
    if (Platform.isLinux) {
      return _sampleLinux(cores);
    }
    return SystemResourceSnapshot(
      cpuUsage: null,
      cpuCores: cores,
      memoryUsage: null,
      memoryUsedBytes: 0,
      memoryTotalBytes: 0,
    );
  }

  double? _cpuFromTicks(int idle, int total) {
    final int? pIdle = _prevIdle;
    final int? pTotal = _prevTotal;
    _prevIdle = idle;
    _prevTotal = total;
    if (pIdle == null || pTotal == null) {
      return null;
    }
    final int dTotal = total - pTotal;
    final int dIdle = idle - pIdle;
    if (dTotal <= 0) {
      return null;
    }
    return ((dTotal - dIdle) / dTotal).clamp(0.0, 1.0);
  }

  SystemResourceSnapshot _sampleWindows(int cores) {
    double? cpuUsage;
    double? memUsage;
    int memUsed = 0;
    int memTotal = 0;
    try {
      final ffi.DynamicLibrary k32 = ffi.DynamicLibrary.open('kernel32.dll');
      final _GetSystemTimesDart getSystemTimes =
          k32.lookupFunction<_GetSystemTimesNative, _GetSystemTimesDart>(
            'GetSystemTimes',
          );
      final ffi.Pointer<_FileTime> idle = calloc<_FileTime>();
      final ffi.Pointer<_FileTime> kernel = calloc<_FileTime>();
      final ffi.Pointer<_FileTime> user = calloc<_FileTime>();
      try {
        if (getSystemTimes(idle, kernel, user) != 0) {
          final int idleTicks = _fileTimeToInt(idle.ref);
          final int totalTicks =
              _fileTimeToInt(kernel.ref) + _fileTimeToInt(user.ref);
          cpuUsage = _cpuFromTicks(idleTicks, totalTicks);
        }
      } finally {
        calloc.free(idle);
        calloc.free(kernel);
        calloc.free(user);
      }

      final _GlobalMemoryStatusExDart globalMemoryStatusEx = k32
          .lookupFunction<
            _GlobalMemoryStatusExNative,
            _GlobalMemoryStatusExDart
          >('GlobalMemoryStatusEx');
      final ffi.Pointer<_MemoryStatusEx> status = calloc<_MemoryStatusEx>();
      try {
        status.ref.dwLength = ffi.sizeOf<_MemoryStatusEx>();
        if (globalMemoryStatusEx(status) != 0) {
          memTotal = status.ref.ullTotalPhys;
          final int avail = status.ref.ullAvailPhys;
          memUsed = (memTotal - avail).clamp(0, memTotal);
          if (memTotal > 0) {
            memUsage = (memUsed / memTotal).clamp(0.0, 1.0);
          }
        }
      } finally {
        calloc.free(status);
      }
    } on Object {
      // Fall back gracefully if FFI lookup fails.
    }
    return SystemResourceSnapshot(
      cpuUsage: cpuUsage,
      cpuCores: cores,
      memoryUsage: memUsage,
      memoryUsedBytes: memUsed,
      memoryTotalBytes: memTotal,
    );
  }

  SystemResourceSnapshot _sampleLinux(int cores) {
    double? cpuUsage;
    double? memUsage;
    int memUsed = 0;
    int memTotal = 0;
    try {
      final List<String> statLines = File('/proc/stat').readAsLinesSync();
      if (statLines.isNotEmpty && statLines.first.startsWith('cpu ')) {
        final List<int> vals =
            statLines.first
                .split(RegExp(r'\s+'))
                .skip(1)
                .map(int.tryParse)
                .whereType<int>()
                .toList();
        if (vals.length >= 4) {
          final int idle = vals[3] + (vals.length > 4 ? vals[4] : 0);
          final int total = vals.fold<int>(0, (int a, int b) => a + b);
          cpuUsage = _cpuFromTicks(idle, total);
        }
      }
    } on Object {
      // Ignore /proc/stat read error.
    }
    try {
      int? totalKb;
      int? availKb;
      for (final String line in File('/proc/meminfo').readAsLinesSync()) {
        if (line.startsWith('MemTotal:')) {
          totalKb = int.tryParse(line.replaceAll(RegExp(r'\D+'), ''));
        } else if (line.startsWith('MemAvailable:')) {
          availKb = int.tryParse(line.replaceAll(RegExp(r'\D+'), ''));
        }
        if (totalKb != null && availKb != null) {
          break;
        }
      }
      if (totalKb != null && availKb != null && totalKb > 0) {
        memTotal = totalKb * 1024;
        memUsed = ((totalKb - availKb) * 1024).clamp(0, memTotal);
        memUsage = (memUsed / memTotal).clamp(0.0, 1.0);
      }
    } on Object {
      // Ignore /proc/meminfo read error.
    }
    return SystemResourceSnapshot(
      cpuUsage: cpuUsage,
      cpuCores: cores,
      memoryUsage: memUsage,
      memoryUsedBytes: memUsed,
      memoryTotalBytes: memTotal,
    );
  }
}

int _fileTimeToInt(_FileTime ft) => (ft.dwHighDateTime << 32) | ft.dwLowDateTime;

final class _FileTime extends ffi.Struct {
  @ffi.Uint32()
  external int dwLowDateTime;

  @ffi.Uint32()
  external int dwHighDateTime;
}

final class _MemoryStatusEx extends ffi.Struct {
  @ffi.Uint32()
  external int dwLength;

  @ffi.Uint32()
  external int dwMemoryLoad;

  @ffi.Uint64()
  external int ullTotalPhys;

  @ffi.Uint64()
  external int ullAvailPhys;

  @ffi.Uint64()
  external int ullTotalPageFile;

  @ffi.Uint64()
  external int ullAvailPageFile;

  @ffi.Uint64()
  external int ullTotalVirtual;

  @ffi.Uint64()
  external int ullAvailVirtual;

  @ffi.Uint64()
  external int ullAvailExtendedVirtual;
}

typedef _GetSystemTimesNative =
    ffi.Int32 Function(
      ffi.Pointer<_FileTime>,
      ffi.Pointer<_FileTime>,
      ffi.Pointer<_FileTime>,
    );
typedef _GetSystemTimesDart =
    int Function(
      ffi.Pointer<_FileTime>,
      ffi.Pointer<_FileTime>,
      ffi.Pointer<_FileTime>,
    );

typedef _GlobalMemoryStatusExNative =
    ffi.Int32 Function(ffi.Pointer<_MemoryStatusEx>);
typedef _GlobalMemoryStatusExDart =
    int Function(ffi.Pointer<_MemoryStatusEx>);

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Lightweight wrapper around `aria2c` for desktop model downloads.
///
/// Provides native C++ multi-connection splitting, `.aria2` resume control
/// files, infinite reconnect retries, and low-speed/stall detection.
/// On mobile platforms (or when `aria2c` is unavailable), callers fall back to
/// the resilient Dart HTTP Range downloader.
class Aria2Downloader {
  Aria2Downloader._();

  @visibleForTesting
  static String? testBinaryOverride;

  static String? _cachedBinaryPath;
  static bool _resolved = false;

  @visibleForTesting
  static void resetCache() {
    _cachedBinaryPath = null;
    _resolved = false;
  }

  static Future<String?> resolveBinaryPath() async {
    final String? override = testBinaryOverride;
    if (override != null) {
      return override.trim().isEmpty ? null : override.trim();
    }
    if (Platform.isIOS || Platform.isAndroid) {
      return null;
    }
    if (_resolved) {
      return _cachedBinaryPath;
    }
    _resolved = true;

    final List<String> candidates = <String>[
      if (Platform.isMacOS)
        p.normalize(
          p.join(
            p.dirname(Platform.resolvedExecutable),
            '..',
            'Resources',
            'bin',
            'aria2c',
          ),
        ),
      if (Platform.isWindows)
        p.normalize(
          p.join(
            p.dirname(Platform.resolvedExecutable),
            'bin',
            'aria2c.exe',
          ),
        ),
      '/opt/homebrew/bin/aria2c',
      '/usr/local/bin/aria2c',
    ];

    for (final String candidate in candidates) {
      if (await File(candidate).exists()) {
        _cachedBinaryPath = candidate;
        return candidate;
      }
    }

    try {
      final ProcessResult probe = await Process.run(
        Platform.isWindows ? 'where' : 'which',
        <String>['aria2c'],
      );
      if (probe.exitCode == 0) {
        final String first =
            probe.stdout
                .toString()
                .split(RegExp(r'\r?\n'))
                .map((String s) => s.trim())
                .firstWhere((String s) => s.isNotEmpty, orElse: () => '');
        if (first.isNotEmpty && await File(first).exists()) {
          _cachedBinaryPath = first;
          return first;
        }
      }
    } on Object {
      // Ignore lookup failures and fall back to built-in Dart downloader.
    }

    _cachedBinaryPath = null;
    return null;
  }

  static final RegExp _progressRegex = RegExp(
    r'\[#[0-9a-fA-F]+\s+([0-9.]+)\s*([KMG]?i?B)\s*/\s*([0-9.]+)\s*([KMG]?i?B)(?:\([^)]*\))?(?:\s+CN:\d+)?(?:\s+DL:([0-9.]+)\s*([KMG]?i?B))?',
  );

  static ({int receivedBytes, int totalBytes, double speedBytesPerSecond})?
  parseProgressLine(String line) {
    final Match? match = _progressRegex.firstMatch(line);
    if (match == null) {
      return null;
    }
    final int? received = _parseBytes(match.group(1), match.group(2));
    final int? total = _parseBytes(match.group(3), match.group(4));
    if (received == null || total == null || total <= 0) {
      return null;
    }
    final double speed =
        _parseBytes(match.group(5), match.group(6))?.toDouble() ?? 0.0;
    return (
      receivedBytes: received,
      totalBytes: total,
      speedBytesPerSecond: speed,
    );
  }

  static int? _parseBytes(String? rawValue, String? rawUnit) {
    if (rawValue == null || rawUnit == null) {
      return null;
    }
    final double? value = double.tryParse(rawValue);
    if (value == null || !value.isFinite) {
      return null;
    }
    final double multiplier = switch (rawUnit) {
      'B' => 1.0,
      'KiB' => 1024.0,
      'MiB' => 1024.0 * 1024.0,
      'GiB' => 1024.0 * 1024.0 * 1024.0,
      'KB' => 1000.0,
      'MB' => 1000.0 * 1000.0,
      'GB' => 1000.0 * 1000.0 * 1000.0,
      _ => 1.0,
    };
    return (value * multiplier).round();
  }

  static Future<void> downloadFile({
    required Uri uri,
    required File targetFile,
    int threads = 8,
    bool bypassProxy = false,
    Map<String, String>? headers,
    int? expectedTotalBytes,
    required bool Function() isCancelled,
    void Function(
      int receivedBytes,
      int totalBytes,
      double speedBytesPerSecond,
    )?
    onProgress,
    void Function(Process process)? onProcessStarted,
  }) async {
    final String? binary = await resolveBinaryPath();
    if (binary == null) {
      throw StateError('aria2c binary is not available');
    }
    await targetFile.parent.create(recursive: true);

    final int effectiveThreads = threads.clamp(1, 16);
    final List<String> args = <String>[
      '--continue=true',
      '--allow-overwrite=true',
      '--auto-file-renaming=false',
      '--max-connection-per-server=$effectiveThreads',
      '--split=$effectiveThreads',
      '--min-split-size=4M',
      '--max-tries=0',
      '--retry-wait=3',
      '--timeout=20',
      '--connect-timeout=15',
      '--lowest-speed-limit=10K',
      '--summary-interval=1',
      '--console-log-level=notice',
      '--dir=${targetFile.parent.path}',
      '--out=${p.basename(targetFile.path)}',
      if (bypassProxy) '--all-proxy=',
      if (headers != null)
        for (final MapEntry<String, String> entry in headers.entries)
          '--header=${entry.key}: ${entry.value}',
      uri.toString(),
    ];

    final Map<String, String>? env =
        bypassProxy
            ? <String, String>{
              ...Platform.environment,
              'HTTP_PROXY': '',
              'HTTPS_PROXY': '',
              'ALL_PROXY': '',
              'http_proxy': '',
              'https_proxy': '',
              'all_proxy': '',
            }
            : null;

    final Process process = await Process.start(
      binary,
      args,
      environment: env,
    );
    onProcessStarted?.call(process);

    DateTime lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
    String lastStderr = '';
    Timer? cancelTimer;
    bool cancelled = false;

    void handleLine(String line) {
      final parsed = parseProgressLine(line);
      if (parsed == null || onProgress == null) {
        return;
      }
      final DateTime now = DateTime.now();
      if (now.difference(lastEmit).inMilliseconds < 250) {
        return;
      }
      lastEmit = now;
      final int total =
          expectedTotalBytes != null && expectedTotalBytes > 0
              ? expectedTotalBytes
              : parsed.totalBytes;
      onProgress(
        parsed.receivedBytes.clamp(0, total),
        total,
        parsed.speedBytesPerSecond,
      );
    }

    final StreamSubscription<String> stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleLine);
    final StreamSubscription<String> stderrSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
          final String trimmed = line.trim();
          if (trimmed.isNotEmpty) {
            lastStderr = trimmed;
          }
          handleLine(line);
        });

    cancelTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!cancelled && isCancelled()) {
        cancelled = true;
        try {
          process.kill(ProcessSignal.sigterm);
        } on Object {
          // Process may have already exited.
        }
      }
    });

    try {
      final int exitCode = await process.exitCode;
      if (cancelled || isCancelled()) {
        throw const Aria2DownloadCancelled();
      }
      if (exitCode != 0) {
        throw StateError('aria2c exited with code $exitCode: $lastStderr');
      }
      if (onProgress != null && expectedTotalBytes != null) {
        onProgress(expectedTotalBytes, expectedTotalBytes, 0);
      }
    } finally {
      cancelTimer.cancel();
      await stdoutSub.cancel();
      await stderrSub.cancel();
    }
  }
}

class Aria2DownloadCancelled implements Exception {
  const Aria2DownloadCancelled();

  @override
  String toString() => 'aria2c download cancelled.';
}

/// Engine-neutral download contract shared by model, runtime and (later)
/// archive / gallery downloads.
///
/// This directory is deliberately free of Flutter imports (except the app proxy
/// bridge) so the engines also run in a plain Dart process.
library;

import 'dart:io';

import 'download_proxy.dart';

export 'download_proxy.dart';

/// Bytes already on disk in a format the engine did not write itself (for
/// example the chunk files of the previous model downloaders). The engine may
/// move them into its own partial file and delete [file].
class DownloadSeed {
  const DownloadSeed({required this.file, required this.offset});

  final File file;

  /// Position of the first byte of [file] inside the final file.
  final int offset;
}

class DownloadRequest {
  DownloadRequest({
    required this.uris,
    required this.targetFile,
    this.headers = const <String, String>{},
    this.proxy = const DownloadProxy.environment(),
    this.expectedSize,
    this.sha256,
    this.maxConnections = 4,
    this.speedLimitBytesPerSecond,
    this.minSegmentSize = defaultMinSegmentSize,
    this.seeds = const <DownloadSeed>[],
  }) : assert(uris.isNotEmpty),
       assert(maxConnections > 0),
       assert(minSegmentSize > 0);

  static const int defaultMinSegmentSize = 4 * 1024 * 1024;

  /// Mirrors of the same file.
  final List<Uri> uris;

  /// Published atomically, only after size and checksum verification.
  final File targetFile;
  final Map<String, String> headers;
  final DownloadProxy proxy;
  final int? expectedSize;

  /// Hex SHA-256 of the whole file, or null when the source publishes none.
  final String? sha256;
  final int maxConnections;
  final int? speedLimitBytesPerSecond;

  /// A file is not split into pieces smaller than this.
  final int minSegmentSize;

  /// Only the Dart engine can adopt these; they require [expectedSize].
  final List<DownloadSeed> seeds;
}

enum DownloadStatus { running, paused, verifying, completed, failed, cancelled }

class DownloadProgress {
  const DownloadProgress({
    required this.status,
    required this.receivedBytes,
    this.totalBytes,
    this.bytesPerSecond = 0,
    this.connections = 0,
  });

  final DownloadStatus status;
  final int receivedBytes;
  final int? totalBytes;
  final double bytesPerSecond;
  final int connections;
}

abstract class DownloadHandle {
  /// Broadcast stream; it closes after [result] completes.
  Stream<DownloadProgress> get progress;

  /// The published file, or a [DownloadException].
  Future<File> get result;

  /// Stops all traffic and keeps the partial data. Completes once idle.
  Future<void> pause();

  Future<void> resume();

  /// Stops the download. The partial files are removed unless [keepPartial].
  /// Completes once every socket and file handle has been released.
  Future<void> cancel({bool keepPartial = false});
}

abstract class DownloadEngine {
  String get name;

  /// Whether the engine can run on this machine at all.
  Future<bool> isAvailable();

  /// Whether this particular request is within the engine's abilities.
  bool supports(DownloadRequest request);

  DownloadHandle start(DownloadRequest request);

  /// Bytes this engine already holds for [targetFile] (excluding seeds).
  Future<int> partialBytes(File targetFile);

  Future<void> discardPartial(File targetFile);

  Future<void> dispose();
}

/// Retry and stall behaviour shared by both engines.
class DownloadRetryPolicy {
  const DownloadRetryPolicy({
    this.maxAttempts = 12,
    this.stallTimeout = const Duration(seconds: 20),
    this.baseDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(seconds: 10),
  });

  /// Consecutive attempts without new data before giving up.
  final int maxAttempts;

  /// Longest silence on a connection before it is dropped and retried.
  final Duration stallTimeout;
  final Duration baseDelay;
  final Duration maxDelay;

  Duration delayFor(int failures) {
    final Duration delay = baseDelay * (1 << (failures - 1).clamp(0, 10));
    return delay > maxDelay ? maxDelay : delay;
  }
}

sealed class DownloadException implements Exception {
  const DownloadException(this.message);

  /// Never contains credentials, headers or URL query strings.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

class DownloadCancelledException extends DownloadException {
  const DownloadCancelledException() : super('download cancelled');
}

class DownloadNetworkException extends DownloadException {
  const DownloadNetworkException(super.message);
}

class DownloadHttpException extends DownloadException {
  const DownloadHttpException(this.statusCode, String message) : super(message);

  final int statusCode;
}

class DownloadDiskFullException extends DownloadException {
  const DownloadDiskFullException(super.message);
}

/// The received file does not have the expected size or SHA-256.
class DownloadChecksumException extends DownloadException {
  const DownloadChecksumException(super.message);
}

class DownloadUnsupportedException extends DownloadException {
  const DownloadUnsupportedException(super.message);
}

class DownloadFileException extends DownloadException {
  const DownloadFileException(super.message);
}

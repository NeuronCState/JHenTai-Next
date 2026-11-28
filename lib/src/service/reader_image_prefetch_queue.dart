import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:path/path.dart' as path;

import '../network/gallery_network_health.dart';
import '../utils/image_cache_util.dart';
import 'reader_pipeline_scheduler.dart';

typedef ReaderImagePrefetchDownload = Future<bool> Function(String url);

/// Downloads planned reader images into the same disk cache used by EHImage.
///
/// It intentionally does not decode images. Flutter/EHImage remains the owner
/// of decode and memory-cache work when an item approaches the viewport.
class ReaderImagePrefetchQueue {
  ReaderImagePrefetchQueue({
    ReaderImagePrefetchDownload? downloader,
    GalleryNetworkHealth? networkHealth,
    int concurrency = 2,
  }) : _downloader = downloader ?? prefetchReaderImageToDisk,
       _networkHealth =
           networkHealth ?? (downloader == null ? galleryNetworkHealth : null),
       _concurrency = concurrency < 0 ? 0 : concurrency {
    _networkHealth?.prefetchChanges.addListener(_drain);
  }

  final ReaderImagePrefetchDownload _downloader;
  final GalleryNetworkHealth? _networkHealth;
  final Map<int, _ReaderImagePrefetchJob> _pending =
      <int, _ReaderImagePrefetchJob>{};
  final Map<int, _ReaderImagePrefetchJob> _running =
      <int, _ReaderImagePrefetchJob>{};
  final Set<String> _completedCacheKeys = <String>{};
  final List<Completer<void>> _idleWaiters = <Completer<void>>[];

  int _concurrency;
  int _sequence = 0;
  bool _disposed = false;
  Timer? _cooldownWakeup;

  int get concurrency => _concurrency;
  int get pendingCount => _pending.length;
  int get runningCount => _running.length;
  int get completedCount => _completedCacheKeys.length;

  Future<void> get idle {
    if (_pending.isEmpty && _running.isEmpty) {
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _idleWaiters.add(completer);
    return completer.future;
  }

  void configure({required int concurrency}) {
    if (_disposed) {
      return;
    }
    _concurrency = concurrency < 0 ? 0 : concurrency;
    _drain();
  }

  /// Replaces queued work with the current viewport plan.
  ///
  /// Visible images are deliberately excluded because EHImage already owns
  /// their demand load. In-flight downloads are allowed to finish and populate
  /// the shared disk cache; stale queued work is dropped immediately.
  void updatePlan(
    Iterable<MapEntry<int, ReaderPagePriority>> plan,
    String? Function(int imageIndex) urlForIndex,
  ) {
    if (_disposed) {
      return;
    }

    final Set<int> desiredIndices = <int>{};
    final List<_ReaderImagePrefetchJob> candidates =
        <_ReaderImagePrefetchJob>[];
    for (final MapEntry<int, ReaderPagePriority> entry in plan) {
      if (entry.value == ReaderPagePriority.visible) {
        continue;
      }
      final String? rawUrl = urlForIndex(entry.key);
      if (rawUrl == null || rawUrl.trim().isEmpty) {
        continue;
      }
      final String url = effectiveEHImageUrl(rawUrl);
      final String cacheKey = normalizedImageCacheKey(url);
      desiredIndices.add(entry.key);
      candidates.add(
        _ReaderImagePrefetchJob(
          imageIndex: entry.key,
          url: url,
          cacheKey: cacheKey,
          priority: entry.value,
          sequence: _sequence++,
        ),
      );
    }

    _pending.clear();
    final Set<int> runningIndices = _running.keys.toSet();
    final Set<String> activeKeys = <String>{
      ..._running.values.map((job) => job.cacheKey),
    };
    for (final _ReaderImagePrefetchJob candidate in candidates) {
      if (!desiredIndices.contains(candidate.imageIndex) ||
          runningIndices.contains(candidate.imageIndex) ||
          _completedCacheKeys.contains(candidate.cacheKey) ||
          activeKeys.contains(candidate.cacheKey)) {
        continue;
      }
      _pending[candidate.imageIndex] = candidate;
      activeKeys.add(candidate.cacheKey);
    }
    _drain();
  }

  void clear() {
    _cooldownWakeup?.cancel();
    _pending.clear();
    _completeIdleWaitersIfNeeded();
  }

  void dispose() {
    _disposed = true;
    _networkHealth?.prefetchChanges.removeListener(_drain);
    clear();
  }

  void _drain() {
    _cooldownWakeup?.cancel();
    if (_disposed || _concurrency <= 0) {
      _completeIdleWaitersIfNeeded();
      return;
    }
    final List<_ReaderImagePrefetchJob> ordered =
        _pending.values.toList()..sort((a, b) {
          final int priority = a.priority.executorPriority.compareTo(
            b.priority.executorPriority,
          );
          return priority != 0 ? priority : a.sequence.compareTo(b.sequence);
        });
    DateTime? wakeup;
    for (final job in ordered) {
      if (_running.length >= _concurrency) break;
      final bool limited = _networkHealth?.prefetchLimited(job.origin) ?? false;
      final DateTime? pausedUntil = _networkHealth?.prefetchPausedUntil(
        job.origin,
      );
      if ((limited || pausedUntil != null) &&
          job.priority == ReaderPagePriority.background) {
        _pending.remove(job.imageIndex);
        continue;
      }
      if (pausedUntil != null) {
        if (wakeup == null || pausedUntil.isBefore(wakeup))
          wakeup = pausedUntil;
        continue;
      }
      if (limited &&
          _running.values.any((running) => running.origin == job.origin))
        continue;
      _pending.remove(job.imageIndex);
      _running[job.imageIndex] = job;
      unawaited(_run(job));
    }
    if (wakeup != null) {
      _cooldownWakeup = Timer(wakeup.difference(_networkHealth!.now()), _drain);
    }
    _completeIdleWaitersIfNeeded();
  }

  Future<void> _run(_ReaderImagePrefetchJob job) async {
    bool succeeded = false;
    try {
      succeeded = await _downloader(job.url);
    } catch (_) {
      succeeded = false;
    } finally {
      if (succeeded) {
        _completedCacheKeys.add(job.cacheKey);
      }
      _running.remove(job.imageIndex);
      _drain();
    }
  }

  void _completeIdleWaitersIfNeeded() {
    if (_pending.isNotEmpty || _running.isNotEmpty) {
      return;
    }
    for (final Completer<void> waiter in _idleWaiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
    _idleWaiters.clear();
  }
}

/// Fetches compressed image bytes without decoding, then atomically publishes
/// them under EHImage's exact disk-cache key.
Future<bool> prefetchReaderImageToDisk(String rawUrl) async {
  final String url = effectiveEHImageUrl(rawUrl);
  final String cacheKey = normalizedImageCacheKey(url);
  final Directory directory = Directory(
    await getExtendedImageDiskCacheDirectory(),
  );
  await directory.create(recursive: true);
  final File destination = File(path.join(directory.path, cacheKey));
  if (await destination.exists()) {
    return true;
  }
  final File? compatible = await findCompatibleImageCacheFile(
    directory: directory.path,
    url: url,
  );
  if (compatible != null) {
    return true;
  }

  final ExtendedNetworkImageProvider provider = ExtendedNetworkImageProvider(
    url,
    cache: true,
    cacheKey: cacheKey,
    retries: 1,
    printError: false,
  );
  final Uint8List? bytes = await provider.getNetworkImageData();
  if (bytes == null || bytes.isEmpty) {
    return false;
  }

  return true;
}

class _ReaderImagePrefetchJob {
  _ReaderImagePrefetchJob({
    required this.imageIndex,
    required this.url,
    required this.cacheKey,
    required this.priority,
    required this.sequence,
  }) : origin = _originFor(url);

  final int imageIndex;
  final String url;
  final String cacheKey;
  final ReaderPagePriority priority;
  final int sequence;
  final String origin;

  static String _originFor(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty
        ? uri.origin
        : '';
  }
}

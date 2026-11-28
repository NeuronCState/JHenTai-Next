import 'package:extended_image_library/extended_image_library.dart'
    show ImageNetworkSample;
import 'package:flutter/foundation.dart';

final GalleryNetworkHealth galleryNetworkHealth = GalleryNetworkHealth();

class GalleryNetworkHealth {
  GalleryNetworkHealth({DateTime Function()? now}) : now = now ?? DateTime.now;

  final DateTime Function() now;
  final Map<String, ImageNetworkSample> _images = {};
  final Map<String, ({Duration elapsed, int? statusCode})> _pages = {};
  final Map<String, _OriginHealth> _origins = {};

  Iterable<ImageNetworkSample> get images => _images.values.toList().reversed;
  Iterable<MapEntry<String, ({Duration elapsed, int? statusCode})>> get pages =>
      _pages.entries.toList().reversed;

  void recordPage(String host, Duration elapsed, int? statusCode) {
    _record(_pages, host, (elapsed: elapsed, statusCode: statusCode), 8);
  }

  void recordImage(ImageNetworkSample sample) {
    final String origin = sample.origin;
    _record(_images, origin, sample, 16);

    final DateTime time = now();
    final int? status = sample.statusCode;
    final bool rateLimited =
        sample.retryAfter != null || status == 429 || status == 509;
    final headers = sample.headersElapsed;
    final transfer = headers == null ? Duration.zero : sample.elapsed - headers;
    final bool slowTransfer =
        sample.bytes >= 64 * 1024 &&
        transfer >= const Duration(seconds: 1) &&
        sample.bytes * Duration.microsecondsPerSecond <
            128 * 1024 * transfer.inMicroseconds;
    final bool degraded =
        rateLimited ||
        (!sample.succeeded &&
            (status == null ||
                status == 200 ||
                status == 408 ||
                status >= 500)) ||
        (sample.succeeded &&
            (slowTransfer ||
                (headers ?? Duration.zero) > const Duration(seconds: 2)));
    final _OriginHealth health = _origins[origin] ?? _OriginHealth();
    bool changed = false;
    if (degraded) {
      health.limitedUntil = time.add(const Duration(seconds: 30));
      health.successes = 0;
      changed = true;
    }
    if (rateLimited) {
      final DateTime pause = time.add(
        sample.retryAfter ?? Duration(seconds: status == 509 ? 60 : 5),
      );
      if (health.pauseUntil == null || pause.isAfter(health.pauseUntil!)) {
        health.pauseUntil = pause;
      }
    } else if (!degraded && sample.succeeded && health.limitedUntil != null) {
      if (++health.successes >= 3) {
        health.limitedUntil = null;
        changed = true;
      }
    }
    if (health.limitedUntil != null || health.pauseUntil != null) {
      _record(_origins, origin, health, 64);
    } else {
      _origins.remove(origin);
    }
    if (changed) prefetchChanges.value++;
  }

  final ValueNotifier<int> prefetchChanges = ValueNotifier<int>(0);

  DateTime? prefetchPausedUntil(String origin) {
    final DateTime? until = _origins[origin]?.pauseUntil;
    return until != null && until.isAfter(now()) ? until : null;
  }

  bool prefetchLimited(String origin) {
    final DateTime? until = _origins[origin]?.limitedUntil;
    return until != null && until.isAfter(now());
  }

  void resetRoute() {
    _images.clear();
    _pages.clear();
    // Retry-After belongs to the server and still applies after reconnecting.
    _origins.removeWhere(
      (_, health) => health.pauseUntil?.isAfter(now()) != true,
    );
    for (final health in _origins.values) {
      health.limitedUntil = health.pauseUntil;
      health.successes = 0;
    }
    prefetchChanges.value++;
  }

  void dispose() {
    prefetchChanges.dispose();
  }
}

void _record<K, V>(Map<K, V> entries, K key, V value, int capacity) {
  entries.remove(key);
  entries[key] = value;
  if (entries.length > capacity) entries.remove(entries.keys.first);
}

class _OriginHealth {
  DateTime? limitedUntil;
  DateTime? pauseUntil;
  int successes = 0;
}

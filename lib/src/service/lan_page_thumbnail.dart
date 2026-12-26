import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as image;

import 'inference/native_image_decoder.dart';

/// Long edge of the previews a host makes from its downloaded pages: sharp
/// enough for the reader's page placeholder, about 1-3% of a full page.
const int lanPageThumbnailLongEdge = 360;

/// Scales a page down to a small JPEG. Null when the bytes cannot be decoded.
Future<Uint8List?> encodeLanPageThumbnail(Uint8List page) async {
  // The engine decodes off the UI thread; the JPEG encoder is plain Dart.
  final decoded = await decodeRgbFast(
    page,
    maxLongEdge: lanPageThumbnailLongEdge,
  );
  if (decoded == null) {
    return null;
  }
  return _encodeJpeg(decoded.rgb, decoded.width, decoded.height);
}

Future<Uint8List> _encodeJpeg(Uint8List rgb, int width, int height) =>
    Isolate.run(
      () => image.encodeJpg(
        image.Image.fromBytes(
          width: width,
          height: height,
          bytes: rgb.buffer,
          bytesOffset: rgb.offsetInBytes,
          numChannels: 3,
        ),
        quality: 78,
      ),
    );

/// Recently made previews, so reopening a gallery costs the host no decoding.
class LanPageThumbnailCache {
  LanPageThumbnailCache({this.maxBytes = 16 * 1024 * 1024});

  final int maxBytes;
  final LinkedHashMap<String, Uint8List> _entries =
      LinkedHashMap<String, Uint8List>();
  int _bytes = 0;

  int get totalBytes => _bytes;

  Uint8List? operator [](String key) {
    final Uint8List? value = _entries.remove(key);
    if (value != null) {
      _entries[key] = value;
    }
    return value;
  }

  void operator []=(String key, Uint8List value) {
    _bytes += value.length - (_entries.remove(key)?.length ?? 0);
    _entries[key] = value;
    while (_bytes > maxBytes && _entries.isNotEmpty) {
      _bytes -= _entries.remove(_entries.keys.first)!.length;
    }
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}

/// [center] first, then its neighbours in both directions: +1, -1, +2, -2, ...
Iterable<int> outwardPages({
  required int center,
  required int pageCount,
  required int radius,
}) sync* {
  if (center >= 0 && center < pageCount) {
    yield center;
  }
  for (int distance = 1; distance <= radius; distance++) {
    if (center + distance < pageCount) {
      yield center + distance;
    }
    if (center - distance >= 0) {
      yield center - distance;
    }
  }
}

/// Loads page previews outward from the page being read. Every free slot picks
/// the closest missing page again, so a jump redirects the queue at once.
class LanThumbnailFiller {
  LanThumbnailFiller({
    required this.pageCount,
    required this.fetch,
    required this.onLoaded,
    this.radius = 100,
    this.concurrency = 4,
  });

  final int pageCount;
  final Future<List<int>?> Function(int pageIndex) fetch;
  final void Function(int pageIndex, Uint8List bytes) onLoaded;
  final int radius;
  final int concurrency;

  /// This many misses in a row mean an older or unreachable host.
  static const int _maxConsecutiveFailures = 6;

  final Set<int> _loaded = <int>{};
  final Set<int> _running = <int>{};
  final Set<int> _failed = <int>{};
  int _consecutiveFailures = 0;
  int _center = 0;
  bool _disposed = false;

  /// Moves the queue to [center] and gives failed pages another chance.
  void focus(int center) {
    _center = center;
    _failed.clear();
    _consecutiveFailures = 0;
    _pump();
  }

  void dispose() => _disposed = true;

  void _pump() {
    while (!_disposed &&
        _running.length < concurrency &&
        _consecutiveFailures < _maxConsecutiveFailures) {
      int? next;
      for (final int index in outwardPages(
        center: _center,
        pageCount: pageCount,
        radius: radius,
      )) {
        if (!_loaded.contains(index) &&
            !_running.contains(index) &&
            !_failed.contains(index)) {
          next = index;
          break;
        }
      }
      if (next == null) {
        return;
      }
      _running.add(next);
      unawaited(_load(next));
    }
  }

  Future<void> _load(int index) async {
    List<int>? bytes;
    try {
      bytes = await fetch(index);
    } on Object {
      bytes = null;
    }
    _running.remove(index);
    if (_disposed) {
      return;
    }
    if (bytes == null || bytes.isEmpty) {
      _failed.add(index);
      _consecutiveFailures++;
    } else {
      _loaded.add(index);
      _consecutiveFailures = 0;
      onLoaded(index, bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    }
    _pump();
  }
}

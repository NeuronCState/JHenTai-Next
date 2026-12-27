import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show Codec;
import 'package:extended_image_library/src/extended_image_provider.dart';
import 'package:extended_image_library/src/platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http_client_helper/http_client_helper.dart';
import 'package:path/path.dart';

import 'extended_network_image_provider.dart' as image_provider;
import 'image_network_exception.dart';
import 'image_network_sample.dart';
import 'image_route.dart';

class ExtendedNetworkImageProvider
    extends ImageProvider<image_provider.ExtendedNetworkImageProvider>
    with ExtendedImageProvider<image_provider.ExtendedNetworkImageProvider>
    implements image_provider.ExtendedNetworkImageProvider {
  /// Creates an object that fetches the image at the given URL.
  ///
  /// The arguments must not be null.
  ExtendedNetworkImageProvider(
    this.url, {
    this.scale = 1.0,
    this.headers,
    this.cache = false,
    this.retries = 3,
    this.timeLimit,
    this.timeRetry = const Duration(milliseconds: 100),
    this.cacheKey,
    this.printError = true,
    this.cacheRawData = false,
    this.cancelToken,
    this.imageCacheName,
    this.cacheMaxAge,
  });

  /// The name of [ImageCache], you can define custom [ImageCache] to store this provider.
  @override
  final String? imageCacheName;

  /// Whether cache raw data if you need to get raw data directly.
  /// For example, we need raw image data to edit,
  /// but [ui.Image.toByteData()] is very slow. So we cache the image
  /// data here.
  @override
  final bool cacheRawData;

  /// The time limit to request image
  @override
  final Duration? timeLimit;

  /// The time to retry to request
  @override
  final int retries;

  /// The time duration to retry to request
  @override
  final Duration timeRetry;

  /// Whether cache image to local
  @override
  final bool cache;

  /// The URL from which the image will be fetched.
  @override
  final String url;

  /// The scale to place in the [ImageInfo] object of the image.
  @override
  final double scale;

  /// The HTTP headers that will be used with [HttpClient.get] to fetch image from network.
  @override
  final Map<String, String>? headers;

  /// The token to cancel network request
  @override
  final CancellationToken? cancelToken;

  /// Custom cache key
  @override
  final String? cacheKey;

  /// print error
  @override
  final bool printError;

  /// The max duration to cahce image.
  /// After this time the cache is expired and the image is reloaded.
  @override
  final Duration? cacheMaxAge;

  @override
  ImageStreamCompleter loadImage(
    image_provider.ExtendedNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) {
    // Ownership of this controller is handed off to [_loadAsync]; it is that
    // method's responsibility to close the controller's stream when the image
    // has been loaded or an error is thrown.
    final StreamController<ImageChunkEvent> chunkEvents =
        StreamController<ImageChunkEvent>();

    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(
        key as ExtendedNetworkImageProvider,
        chunkEvents,
        decode,
      ),
      scale: key.scale,
      chunkEvents: chunkEvents.stream,
      debugLabel: key.url,
      informationCollector: () {
        return <DiagnosticsNode>[
          DiagnosticsProperty<ImageProvider>('Image provider', this),
          DiagnosticsProperty<image_provider.ExtendedNetworkImageProvider>(
              'Image key', key),
        ];
      },
    );
  }

  @override
  Future<ExtendedNetworkImageProvider> obtainKey(
      ImageConfiguration configuration) {
    return SynchronousFuture<ExtendedNetworkImageProvider>(this);
  }

  Future<ui.Codec> _loadAsync(
    ExtendedNetworkImageProvider key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    assert(key == this);
    final String md5Key = cacheKey ?? keyToMd5(key.url);
    ui.Codec? result;
    try {
      if (cache) {
        try {
          final Uint8List? data = await _loadCache(
            key,
            chunkEvents,
            md5Key,
          );
          if (data != null) {
            result = await instantiateImageCodec(data, decode);
          }
        } on ExtendedImageNetworkException {
          rethrow;
        } catch (e) {
          if (printError) {
            print(e);
          }
        }
      }

      if (result == null) {
        try {
          final Uint8List? data = await _loadNetwork(
            key,
            chunkEvents,
          );
          if (data != null) {
            result = await instantiateImageCodec(data, decode);
          }
        } on ExtendedImageNetworkException {
          rethrow;
        } catch (e) {
          if (printError) {
            print(e);
          }
        }
      }

      //Failed to load
      if (result == null) {
        //result = await ui.instantiateImageCodec(kTransparentImage);
        throw StateError('Failed to load $url.');
      }

      return result;
    } finally {
      await chunkEvents.close();
    }
  }

  // Share compressed bytes rather than decoded codecs. Animated readers and
  // disk prefetch use different ImageProvider keys, so Flutter's ImageCache
  // cannot coalesce these requests for us.
  static final Map<String, _PendingImageCacheFill> _pendingCacheFills =
      <String, _PendingImageCacheFill>{};
  static int _temporarySequence = 0;

  /// Get the image from cache folder, coalescing concurrent cache misses.
  Future<Uint8List?> _loadCache(
    ExtendedNetworkImageProvider key,
    StreamController<ImageChunkEvent>? chunkEvents,
    String md5Key,
  ) async {
    final Directory directory =
        Directory(await getExtendedImageDiskCacheDirectory());
    await directory.create(recursive: true);
    final File destination = File(join(directory.path, md5Key));
    // ignore: avoid_slow_async_io
    if (await destination.exists()) {
      if (key.cacheMaxAge != null &&
          DateTime.now()
              .subtract(key.cacheMaxAge!)
              // ignore: avoid_slow_async_io
              .isAfter((await destination.stat()).changed)) {
        await destination.delete();
      } else {
        final Uint8List bytes = await destination.readAsBytes();
        notifyExtendedImageCacheEvent(md5Key, ExtendedImageCacheEventType.hit);
        return bytes;
      }
    }

    // A cancellable request owns its transport lifetime. Do not allow another
    // widget's cancellation to terminate a shared download (or vice versa).
    final bool share = cancelToken == null;
    final List<String> headerNames = headers?.keys.toList() ?? <String>[];
    headerNames.sort();
    final String identity = jsonEncode(<Object?>[
      _transportGeneration,
      directory.path,
      md5Key,
      url,
      timeLimit?.inMicroseconds,
      for (final String name in headerNames) <String>[name, headers![name]!],
    ]);
    final _PendingImageCacheFill? pending =
        share ? _pendingCacheFills[identity] : null;
    if (pending != null) {
      pending.listeners.add(chunkEvents);
      try {
        final Uint8List? bytes = await pending.future;
        if (bytes != null) {
          return bytes;
        }
        // Prefetch can have a cheaper retry policy. A failed shared attempt
        // must not consume the foreground reader's own retry budget.
      } catch (_) {
        // A failed owner's cache write likewise must not poison its waiters.
      } finally {
        pending.listeners.remove(chunkEvents);
      }
    }

    final _PendingImageCacheFill fill = _PendingImageCacheFill();
    fill.listeners.add(chunkEvents);
    if (share) {
      _pendingCacheFills[identity] = fill;
    }
    fill.future = () async {
      try {
        final Uint8List? bytes = await _loadNetwork(
          key,
          null,
          onProgress: fill.progress,
        );
        if (bytes == null) {
          return null;
        }
        // Readers must never see a file while its contents are still being
        // written. Publish the complete compressed image with an atomic rename.
        final File temporary = File(
            join(directory.path, '.$md5Key.fill-$pid-${_temporarySequence++}'));
        try {
          await temporary.writeAsBytes(bytes);
          await temporary.rename(destination.path);
          notifyExtendedImageCacheEvent(
              md5Key, ExtendedImageCacheEventType.written);
        } finally {
          // ignore: avoid_slow_async_io
          if (await temporary.exists()) {
            await temporary.delete();
          }
        }
        return bytes;
      } finally {
        if (share && identical(_pendingCacheFills[identity], fill)) {
          _pendingCacheFills.remove(identity);
        }
      }
    }();
    try {
      return await fill.future;
    } finally {
      fill.listeners.remove(chunkEvents);
    }
  }

  static final Map<String, _ImageOriginCooldown> _originCooldowns =
      <String, _ImageOriginCooldown>{};

  /// Retry a complete GET, including the response body. Only transient failures
  /// retry the same URL; expired/missing URLs return to the reader's reparse path.
  Future<Uint8List?> _loadNetwork(
    ExtendedNetworkImageProvider key,
    StreamController<ImageChunkEvent>? chunkEvents, {
    void Function(ImageChunkEvent)? onProgress,
  }) async {
    final Uri resolved = Uri.base.resolve(key.url);
    for (int attempt = 0; attempt <= retries; attempt++) {
      cancelToken?.throwIfCancellationRequested();
      final _ImageOriginCooldown? cooldown = _originCooldowns[resolved.origin];
      if (cooldown != null) {
        final Duration remaining = cooldown.until.difference(DateTime.now());
        if (remaining > Duration.zero) {
          throw ExtendedImageNetworkException(
            url: url,
            statusCode: cooldown.statusCode,
            retryAfter: remaining,
          );
        }
        _originCooldowns.remove(resolved.origin);
      }
      try {
        return await _loadNetworkAttempt(resolved, (ImageChunkEvent event) {
          if (chunkEvents != null && !chunkEvents.isClosed) {
            chunkEvents.add(event);
          }
          onProgress?.call(event);
        });
      } on OperationCanceledError {
        rethrow;
      } catch (error) {
        final ExtendedImageNetworkException failure =
            error is ExtendedImageNetworkException
                ? error
                : ExtendedImageNetworkException(url: url, cause: error);
        if (failure.retryAfter != null ||
            failure.statusCode == 429 ||
            failure.statusCode == 509) {
          final Duration delay = failure.retryAfter ??
              Duration(seconds: failure.statusCode == 509 ? 60 : 5);
          // Keep this process-wide history bounded; live entries keep their
          // server-specified deadline, including across manual reader reloads.
          final _ImageOriginCooldown? existing =
              _originCooldowns[resolved.origin];
          if (existing == null && _originCooldowns.length >= 256) {
            _originCooldowns.remove(_originCooldowns.keys.first);
          }
          final DateTime deadline = DateTime.now().add(delay);
          final _ImageOriginCooldown merged = _ImageOriginCooldown(
            until: existing != null && existing.until.isAfter(deadline)
                ? existing.until
                : deadline,
            statusCode:
                existing?.statusCode == 509 ? 509 : failure.statusCode ?? 429,
          );
          _originCooldowns[resolved.origin] = merged;
          final Duration remaining = merged.until.difference(DateTime.now());
          throw ExtendedImageNetworkException(
            url: url,
            statusCode: merged.statusCode,
            retryAfter: remaining > delay ? remaining : delay,
            cause: failure.cause,
          );
        }
        if (!failure.isTransient || attempt >= retries) {
          throw failure;
        }
        final int baseMilliseconds =
            timeRetry.inMilliseconds < 250 ? 250 : timeRetry.inMilliseconds;
        final int delayMilliseconds =
            (baseMilliseconds * (1 << attempt.clamp(0, 5))).clamp(0, 8000);
        await CancellationTokenSource.register(
          cancelToken,
          Future<void>.delayed(Duration(milliseconds: delayMilliseconds)),
        );
      }
    }
    return null;
  }

  Future<Uint8List> _loadNetworkAttempt(
    Uri resolved,
    void Function(ImageChunkEvent) onProgress,
  ) async {
    final ImageRoute? route = routeSelector?.call(resolved);
    // With a second route to fall back on, a silent one is given up earlier.
    final Duration timeout =
        timeLimit ?? Duration(seconds: route == null ? 30 : 15);
    final int generation = _transportGeneration;
    final Stopwatch? watch = onNetworkSample == null ? null : (Stopwatch()..start());
    Duration? headersElapsed;
    Duration? retryAfter;
    int? statusCode;
    int received = 0;
    bool cancelled = false;
    HttpClientRequest? request;
    StreamSubscription<List<int>>? bodySubscription;
    Completer<Uint8List>? bodyResult;
    bool finished = false;
    bool succeeded = false;
    final Stopwatch routeWatch = Stopwatch()..start();
    Future<Uint8List> transfer() async {
      final Future<HttpClientRequest> opening =
          (route?.client ?? httpClient).getUrl(resolved);
      // A cancelled/timed-out connection may finish opening later. Close it
      // instead of leaking an orphan request outside the caller's lifetime.
      unawaited(opening.then((HttpClientRequest opened) {
        if (finished) {
          opened.abort();
        }
      }, onError: (Object _) {}));
      request = await opening.timeout(timeout);
      cancelToken?.throwIfCancellationRequested();
      if (finished) {
        request!.abort();
        throw StateError('Image transfer ended');
      }
      headers?.forEach((String name, String value) {
        request!.headers.add(name, value);
      });
      final HttpClientResponse response =
          await request!.close().timeout(timeout);
      headersElapsed = watch?.elapsed;
      statusCode = response.statusCode;
      if (finished) {
        await response.listen((List<int> _) {}).cancel();
        throw StateError('Image transfer ended');
      }
      if (response.statusCode != HttpStatus.ok) {
        final String? header =
            response.headers.value(HttpHeaders.retryAfterHeader);
        if (header != null) {
          final int? seconds = int.tryParse(header.trim());
          if (seconds != null && seconds >= 0) {
            retryAfter = Duration(seconds: seconds);
          } else {
            try {
              final Duration remaining =
                  HttpDate.parse(header).difference(DateTime.now());
              retryAfter = remaining.isNegative ? Duration.zero : remaining;
            } on HttpException {
              // An invalid header does not disable the bounded retry policy.
            }
          }
        }
        await response.listen((List<int> _) {}).cancel();
        throw ExtendedImageNetworkException(
          url: url,
          statusCode: response.statusCode,
          retryAfter: retryAfter,
        );
      }
      final BytesBuilder output = BytesBuilder(copy: false);
      final int? expected = response.contentLength < 0 ||
              response.compressionState !=
                  HttpClientResponseCompressionState.notCompressed
          ? null
          : response.contentLength;
      // Keep the body subscription so timeout/cancellation explicitly stops
      // accumulation even after request.close() has delivered the headers.
      Stream<List<int>> body = response.timeout(timeout).map((List<int> chunk) {
        received += chunk.length;
        onProgress(ImageChunkEvent(
          cumulativeBytesLoaded: received,
          expectedTotalBytes: expected,
        ));
        return chunk;
      });
      if (response.compressionState ==
          HttpClientResponseCompressionState.compressed) {
        body = body.transform(gzip.decoder);
      }
      final Completer<Uint8List> completed = Completer<Uint8List>();
      bodyResult = completed;
      bodySubscription = body.listen(
        output.add,
        onDone: () => completed.complete(output.takeBytes()),
        onError: completed.completeError,
        cancelOnError: true,
      );
      final Uint8List result = await completed.future;
      if (result.isEmpty) {
        throw StateError('Image response was empty');
      }
      return result;
    }

    try {
      final Uint8List result = await CancellationTokenSource.register(
        cancelToken,
        transfer(),
      );
      succeeded = true;
      return result;
    } on OperationCanceledError {
      cancelled = true;
      rethrow;
    } finally {
      finished = true;
      watch?.stop();
      await bodySubscription?.cancel();
      if (!succeeded) {
        request?.abort();
        if (bodyResult != null && !bodyResult!.isCompleted) {
          bodyResult!.completeError(StateError('Image transfer ended'));
        }
      }
      // A server that answered with an error was still reached.
      final bool conclusive = !cancelled &&
          generation == _transportGeneration &&
          (succeeded || statusCode == null || statusCode == HttpStatus.ok);
      route?.onFinished(
          conclusive ? succeeded : null, received, routeWatch.elapsed);
      if (!cancelled && watch != null && generation == _transportGeneration) {
        onNetworkSample?.call(ImageNetworkSample(
          origin: resolved.origin,
          elapsed: watch.elapsed,
          headersElapsed: headersElapsed,
          statusCode: statusCode,
          bytes: received,
          retryAfter: retryAfter,
          succeeded: succeeded,
        ));
      }
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is ExtendedNetworkImageProvider &&
        url == other.url &&
        scale == other.scale &&
        cacheRawData == other.cacheRawData &&
        timeLimit == other.timeLimit &&
        cancelToken == other.cancelToken &&
        timeRetry == other.timeRetry &&
        cache == other.cache &&
        cacheKey == other.cacheKey &&
        //headers == other.headers &&
        retries == other.retries &&
        imageCacheName == other.imageCacheName &&
        cacheMaxAge == other.cacheMaxAge;
  }

  @override
  int get hashCode => Object.hash(
        url,
        scale,
        cacheRawData,
        timeLimit,
        cancelToken,
        timeRetry,
        cache,
        cacheKey,
        //headers,
        retries,
        imageCacheName,
        cacheMaxAge,
      );

  @override
  String toString() => '$runtimeType("$url", scale: $scale)';

  @override

  /// Get network image data from cached
  Future<Uint8List?> getNetworkImageData({
    StreamController<ImageChunkEvent>? chunkEvents,
  }) async {
    try {
      final String uId = cacheKey ?? keyToMd5(url);
      return cache
          ? await _loadCache(this, chunkEvents, uId)
          : await _loadNetwork(this, chunkEvents);
    } on ExtendedImageNetworkException {
      return null;
    } on OperationCanceledError {
      throw StateError('User cancel request');
    } finally {
      await chunkEvents?.close();
    }
  }

  // Do not access this field directly; use [_httpClient] instead.
  // We set `autoUncompress` to false to ensure that we can trust the value of
  // the `Content-Length` HTTP header. We automatically uncompress the content
  // in our call to [consolidateHttpClientResponseBytes].
  static HttpClient? _sharedHttpClient;
  static int _transportGeneration = 0;
  static void Function(ImageNetworkSample)? onNetworkSample;
  static ImageRoute? Function(Uri)? routeSelector;

  /// New requests use current routing while already-open responses may finish.
  static void resetSharedHttpClient() {
    _transportGeneration++;
    _sharedHttpClient?.close();
    _sharedHttpClient = null;
  }

  static HttpClient get httpClient {
    HttpClient? client;
    assert(() {
      if (debugNetworkImageHttpClientProvider != null) {
        client = debugNetworkImageHttpClientProvider!();
      }
      return true;
    }());
    return client ?? (_sharedHttpClient ??= (HttpClient()..autoUncompress = false));
  }
}

class _PendingImageCacheFill {
  late Future<Uint8List?> future;
  final Set<StreamController<ImageChunkEvent>?> listeners =
      <StreamController<ImageChunkEvent>?>{};

  void progress(ImageChunkEvent event) {
    for (final StreamController<ImageChunkEvent>? listener in listeners) {
      if (listener != null && !listener.isClosed) {
        listener.add(event);
      }
    }
  }
}

class _ImageOriginCooldown {
  const _ImageOriginCooldown({required this.until, required this.statusCode});

  final DateTime until;
  final int statusCode;
}

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'download_engine.dart';
import 'download_files.dart';
import 'download_http.dart';
import 'download_job.dart';

/// Segmented, resumable HTTP(S) downloader on `dart:io`, for every platform.
///
/// Data goes to `<target>.dart-part`; per-segment progress and the resource
/// validator go to `<target>.dart-part.json`.
class DartDownloadEngine implements DownloadEngine {
  DartDownloadEngine({
    this.policy = const DownloadRetryPolicy(),
    DownloadHttpClientFactory? clientFactory,
    this.closesClients = true,
  }) : clientFactory = clientFactory ?? createDownloadHttpClient;

  static const String partialSuffix = '.dart-part';

  final DownloadRetryPolicy policy;
  final DownloadHttpClientFactory clientFactory;

  /// False when [clientFactory] hands out a client owned by the caller.
  final bool closesClients;

  final Set<String> _activeTargets = <String>{};
  final Set<_DartJob> _jobs = <_DartJob>{};

  static File partialFileFor(File target) =>
      File('${target.path}$partialSuffix');

  static File stateFileFor(File target) =>
      File('${target.path}$partialSuffix.json');

  @override
  String get name => 'dart';

  @override
  Future<bool> isAvailable() async => true;

  @override
  bool supports(DownloadRequest request) =>
      request.uris.every((Uri uri) => uri.isScheme('http') || uri.isScheme('https'));

  @override
  DownloadHandle start(DownloadRequest request) {
    if (!supports(request)) {
      throw const DownloadUnsupportedException('only HTTP(S) is supported');
    }
    final String key = request.targetFile.absolute.path;
    if (!_activeTargets.add(key)) {
      throw StateError('A download for this file is already running.');
    }
    final _DartJob job = _DartJob(this, request, key);
    _jobs.add(job);
    job.run();
    return job;
  }

  @override
  Future<int> partialBytes(File targetFile) async {
    if (!await partialFileFor(targetFile).exists()) {
      return 0;
    }
    final _State? state = _State.fromJson(
      await readJsonFile(stateFileFor(targetFile)),
    );
    return state?.received ?? 0;
  }

  @override
  Future<void> discardPartial(File targetFile) async {
    await deleteIfExists(partialFileFor(targetFile));
    await deleteIfExists(stateFileFor(targetFile));
    await deleteIfExists(File('${stateFileFor(targetFile).path}.tmp'));
  }

  @override
  Future<void> dispose() => Future.wait(<Future<void>>[
    for (final _DartJob job in _jobs.toList()) job.cancel(keepPartial: true),
  ]);
}

class _Segment {
  _Segment(this.start, this.end, [this.done = 0]);

  final int start;

  /// Exclusive; null when the length is unknown.
  int? end;
  int done;

  int? get length => end == null ? null : end! - start;

  bool complete = false;
}

class _State {
  _State({required this.total, required this.segments});

  static _State? fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    try {
      final _State state = _State(
        total: json['total'] as int?,
        segments: <_Segment>[
          for (final dynamic item in json['segments'] as List<dynamic>)
            _Segment(
              (item as List<dynamic>)[0] as int,
              item[1] as int?,
              item[2] as int,
            ),
        ],
      );
      state.validator = ResourceValidator.fromJson(json);
      state.validatorUri = json['uri'] as String?;
      return state.segments.isEmpty ? null : state;
    } on TypeError {
      return null;
    }
  }

  int? total;
  List<_Segment> segments;
  ResourceValidator validator = const ResourceValidator();
  String? validatorUri;

  int get received =>
      segments.fold<int>(0, (int sum, _Segment s) => sum + s.done);

  /// Length the data file must have for the recorded progress to be real.
  int get writtenLength => segments.fold<int>(
    0,
    (int length, _Segment s) =>
        s.done == 0 ? length : math.max(length, s.start + s.done),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'total': total,
    'uri': validatorUri,
    ...validator.toJson(),
    'segments': <List<int?>>[
      for (final _Segment s in segments) <int?>[s.start, s.end, s.done],
    ],
  };
}

/// The server's view no longer matches the partial data.
class _Restart implements Exception {
  const _Restart({this.singleStream = false});

  final bool singleStream;
}

class _Retry implements Exception {
  const _Retry(this.cause);

  final DownloadException cause;
}

class _DartJob extends DownloadJob {
  _DartJob(this.engine, super.request, this.key);

  final DartDownloadEngine engine;
  final String key;

  bool _singleStream = false;
  bool _ignoreValidators = false;
  int _restarts = 0;
  bool _interrupted = false;
  bool _retriedChecksum = false;

  File get _partial => DartDownloadEngine.partialFileFor(request.targetFile);

  File get _stateFile => DartDownloadEngine.stateFileFor(request.targetFile);

  @override
  Future<void> discardPartial() => engine.discardPartial(request.targetFile);

  @override
  void onFinished() {
    engine._activeTargets.remove(key);
    engine._jobs.remove(this);
  }

  @override
  Future<void> attempt(AbortSignal abort) async {
    await request.targetFile.parent.create(recursive: true);
    if (await isVerifiedFile(request, request.targetFile)) {
      await discardPartial();
      final int length = await request.targetFile.length();
      report(length, length);
      return;
    }
    while (true) {
      abort.check();
      final HttpClient client = engine.clientFactory(request.proxy);
      final void Function() removeClose = abort.onAbort(() {
        if (engine.closesClients) {
          client.close(force: true);
        }
      });
      try {
        final _State state = await _prepare(client, abort);
        await _transfer(client, state, abort);
        report(
          state.received,
          state.total ?? state.received,
          status: DownloadStatus.verifying,
        );
        await publishDownload(
          request,
          _partial,
          abort,
          resolvedSize: state.total,
        );
        await deleteIfExists(_stateFile);
        return;
      } on _Restart catch (restart) {
        await discardPartial();
        _singleStream = _singleStream || restart.singleStream;
        if (!restart.singleStream) {
          _restarts++;
          // Mirrors and CDN nodes may disagree about ETags; a checksum is the
          // stronger authority.
          _ignoreValidators = _restarts > 1 && request.sha256 != null;
          if (_restarts > 3) {
            throw const DownloadNetworkException(
              'the remote file keeps changing',
            );
          }
        }
      } on DownloadChecksumException {
        await discardPartial();
        // Stale or damaged partial data is worth one clean download.
        if (!_interrupted || _retriedChecksum) {
          rethrow;
        }
        _retriedChecksum = true;
      } finally {
        removeClose();
        if (engine.closesClients) {
          client.close(force: true);
        }
      }
    }
  }

  Future<_State> _prepare(HttpClient client, AbortSignal abort) async {
    final int? expected = request.expectedSize;
    final _State? saved = _State.fromJson(await readJsonFile(_stateFile));
    if (saved != null &&
        await _partial.exists() &&
        await _partial.length() >= saved.writtenLength &&
        (expected == null || saved.total == expected)) {
      if (saved.received > 0) {
        _interrupted = true;
      }
      return saved;
    }
    await discardPartial();
    await _partial.create();
    int? total = expected;
    if (total == null && request.maxConnections > 1 && !_singleStream) {
      total = await _probeLength(client, abort);
    }
    final int count =
        total == null || _singleStream
            ? 1
            : math.max(
              1,
              math.min(
                request.maxConnections,
                total ~/ request.minSegmentSize,
              ),
            );
    final int size = total == null ? 0 : (total / count).ceil();
    final _State state = _State(
      total: total,
      segments:
          total == null
              ? <_Segment>[_Segment(0, null)]
              : <_Segment>[
                for (int start = 0; start < total; start += size)
                  _Segment(start, math.min(start + size, total)),
              ],
    );
    if (state.segments.isEmpty) {
      state.segments = <_Segment>[_Segment(0, 0)];
    }
    if (total != null && request.seeds.isNotEmpty) {
      await _adoptSeeds(state, total);
    }
    await writeJsonFile(_stateFile, state.toJson());
    return state;
  }

  Future<int?> _probeLength(HttpClient client, AbortSignal abort) async {
    try {
      final HttpClientResponse response = await openDownloadRequest(
        client,
        request.uris.first,
        request,
        engine.policy,
        abort,
        range: 'bytes=0-0',
      );
      final ContentRange? range = ContentRange.parse(
        response.headers.value(HttpHeaders.contentRangeHeader),
      );
      discardResponse(response);
      return (response.statusCode == HttpStatus.partialContent ||
              (response.statusCode == HttpStatus.ok && range?.total != null))
          ? range?.total
          : null;
    } on DownloadInterrupted {
      rethrow;
    } on Exception {
      // The segment loop reports and retries real failures.
      return null;
    }
  }

  /// Copies bytes left by older downloaders into the partial file.
  Future<void> _adoptSeeds(_State state, int total) async {
    final List<DownloadSeed> seeds =
        request.seeds.toList()..sort((a, b) => a.offset.compareTo(b.offset));
    final RandomAccessFile output = await _partial.open(mode: FileMode.append);
    final List<(int, int)> covered = <(int, int)>[];
    try {
      for (final DownloadSeed seed in seeds) {
        if (seed.offset < 0 || seed.offset >= total) {
          continue;
        }
        if (!await seed.file.exists()) {
          continue;
        }
        int position = seed.offset;
        await output.setPosition(position);
        await for (final List<int> chunk in seed.file.openRead()) {
          final int take = math.min(chunk.length, total - position);
          await output.writeFrom(chunk, 0, take);
          position += take;
          if (position >= total) {
            break;
          }
        }
        covered.add((seed.offset, position));
      }
      await output.flush();
    } finally {
      await output.close();
    }
    for (final _Segment segment in state.segments) {
      int reach = segment.start;
      for (final (int from, int to) in covered) {
        if (from <= reach && to > reach) {
          reach = to;
        }
      }
      segment.done = math.min(reach, segment.end!) - segment.start;
    }
    if (state.received > 0) {
      _interrupted = true;
    }
    await writeJsonFile(_stateFile, state.toJson());
    for (final DownloadSeed seed in seeds) {
      await deleteIfExists(seed.file);
    }
  }

  Future<void> _transfer(
    HttpClient client,
    _State state,
    AbortSignal abort,
  ) async {
    final AbortSignal segments = AbortSignal();
    final void Function() removeLink = abort.onAbort(segments.abort);
    final _Throttle throttle = _Throttle(request.speedLimitBytesPerSecond);
    final _Meter meter = _Meter(state.received);
    int active = 0;

    void emit() => report(
      state.received,
      state.total,
      bytesPerSecond: meter.sample(state.received),
      connections: active,
    );

    Future<void>? saving;
    Future<void> save() => saving ??= writeJsonFile(
      _stateFile,
      state.toJson(),
    ).whenComplete(() => saving = null);

    emit();
    final Timer ticker = Timer.periodic(const Duration(milliseconds: 200), (
      Timer timer,
    ) {
      emit();
      if (timer.tick % 5 == 0) {
        // A failed periodic save surfaces at the final save.
        save().ignore();
      }
    });
    Object? failure;
    StackTrace? failureStack;
    try {
      await Future.wait(<Future<void>>[
        for (final _Segment segment in state.segments)
          () async {
            active++;
            try {
              await _fetch(client, state, segment, segments, throttle);
            } on Object catch (error, stack) {
              // The first real failure wins; the others are only interrupted.
              if (failure == null && error is! DownloadInterrupted) {
                failure = error;
                failureStack = stack;
                segments.abort();
              }
            } finally {
              active--;
            }
          }(),
      ]);
    } finally {
      ticker.cancel();
      removeLink();
      await saving;
      await writeJsonFile(_stateFile, state.toJson());
    }
    emit();
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack!);
    }
    abort.check();
  }

  Future<void> _fetch(
    HttpClient client,
    _State state,
    _Segment segment,
    AbortSignal abort,
    _Throttle throttle,
  ) async {
    final DownloadRetryPolicy policy = engine.policy;
    final List<Uri> uris = request.uris.toList();
    int uriIndex = 0;
    int failures = 0;
    int highWater = segment.done;
    while (!segment.complete &&
        (segment.length == null || segment.done < segment.length!)) {
      abort.check();
      final Uri uri = uris[uriIndex % uris.length];
      try {
        await _fetchOnce(client, state, segment, uri, abort, throttle);
      } on DownloadInterrupted {
        rethrow;
      } on _Restart {
        rethrow;
      } on FileSystemException {
        rethrow;
      } on DownloadHttpException {
        // Permanent for this mirror.
        uris.remove(uri);
        if (uris.isEmpty) {
          rethrow;
        }
        continue;
      } on DownloadException {
        rethrow;
      } on Object catch (error) {
        abort.check();
        _interrupted = true;
        if (segment.done > highWater) {
          highWater = segment.done;
          failures = 0;
        }
        failures++;
        if (failures >= policy.maxAttempts) {
          throw error is _Retry
              ? error.cause
              : mapDownloadError(error) as DownloadException;
        }
        uriIndex++;
        await abort.delay(policy.delayFor(failures));
      }
    }
    segment.complete = true;
  }

  Future<void> _fetchOnce(
    HttpClient client,
    _State state,
    _Segment segment,
    Uri uri,
    AbortSignal abort,
    _Throttle throttle,
  ) async {
    final bool only = state.segments.length == 1;
    final int offset = segment.start + segment.done;
    final String? range =
        segment.end != null
            ? 'bytes=$offset-${segment.end! - 1}'
            : offset > 0
            ? 'bytes=$offset-'
            : null;
    final bool resumesSameResource =
        offset > 0 && state.validatorUri == uri.toString();
    final HttpClientResponse response = await openDownloadRequest(
      client,
      uri,
      request,
      engine.policy,
      abort,
      range: range,
      ifRange:
          resumesSameResource && !_ignoreValidators
              ? state.validator.ifRange
              : null,
    );
    bool consumed = false;
    try {
      final int status = response.statusCode;
      final ResourceValidator validator = ResourceValidator.of(response);
      // Read after the response: a sibling segment may have recorded it.
      final bool sameResource = state.validatorUri == uri.toString();
      final bool changed =
          !_ignoreValidators &&
          sameResource &&
          state.validator.differsFrom(validator);
      final ContentRange? got =
          (status == HttpStatus.partialContent || status == HttpStatus.ok)
              ? ContentRange.parse(
                response.headers.value(HttpHeaders.contentRangeHeader),
              )
              : null;
      if (status == HttpStatus.partialContent ||
          (status == HttpStatus.ok && got != null)) {
        if (got == null || got.start != offset) {
          throw const _Retry(DownloadNetworkException('bad Content-Range'));
        }
        if (changed) {
          throw const _Restart();
        }
        if (got.total != null && state.total != null && got.total != state.total) {
          _sizeChanged(state, got.total!);
        }
        if (state.total == null && got.total != null) {
          state.total = got.total;
          segment.end = got.total;
        }
      } else if (status == HttpStatus.ok) {
        if (!only) {
          // Either If-Range failed or the server has no Range support.
          throw _Restart(singleStream: !changed);
        }
        final int length = response.contentLength;
        if (length >= 0 && state.total != null && length != state.total) {
          _sizeChanged(state, length);
        }
        if (state.total == null && length >= 0) {
          state.total = length;
          segment.end = length;
        }
        segment.done = 0;
      } else if (status == HttpStatus.requestedRangeNotSatisfiable &&
          segment.done > 0) {
        throw const _Restart();
      } else {
        final DownloadHttpException error = DownloadHttpException(
          status,
          'HTTP $status for ${describeUri(uri)}',
        );
        if (isRetryableStatus(status)) {
          throw _Retry(error);
        }
        throw error;
      }
      if (!validator.isEmpty && state.validatorUri == null || sameResource) {
        state.validator = validator;
        state.validatorUri = uri.toString();
      }
      consumed = true;
      await _write(response, segment, abort, throttle);
    } finally {
      if (!consumed) {
        discardResponse(response);
      }
    }
  }

  Never _sizeChanged(_State state, int actual) {
    if (request.expectedSize == null) {
      throw const _Restart();
    }
    throw DownloadChecksumException(
      'server reports $actual bytes, expected ${request.expectedSize}',
    );
  }

  Future<void> _write(
    HttpClientResponse response,
    _Segment segment,
    AbortSignal abort,
    _Throttle throttle,
  ) async {
    final StreamIterator<List<int>> body = StreamIterator<List<int>>(
      response.timeout(engine.policy.stallTimeout),
    );
    final void Function() removeCancel = abort.onAbort(
      () => unawaited(body.cancel()),
    );
    RandomAccessFile? output;
    try {
      // Append mode never truncates; the position is set explicitly.
      output = await _partial.open(mode: FileMode.append);
      await output.setPosition(segment.start + segment.done);
      while (await body.moveNext()) {
        abort.check();
        final List<int> chunk = body.current;
        final int? length = segment.length;
        final int take =
            length == null
                ? chunk.length
                : math.min(chunk.length, length - segment.done);
        await output.writeFrom(chunk, 0, take);
        segment.done += take;
        // Before the exit check: a single chunk can be a whole segment.
        await throttle.consume(take, abort);
        if (length != null && segment.done >= length) {
          break;
        }
      }
      abort.check();
      if (segment.length != null && segment.done < segment.length!) {
        throw const _Retry(DownloadNetworkException('connection closed early'));
      }
      if (segment.length == null) {
        segment.complete = true;
        await output.truncate(segment.start + segment.done);
      }
    } finally {
      removeCancel();
      await body.cancel();
      await output?.close();
    }
  }
}

class _Throttle {
  _Throttle(this.bytesPerSecond);

  final int? bytesPerSecond;
  final Stopwatch _clock = Stopwatch()..start();
  int _bytes = 0;

  Future<void> consume(int bytes, AbortSignal abort) async {
    final int? limit = bytesPerSecond;
    if (limit == null || limit <= 0) {
      return;
    }
    _bytes += bytes;
    final int due = _bytes * 1000 ~/ limit - _clock.elapsedMilliseconds;
    if (due > 0) {
      await abort.delay(Duration(milliseconds: due));
    }
  }
}

class _Meter {
  _Meter(this._last);

  final Stopwatch _clock = Stopwatch()..start();
  int _last;
  double _speed = 0;

  double sample(int received) {
    final int elapsed = _clock.elapsedMilliseconds;
    if (elapsed >= 100) {
      final double instant = math.max(0, received - _last) * 1000 / elapsed;
      _speed = _speed == 0 ? instant : _speed * 0.7 + instant * 0.3;
      _last = received;
      _clock.reset();
    }
    return _speed;
  }
}

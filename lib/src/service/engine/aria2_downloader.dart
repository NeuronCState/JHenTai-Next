import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'download/download_engine.dart';
import 'download/download_files.dart';
import 'download/download_http.dart';
import 'download/download_job.dart';

/// Locates the `aria2c` binary used by [Aria2DownloadEngine].
class Aria2Downloader {
  Aria2Downloader._();

  /// Tests only: an explicit binary, or an empty string for "not installed".
  static String? testBinaryOverride;

  static String? _cachedBinaryPath;
  static bool _resolved = false;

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

    final String appDirectory = p.dirname(Platform.resolvedExecutable);
    final List<String> candidates = <String>[
      if (Platform.isMacOS)
        p.normalize(
          p.join(appDirectory, '..', 'Resources', 'bin', 'aria2c'),
        ),
      if (Platform.isWindows) p.join(appDirectory, 'bin', 'aria2c.exe'),
      if (Platform.isLinux) p.join(appDirectory, 'bin', 'aria2c'),
      if (!Platform.isWindows) ...<String>[
        '/opt/homebrew/bin/aria2c',
        '/usr/local/bin/aria2c',
      ],
    ];

    String? found;
    for (final String candidate in candidates) {
      if (await File(candidate).exists()) {
        found = candidate;
        break;
      }
    }
    if (found == null) {
      try {
        final ProcessResult probe = await Process.run(
          Platform.isWindows ? 'where' : 'which',
          <String>['aria2c'],
        );
        final String first = probe.stdout
            .toString()
            .split(RegExp(r'\r?\n'))
            .map((String s) => s.trim())
            .firstWhere((String s) => s.isNotEmpty, orElse: () => '');
        if (probe.exitCode == 0 &&
            first.isNotEmpty &&
            await File(first).exists()) {
          found = first;
        }
      } on Exception {
        // No lookup tool: the Dart engine takes over.
      }
    }
    _cachedBinaryPath = found;
    _resolved = true;
    return found;
  }

  static final RegExp _progressRegex = RegExp(
    r'\[#[0-9a-fA-F]+\s+([0-9.]+)\s*([KMG]?i?B)\s*/\s*([0-9.]+)\s*([KMG]?i?B)(?:\([^)]*\))?(?:\s+CN:\d+)?(?:\s+DL:([0-9.]+)\s*([KMG]?i?B))?',
  );

  /// Parses an aria2 console readout line. The engine itself uses JSON-RPC.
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
}

/// Desktop engine driving one long-lived `aria2c` over loopback JSON-RPC.
///
/// Data goes to `<target>.aria2-part` with aria2's control file beside it
/// (`.aria2-part.aria2`) and the resource validator in `.aria2-part.json`.
class Aria2DownloadEngine implements DownloadEngine {
  Aria2DownloadEngine({
    this.policy = const DownloadRetryPolicy(),
    Future<String?> Function()? binaryResolver,
    int Function()? portPicker,
  }) : _binaryResolver = binaryResolver ?? Aria2Downloader.resolveBinaryPath,
       _portPicker = portPicker ?? _randomPort;

  static const String partialSuffix = '.aria2-part';
  static const int _maxStartAttempts = 6;
  static const int _maxDaemonRestarts = 3;

  final DownloadRetryPolicy policy;
  final Future<String?> Function() _binaryResolver;
  final int Function() _portPicker;

  Future<_Daemon>? _starting;
  _Daemon? _daemon;
  bool _disposed = false;
  final Set<String> _activeTargets = <String>{};
  final Set<_Aria2Job> _jobs = <_Aria2Job>{};

  static final math.Random _random = math.Random.secure();

  static int _randomPort() => 20000 + _random.nextInt(40000);

  static File partialFileFor(File target) =>
      File('${target.path}$partialSuffix');

  static File controlFileFor(File target) =>
      File('${target.path}$partialSuffix.aria2');

  static File stateFileFor(File target) =>
      File('${target.path}$partialSuffix.json');

  /// Diagnostics and tests.
  int? get processId => _daemon?.process.pid;

  int? get rpcPort => _daemon?.port;

  @override
  String get name => 'aria2';

  @override
  Future<bool> isAvailable() async =>
      !_disposed && await _binaryResolver() != null;

  @override
  bool supports(DownloadRequest request) =>
      !Platform.isAndroid &&
      !Platform.isIOS &&
      request.seeds.isEmpty &&
      (request.proxy.kind == DownloadProxyKind.environment ||
          request.proxy.kind == DownloadProxyKind.direct ||
          request.proxy.kind == DownloadProxyKind.http) &&
      request.uris.every(
        (Uri uri) => uri.isScheme('http') || uri.isScheme('https'),
      ) &&
      request.headers.entries.every(
        (MapEntry<String, String> header) =>
            !'${header.key}${header.value}'.contains(RegExp(r'[\r\n]')),
      );

  @override
  DownloadHandle start(DownloadRequest request) {
    if (!supports(request)) {
      throw const DownloadUnsupportedException('request not supported by aria2');
    }
    final String key = request.targetFile.absolute.path;
    if (!_activeTargets.add(key)) {
      throw StateError('A download for this file is already running.');
    }
    final _Aria2Job job = _Aria2Job(this, request, key);
    _jobs.add(job);
    job.run();
    return job;
  }

  @override
  Future<int> partialBytes(File targetFile) async {
    if (!await partialFileFor(targetFile).exists()) {
      return 0;
    }
    final Map<String, dynamic>? state = await readJsonFile(
      stateFileFor(targetFile),
    );
    return state?['completed'] as int? ?? 0;
  }

  @override
  Future<void> discardPartial(File targetFile) async {
    await deleteIfExists(partialFileFor(targetFile));
    await deleteIfExists(controlFileFor(targetFile));
    await deleteIfExists(stateFileFor(targetFile));
    await deleteIfExists(File('${stateFileFor(targetFile).path}.tmp'));
  }

  /// Stops running downloads (keeping their data) and shuts aria2c down.
  @override
  Future<void> dispose() async {
    _disposed = true;
    await Future.wait(<Future<void>>[
      for (final _Aria2Job job in _jobs.toList()) job.cancel(keepPartial: true),
    ]);
    try {
      await _starting;
    } on Object {
      // A failed start left nothing running.
    }
    await _daemon?.shutdown();
    _daemon = null;
  }

  /// The running daemon, started lazily and again after a crash.
  Future<_Daemon> _ensureDaemon() {
    if (_disposed) {
      throw const DownloadUnsupportedException('aria2 engine is disposed');
    }
    final _Daemon? running = _daemon;
    if (running != null && !running.exited) {
      return Future<_Daemon>.value(running);
    }
    return _starting ??= _startDaemon().whenComplete(() => _starting = null);
  }

  Map<String, String> _torrentRpcOptions(
    Directory saveDir,
    DownloadProxy proxy,
  ) {
    if (proxy.kind == DownloadProxyKind.socks) {
      throw const DownloadUnsupportedException(
        'aria2c does not support SOCKS5 proxy; please use an HTTP/mixed proxy or direct connection',
      );
    }
    if (proxy.kind == DownloadProxyKind.unavailable) {
      throw const DownloadUnsupportedException(
        'Proxy configuration is unavailable for aria2c torrent task',
      );
    }
    final Map<String, String> options = <String, String>{
      'dir': saveDir.path,
      'seed-time': '0',
      'auto-file-renaming': 'true',
      'bt-save-metadata': 'true',
    };
    if (proxy.kind == DownloadProxyKind.http && proxy.address != null) {
      options['all-proxy'] = proxy.address!;
      if (proxy.username != null && proxy.username!.isNotEmpty) {
        options['all-proxy-user'] = proxy.username!;
      }
      if (proxy.password != null && proxy.password!.isNotEmpty) {
        options['all-proxy-passwd'] = proxy.password!;
      }
    }
    return options;
  }

  Future<String> addTorrentBytes({
    required Uint8List torrentBytes,
    required Directory saveDir,
    DownloadProxy proxy = const DownloadProxy.environment(),
  }) async {
    await saveDir.create(recursive: true);
    final _Daemon daemon = await _ensureDaemon();
    final Object? result = await daemon.call('addTorrent', <dynamic>[
      base64Encode(torrentBytes),
      <String>[],
      _torrentRpcOptions(saveDir, proxy),
    ]);
    return result.toString();
  }

  Future<String> addMagnetUri({
    required String magnetUri,
    required Directory saveDir,
    DownloadProxy proxy = const DownloadProxy.environment(),
  }) async {
    await saveDir.create(recursive: true);
    final _Daemon daemon = await _ensureDaemon();
    final Object? result = await daemon.call('addUri', <dynamic>[
      <String>[magnetUri],
      _torrentRpcOptions(saveDir, proxy),
    ]);
    return result.toString();
  }

  Future<Aria2TorrentTaskStatus> tellTorrentStatus(
    String gid, {
    String fallbackTitle = '',
  }) async {
    final _Daemon daemon = await _ensureDaemon();
    final Object? result = await daemon.call('tellStatus', <dynamic>[
      gid,
      <String>[
        'gid',
        'status',
        'totalLength',
        'completedLength',
        'downloadSpeed',
        'dir',
        'errorMessage',
        'bittorrent',
        'files',
      ],
    ]);
    return Aria2TorrentTaskStatus.fromRpcMap(
      Map<String, dynamic>.from(result as Map),
      fallbackTitle: fallbackTitle,
    );
  }

  Future<void> pauseGid(String gid) async {
    final _Daemon daemon = await _ensureDaemon();
    await daemon.call('pause', <dynamic>[gid]);
  }

  Future<void> unpauseGid(String gid) async {
    final _Daemon daemon = await _ensureDaemon();
    await daemon.call('unpause', <dynamic>[gid]);
  }

  Future<void> removeGid(String gid) async {
    final _Daemon daemon = await _ensureDaemon();
    try {
      await daemon.call('forceRemove', <dynamic>[gid]);
    } on _RpcError {
      // May already be stopped/complete.
    }
    try {
      await daemon.call('removeDownloadResult', <dynamic>[gid]);
    } on _RpcError {
      // May already be pruned.
    }
  }

  Future<_Daemon> _startDaemon() async {
    _daemon?.close();
    _daemon = null;
    final String? binary = await _binaryResolver();
    if (binary == null) {
      throw const DownloadUnsupportedException('aria2c is not available');
    }
    for (int attempt = 0; attempt < _maxStartAttempts; attempt++) {
      final _Daemon? daemon = await _Daemon.launch(binary, _portPicker());
      if (daemon != null) {
        return _daemon = daemon;
      }
    }
    throw const DownloadUnsupportedException('aria2c could not be started');
  }
}

class _Daemon {
  _Daemon._(this.process, this.port, this._secret);

  final Process process;
  final int port;
  final String _secret;
  bool exited = false;
  final HttpClient _client =
      HttpClient()
        ..findProxy = ((Uri _) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 5);

  /// Null when this attempt failed (typically because [port] was taken).
  static Future<_Daemon?> launch(String binary, int port) async {
    final math.Random random = math.Random.secure();
    final String secret = base64Url
        .encode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    // mkdtemp creates the directory with owner-only access on Unix; on
    // Windows the per-user temp directory provides it.
    final Directory directory = await Directory.systemTemp.createTemp(
      'jh-aria2-',
    );
    try {
      final File config = File(p.join(directory.path, 'aria2.conf'));
      await config.create();
      if (!Platform.isWindows) {
        final ProcessResult chmod = await Process.run('chmod', <String>[
          '600',
          config.path,
        ]);
        if (chmod.exitCode != 0) {
          return null;
        }
      }
      await config.writeAsString('rpc-secret=$secret\n', flush: true);

      final Map<String, String> environment = Map<String, String>.of(
        Platform.environment,
      )..removeWhere(
        (String key, String _) => key.toLowerCase().endsWith('_proxy'),
      );
      final Process process;
      try {
        process = await Process.start(
          binary,
          <String>[
            // Replaces the default path, so the user's aria2.conf is never
            // read. (--no-conf would disable this file as well.)
            '--conf-path=${config.path}',
            '--enable-rpc=true',
            '--rpc-listen-all=false',
            '--rpc-listen-port=$port',
            '--stop-with-process=$pid',
            '--console-log-level=notice',
            '--enable-color=false',
            '--summary-interval=0',
            '--show-console-readout=false',
            '--no-netrc=true',
            '--follow-torrent=false',
            '--follow-metalink=false',
            '--auto-file-renaming=false',
            '--file-allocation=none',
            '--auto-save-interval=1',
            '--max-concurrent-downloads=16',
          ],
          environment: environment,
          includeParentEnvironment: false,
        );
      } on ProcessException {
        throw const DownloadUnsupportedException('aria2c cannot be executed');
      }

      // Only talk to the port once our own process says it owns it, so the
      // secret is never sent to whoever else might be listening there.
      final Completer<bool> listening = Completer<bool>();
      void settle(bool value) {
        if (!listening.isCompleted) {
          listening.complete(value);
        }
      }

      void watch(Stream<List<int>> output) {
        output
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen((String line) {
              if (line.contains('IPv4 RPC: listening on TCP port $port')) {
                settle(true);
              } else if (line.contains('IPv4 RPC: failed to bind')) {
                settle(false);
              }
            }, onDone: () => settle(false));
      }

      watch(process.stdout);
      watch(process.stderr);
      final _Daemon daemon = _Daemon._(process, port, secret);
      unawaited(
        process.exitCode.then((_) {
          daemon.exited = true;
          settle(false);
        }),
      );
      try {
        if (await listening.future.timeout(const Duration(seconds: 10))) {
          await daemon.call('getVersion');
          return daemon;
        }
      } on Exception {
        // Fall through to cleanup.
      }
      process.kill(ProcessSignal.sigkill);
      daemon.close();
      return null;
    } finally {
      await directory.delete(recursive: true);
    }
  }

  Future<dynamic> call(
    String method, [
    List<dynamic> params = const <dynamic>[],
  ]) async {
    Future<dynamic> send() async {
      final HttpClientRequest request = await _client.postUrl(
        Uri.parse('http://127.0.0.1:$port/jsonrpc'),
      );
      final List<int> body = utf8.encode(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'aria2.$method',
          'params': <dynamic>['token:$_secret', ...params],
        }),
      );
      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);
      final HttpClientResponse response = await request.close();
      final Map<String, dynamic> reply =
          jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
      final Object? error = reply['error'];
      if (error is Map) {
        throw _RpcError('${error['message']}');
      }
      return reply['result'];
    }

    return send().timeout(const Duration(seconds: 10));
  }

  void close() => _client.close(force: true);

  /// SIGTERM lets aria2 flush its control files and exit; the `shutdown` RPC
  /// does the same after a fixed three second pause. Jobs are stopped before
  /// this is called.
  Future<void> shutdown() async {
    if (!exited) {
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return process.exitCode;
        },
      );
    }
    close();
  }
}

class _RpcError implements Exception {
  const _RpcError(this.message);

  final String message;
}

class _DaemonLost implements Exception {
  const _DaemonLost();
}

class _Restart implements Exception {
  const _Restart();
}

class _Resource {
  const _Resource(this.total, this.ranges, this.validator, this.redirect);

  final int? total;
  final bool ranges;
  final ResourceValidator validator;

  /// Set when the resource redirected to another host.
  final Uri? redirect;
}

class _Aria2Job extends DownloadJob {
  _Aria2Job(this.engine, super.request, this.key);

  final Aria2DownloadEngine engine;
  final String key;

  int _restarts = 0;
  int _daemonRestarts = 0;
  bool _interrupted = false;
  bool _retriedChecksum = false;
  bool _singleStream = false;

  File get _partial => Aria2DownloadEngine.partialFileFor(request.targetFile);

  File get _control => Aria2DownloadEngine.controlFileFor(request.targetFile);

  File get _stateFile => Aria2DownloadEngine.stateFileFor(request.targetFile);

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
      // Fail fast (and fall back) before any traffic if aria2 cannot run.
      final _Daemon daemon = await engine._ensureDaemon();
      try {
        final _Resource resource = await _probe(abort);
        final bool complete = await _preparePartial(resource);
        if (!complete) {
          await _transfer(daemon, resource, abort);
        }
        report(
          await _partial.length(),
          resource.total,
          status: DownloadStatus.verifying,
        );
        if (request.sha256 == null) {
          // aria2 sends no If-Range, so check nothing changed underneath it.
          final _Resource after = await _probe(abort);
          if (after.total != resource.total ||
              after.validator.differsFrom(resource.validator)) {
            throw const _Restart();
          }
        }
        await publishDownload(
          request,
          _partial,
          abort,
          resolvedSize: resource.total,
        );
        await deleteIfExists(_control);
        await deleteIfExists(_stateFile);
        return;
      } on _Restart {
        await discardPartial();
        if (++_restarts > 3) {
          throw const DownloadNetworkException('the remote file keeps changing');
        }
      } on _DaemonLost {
        _interrupted = true;
        if (++_daemonRestarts > Aria2DownloadEngine._maxDaemonRestarts) {
          throw const DownloadUnsupportedException('aria2c keeps exiting');
        }
      } on DownloadChecksumException {
        await discardPartial();
        if (!_interrupted || _retriedChecksum) {
          rethrow;
        }
        _retriedChecksum = true;
      }
    }
  }

  /// Asks for one byte: permanent errors fail at once (aria2 would retry
  /// some of them), and the answer tells whether resuming is safe.
  Future<_Resource> _probe(AbortSignal abort) async {
    final DownloadRetryPolicy policy = engine.policy;
    final List<Uri> uris = request.uris.toList();
    final HttpClient client = createDownloadHttpClient(request.proxy);
    final void Function() removeClose = abort.onAbort(
      () => client.close(force: true),
    );
    try {
      int index = 0;
      int failures = 0;
      while (true) {
        abort.check();
        final Uri uri = uris[index % uris.length];
        DownloadException failure;
        try {
          final HttpClientResponse response = await openDownloadRequest(
            client,
            uri,
            request,
            policy,
            abort,
            range: 'bytes=0-0',
          );
          discardResponse(response);
          final int status = response.statusCode;
          if (status == HttpStatus.partialContent ||
              status == HttpStatus.ok) {
            final bool ranges = status == HttpStatus.partialContent;
            final int? total =
                ranges
                    ? ContentRange.parse(
                      response.headers.value(HttpHeaders.contentRangeHeader),
                    )?.total
                    : response.contentLength >= 0
                    ? response.contentLength
                    : null;
            if (total != null &&
                request.expectedSize != null &&
                total != request.expectedSize) {
              throw DownloadChecksumException(
                'server reports $total bytes, expected ${request.expectedSize}',
              );
            }
            Uri location = uri;
            for (final RedirectInfo redirect in response.redirects) {
              location = location.resolveUri(redirect.location);
            }
            return _Resource(
              total,
              ranges,
              ResourceValidator.of(response),
              location.host == uri.host ? null : location,
            );
          }
          failure = DownloadHttpException(
            status,
            'HTTP $status for ${describeUri(uri)}',
          );
          if (!isRetryableStatus(status)) {
            uris.remove(uri);
            if (uris.isEmpty) {
              throw failure;
            }
            continue;
          }
        } on DownloadException {
          rethrow;
        } on DownloadInterrupted {
          rethrow;
        } on Exception catch (error) {
          abort.check();
          failure = mapDownloadError(error) as DownloadException;
        }
        if (++failures >= policy.maxAttempts) {
          throw failure;
        }
        index++;
        await abort.delay(policy.delayFor(failures));
      }
    } finally {
      removeClose();
      client.close(force: true);
    }
  }

  /// Keeps only partial data that is safe to continue. Returns true when it
  /// is already complete and just needs verification.
  Future<bool> _preparePartial(_Resource resource) async {
    bool complete = false;
    if (await _partial.exists()) {
      final Map<String, dynamic>? state = await readJsonFile(_stateFile);
      bool usable =
          state != null &&
          resource.ranges &&
          state['total'] == resource.total &&
          (request.sha256 != null ||
              !ResourceValidator.fromJson(
                state,
              ).differsFrom(resource.validator));
      if (usable && !await _control.exists()) {
        // Without a control file aria2 would treat the length of a sparse,
        // segmented file as downloaded. Only a verifiable full file survives.
        complete =
            request.sha256 != null &&
            await _partial.length() == resource.total;
        usable = complete;
      }
      if (usable) {
        _interrupted = true;
      } else {
        await discardPartial();
      }
    } else {
      await discardPartial();
    }
    await _saveState(resource, await engine.partialBytes(request.targetFile));
    return complete;
  }

  Future<void> _saveState(_Resource resource, int completed) =>
      writeJsonFile(_stateFile, <String, dynamic>{
        'total': resource.total,
        'completed': completed,
        ...resource.validator.toJson(),
      });

  Map<String, dynamic> _options(_Resource resource) {
    final DownloadRetryPolicy policy = engine.policy;
    final Map<String, String> headers = Map<String, String>.of(request.headers);
    if (resource.redirect != null) {
      // aria2 would forward these to the redirect target.
      headers.removeWhere(
        (String key, String _) => const <String>{
          'authorization',
          'cookie',
        }.contains(key.toLowerCase()),
      );
    }
    final int connections =
        resource.ranges && !_singleStream
            ? request.maxConnections.clamp(1, 16)
            : 1;
    final int seconds = math.max(1, policy.stallTimeout.inSeconds);
    return <String, dynamic>{
      'dir': request.targetFile.parent.absolute.path,
      'out': p.basename(_partial.path),
      'continue': 'true',
      'allow-overwrite': 'true',
      'split': '$connections',
      'max-connection-per-server': '$connections',
      'min-split-size':
          '${request.minSegmentSize.clamp(1 << 20, 1 << 30)}',
      // Never 0: aria2 would retry a 503 for ever.
      'max-tries': '${policy.maxAttempts}',
      'retry-wait': '${math.max(1, policy.baseDelay.inSeconds)}',
      'timeout': '$seconds',
      'connect-timeout': '$seconds',
      'max-download-limit': '${request.speedLimitBytesPerSecond ?? 0}',
      if (headers.isNotEmpty)
        'header': <String>[
          for (final MapEntry<String, String> header in headers.entries)
            '${header.key}: ${header.value}',
        ],
      ..._proxyOptions(),
    };
  }

  Map<String, String> _proxyOptions() {
    final DownloadProxy proxy = request.proxy;
    String? address = proxy.address;
    String? username = proxy.username;
    String? password = proxy.password;
    if (proxy.kind == DownloadProxyKind.environment) {
      final String route = HttpClient.findProxyFromEnvironment(
        request.uris.first,
      );
      if (route.startsWith('PROXY ')) {
        String value = route.substring(6).split(';').first.trim();
        final int at = value.lastIndexOf('@');
        if (at >= 0) {
          final List<String> user = value.substring(0, at).split(':');
          username = user.first;
          password = user.skip(1).join(':');
          value = value.substring(at + 1);
        }
        address = value;
      }
    }
    if (address == null) {
      return <String, String>{'all-proxy': ''};
    }
    return <String, String>{
      'all-proxy': address.contains('://') ? address : 'http://$address',
      if (username != null && username.isNotEmpty) 'all-proxy-user': username,
      if (password != null && password.isNotEmpty) 'all-proxy-passwd': password,
    };
  }

  Future<dynamic> _rpc(
    _Daemon daemon,
    String method,
    List<dynamic> params,
  ) async {
    try {
      return await daemon.call(method, params);
    } on _RpcError catch (error) {
      throw DownloadUnsupportedException('aria2 rejected: ${error.message}');
    } on Exception {
      if (!daemon.exited) {
        // Hung or unreachable: replace it.
        daemon.process.kill(ProcessSignal.sigkill);
        await daemon.process.exitCode;
        daemon.exited = true;
      }
      throw const _DaemonLost();
    }
  }

  Future<void> _transfer(
    _Daemon daemon,
    _Resource resource,
    AbortSignal abort,
  ) async {
    int failures = 0;
    int highWater = await engine.partialBytes(request.targetFile);
    while (true) {
      abort.check();
      final List<Uri> uris =
          resource.redirect != null &&
                  request.headers.keys.any(
                    (String k) => const <String>{
                      'authorization',
                      'cookie',
                    }.contains(k.toLowerCase()),
                  )
              ? <Uri>[resource.redirect!]
              : request.uris;
      final String gid =
          await _rpc(daemon, 'addUri', <dynamic>[
                <String>[for (final Uri uri in uris) uri.toString()],
                _options(resource),
              ])
              as String;
      Map<String, dynamic>? status;
      int completed = highWater;
      try {
        final Stopwatch sinceSave = Stopwatch()..start();
        while (true) {
          await abort.delay(const Duration(milliseconds: 200));
          status =
              await _rpc(daemon, 'tellStatus', <dynamic>[
                    gid,
                    <String>[
                      'status',
                      'completedLength',
                      'downloadSpeed',
                      'connections',
                      'errorCode',
                      'errorMessage',
                    ],
                  ])
                  as Map<String, dynamic>;
          completed = int.parse(status['completedLength'] as String);
          final String state = status['status'] as String;
          if (state == 'complete') {
            await _saveState(resource, completed);
            report(completed, resource.total ?? completed);
            await _forget(daemon, gid);
            return;
          }
          if (state == 'error' || state == 'removed') {
            break;
          }
          // aria2 reports zero until it has read the control file.
          if (completed > 0) {
            report(
              completed,
              resource.total,
              bytesPerSecond: double.parse(status['downloadSpeed'] as String),
              connections: int.parse(status['connections'] as String),
            );
          }
          if (completed > 0 && sinceSave.elapsedMilliseconds >= 1000) {
            sinceSave.reset();
            await _saveState(resource, completed);
          }
        }
      } on DownloadInterrupted {
        _interrupted = true;
        await _remove(daemon, gid);
        if (completed > 0) {
          await _saveState(resource, completed);
        }
        rethrow;
      }
      await _forget(daemon, gid);
      _interrupted = true;
      if (completed > 0) {
        await _saveState(resource, completed);
      }
      final int code = int.tryParse('${status['errorCode']}') ?? 1;
      final DownloadException error = _mapAria2Error(
        code,
        '${status['errorMessage'] ?? ''}',
      );
      // Error 8: the server cannot resume.
      if (code == 8 && !_singleStream) {
        _singleStream = true;
        throw const _Restart();
      }
      if (completed > highWater) {
        highWater = completed;
        failures = 0;
      }
      if (error is! DownloadNetworkException &&
          !(error is DownloadHttpException &&
              isRetryableStatus(error.statusCode))) {
        throw error;
      }
      // aria2 already spent its own tries on this round.
      if (++failures >= math.min(3, engine.policy.maxAttempts)) {
        // The probe reached the server but aria2 never got a byte (TLS or
        // resolver differences): let the selector use the Dart engine.
        if (highWater == 0 && error is DownloadNetworkException) {
          throw DownloadUnsupportedException(error.message);
        }
        throw error;
      }
      await abort.delay(engine.policy.delayFor(failures));
    }
  }

  /// Stops a download and waits until aria2 has saved its control file.
  Future<void> _remove(_Daemon daemon, String gid) async {
    try {
      await daemon.call('forceRemove', <dynamic>[gid]);
      for (int i = 0; i < 100; i++) {
        final Map<String, dynamic> status =
            await daemon.call('tellStatus', <dynamic>[
                  gid,
                  <String>['status'],
                ])
                as Map<String, dynamic>;
        if (status['status'] != 'active' && status['status'] != 'waiting') {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await daemon.call('removeDownloadResult', <dynamic>[gid]);
    } on Exception {
      // Already finished, or the daemon is gone.
    }
  }

  Future<void> _forget(_Daemon daemon, String gid) async {
    try {
      await daemon.call('removeDownloadResult', <dynamic>[gid]);
    } on Exception {
      // Only bookkeeping.
    }
  }

  DownloadException _mapAria2Error(int code, String message) {
    final int? status = int.tryParse(
      RegExp(r'status=(\d{3})').firstMatch(message)?.group(1) ?? '',
    );
    if (status != null) {
      return DownloadHttpException(status, 'HTTP $status');
    }
    // The message can quote URLs with query strings, so only the code is kept.
    final String text = 'aria2 error $code';
    return switch (code) {
      3 || 4 => const DownloadHttpException(404, 'HTTP 404'),
      9 => DownloadDiskFullException(text),
      29 => const DownloadHttpException(503, 'HTTP 503'),
      32 => DownloadChecksumException(text),
      15 || 16 || 17 || 18 => DownloadFileException(text),
      24 => const DownloadHttpException(401, 'HTTP 401'),
      28 => DownloadUnsupportedException(text),
      _ => DownloadNetworkException(text),
    };
  }
}

/// Snapshot of a BitTorrent / magnet task managed by `aria2c`.
class Aria2TorrentTaskStatus {
  const Aria2TorrentTaskStatus({
    required this.gid,
    required this.title,
    required this.status,
    required this.completedBytes,
    required this.totalBytes,
    required this.downloadSpeed,
    required this.saveDir,
    required this.files,
    this.errorMessage,
  });

  final String gid;
  final String title;
  final String status;
  final int completedBytes;
  final int totalBytes;
  final int downloadSpeed;
  final String saveDir;
  final List<String> files;
  final String? errorMessage;

  factory Aria2TorrentTaskStatus.fromRpcMap(
    Map<String, dynamic> map, {
    String fallbackTitle = '',
  }) {
    final List<String> files = <String>[];
    final Object? rawFiles = map['files'];
    if (rawFiles is List) {
      for (final Object? entry in rawFiles) {
        if (entry is Map) {
          final String path = entry['path']?.toString().trim() ?? '';
          if (path.isNotEmpty) {
            files.add(path);
          }
        }
      }
    }

    String resolvedTitle = '';
    final Object? bt = map['bittorrent'];
    if (bt is Map && bt['info'] is Map) {
      resolvedTitle = (bt['info'] as Map)['name']?.toString().trim() ?? '';
    }
    if (resolvedTitle.isEmpty && files.isNotEmpty) {
      resolvedTitle = p.basename(files.first);
    }
    if (resolvedTitle.isEmpty) {
      resolvedTitle = fallbackTitle;
    }

    final String rawError = map['errorMessage']?.toString().trim() ?? '';
    return Aria2TorrentTaskStatus(
      gid: map['gid']?.toString() ?? '',
      title: resolvedTitle,
      status: map['status']?.toString() ?? 'unknown',
      completedBytes: int.tryParse(map['completedLength']?.toString() ?? '') ?? 0,
      totalBytes: int.tryParse(map['totalLength']?.toString() ?? '') ?? 0,
      downloadSpeed: int.tryParse(map['downloadSpeed']?.toString() ?? '') ?? 0,
      saveDir: map['dir']?.toString() ?? '',
      files: files,
      errorMessage: rawError.isEmpty ? null : rawError,
    );
  }

  Map<String, dynamic> toBridgeMap() => <String, dynamic>{
        'gid': gid,
        'title': title,
        'status': status,
        'completedBytes': completedBytes,
        'totalBytes': totalBytes,
        'downloadSpeed': downloadSpeed,
        'saveDir': saveDir,
        'files': files,
        if (errorMessage != null) 'errorMessage': errorMessage,
      };
}

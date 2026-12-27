import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path/path.dart' as p;

import '../../network/eh_request.dart';
import '../../setting/download_setting.dart';
import '../../setting/eh_setting.dart';
import '../../setting/network_setting.dart';
import '../image_route_service.dart';
import '../jh_service.dart';
import '../lan_trust_repository.dart';
import '../log.dart';
import '../path_service.dart';
import 'mihomo_core.dart';
import 'mihomo_runtime_store.dart';
import 'proxy_exit_checker.dart';

final ProxySubscriptionService proxySubscriptionService =
    ProxySubscriptionService();

enum ProxySubscriptionPhase { idle, importing, downloadingCore, starting, checking, measuring }

/// The names double as translation keys: `proxySubError_<name>`.
enum ProxySubscriptionError {
  invalidUrl,
  importFailed,
  coreDownloadFailed,
  coreStartFailed,
  noNodes,
  coreStopped,
  storageFailed,
  needsCheck,
}

class _Failure implements Exception {
  const _Failure(this.error);

  final ProxySubscriptionError error;
}

/// Imports a Clash subscription and finds out which nodes reach E-Hentai and
/// how many different exit addresses they have. The core only runs while a
/// check is in progress or while downloads use its exits; the app's own proxy
/// settings are not touched.
class ProxySubscriptionService extends ChangeNotifier
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  ProxySubscriptionService({LanSecretStore? vault, Directory? dataDirectory})
    : _vaultOverride = vault,
      _dataDirectoryOverride = dataDirectory;

  static const String _urlKey = 'subscription-url';
  static const String _contentKey = 'subscription-content';
  static const String _exitNodesKey = 'exit-nodes';
  static const int maxLanes = NetworkSetting.maxRouteConcurrency;

  /// Lanes that only test, so a test never touches a running download.
  static const int _testLanes = 2;
  static const Duration retestInterval = Duration(hours: 1);

  /// Bounds the traffic of one speed test to about 32 MB.
  static const int _maxTestedExits = 32;
  static const int _maxSubscriptionBytes = 10 * 1024 * 1024;

  /// Providers pick the format by client name; this one yields Clash nodes.
  static const String _userAgent = 'clash.meta/$mihomoVersion';

  static bool get isSupported =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  final LanSecretStore? _vaultOverride;
  final Directory? _dataDirectoryOverride;

  Directory get _dataDirectory =>
      _dataDirectoryOverride ?? pathService.jhLanSecretDir.parent;

  /// Subscription links and nodes are credentials: keep them out of the
  /// config database, which is synced and exported.
  late final LanSecretStore _vault =
      _vaultOverride ??
      EncryptedFileLanSecretStore(
        directory: Directory(p.join(_dataDirectory.path, 'proxy-secrets')),
      );
  late final MihomoRuntimeStore _store = MihomoRuntimeStore(
    rootDirectory: Directory(p.join(_dataDirectory.path, 'proxy-core')),
  );

  ProxySubscriptionPhase phase = ProxySubscriptionPhase.idle;
  ProxySubscriptionError? error;
  String? host;
  String? subscriptionUrl;
  double coreProgress = 0;
  int nodeCount = 0;
  int measuredCount = 0;
  int checkedCount = 0;

  /// All nodes of the subscription, known as soon as it was parsed.
  List<ProxyNode> nodes = const <ProxyNode>[];
  List<ProxyNodeResult> results = const <ProxyNodeResult>[];

  /// Every node to show with its latest result. The order is fixed while a
  /// check runs; afterwards the best come first.
  List<(ProxyNode, ProxyNodeResult?)> get rows {
    if (_isTesting) {
      final Map<String, ProxyNodeResult> byName = <String, ProxyNodeResult>{
        for (final ProxyNodeResult result in results) result.node.name: result,
      };
      return <(ProxyNode, ProxyNodeResult?)>[
        for (final ProxyNode node in nodes) (node, byName[node.name]),
      ];
    }
    final Set<String> listed = <String>{
      for (final ProxyNodeResult exit in exits) exit.node.name,
    };
    final List<ProxyNodeResult> rest = <ProxyNodeResult>[
      for (final ProxyNodeResult result in results)
        if (!listed.contains(result.node.name)) result,
    ]..sort((ProxyNodeResult a, ProxyNodeResult b) {
      return a.reachesSite == b.reachesSite
          ? compareExits(a, b)
          : (a.reachesSite ? -1 : 1);
    });
    return <(ProxyNode, ProxyNodeResult?)>[
      for (final ProxyNodeResult result in exits.followedBy(rest))
        (result.node, result),
    ];
  }

  /// Progress over both steps of a check, so that it never starts over.
  /// Null while there is nothing to count.
  double? get testProgress {
    if (!_isTesting || nodeCount == 0) {
      return null;
    }
    return phase == ProxySubscriptionPhase.checking
        ? min(1, checkedCount / nodeCount) / 2
        : (1 + min(1, measuredCount / nodeCount)) / 2;
  }

  bool get _isTesting =>
      phase == ProxySubscriptionPhase.checking ||
      phase == ProxySubscriptionPhase.measuring;

  /// Whether a better node leaves through the same address.
  bool isSameExit(ProxyNodeResult result) {
    final String? ip = result.exitIp;
    return !_isTesting &&
        ip != null &&
        exits.any(
          (ProxyNodeResult exit) =>
              exit.node.name != result.node.name &&
              exitKey(exit.exitIp!) == exitKey(ip),
        );
  }

  /// One node per distinct exit address, the best first.
  List<ProxyNodeResult> exits = const <ProxyNodeResult>[];
  DateTime? testedAt;

  /// A background speed test is running; everything else stays usable.
  bool isRetesting = false;

  bool _cancelled = false;
  ProxyExitChecker? _checker;
  HttpClient? _importClient;

  MihomoCore? _laneCore;
  bool _shutDown = false;

  /// Exits that downloads are using right now.
  int get activeLanes => _laneNodes.length;

  bool isActive(ProxyNodeResult exit) =>
      _laneNodes.containsValue(exit.node.name);

  /// Lane index to the name of the node it is using.
  final Map<int, String> _laneNodes = <int, String>{};
  Future<void> _applying = Future<void>.value();
  ProxyExitChecker? _retestChecker;

  Directory get _runtimeDirectory =>
      Directory(p.join(_dataDirectory.path, 'proxy-core', 'run'));

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..addAll(<JHLifeCircleBean>[
        networkSetting,
        downloadSetting,
        ehRequest,
        imageRouteService,
      ]);

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    if (!isSupported) {
      return;
    }
    AppLifecycleListener(
      onExitRequested: () async {
        await shutdown();
        return AppExitResponse.exit;
      },
    );
    imageRouteService.addListener(() => unawaited(_onRoutesChanged()));
    await load();
    // Checked often, so that a computer waking from sleep catches up soon.
    Timer.periodic(const Duration(minutes: 5), (_) => _retestIfDue());
    if (_wantsLanes) {
      await _run(_startLanes);
      _retestIfDue();
    } else {
      // A core that survived a crash of the app.
      await MihomoCore.reclaim(_runtimeDirectory);
    }
  }

  /// The core is a separate process and would outlive the app.
  Future<void> shutdown() async {
    _shutDown = true;
    cancel();
    try {
      await _stopLanes().timeout(const Duration(seconds: 3));
    } on Object catch (e) {
      log.warning('Stop proxy core failed: ${e.runtimeType}');
    }
  }

  bool get _wantsLanes =>
      networkSetting.routeConcurrency.value > 1 && exits.isNotEmpty;

  /// The core only runs while its exits may be used.
  Future<void> setConcurrency(int value) async {
    await networkSetting.saveRouteConcurrency(value);
    if (!_wantsLanes) {
      await _stopLanes();
    } else if (_laneCore == null) {
      // While a check is running this does nothing; the check starts them.
      await _run(_startLanes);
    }
    // Also moves the lanes, see [_onRoutesChanged].
    imageRouteService.refresh();
    notifyListeners();
  }

  /// Exits compete with this device's own routes for the places.
  Future<void> _onRoutesChanged() async {
    final MihomoCore? core = _laneCore;
    if (core == null) {
      return;
    }
    try {
      await _applyLanes(core);
    } on Object catch (e) {
      log.warning('Change proxy lanes failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  /// The provider may have removed nodes since the last check.
  void _offerExits(MihomoCore core) {
    final Set<String> known = <String>{
      for (final ProxyNode node in core.nodes) node.name,
    };
    imageRouteService.setExits(<ProxyNodeResult>[
      for (final ProxyNodeResult exit in exits)
        if (known.contains(exit.node.name)) exit,
    ]);
  }

  Future<void> _startLanes() async {
    if (_laneCore != null) {
      return;
    }
    final String? content = await _vault.read(_contentKey);
    final File? executable = await _store.resolveInstalledExecutable();
    if (content == null || exits.isEmpty || executable == null) {
      throw const _Failure(ProxySubscriptionError.needsCheck);
    }
    final MihomoCore core = await MihomoCore.start(
      executable: executable,
      runtimeDirectory: _runtimeDirectory,
      subscription: content,
      laneCount: maxLanes + _testLanes,
    );
    try {
      _throwIfCancelled();
      final Set<String> known = <String>{
        for (final ProxyNode node in core.nodes) node.name,
      };
      if (!exits.any((ProxyNodeResult e) => known.contains(e.node.name))) {
        throw const _Failure(ProxySubscriptionError.needsCheck);
      }
      _laneCore = core;
      _offerExits(core);
      await _applyLanes(core);
    } on Object {
      await _stopLanes();
      await core.stop();
      rethrow;
    }
    if (!_wantsLanes) {
      // Turned off in the meantime.
      await _stopLanes();
      return;
    }
    log.info('Proxy lanes started: $activeLanes');
    unawaited(
      core.done.then((_) async {
        if (identical(_laneCore, core)) {
          log.warning('Proxy core exited while in use');
          await _stopLanes();
          error = ProxySubscriptionError.coreStopped;
          notifyListeners();
        }
      }),
    );
  }

  /// Puts the planned exits on the lanes.
  /// A lane whose node is still among them is left alone.
  Future<void> _applyLanes(MihomoCore core) {
    final Future<void> next = _applying.then((_) async {
      if (!identical(_laneCore, core)) {
        return;
      }
      final Map<String, ProxyNode> nodes = <String, ProxyNode>{
        for (final ProxyNode node in core.nodes) node.name: node,
      };
      const int count = maxLanes;
      final Map<String, ProxyNodeResult> wanted = <String, ProxyNodeResult>{
        for (final ProxyNodeResult exit in imageRouteService.plan.exits)
          if (nodes.containsKey(exit.node.name)) exit.node.name: exit,
      };
      final Map<int, String> assigned = <int, String>{
        for (final MapEntry<int, String> entry in _laneNodes.entries)
          if (entry.key < count && wanted.containsKey(entry.value))
            entry.key: entry.value,
      };
      for (final String name in wanted.keys) {
        if (assigned.containsValue(name)) {
          continue;
        }
        final int lane = List<int>.generate(
          count,
          (int i) => i,
        ).firstWhere((int i) => !assigned.containsKey(i));
        await core.select(core.lanes[lane], nodes[name]!);
        assigned[lane] = name;
      }
      if (!identical(_laneCore, core) || mapEquals(assigned, _laneNodes)) {
        return;
      }
      _laneNodes
        ..clear()
        ..addAll(assigned);
      log.info(
        '[Route] proxy lanes assigned: ${assigned.entries.map((MapEntry<int, String> e) => 'lane-${e.key}=${e.value}').join(', ')}',
      );
      ehRequest.setProxyLanes(<ProxyLane, double?>{
        for (final ProxyLane lane in core.lanes)
          if (assigned.containsKey(lane.index))
            lane: wanted[assigned[lane.index]]!.bytesPerSecond,
      });
    });
    // A failure belongs to its caller, not to the next change.
    _applying = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void _retestIfDue() {
    final DateTime? last = testedAt;
    if (last == null || DateTime.now().difference(last) >= retestInterval) {
      unawaited(retest());
    }
  }

  /// Measures the known exits again on spare lanes and moves the downloads to
  /// the ones that are fastest now.
  Future<void> retest() async {
    final MihomoCore? core = _laneCore;
    if (core == null || isBusy || isRetesting || _shutDown) {
      return;
    }
    isRetesting = true;
    notifyListeners();
    try {
      final Set<String> known = <String>{
        for (final ProxyNode node in core.nodes) node.name,
      };
      final String targetSite =
          ehSetting.site.value == 'EX'
              ? 'https://exhentai.org'
              : 'https://e-hentai.org';
      final ProxyExitChecker checker = ProxyExitChecker(
        lanes: core.lanes.sublist(maxLanes),
        select: core.select,
        site: targetSite,
        measureSpeed: true,
      );
      _retestChecker = checker;
      final List<ProxyNodeResult> measured = <ProxyNodeResult>[];
      await checker.run(<ProxyNode>[
        for (final ProxyNodeResult exit in exits)
          if (known.contains(exit.node.name)) exit.node,
      ], measured.add);
      if (!identical(_laneCore, core)) {
        return;
      }
      testedAt = DateTime.now();
      final List<ProxyNodeResult> ranked = distinctExits(measured);
      if (ranked.isEmpty) {
        // Most likely this device is offline: keep what worked before.
        log.warning('Proxy speed test reached no exit');
        return;
      }
      // Exits that failed now go last, so that they are tried again later.
      final Set<String> working = <String>{
        for (final ProxyNodeResult exit in ranked) exit.node.name,
      };
      exits = <ProxyNodeResult>[
        ...ranked,
        for (final ProxyNodeResult exit in exits)
          if (!working.contains(exit.node.name))
            ProxyNodeResult(
              node: exit.node,
              status: ProxyNodeStatus.usable,
              exitIp: exit.exitIp,
            ),
      ];
      await _saveExits();
      _offerExits(core);
      await _applyLanes(core);
      log.info('Proxy speed test finished: ${ranked.length} exits');
    } on Object catch (e) {
      log.warning('Proxy speed test failed: ${e.runtimeType}');
    } finally {
      _retestChecker = null;
      isRetesting = false;
      notifyListeners();
    }
  }

  Future<void> _saveExits() => _vault.write(
    _exitNodesKey,
    jsonEncode(<String, Object?>{
      'testedAt': testedAt?.millisecondsSinceEpoch,
      'exits': <Object>[
        for (final ProxyNodeResult exit in exits) exit.toJson(),
      ],
    }),
  );

  Future<void> _loadExits() async {
    final Object? saved = jsonDecode(await _vault.read(_exitNodesKey) ?? '{}');
    if (saved is! Map) {
      return;
    }
    final Object? time = saved['testedAt'];
    testedAt = time is int ? DateTime.fromMillisecondsSinceEpoch(time) : null;
    final Object? list = saved['exits'];
    exits = <ProxyNodeResult>[
      if (list is List)
        for (final Object? item in list)
          if (ProxyNodeResult.fromJson(item) case final ProxyNodeResult exit)
            exit,
    ];
  }

  Future<void> _stopLanes() async {
    final MihomoCore? core = _laneCore;
    if (core == null) {
      return;
    }
    _laneCore = null;
    _retestChecker?.cancel();
    _laneNodes.clear();
    imageRouteService.setExits(const <ProxyNodeResult>[]);
    ehRequest.setProxyLanes(const <ProxyLane, double?>{});
    await core.stop();
  }

  bool get isBusy => phase != ProxySubscriptionPhase.idle;

  bool get hasSubscription => host != null;

  Future<void> load() async {
    if (isBusy || host != null) {
      return;
    }
    try {
      final String? url = await _vault.read(_urlKey);
      subscriptionUrl = url;
      host = url == null ? null : Uri.tryParse(url)?.host;
      await _loadExits();
    } on Object catch (e) {
      log.error('Read proxy subscription failed: ${e.runtimeType}');
      error = ProxySubscriptionError.storageFailed;
    }
    notifyListeners();
  }

  /// Saves the link only after its content has been downloaded, then tests the
  /// nodes and starts using the best ones.
  Future<void> importAndCheck(String input) async {
    final String trimmed = input.trim();
    if ((trimmed.isEmpty || trimmed == subscriptionUrl?.trim()) &&
        hasSubscription) {
      await check();
      return;
    }
    await importFrom(trimmed);
    if (error != null || _cancelled || !hasSubscription) {
      return;
    }
    await check();
    if (error == null && !_cancelled && exits.isNotEmpty) {
      await setConcurrency(
        networkSetting.routeConcurrency.value > 1
            ? networkSetting.routeConcurrency.value
            : maxLanes,
      );
    }
  }

  Future<void> importFrom(String input) => _run(() async {
    final Uri? uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const _Failure(ProxySubscriptionError.invalidUrl);
    }
    _enter(ProxySubscriptionPhase.importing);
    final String content = await _fetch(uri);
    _throwIfCancelled();
    await _stopLanes();
    await _save(uri, content);
    // The nodes of another subscription mean nothing here.
    await _vault.delete(_exitNodesKey);
    nodes = const <ProxyNode>[];
    results = const <ProxyNodeResult>[];
    exits = const <ProxyNodeResult>[];
    testedAt = null;
    nodeCount = 0;
  });

  Future<void> remove() => _run(() async {
    await _stopLanes();
    try {
      await _vault.delete(_exitNodesKey);
      await _vault.delete(_urlKey);
      await _vault.delete(_contentKey);
    } on Object {
      throw const _Failure(ProxySubscriptionError.storageFailed);
    }
    host = null;
    subscriptionUrl = null;
    nodeCount = 0;
    nodes = const <ProxyNode>[];
    results = const <ProxyNodeResult>[];
    exits = const <ProxyNodeResult>[];
    testedAt = null;
  });

  /// Refreshes the subscription, then tests every node.
  Future<void> check() => _run(() async {
    // Both need the only core. Downloads continue on the other routes.
    await _stopLanes();
    try {
      await _check();
    } finally {
      if (_wantsLanes && !_shutDown) {
        final bool cancelled = _cancelled;
        _cancelled = false;
        try {
          await _startLanes();
        } on Object catch (e) {
          log.warning('Restart proxy lanes failed: ${e.runtimeType}');
        }
        _cancelled = cancelled;
      }
    }
  });

  Future<void> _check() async {
    final Uri? uri = Uri.tryParse(await _vault.read(_urlKey) ?? '');
    final String? saved = await _vault.read(_contentKey);
    if (uri == null || uri.host.isEmpty || saved == null) {
      throw const _Failure(ProxySubscriptionError.invalidUrl);
    }
    final List<ProxyNode> prevNodes = nodes;
    final List<ProxyNodeResult> prevResults = results;
    final int prevNodeCount = nodeCount;
    String content = saved;
    nodes = const <ProxyNode>[];
    results = const <ProxyNodeResult>[];
    nodeCount = 0;

    bool restored = false;
    void restorePrevious() {
      if (!restored && exits.isNotEmpty) {
        restored = true;
        nodes = prevNodes;
        results = prevResults;
        nodeCount = prevNodeCount;
      }
    }

    _enter(ProxySubscriptionPhase.importing);
    try {
      final String fresh = await _fetch(uri);
      _throwIfCancelled();
      await _save(uri, fresh);
      content = fresh;
    } on _Failure catch (failure) {
      if (failure.error != ProxySubscriptionError.importFailed) {
        restorePrevious();
        rethrow;
      }
      // The saved nodes may still work while the provider is unreachable.
      log.warning('Proxy subscription refresh failed, using the saved copy');
    }
    try {
      _throwIfCancelled();

      coreProgress = 0;
      _enter(ProxySubscriptionPhase.downloadingCore);
      final File executable;
      try {
        executable = await _store.ensureInstalled(
          onProgress: (double value) {
            coreProgress = value;
            notifyListeners();
          },
        );
      } on Object catch (e) {
        _throwIfCancelled();
        log.error('Proxy core download failed: ${e.runtimeType}');
        throw const _Failure(ProxySubscriptionError.coreDownloadFailed);
      }
      _throwIfCancelled();

      _enter(ProxySubscriptionPhase.starting);
      final MihomoCore core = await MihomoCore.start(
        executable: executable,
        runtimeDirectory: _runtimeDirectory,
        subscription: content,
      );
      try {
        _throwIfCancelled();
        nodes = core.nodes;
        nodeCount = nodes.length;
        checkedCount = 0;
        _enter(ProxySubscriptionPhase.checking);
        final String targetSite =
            ehSetting.site.value == 'EX'
                ? 'https://exhentai.org'
                : 'https://e-hentai.org';
        final ProxyExitChecker checker = ProxyExitChecker(
          lanes: core.lanes,
          select: core.select,
          site: targetSite,
        );
        _checker = checker;
        await checker.run(core.nodes, (ProxyNodeResult result) {
          results = <ProxyNodeResult>[...results, result];
          checkedCount = results.length;
          notifyListeners();
        });
        _throwIfCancelled();
        if (!core.isRunning) {
          throw const _Failure(ProxySubscriptionError.coreStopped);
        }

        // Speed only matters for exits that can be used, one node each.
        final List<ProxyNodeResult> found = distinctExits(results);
        final List<ProxyNodeResult> measured = <ProxyNodeResult>[];
        nodeCount = min(found.length, _maxTestedExits);
        measuredCount = 0;
        _enter(ProxySubscriptionPhase.measuring);
        final ProxyExitChecker speed = ProxyExitChecker(
          // Few at a time: they share this device's bandwidth.
          lanes: core.lanes.take(_testLanes).toList(),
          select: core.select,
          site: targetSite,
          measureSpeed: true,
        );
        _checker = speed;
        await speed.run(
          <ProxyNode>[
            for (final ProxyNodeResult exit in found.take(_maxTestedExits))
              exit.node,
          ],
          (ProxyNodeResult result) {
            measured.add(result);
            results = <ProxyNodeResult>[
              for (final ProxyNodeResult old in results)
                old.node.name == result.node.name ? result : old,
            ];
            measuredCount = measured.length;
            notifyListeners();
          },
        );
        if (_cancelled || !core.isRunning) {
          // A dead core makes every node look unreachable: trust only successes.
          final List<ProxyNodeResult> partial = partialExits(
            found: found,
            measured: <ProxyNodeResult>[
              for (final ProxyNodeResult result in measured)
                if (core.isRunning || result.reachesSite) result,
            ],
          );
          if (partial.isEmpty && exits.isNotEmpty) {
            restorePrevious();
          } else {
            exits = partial;
            // Without a time the next periodic test measures all of them.
            testedAt = null;
            await _saveExits();
          }
          log.info(
            'Proxy speed test ended early: ${measured.length}/$nodeCount measured, '
            'kept ${exits.length} exits',
          );
        }
        _throwIfCancelled();
        if (!core.isRunning) {
          throw const _Failure(ProxySubscriptionError.coreStopped);
        }
        final List<ProxyNodeResult> nextExits = distinctExits(measured);
        if (nextExits.isEmpty && exits.isNotEmpty) {
          log.warning('Proxy check reached no exit, keeping previous exits');
          restorePrevious();
        } else {
          exits = nextExits;
          testedAt = DateTime.now();
          log.info(
            'Proxy check finished: ${results.length} nodes, ${exits.length} exits',
          );
          await _saveExits();
        }
      } finally {
        _checker = null;
        await core.stop();
      }
    } on Object {
      restorePrevious();
      rethrow;
    }
  }

  void cancel() {
    if (!isBusy) {
      return;
    }
    _cancelled = true;
    _importClient?.close(force: true);
    _store.cancel();
    _checker?.cancel();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (isBusy) {
      return;
    }
    _cancelled = false;
    error = null;
    _enter(ProxySubscriptionPhase.starting);
    try {
      await action();
    } on _Cancelled {
      // Finished results stay visible.
      log.info('Proxy task cancelled: $_progressSummary');
    } on _Failure catch (failure) {
      log.warning(
        'Proxy task failed: ${failure.error.name}, $_progressSummary',
      );
      error = failure.error;
    } on ProxyCoreException catch (failure) {
      log.warning(
        'Proxy core failed: ${failure.failure.name}, $_progressSummary',
      );
      if (!_cancelled) {
        error =
            failure.failure == ProxyCoreFailure.noNodes
                ? ProxySubscriptionError.noNodes
                : ProxySubscriptionError.coreStartFailed;
      }
    } on Object catch (e) {
      // Only the type: messages may contain the subscription link.
      log.error('Proxy subscription task failed: ${e.runtimeType}');
      error = ProxySubscriptionError.storageFailed;
    } finally {
      _enter(ProxySubscriptionPhase.idle);
    }
  }

  String get _progressSummary =>
      'phase=${phase.name}, checked=$checkedCount, measured=$measuredCount, '
      'total=$nodeCount';

  void _enter(ProxySubscriptionPhase next) {
    phase = next;
    notifyListeners();
  }

  void _throwIfCancelled() {
    if (_cancelled) {
      throw const _Cancelled();
    }
  }

  Future<void> _save(Uri uri, String content) async {
    try {
      await _vault.write(_urlKey, uri.toString());
      await _vault.write(_contentKey, content);
    } on Object {
      throw const _Failure(ProxySubscriptionError.storageFailed);
    }
    subscriptionUrl = uri.toString();
    host = uri.host;
  }

  /// Uses the app's current network route.
  Future<String> _fetch(Uri uri) async {
    final HttpClient client =
        HttpClient()
          ..connectionTimeout = const Duration(seconds: 15)
          ..userAgent = _userAgent;
    _importClient = client;
    Future<String> load() async {
      final HttpClientRequest request = await client.getUrl(uri);
      final HttpClientResponse response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw const _Failure(ProxySubscriptionError.importFailed);
      }
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in response) {
        bytes.add(chunk);
        if (bytes.length > _maxSubscriptionBytes) {
          throw const _Failure(ProxySubscriptionError.importFailed);
        }
      }
      final String text = utf8.decode(bytes.takeBytes());
      if (text.trim().isEmpty) {
        throw const _Failure(ProxySubscriptionError.importFailed);
      }
      return text;
    }

    try {
      return await load().timeout(const Duration(seconds: 30));
    } on Object {
      _throwIfCancelled();
      throw const _Failure(ProxySubscriptionError.importFailed);
    } finally {
      _importClient = null;
      client.close(force: true);
    }
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

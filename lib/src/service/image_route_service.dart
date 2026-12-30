import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../network/adaptive_concurrency.dart';
import '../network/eh_request.dart';
import '../network/network_route.dart';
import '../network/physical_network.dart';
import '../setting/download_setting.dart';
import '../setting/eh_setting.dart';
import '../setting/network_setting.dart';
import 'jh_service.dart';
import 'log.dart';
import 'path_service.dart';
import 'proxy_core/mihomo_core.dart' show ProxyLane, ProxyNode;
import 'proxy_core/proxy_exit_checker.dart';

final ImageRouteService imageRouteService = ImageRouteService();

/// The routes that images should take. The others only step in when these fail.
class ImageRoutePlan {
  const ImageRoutePlan({
    this.local = const <NetworkRoute>{},
    this.exits = const <ProxyNodeResult>[],
  });

  final Set<NetworkRoute> local;
  final List<ProxyNodeResult> exits;

  int get length => local.length + exits.length;
}

/// Ranks this device's own routes together with the subscription's exits and
/// keeps the [count] fastest that work. Two of them never share an address, so
/// one whose address is unknown or was not tested yet is only used alone, when
/// there is nothing better.
ImageRoutePlan planImageRoutes({
  required Map<NetworkRoute, ProxyNodeResult?> local,
  required List<ProxyNodeResult> exits,
  required int count,
}) {
  final List<(NetworkRoute?, ProxyNodeResult)> ranked =
      <(NetworkRoute?, ProxyNodeResult)>[
        for (final MapEntry<NetworkRoute, ProxyNodeResult?> entry
            in local.entries)
          if (entry.value case final ProxyNodeResult result
              when result.reachesSite)
            (entry.key, result),
        for (final ProxyNodeResult exit in exits) (null, exit),
      ]..sort((a, b) => compareExits(a.$2, b.$2));

  final Set<String> seen = <String>{};
  final Set<NetworkRoute> chosenLocal = <NetworkRoute>{};
  final List<ProxyNodeResult> chosenExits = <ProxyNodeResult>[];
  for (final (NetworkRoute? route, ProxyNodeResult result) in ranked) {
    if (chosenLocal.length + chosenExits.length >= count) {
      break;
    }
    final String? ip = result.exitIp;
    if (ip == null || !seen.add(exitKey(ip))) {
      continue;
    }
    if (route == null) {
      chosenExits.add(result);
    } else {
      chosenLocal.add(route);
    }
  }
  if (chosenLocal.isEmpty && chosenExits.isEmpty) {
    final NetworkRoute? fallback =
        ranked
            .map(((NetworkRoute?, ProxyNodeResult) entry) => entry.$1)
            .nonNulls
            .firstOrNull ??
        local.entries
            .where((entry) => entry.value == null)
            .firstOrNull
            ?.key;
    if (fallback != null) {
      chosenLocal.add(fallback);
    }
  }
  return ImageRoutePlan(local: chosenLocal, exits: chosenExits);
}

/// Tests the device's own routes before images use them, and decides which of
/// all routes are worth using at the chosen concurrency.
class ImageRouteService extends ChangeNotifier
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  static const Duration retestInterval = Duration(hours: 2);
  static const Duration demoteCooldown = Duration(minutes: 5);
  static const Duration banCooldown = Duration(hours: 2);
  static const Duration slowImageThreshold = Duration(milliseconds: 3500);
  static const Duration severeStallThreshold = Duration(seconds: 10);

  Map<NetworkRoute, ProxyNodeResult> results =
      const <NetworkRoute, ProxyNodeResult>{};
  DateTime? testedAt;
  bool isMeasuring = false;
  ImageRoutePlan plan = const ImageRoutePlan();

  List<ProxyNodeResult> _exits = const <ProxyNodeResult>[];
  final Map<String, DateTime> _demotedExits = <String, DateTime>{};
  final Map<String, int> _slowOrFailStreak = <String, int>{};
  ProxyExitChecker? _checker;
  Timer? _pending;
  int _run = 0;
  (int, int)? _concurrencyFor;
  String? _lastPlanLog;
  String? _lastFingerprint;

  List<NetworkRoute> get localRoutes => ehRequest.localImageRoutes;

  /// With a single route there is nothing to choose. Nothing is tested on its
  /// own before the user asks for more than one.
  bool get _hasChoice =>
      networkSetting.routeConcurrency.value > 1 &&
      (_exits.isNotEmpty || localRoutes.length > 1);

  bool isDirect(NetworkRoute route) =>
      route == NetworkRoute.direct || localRoutes.length == 1;

  bool isActive(NetworkRoute route) =>
      _hasChoice && plan.local.contains(route);

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies
        ..addAll(<JHLifeCircleBean>[
          networkSetting,
          downloadSetting,
          ehRequest,
        ]);

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    everAll([
      networkSetting.enableDomainFronting,
      networkSetting.proxyType,
      networkSetting.proxyAddress,
      networkSetting.proxyUsername,
      networkSetting.proxyPassword,
      ehSetting.site,
    ], (_) => _onConfigMaybeChanged());
    ever(downloadSetting.downloadTaskConcurrency, (_) => update());
    ehRequest.networkRouteGeneration.addListener(() {
      _onConfigMaybeChanged();
      unawaited(_checkNetwork());
    });
    if (networkSetting.routeConcurrency.value > 1) {
      await PhysicalNetwork.refresh();
    }
    _lastFingerprint = _localConfigFingerprint;
    await _loadLocalResults();
    update();
    // Checked often, so that a device waking from sleep catches up soon.
    Timer.periodic(const Duration(minutes: 5), (_) => _checkNetwork());
    _measureIfDue();
  }

  /// Exits of the proxy core that could be used, the best first.
  void setExits(List<ProxyNodeResult> exits) {
    _exits = exits;
    refresh();
  }

  /// Whether [nodeName] is temporarily demoted due to repeated failures or slow
  /// image fetches.
  bool isDemoted(String nodeName, {DateTime? now}) {
    final DateTime? until = _demotedExits[nodeName];
    if (until == null) {
      return false;
    }
    if (!until.isAfter(now ?? DateTime.now())) {
      _demotedExits.remove(nodeName);
      return false;
    }
    return true;
  }

  /// Records a real image request outcome on a proxy exit node and hot-swaps
  /// it out of the active plan if it is failing or consistently slow.
  void recordLaneOutcome(
    String nodeName, {
    required bool ok,
    required Duration elapsed,
    DateTime? now,
    bool replan = true,
  }) {
    final DateTime current = now ?? DateTime.now();
    _demotedExits.removeWhere((_, DateTime until) => !until.isAfter(current));
    if (ok && elapsed < slowImageThreshold) {
      _slowOrFailStreak.remove(nodeName);
      return;
    }
    final int streak = (_slowOrFailStreak[nodeName] ?? 0) + 1;
    _slowOrFailStreak[nodeName] = streak;

    final bool shouldDemote =
        (!ok && elapsed >= severeStallThreshold) ||
        (!ok && streak >= 2) ||
        (elapsed >= slowImageThreshold && streak >= 3);
    if (!shouldDemote || isDemoted(nodeName, now: current)) {
      return;
    }
    _demotedExits[nodeName] = current.add(demoteCooldown);
    _slowOrFailStreak.remove(nodeName);
    log.warning(
      '[Route] demoting slow/unstable exit $nodeName '
      '(ok=$ok, elapsed=${elapsed.inMilliseconds}ms, streak=$streak) '
      'for ${demoteCooldown.inMinutes}m',
    );
    if (replan) {
      update();
    }
  }

  /// Immediately demotes [nodeName] after an E-Hentai IP-ban response so it is
  /// removed from the active proxy lane plan and replaced by a healthy exit.
  bool reportExitBanned(
    String nodeName, {
    DateTime? now,
    Duration? cooldown,
    bool replan = true,
  }) {
    final DateTime current = now ?? DateTime.now();
    _demotedExits.removeWhere((_, DateTime until) => !until.isAfter(current));
    final bool wasDemoted = isDemoted(nodeName, now: current);
    final Duration effectiveCooldown = cooldown ?? banCooldown;
    _demotedExits[nodeName] = current.add(effectiveCooldown);
    _slowOrFailStreak.remove(nodeName);
    log.warning(
      '[Route] banning exit $nodeName for ${effectiveCooldown.inMinutes}m '
      'after E-Hentai IP ban',
    );
    if (replan) {
      update();
    }
    return !wasDemoted;
  }

  void refresh() {
    update();
    unawaited(_checkNetwork());
  }

  /// A VPN can come and go without any setting of the system changing.
  Future<void> _checkNetwork() async {
    if (networkSetting.routeConcurrency.value > 1) {
      await PhysicalNetwork.refresh();
      _onConfigMaybeChanged();
    }
    _measureIfDue();
  }

  /// Chooses again from what is already known.
  void update() {
    final List<NetworkRoute> routes = localRoutes;
    final DateTime now = DateTime.now();
    final List<ProxyNodeResult> healthyExits = <ProxyNodeResult>[
      for (final ProxyNodeResult exit in _exits)
        if (!isDemoted(exit.node.name, now: now)) exit,
    ];
    final List<ProxyNodeResult> candidateExits =
        healthyExits.isNotEmpty ? healthyExits : _exits;
    plan =
        _hasChoice
            ? planImageRoutes(
              local: <NetworkRoute, ProxyNodeResult?>{
                for (final NetworkRoute route in routes) route: results[route],
              },
              exits: candidateExits,
              count: networkSetting.routeConcurrency.value,
            )
            : ImageRoutePlan(
              local: <NetworkRoute>{NetworkRoute.configured},
            );
    ehRequest.setLocalRoutes(
      reserves: routes.toSet().difference(plan.local),
      unreachable: <NetworkRoute>{
        for (final NetworkRoute route in routes)
          if (results[route]?.reachesSite == false) route,
      },
      speeds: <NetworkRoute, double>{
        for (final NetworkRoute route in routes)
          if (results[route]?.bytesPerSecond case final double speed)
            route: speed,
      },
    );
    // The download setting stays the ceiling, but every route gets an image.
    final int maximum = max(
      downloadSetting.downloadTaskConcurrency.value,
      plan.length,
    );
    if (plan.length < 2) {
      _concurrencyFor = null;
      if (downloadConcurrency.limit != null) {
        downloadConcurrency.stop();
      }
    } else if (_concurrencyFor != (plan.length, maximum)) {
      _concurrencyFor = (plan.length, maximum);
      // Goes down by itself when images start failing.
      downloadConcurrency.start(maximum: maximum, initial: maximum);
    }
    final String planSummary =
        'local=[${plan.local.map((NetworkRoute r) => r.id).join(', ')}], '
        'exits=[${plan.exits.map((ProxyNodeResult e) => e.node.name).join(', ')}], '
        'total=${plan.length}, '
        'routeConcurrency=${networkSetting.routeConcurrency.value}, '
        'downloadMax=$maximum, '
        'adaptiveLimit=${downloadConcurrency.limit}';
    if (_lastPlanLog != planSummary) {
      _lastPlanLog = planSummary;
      log.info('[Route] plan: $planSummary');
    }
    notifyListeners();
  }

  void _measureIfDue() {
    final DateTime? last = testedAt;
    if (!isMeasuring &&
        _hasChoice &&
        (last == null || DateTime.now().difference(last) >= retestInterval)) {
      unawaited(measure());
    }
  }

  String get _localConfigFingerprint {
    final sys = ehRequest.systemProxyMonitor.settings;
    return jsonEncode(<String, Object?>{
      // Raised when results of an older version mean something else.
      'version': 2,
      'site': ehSetting.site.value,
      'fronting': networkSetting.enableDomainFronting.value,
      'proxyType': networkSetting.proxyType.value.name,
      'proxyAddress': networkSetting.proxyAddress.value,
      'proxyUsername': networkSetting.proxyUsername.value,
      'proxyPassword': networkSetting.proxyPassword.value,
      'vpn': PhysicalNetwork.isVpnActive,
      'sysHttp': sys?.http,
      'sysHttps': sys?.https,
      'sysSocks': sys?.socks,
      'sysAuto': sys?.usesAutoConfiguration,
    });
  }

  void _onConfigMaybeChanged() {
    final String current = _localConfigFingerprint;
    if (current == _lastFingerprint) {
      return;
    }
    _lastFingerprint = current;
    _invalidate();
  }

  File get _localResultsFile => File(
    p.join(
      pathService.jhLanSecretDir.parent.path,
      'proxy-core',
      'local-routes.json',
    ),
  );

  Future<void> _loadLocalResults() async {
    try {
      final File file = _localResultsFile;
      if (!await file.exists()) {
        return;
      }
      final Object? saved = jsonDecode(await file.readAsString());
      if (saved is! Map || saved['fingerprint'] != _localConfigFingerprint) {
        return;
      }
      final Object? time = saved['testedAt'];
      final Object? items = saved['results'];
      if (items is! Map) {
        return;
      }
      final Map<NetworkRoute, ProxyNodeResult> loaded =
          <NetworkRoute, ProxyNodeResult>{};
      for (final NetworkRoute route in localRoutes) {
        final ProxyNodeResult? result = ProxyNodeResult.fromJson(
          items[route.id],
        );
        if (result != null) {
          loaded[route] = result;
        }
      }
      if (loaded.isNotEmpty) {
        results = loaded;
        testedAt =
            time is int ? DateTime.fromMillisecondsSinceEpoch(time) : null;
      }
    } on Object catch (e) {
      log.warning('Load local route results failed: ${e.runtimeType}');
    }
  }

  Future<void> _saveLocalResults() async {
    try {
      final File file = _localResultsFile;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'fingerprint': _localConfigFingerprint,
          'testedAt': testedAt?.millisecondsSinceEpoch,
          'results': <String, Object?>{
            for (final MapEntry<NetworkRoute, ProxyNodeResult> entry
                in results.entries)
              entry.key.id: entry.value.toJson(),
          },
        }),
      );
    } on Object catch (e) {
      log.warning('Save local route results failed: ${e.runtimeType}');
    }
  }

  /// The network changed: old results say nothing about it.
  void _invalidate() {
    _run++;
    _checker?.cancel();
    _pending?.cancel();
    isMeasuring = false;
    results = const <NetworkRoute, ProxyNodeResult>{};
    testedAt = null;
    update();
  }

  Future<void> measure() async {
    final int run = ++_run;
    final Stopwatch watch = Stopwatch()..start();
    _checker?.cancel();
    isMeasuring = true;
    notifyListeners();
    try {
      final Map<NetworkRoute, ProxyNodeResult> measured =
          <NetworkRoute, ProxyNodeResult>{};
      // One after the other: they share this device's bandwidth.
      for (final NetworkRoute route in localRoutes) {
        final ProxyNodeResult result = await _probe(route, run);
        if (run != _run) {
          return;
        }
        measured[route] = result;
      }
      if (measured.values.any((ProxyNodeResult r) => r.reachesSite)) {
        results = measured;
        testedAt = DateTime.now();
        unawaited(_saveLocalResults());
        final Set<String> seenExitKeys = <String>{};
        final String summary = measured.entries
            .map((MapEntry<NetworkRoute, ProxyNodeResult> e) {
              final ProxyNodeResult r = e.value;
              final String latency =
                  r.latency == null ? '-' : '${r.latency!.inMilliseconds}ms';
              final String speed =
                  r.bytesPerSecond == null
                      ? '-'
                      : '${(r.bytesPerSecond! / 1024 / 1024).toStringAsFixed(2)}MB/s';
              final String ip = r.exitIp ?? '-';
              final bool sameExit =
                  r.exitIp != null && !seenExitKeys.add(exitKey(r.exitIp!));
              return '${e.key.id}=${r.status.name}(latency=$latency, speed=$speed, exit=$ip${sameExit ? ', sameExit=true' : ''})';
            })
            .join(', ');
        log.info(
          'Route test finished in ${watch.elapsedMilliseconds}ms: $summary',
        );
      } else {
        // Most likely offline: keep what worked and try again soon.
        log.warning('Route test reached the site on no route');
      }
    } on Object catch (e) {
      log.warning('Route test failed: ${e.runtimeType}');
    } finally {
      if (run == _run) {
        isMeasuring = false;
        update();
      }
    }
  }

  /// Like real requests: fronted first where that applies, then normally.
  Future<ProxyNodeResult> _probe(NetworkRoute route, int run) async {
    final String targetSite =
        ehSetting.site.value == 'EX'
            ? 'https://exhentai.org'
            : 'https://e-hentai.org';
    final bool fronted =
        route == NetworkRoute.direct ||
        networkSetting.enableDomainFronting.value;
    if (route == NetworkRoute.direct) {
      await PhysicalNetwork.refresh();
    }
    late ProxyNodeResult result;
    for (final int? address in <int?>[if (fronted) ...<int>[0, 1], null]) {
      final ProxyExitChecker checker = ProxyExitChecker(
        lanes: const <ProxyLane>[],
        select: (_, _) async {},
        site: targetSite,
        measureSpeed: true,
        checkExHentai: false,
        timeout: const Duration(seconds: 10),
        addresses: <String, String>{
          if (address != null)
            for (final MapEntry<String, List<String>> entry
                in NetworkSetting.host2IPs.entries)
              entry.key: entry.value[address],
        },
      );
      _checker = checker;
      final HttpClient client = ehRequest.createRouteClient(route);
      result = await checker.probe(
        ProxyNode(name: route.id, type: 'local'),
        client,
      );
      if (run != _run || result.status != ProxyNodeStatus.unreachable) {
        break;
      }
    }
    return result;
  }
}

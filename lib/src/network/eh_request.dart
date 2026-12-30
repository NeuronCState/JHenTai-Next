import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:extended_image_library/extended_image_library.dart' show ExtendedNetworkImageProvider, ImageRoute;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_rx/src/rx_workers/rx_workers.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:intl/intl.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_ip_provider.dart';
import 'package:jhentai/src/network/eh_timeout_translator.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart' show ProxyLane;
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/proxy_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:path/path.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewCookieManager;
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import 'eh_cache_manager.dart';
import 'eh_cookie_manager.dart';
import 'fronted_certificate_verifier.dart';
import 'fronted_ip_resolver.dart';
import 'gallery_network_health.dart';
import 'network_route.dart';
import 'route_race.dart';
import 'physical_network.dart';
import 'system_proxy_monitor.dart';

EHRequest ehRequest = EHRequest();

class EHRequest with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  late final Dio _dio;
  late final EHCookieManager _cookieManager;
  late final EHCacheManager _cacheManager;
  late final EHIpProvider _ehIpProvider;
  late final FrontedIpAutoUpdater _frontedIpUpdater;
  late final SystemProxyMonitor systemProxyMonitor;
  final ValueNotifier<int> networkRouteGeneration = ValueNotifier<int>(0);
  Timer? _routePoll;
  final _pendingGalleryPages = <({Uri uri, String? cookies, int route}), Future<Response>>{};
  final Map<String, String> _archiveUrlAccountIds = <String, String>{};

  /// Domain-fronted connections go to these addresses without a host name.
  final FrontedCertificateVerifier _certificateVerifier =
      FrontedCertificateVerifier(<String, Set<String>>{
    for (final String ip in networkSetting.allIPs)
      ip: <String>{
        for (final entry in NetworkSetting.host2IPs.entries)
          if (entry.value.contains(ip)) entry.key,
      },
  });

  late final NetworkRouteSelector _routeSelector =
      NetworkRouteSelector(routesFor: _routesFor, isReserve: (NetworkRoute route) => _reserveRoutes.contains(route));
  Set<NetworkRoute> _reserveRoutes = const <NetworkRoute>{};
  Set<NetworkRoute> _unreachableRoutes = const <NetworkRoute>{};
  Map<NetworkRoute, double> _localSpeeds = const <NetworkRoute, double>{};
  final Map<NetworkRoute, HttpClient> _imageClients = <NetworkRoute, HttpClient>{};

  /// Exits of the built-in proxy core. They only carry images, which need no
  /// account; site pages keep to one address.
  List<ProxyLane> _proxyLanes = const <ProxyLane>[];
  int _proxyLaneGeneration = 0;
  final Map<String, DateTime> _frontingPausedUntil = <String, DateTime>{};

  /// The values are measured speeds in bytes per second, if known.
  void setProxyLanes(Map<ProxyLane, double?> lanes) {
    _proxyLanes = List<ProxyLane>.unmodifiable(lanes.keys);
    _proxyLaneGeneration++;
    _resetRoutes();
    lanes.forEach((ProxyLane lane, double? speed) {
      if (speed != null) {
        _routeSelector.seed(NetworkRoute.lane(lane.index), speed);
      }
    });
    _localSpeeds.forEach(_routeSelector.seed);
  }

  /// This device's own routes: the configured one and, next to a proxy, the
  /// direct one.
  List<NetworkRoute> get localImageRoutes => <NetworkRoute>[
        NetworkRoute.configured,
        if (_hasSecondRoute(Uri.parse('https://hath.network/'))) NetworkRoute.direct,
      ];

  /// What a test found out about [localImageRoutes].
  void setLocalRoutes({
    required Set<NetworkRoute> reserves,
    required Set<NetworkRoute> unreachable,
    required Map<NetworkRoute, double> speeds,
  }) {
    _reserveRoutes = reserves;
    _unreachableRoutes = unreachable;
    speeds.forEach((NetworkRoute route, double speed) {
      if (_localSpeeds[route] != speed) {
        _routeSelector.seed(route, speed);
      }
    });
    _localSpeeds = speeds;
  }

  EHRequest();

  @visibleForTesting
  EHRequest.withDio(Dio dio) : _dio = dio;

  List<Cookie> get cookies => List.unmodifiable(_cookieManager.cookies);

  /// Builds the cache [Options] for a request, optionally tagging it as
  /// already probed against the cache by the caller so [EHCacheManager] skips
  /// the redundant SQLite lookup (see its `alreadyProbed` extra key).
  Options _cacheOptions(CacheOptions cacheOptions, {bool alreadyProbed = false}) {
    final Options options = cacheOptions.toOptions();
    if (alreadyProbed) {
      (options.extra ??= <String, dynamic>{})['alreadyProbed'] = true;
    }
    return options;
  }

  static String _sanitizeLogUri(Uri uri) {
    final bool redactHistory =
        !kDebugMode && !advancedSetting.enableVerboseLogging.value;
    String sanitizedPath = uri.path;
    if (redactHistory) {
      if (sanitizedPath.startsWith('/g/')) {
        sanitizedPath = '/g/***';
      } else if (sanitizedPath.startsWith('/s/')) {
        sanitizedPath = '/s/***';
      }
    }
    if (!uri.hasQuery) {
      return uri.replace(path: sanitizedPath).toString();
    }
    final Map<String, List<String>> masked = <String, List<String>>{};
    uri.queryParametersAll.forEach((String k, List<String> values) {
      final String lower = k.toLowerCase();
      final bool isSecret =
          lower.contains('key') ||
          lower.contains('token') ||
          lower.contains('pass') ||
          lower.contains('auth') ||
          lower.contains('cookie') ||
          lower.contains('secret') ||
          lower.contains('sig') ||
          lower.contains('session') ||
          lower == 'sk' ||
          lower == 'igneous' ||
          lower.startsWith('ipb_') ||
          lower == 'showkey';
      final bool isHistory =
          redactHistory &&
          (lower == 'f_search' ||
              lower == 'f_shash' ||
              lower == 'prev' ||
              lower == 'next' ||
              lower == 'sn');
      if (isSecret || isHistory) {
        masked[k] = const <String>['***'];
      } else {
        masked[k] = values;
      }
    });
    return uri.replace(path: sanitizedPath, queryParameters: masked).toString();
  }

  static const String domainFrontingExtraKey = 'JHDF';

  /// The [NetworkRoute] a request takes; absent means the configured one.
  static const String networkRouteExtraKey = 'jhRoute';

  /// Optional [AccountCookieContext] for per-slot cookie isolation.
  static const String accountSlotExtraKey = EHCookieManager.accountSlotExtraKey;

  /// Marks a domain-fronted request that has already been retried once, so the
  /// error interceptor never retries more than once.
  static const String domainFrontingRetryExtraKey = 'jhRetried';

  /// Longest silence on one route before the other one takes over.
  static const Duration _routeStallTimeout = Duration(seconds: 15);

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([networkSetting, ehSetting]);

  @override
  Future<void> doInitBean() async {
    _dio = Dio(BaseOptions(
      connectTimeout: Duration(milliseconds: networkSetting.connectTimeout.value),
      receiveTimeout: Duration(milliseconds: networkSetting.receiveTimeout.value),
    ));

    systemProxyMonitor = SystemProxyMonitor(onRouteChanged: _rotateNetworkClients);
    _initProxy();
    _dio.httpClientAdapter = _GalleryHttpAdapter(createRouteClient);
    await systemProxyMonitor.refresh();
    _startRoutePolling();
    AppLifecycleListener(
      onHide: () => _routePoll?.cancel(),
      onPause: () => _routePoll?.cancel(),
      onResume: () {
        unawaited(systemProxyMonitor.refresh(reconnect: true));
        _startRoutePolling();
      },
    );
    ever(networkSetting.proxyRevision, (_) {
      _rotateNetworkClients();
      if (networkSetting.proxyType.value == JProxyType.system) {
        unawaited(systemProxyMonitor.refresh());
      }
    });

    await _initCookieManager();

    _initCacheManager();

    _initDomainFronting();
    _initCertificateForAndroidWithOldVersion();

    _ehIpProvider = RoundRobinIpProvider(NetworkSetting.host2IPs);
    _frontedIpUpdater = FrontedIpAutoUpdater(
      onHostIpsUpdated: _applyFrontedHostIps,
      readPersisted: () => localConfigService.read(
        configKey: ConfigEnum.networkSetting,
        subConfigKey: 'frontedIpOverrides',
      ),
      writePersisted: (String json) => localConfigService.write(
        configKey: ConfigEnum.networkSetting,
        subConfigKey: 'frontedIpOverrides',
        value: json,
      ),
    );
    await _frontedIpUpdater.loadPersisted();

    _initTimeOutTranslator();

    ever(ehSetting.site, (_) {
      _cookieManager.removeCookies(['sp']);
    });
    ever(networkSetting.connectTimeout, (_) {
      setConnectTimeout(networkSetting.connectTimeout.value);
    });
    ever(networkSetting.receiveTimeout, (_) {
      setReceiveTimeout(networkSetting.receiveTimeout.value);
    });
  }

  @override
  Future<void> doAfterBeanReady() async {}

  void _initProxy() {
    ExtendedNetworkImageProvider.onNetworkSample = galleryNetworkHealth.recordImage;
    SocksProxy.initProxy(
      onCreate: (client) => client.badCertificateCallback =
          (X509Certificate certificate, String host, __) => _acceptsCertificate(certificate, host),
      findProxy: findProxySettingFunc(() => systemProxyMonitor.settings),
    );
    ExtendedNetworkImageProvider.routeSelector = _selectImageRoute;
  }

  bool _acceptsCertificate(X509Certificate certificate, String host) {
    final bool accepted = _certificateVerifier.accepts(certificate.der, host);
    if (!accepted) {
      log.warning('Refused certificate of $host, issuer: ${certificate.issuer}');
    }
    return accepted;
  }

  /// Without a proxy the configured route is already the direct one.
  bool _hasSecondRoute(Uri uri) {
    // A VPN takes the configured route even without any proxy.
    if (PhysicalNetwork.isVpnActive && !shouldBypassProxy(uri)) {
      return true;
    }
    try {
      final ProxyConfig? proxy = currentProxyConfig(uri);
      return proxy != null && proxy.type != ProxyType.direct;
    } on SocketException {
      return false;
    }
  }

  List<NetworkRoute> _routesFor(Uri uri, bool split) {
    // It shows the device's own address, so only when the user asked for it.
    final bool hasDirect = networkSetting.routeConcurrency.value > 1 && _hasSecondRoute(uri);
    final bool isSiteHost = NetworkSetting.isSiteHost(uri.host);
    // Never through the exit of another account.
    if (isSiteHost) {
      if (accountPoolService.primarySiteRoutes case final List<NetworkRoute> own) {
        return own;
      }
    }
    // When the fastest proxy lane beat the local routes, pin site requests to
    // that single lane so the account keeps one stable, faster exit IP.
    final bool pinFastestLane =
        !split &&
        _proxyLanes.isNotEmpty &&
        _reserveRoutes.contains(NetworkRoute.configured);
    // Site pages keep to the first route, so a dead one must not be first.
    final bool directFirst = hasDirect &&
        _unreachableRoutes.contains(NetworkRoute.configured) &&
        !_unreachableRoutes.contains(NetworkRoute.direct);
    return <NetworkRoute>[
      if (pinFastestLane) NetworkRoute.lane(_proxyLanes.first.index),
      if (directFirst) NetworkRoute.direct,
      NetworkRoute.configured,
      if (hasDirect && !directFirst) NetworkRoute.direct,
      if (split && !isSiteHost)
        for (final ProxyLane lane in _proxyLanes) NetworkRoute.lane(lane.index)
      else if (!pinFastestLane && !hasDirect && _proxyLanes.isNotEmpty)
        // Always the same exit, for when the site cannot be reached otherwise.
        NetworkRoute.lane(_proxyLanes.first.index),
    ];
  }

  HttpClient createRouteClient(NetworkRoute route) {
    for (final ProxyLane lane in _proxyLanes) {
      if (route == NetworkRoute.lane(lane.index)) {
        return lane.createClient();
      }
    }
    if (route != NetworkRoute.direct && route != NetworkRoute.configured) {
      // Going on would show the address of another account.
      throw SocketException('Route ${route.id} is gone');
    }
    return route == NetworkRoute.direct
        ? PhysicalNetwork.createClient(
            onBadCertificate: (X509Certificate certificate, String host, _) => _acceptsCertificate(certificate, host),
          )
        : HttpClient();
  }

  ImageRoute? _selectImageRoute(Uri uri) {
    final List<NetworkRoute> routes = _routesFor(uri, true);
    if (routes.length == 1 && routes.single == NetworkRoute.configured) {
      return null;
    }
    final NetworkRoute route = _routeSelector.pick(uri, split: true);
    _routeSelector.begin(route);
    return ImageRoute(
      client: route == NetworkRoute.configured
          ? null
          : (_imageClients[route] ??= (createRouteClient(route)..autoUncompress = false)),
      onFinished: (bool? succeeded, int bytes, Duration elapsed) {
        _routeSelector.end(route);
        if (succeeded == true) {
          _routeSelector.succeeded(uri, route, bytes: bytes, elapsed: elapsed);
          log.debug(
            '[Route] image via ${route.id}: host=${uri.host}, ok=true, bytes=$bytes, elapsed=${elapsed.inMilliseconds}ms',
          );
        } else if (succeeded == false) {
          _routeSelector.failed(uri, route);
          log.warning(
            '[Route] image via ${route.id}: host=${uri.host}, ok=false, bytes=$bytes, elapsed=${elapsed.inMilliseconds}ms',
          );
        }
        if (succeeded != null && route.id.startsWith('lane-')) {
          final int? laneIndex = int.tryParse(route.id.substring(5));
          if (laneIndex != null) {
            onLaneOutcome?.call(
              laneIndex,
              ok: succeeded,
              elapsed: elapsed,
            );
          }
        }
      },
    );
  }

  /// Optional observer invoked after each image request on a proxy lane so
  /// slow or unstable exit nodes can be automatically rotated out.
  void Function(int laneIndex, {required bool ok, required Duration elapsed})?
  onLaneOutcome;

  /// Optional handler invoked when a site request on a proxy lane receives an
  /// E-Hentai IP-ban response. Returns true if the lane was rotated to a
  /// different exit node and the request can be retried.
  Future<bool> Function(int laneIndex, String reason)? onLaneBanned;

  void _startRoutePolling() {
    _routePoll?.cancel();
    final interval = Platform.isWindows || Platform.isLinux ? 8 : 3;
    _routePoll = Timer.periodic(Duration(seconds: interval), (_) {
      unawaited(systemProxyMonitor.refresh());
    });
  }

  void _rotateNetworkClients() {
    _resetRoutes();
    ExtendedNetworkImageProvider.resetSharedHttpClient();
    networkRouteGeneration.value++;
    galleryNetworkHealth.resetRoute();
  }

  /// Requests already under way finish on their old connections.
  void _resetRoutes() {
    final oldAdapter = _dio.httpClientAdapter;
    _dio.httpClientAdapter = _GalleryHttpAdapter(createRouteClient);
    oldAdapter.close();
    for (final HttpClient client in _imageClients.values) {
      client.close();
    }
    _imageClients.clear();
    _frontingPausedUntil.clear();
    _routeSelector.reset();
  }

  Future<void> _initCookieManager() async {
    _cookieManager = EHCookieManager(localConfigService);
    await _cookieManager.initCookies();
    _dio.interceptors.add(_cookieManager);
  }

  void _initCacheManager() {
    _cacheManager = EHCacheManager(
      options: CacheOptions(
        policy: CachePolicy.disable,
        expire: networkSetting.effectivePageCacheMaxAge,
        store: SqliteCacheStore(appDb: appDb),
      ),
    );
    _dio.interceptors.add(_cacheManager);
  }

  bool _isFrontingPaused(String host) => _frontingPausedUntil[host]?.isAfter(DateTime.now()) ?? false;

  void _applyFrontedHostIps(String host, List<String> ips) {
    _ehIpProvider.updateHostIps(host, ips);
    _certificateVerifier.registerHostIps(host, ips);
    cachedAllHostAndIPs.addAll(ips);
    _frontingPausedUntil.remove(host);
    log.info('[Fronting] updated IPs for $host: ${ips.join(', ')}');
  }

  /// Fronting is on by default, so a host whose built-in addresses or CA are
  /// out of date must stay reachable: it is contacted normally for a while,
  /// which reveals its name to the network but is still fully verified.
  Future<void> _retryWithoutFronting(DioException e, ErrorInterceptorHandler handler) async {
    final String host = e.requestOptions.extra[domainFrontingExtraKey]['host'];
    final String ip = e.requestOptions.extra[domainFrontingExtraKey]['ip'];
    _frontingPausedUntil[host] = DateTime.now().add(const Duration(minutes: 10));
    log.warning('Domain fronting failed, using the normal connection: $host');
    if (e.requestOptions.method.toUpperCase() != 'GET' || e.requestOptions.responseType == ResponseType.stream) {
      handler.next(e);
      return;
    }
    try {
      final Response response = await _dio.fetch(e.requestOptions.copyWith(
        path: e.requestOptions.path.replaceFirst(ip, host),
        headers: {...e.requestOptions.headers}..removeWhere((String key, _) => key.toLowerCase() == 'host'),
        extra: {...e.requestOptions.extra}..remove(domainFrontingExtraKey),
      ));
      handler.resolve(response);
    } catch (_) {
      // Not the fault of fronting, for example while offline.
      _frontingPausedUntil.remove(host);
      handler.next(e);
    }
  }

  void _initDomainFronting() {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        options.extra['_logStartMs'] = DateTime.now().millisecondsSinceEpoch;
        if (!options.extra.containsKey(networkRouteExtraKey) &&
            NetworkSetting.isSiteHost(options.uri.host)) {
          // For example posts, which do not choose a route themselves.
          final NetworkRoute? own = accountPoolService.primarySiteRoutes?.first;
          if (own != null) {
            options.extra[networkRouteExtraKey] = own;
          }
        }
        log.debug('[HTTP] -> ${options.method} ${_sanitizeLogUri(options.uri)}');
        handler.next(options);
      },
      onResponse: (Response<dynamic> response, ResponseInterceptorHandler handler) {
        final int? startMs = response.requestOptions.extra['_logStartMs'] as int?;
        final String elapsed = startMs == null
            ? ''
            : ' (${DateTime.now().millisecondsSinceEpoch - startMs}ms)';
        final int status = response.statusCode ?? 0;
        final String msg =
            '[HTTP] <- $status ${response.requestOptions.method} ${_sanitizeLogUri(response.requestOptions.uri)}$elapsed';
        if (status >= 400) {
          log.warning(msg);
        } else {
          log.debug(msg);
        }
        handler.next(response);
      },
      onError: (DioException e, ErrorInterceptorHandler handler) {
        final int? startMs = e.requestOptions.extra['_logStartMs'] as int?;
        final String elapsed = startMs == null
            ? ''
            : ' (${DateTime.now().millisecondsSinceEpoch - startMs}ms)';
        final int? status = e.response?.statusCode;
        final String msg =
            '[HTTP] !! ${status ?? e.type.name} ${e.requestOptions.method} ${_sanitizeLogUri(e.requestOptions.uri)}$elapsed';
        if (e.type == DioExceptionType.cancel) {
          log.debug(msg);
        } else {
          log.warning(msg);
        }
        handler.next(e);
      },
    ));

    /// domain fronting interceptor
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        final Object? route = options.extra[networkRouteExtraKey];
        if (route is NetworkRoute && route.id.startsWith('lane-')) {
          // Proxy exits resolve the nearest edge themselves; do not rewrite to fronting IPs.
          handler.next(options);
          return;
        }
        if (networkSetting.enableDomainFronting.isFalse &&
            route != NetworkRoute.direct) {
          handler.next(options);
          return;
        }

        String rawPath = options.path;
        String host = options.uri.host;
        if (!_ehIpProvider.supports(host) || _isFrontingPaused(host)) {
          handler.next(options);
          return;
        }

        String ip = _ehIpProvider.nextIP(host);
        handler.next(options.copyWith(
          path: rawPath.replaceFirst(host, ip),
          headers: {...options.headers, 'host': host},
          extra: options.extra..[domainFrontingExtraKey] = {'host': host, 'ip': ip},
        ));
      },
      onError: (DioException e, ErrorInterceptorHandler handler) async {
        if (!e.requestOptions.extra.containsKey(domainFrontingExtraKey)) {
          handler.next(e);
          return;
        }

        // Another address would present the same certificate.
        if (e.type == DioExceptionType.unknown && e.error is TlsException) {
          await _retryWithoutFronting(e, handler);
          return;
        }

        if (e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.badResponse || e.type == DioExceptionType.connectionError) {
          String host = e.requestOptions.extra[domainFrontingExtraKey]['host'];
          String ip = e.requestOptions.extra[domainFrontingExtraKey]['ip'];
          _ehIpProvider.addUnavailableIp(host, ip);
          log.info('Add unavailable host-ip: $host-$ip');
          if (e.type == DioExceptionType.connectionError ||
              _ehIpProvider.allIpsUnavailable(host)) {
            unawaited(_frontedIpUpdater.refreshHost(host));
          }

          // Retry exactly once with the next healthy IP, only for plain GET
          // requests. POSTs and downloads (stream responses) are skipped, and
          // the 'jhRetried' marker prevents an endless loop.
          if (e.requestOptions.extra[domainFrontingRetryExtraKey] == true ||
              e.requestOptions.method.toUpperCase() != 'GET' ||
              e.requestOptions.responseType == ResponseType.stream) {
            handler.next(e);
            return;
          }

          String newIp = _ehIpProvider.nextIP(host);
          // copyWith replaces `extra` wholesale (it does not merge), so merge
          // the original keys by hand, mirroring the onRequest style.
          Map<String, dynamic> retryExtra = Map<String, dynamic>.from(e.requestOptions.extra)
            ..[domainFrontingRetryExtraKey] = true
            ..[domainFrontingExtraKey] = {'host': host, 'ip': newIp};
          RequestOptions retryOptions = e.requestOptions.copyWith(
            path: e.requestOptions.path.replaceFirst(ip, newIp),
            headers: {...e.requestOptions.headers, 'host': host},
            extra: retryExtra,
          );
          log.info('Retry domain-fronting GET with next IP: $host $ip -> $newIp');

          // Re-enter the whole interceptor chain (fetch rebuilds the full
          // pipeline: request interceptors -> dispatch -> response
          // interceptors), so cookies and cache still apply to the retry.
          try {
            Response response = await _dio.fetch(retryOptions);
            handler.resolve(response);
            return;
          } catch (retryError) {
            if (retryError is DioException && isRouteFailure(retryError)) {
              await _retryWithoutFronting(e, handler);
              return;
            }
            handler.next(retryError is DioException ? retryError : DioException(requestOptions: e.requestOptions, error: retryError));
            return;
          }
        }

        handler.next(e);
      },
    ));
  }

  /// https://github.com/dart-lang/io/issues/83
  void _initCertificateForAndroidWithOldVersion() {
    if (GetPlatform.isAndroid) {
      const isrgRootX1 = '''-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----
''';
      SecurityContext.defaultContext.setTrustedCertificatesBytes(Uint8List.fromList(isrgRootX1.codeUnits));
    }
  }

  void _initTimeOutTranslator() {
    _dio.interceptors.add(EHTimeoutTranslator());
  }

  Future<void> storeEHCookies(List<Cookie> cookies) {
    return _cookieManager.storeEHCookies(cookies);
  }

  Future<bool> removeAllCookies() {
    return _cookieManager.removeAllCookies();
  }

  Future<void> removeCacheByUrl(String url) {
    _pendingGalleryPages.removeWhere((request, _) => request.uri.toString() == url);
    return _cacheManager.removeCacheByUrl(url);
  }

  Future<void> removeCacheByGalleryUrlAndPage(String galleryUrl, int pageIndex) {
    Uri uri = Uri.parse(galleryUrl);
    uri = uri.replace(queryParameters: {'p': pageIndex.toString()});

    List<Future> futures = [];
    futures.add(removeCacheByUrlPrefix(uri.toString()));

    NetworkSetting.host2IPs[uri.host]?.forEach((ip) {
      futures.add(removeCacheByUrlPrefix(uri.replace(host: ip).toString()));
    });

    return Future.wait(futures);
  }

  Future<void> removeCacheByUrlPrefix(String url) {
    _pendingGalleryPages.removeWhere((request, _) => request.uri.toString().startsWith(url));
    return _cacheManager.removeCacheByUrlPrefix(url);
  }

  /// Invalidates cached `/favorites.php*` pages across both EH/EX hosts and
  /// their domain-fronting IP variants.
  Future<void> removeFavoritePageCache() async {
    const List<String> favoriteUrls = <String>[
      'https://e-hentai.org/favorites.php',
      'https://exhentai.org/favorites.php',
    ];
    final List<Future<void>> futures = <Future<void>>[];
    for (final String url in favoriteUrls) {
      final Uri uri = Uri.parse(url);
      final List<String> prefixes = <String>[
        url,
        ...?NetworkSetting.host2IPs[uri.host]?.map(
          (String ip) => uri.replace(host: ip).toString(),
        ),
      ];
      for (final String prefix in prefixes) {
        _pendingGalleryPages.removeWhere(
          (request, _) => request.uri.toString().startsWith(prefix),
        );
        try {
          futures.add(_cacheManager.removeCacheByUrlPrefix(prefix));
        } catch (_) {
          // `_cacheManager` is late-initialized and omitted in `EHRequest.withDio`.
        }
      }
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
    }
  }

  Future<void> removeAllCache() {
    _pendingGalleryPages.clear();
    return _cacheManager.removeAllCache();
  }

  /// Whether the gallery thumbnails page is available in the page cache.
  Future<bool> hasCachedDetailPage(
      String galleryUrl, int thumbnailsPageIndex) {
    return _cacheManager.hasCache(
      url: galleryUrl,
      queryParameters: {
        'p': thumbnailsPageIndex,
        'hc': preferenceSetting.showAllComments.isTrue ? 1 : 0,
      },
      options: CacheOptions.cacheOptions,
    );
  }

  /// Whether the image page is available in the page cache.
  Future<bool> hasCachedImagePage(String href, {String? reloadKey}) {
    return _cacheManager.hasCache(
      url: href,
      queryParameters: {if (reloadKey != null) 'nl': reloadKey},
      options: CacheOptions.cacheOptionsIgnoreParams,
    );
  }

  ProxyConfig? currentProxyConfig(Uri destination) {
    if (shouldBypassProxy(destination)) {
      return ProxyConfig(type: ProxyType.direct, address: '');
    }
    switch (networkSetting.proxyType.value) {
      case JProxyType.system:
        final settings = systemProxyMonitor.settings;
        if (settings == null) throw const SocketException('System proxy settings unavailable');
        final endpoint = settings.forUri(destination);
        if (endpoint == null) return null;
        return ProxyConfig(
          type: endpoint.socks ? ProxyType.socks5 : ProxyType.http,
          address: endpoint.address,
        );
      case JProxyType.http:
        return ProxyConfig(
          type: ProxyType.http,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks5:
        return ProxyConfig(
          type: ProxyType.socks5,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks4:
        return ProxyConfig(
          type: ProxyType.socks4,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.direct:
        return ProxyConfig(
          type: ProxyType.direct,
          address: '',
        );
    }
  }

  void setConnectTimeout(int connectTimeout) {
    _dio.options.connectTimeout = Duration(milliseconds: connectTimeout);
  }

  void setReceiveTimeout(int receiveTimeout) {
    _dio.options.receiveTimeout = Duration(milliseconds: receiveTimeout);
  }

  Future<T> requestLogin<T>(String userName, String passWord, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EForums,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {'act': 'Login', 'CODE': '01'},
      data: {
        'referer': 'https://forums.e-hentai.org/index.php?',
        'b': '',
        'bt': '',
        'UserName': userName,
        'PassWord': passWord,
        'CookieDate': 365,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<void> requestLogout() async {
    await removeAllCookies();
    await userSetting.clearBeanConfig();
    if (GetPlatform.isWindows || GetPlatform.isLinux) {
      Directory directory = Directory(join(pathService.getVisibleDir().path, EHConsts.desktopWebviewDirectoryName));
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } else {
      await WebViewCookieManager().clearCookies();
    }
  }

  Future<T> requestHomePage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHome);
    return _parseResponse(response, parser);
  }

  Future<T> requestNews<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.ENews);
    return _parseResponse(response, parser);
  }

  Future<T> requestForum<T>(int ipbMemberId, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EForums,
      queryParameters: {
        'showuser': ipbMemberId,
      },
    );
    return _parseResponse(response, parser);
  }

  /// [url]: used for file search
  Future<T> requestGalleryPage<T>({
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    SearchConfig? searchConfig,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getGalleryHtml(
      url ?? searchConfig!.toPath(),
      queryParameters: {
        if (prevGid != null) 'prev': prevGid,
        if (nextGid != null) 'next': nextGid,
        if (seek != null) 'seek': DateFormat('yyyy-MM-dd').format(seek),
        ...?searchConfig?.toQueryParameters(),
      },
      useCacheIfAvailable: useCacheIfAvailable,
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,

    /// Set when the caller already probed this exact request against the cache
    /// and it missed; the cache interceptor then skips the redundant lookup.
    bool alreadyProbed = false,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getGalleryHtml(
      galleryUrl,
      queryParameters: {
        'p': thumbnailsPageIndex,

        /// show all comments
        'hc': preferenceSetting.showAllComments.isTrue ? 1 : 0,
      },
      cancelToken: cancelToken,
      useCacheIfAvailable: useCacheIfAvailable,
      alreadyProbed: alreadyProbed,
    );
    return _parseResponse(response, parser);
  }

  Future<Response> _getGalleryHtml(
    String url, {
    required Map<String, dynamic> queryParameters,
    required bool useCacheIfAvailable,
    CancelToken? cancelToken,
    bool alreadyProbed = false,
  }) async {
    Future<Response> fetch() => _getWithErrorHandler(
      url,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      options: _cacheOptions(
        useCacheIfAvailable ? CacheOptions.cacheOptions : CacheOptions.noCacheOptions,
        alreadyProbed: alreadyProbed,
      ),
    );

    final cookieManager = _dio.interceptors.whereType<EHCookieManager>().firstOrNull;
    final key = (
      uri: Options().compose(_dio.options, url, queryParameters: queryParameters).uri,
      cookies: cookieManager == null ? null : CookieUtil.parse2String(cookieManager.cookies),
      route: networkRouteGeneration.value,
    );
    if (!useCacheIfAvailable) {
      _pendingGalleryPages.remove(key);
      return fetch();
    }
    // A caller with a cancellation token owns its underlying request. Share
    // the HTML for other callers and parse separately so no mutable models leak.
    if (cancelToken != null) {
      return fetch();
    }
    final pending = _pendingGalleryPages[key];
    if (pending != null) {
      return pending;
    }
    final request = fetch();
    _pendingGalleryPages[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_pendingGalleryPages[key], request)) {
        _pendingGalleryPages.remove(key);
      }
    }
  }

  Future<T> requestGalleryMetadata<T>({
    required int gid,
    required String token,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'method': 'gdata',
        'gidlist': [
          [gid, token]
        ],
        "namespace": 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'method': 'gdata',
        'gidlist': list.map((item) => [item.gid, item.token]).toList(),
        "namespace": 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestRanklistPage<T>({required RanklistType ranklistType, required int pageNo, required HtmlParser<T> parser}) async {
    int tl;

    switch (ranklistType) {
      case RanklistType.day:
        tl = 15;
        break;
      case RanklistType.month:
        tl = 13;
        break;
      case RanklistType.year:
        tl = 12;
        break;
      case RanklistType.allTime:
        tl = 11;
        break;
    }

    Response response = await _getWithErrorHandler('${EHConsts.ERanklist}?tl=$tl&p=$pageNo');
    return _parseResponse(response, parser);
  }

  Future<T> requestSubmitRating<T>(int gid, String token, int apiuid, String apikey, int rating, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "rategallery",
        'rating': rating,
        'token': token,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestPopupPage<T>(int gid, String token, String act, HtmlParser<T> parser) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _getWithErrorHandler(
      EHConsts.EPopup,
      queryParameters: {
        'gid': gid,
        't': token,
        'act': act,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestFavoritePage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EFavorite);

    return _parseResponse(response, parser);
  }

  Future<T> requestChangeFavoriteSortOrder<T>(FavoriteSortOrder sortOrder, {HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EFavorite,
      queryParameters: {
        'inline_set': sortOrder == FavoriteSortOrder.publishedTime ? 'fs_p' : 'fs_f',
      },
    );

    await removeFavoritePageCache();
    return _parseResponse(response, parser);
  }

  /// favcat: the favorite tag index
  Future<T> requestAddFavorite<T>(int gid, String token, int favcat, String note, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {
        'gid': gid,
        't': token,
        'act': 'addfav',
      },
      data: {
        'favcat': favcat,
        'favnote': note,
        'apply': 'Add to Favorites',
        'update': 1,
      },
    );
    await removeFavoritePageCache();
    return _parseResponse(response, parser);
  }

  Future<T> requestRemoveFavorite<T>(int gid, String token, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {
        'gid': gid,
        't': token,
        'act': 'addfav',
      },
      data: {
        'favcat': 'favdel',
        'favnote': '',
        'apply': 'Apply Changes',
        'update': 1,
      },
    );
    await removeFavoritePageCache();
    return _parseResponse(response, parser);
  }

  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,

    /// Set when the caller already probed this exact request against the cache
    /// and it missed; the cache interceptor then skips the redundant lookup.
    bool alreadyProbed = false,
    required HtmlParser<T> parser,
  }) async {
    final Uri? uri = Uri.tryParse(href);
    final bool isImagePageOnSite =
        uri != null &&
        NetworkSetting.isSiteHost(uri.host) &&
        uri.path.startsWith('/s/');

    Future<Response> sendAsPrimary() => _getWithErrorHandler(
      href,
      queryParameters: {
        if (reloadKey != null) 'nl': reloadKey,
      },
      cancelToken: cancelToken,
      options: _cacheOptions(
        useCacheIfAvailable
            ? CacheOptions.cacheOptionsIgnoreParams
            : CacheOptions.noCacheOptionsIgnoreParams,
        alreadyProbed: alreadyProbed,
      ),
    );

    // Without another account that can help, the primary keeps its usual way
    // of moving on to other routes.
    if (!isImagePageOnSite ||
        !accountPoolService.hasUsableWorker(requireEx: uri.host == 'exhentai.org')) {
      return _parseResponse(await sendAsPrimary(), parser);
    }

    // A saved page costs no account anything.
    if (useCacheIfAvailable &&
        !alreadyProbed &&
        await hasCachedImagePage(href, reloadKey: reloadKey)) {
      final Response cached = await sendAsPrimary();
      if (!_isLimitPage(cached)) {
        return _parseResponse(cached, parser);
      }
      await _forgetResponse(cached);
    }

    final bool requireEx = uri.host == 'exhentai.org';
    final Set<String> failedAccountIds = <String>{};
    Object? lastError;

    while (true) {
      final AccountLease? lease = accountPoolService.acquireSlot(
        requireEx: requireEx,
        excludeAccountIds: failedAccountIds,
      );
      if (lease == null) {
        // After connection failures the primary may still have other routes.
        if (lastError != null &&
            !(accountPoolService.isPrimaryLoggedIn &&
                lastError is DioException &&
                isRouteFailure(lastError))) {
          throw lastError;
        }
        return _parseResponse(await sendAsPrimary(), parser);
      }

      try {
        final Options reqOptions = _cacheOptions(
          CacheOptions.noCacheOptionsIgnoreParams,
          alreadyProbed: false,
        );
        final Map<String, dynamic> extra = Map<String, dynamic>.from(
          reqOptions.extra ?? const <String, dynamic>{},
        );
        extra[networkRouteExtraKey] = lease.boundRoute;
        if (lease.cookieContext != null) {
          extra[accountSlotExtraKey] = lease.cookieContext;
        }
        reqOptions.extra = extra;

        final Stopwatch watch = Stopwatch()..start();
        final Response response = await _getWithErrorHandler(
          href,
          queryParameters: {
            if (reloadKey != null) 'nl': reloadKey,
          },
          cancelToken: cancelToken,
          options: reqOptions,
        );
        if (_isLimitPage(response)) {
          // Saved, it would count against the next account as well.
          await _forgetResponse(response);
          throw EHSiteException(
            type: EHSiteExceptionType.exceedLimit,
            message: 'exceedImageLimits'.tr,
          );
        }
        accountPoolService.reportSlotSuccess(
          lease.accountId,
          elapsed: watch.elapsed,
        );
        return await _parseResponse(response, parser);
      } on EHSiteException catch (e) {
        final AccountFailureKind? failureKind = _classifySiteFailure(e);
        if (failureKind == null) {
          rethrow;
        }
        await accountPoolService.reportSlotFailure(
          lease.accountId,
          failureKind,
        );
        failedAccountIds.add(lease.accountId);
        lastError = e;
      } on DioException catch (e) {
        if (e.response?.statusCode == 429) {
          await accountPoolService.reportSlotFailure(
            lease.accountId,
            AccountFailureKind.rateLimit429,
          );
          failedAccountIds.add(lease.accountId);
          lastError = e;
        } else if (isRouteFailure(e)) {
          accountPoolService.reportSlotTransientError(lease.accountId);
          failedAccountIds.add(lease.accountId);
          lastError = e;
        } else {
          rethrow;
        }
      } finally {
        accountPoolService.releaseSlot(lease);
      }
    }
  }

  /// Sends an isolated GET request pinned to [route] with ONLY [cookieContext]'s
  /// cookies. Used by [AccountPoolService] for daily bonus claims and
  /// Credits/GP refreshes without ever hopping IPs or touching primary cookies.
  Future<Response<dynamic>> requestWithAccountSlot({
    required String url,
    required AccountCookieContext cookieContext,
    required NetworkRoute route,
    CancelToken? cancelToken,
  }) async {
    final Options options = CacheOptions.noCacheOptions.toOptions();
    options.extra = <String, dynamic>{
      ...?options.extra,
      networkRouteExtraKey: route,
      accountSlotExtraKey: cookieContext,
    };
    return _dio.get(
      url,
      options: options,
      cancelToken: cancelToken,
    );
  }

  /// Sends an isolated form-urlencoded POST pinned to [route] with ONLY
  /// [cookieContext]'s cookies. Used by [AccountPoolService] for Credits -> GP
  /// exchange without ever hopping IPs or touching primary cookies.
  Future<Response<dynamic>> requestPostWithAccountSlot({
    required String url,
    required Map<String, dynamic> data,
    required AccountCookieContext cookieContext,
    required NetworkRoute route,
    CancelToken? cancelToken,
  }) async {
    final Options options = CacheOptions.noCacheOptions.toOptions();
    options.contentType = Headers.formUrlEncodedContentType;
    options.extra = <String, dynamic>{
      ...?options.extra,
      networkRouteExtraKey: route,
      accountSlotExtraKey: cookieContext,
    };
    return _dio.post(
      url,
      data: data,
      options: options,
      cancelToken: cancelToken,
    );
  }

  bool _isLimitPage(Response response) =>
      response.data is String && (response.data as String).contains('509.gif');

  /// Removes a response from the page cache. It is kept under the address
  /// before any parameters were dropped and before domain fronting.
  Future<void> _forgetResponse(Response response) => removeCacheByUrl(
    (response.requestOptions.extra[EHCacheManager.realUriExtraKey] ??
            response.requestOptions.uri)
        .toString(),
  );

  AccountFailureKind? _classifySiteFailure(EHSiteException e) => switch (e.type) {
    EHSiteExceptionType.exceedLimit => AccountFailureKind.limit509,
    EHSiteExceptionType.banned => AccountFailureKind.banned,
    EHSiteExceptionType.blankBody => AccountFailureKind.blankPage,
    _ => null,
  };

  Future<T> requestTorrentPage<T>(int gid, String token, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.ETorrent,
      queryParameters: {
        'gid': gid,
        't': token,
      },
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EUconfig);
    return _parseResponse(response, parser);
  }

  Future<T> createProfile<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EUconfig,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'profile_action': 'create',
        'profile_name': 'JHenTai',
        'profile_set': '616',
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestMyTagsPage<T>({int tagSetNo = 1, required HtmlParser<T> parser}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EMyTags,
      queryParameters: {'tagset': tagSetNo},
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestStatPage<T>({required int gid, required String token, required HtmlParser<T> parser}) async {
    Response response = await _getWithErrorHandler(
      '${EHConsts.EStat}?gid=$gid&t=$token',
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestAddWatchedTag<T>({
    required String tag,
    String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    int tagSetNo = 1,
    HtmlParser<T>? parser,
  }) async {
    Map<String, dynamic> data = {
      'usertag_action': "add",
      'tagname_new': tag,
      'tagcolor_new': tagColor ?? "",
      'usertag_target': 0,
      'tagweight_new': tagWeight,
    };

    if (hidden) {
      data['taghide_new'] = 'on';
    }
    if (watch) {
      data['tagwatch_new'] = 'on';
    }

    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: data,
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 302) {
        response = e.response!;
      } else {
        rethrow;
      }
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestDeleteWatchedTag<T>({required int watchedTagId, int tagSetNo = 1, HtmlParser<T>? parser}) async {
    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: {
          'usertag_action': 'mass',
          'tagname_new': '',
          'tagcolor_new': '',
          'usertag_target': 0,
          'tagweight_new': 10,
          'modify_usertags[]': watchedTagId,
        },
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }
      response = e.response!;
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateTagSet<T>({
    required int tagSetNo,
    required bool enable,
    required String? color,
    HtmlParser<T>? parser,
  }) async {
    Response response;
    try {
      response = await _postWithErrorHandler(
        EHConsts.EMyTags,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        queryParameters: {'tagset': tagSetNo},
        data: {
          'tagset_action': 'update',
          'tagset_name': '',
          if (enable) 'tagset_enable': 'on',
          'tagset_color': color ?? '',
        },
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }
      response = e.response!;
    }

    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateWatchedTag<T>({
    required int apiuid,
    required String apikey,
    required int tagId,
    required String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'method': "setusertag",
        'apiuid': apiuid,
        'apikey': apikey,
        'tagcolor': tagColor ?? "",
        'taghide': hidden ? 1 : 0,
        'tagwatch': watch ? 1 : 0,
        'tagid': tagId,
        'tagweight': tagWeight.toString(),
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,

    /// For gallery images: spreads them over all enabled routes and moves to
    /// another one when a route fails or stalls.
    bool useAllRoutes = false,

    /// With [useAllRoutes], when to ask a second route as well while the first
    /// has not answered.
    Duration? hedgeAfter,
    VoidCallback? onRouteSwitch,
    HtmlParser<T>? parser,
  }) async {
    /// Without a [route] the usual one of the primary is taken.
    Future<Response> send(
      NetworkRoute? route,
      bool canFallBack, {
      AccountCookieContext? cookieContext,
      RouteAttempt? attempt,
      String? targetPath,
    }) {
      final Map<String, dynamic> extra = <String, dynamic>{
        if (route != null) networkRouteExtraKey: route,
        if (cookieContext != null) accountSlotExtraKey: cookieContext,
      };
      return _dio.download(
        url,
        targetPath ?? path,
        onReceiveProgress: attempt?.onProgress ?? onReceiveProgress,
        shouldAppendFile: appendMode,
        cancelToken: attempt?.cancelToken ?? cancelToken,
        deleteOnError: attempt != null || deleteOnError,
        options: Options(
          preserveHeaderCase: preserveHeaderCase,
          headers: range == null ? null : {'Range': range},
          receiveTimeout: canFallBack
              ? _routeStallTimeout
              : Duration(milliseconds: receiveTimeout ?? 0),
          extra: extra.isEmpty ? null : extra,
        ),
      );
    }

    final Uri uri = Uri.parse(url);
    final bool isSiteHost = NetworkSetting.isSiteHost(uri.host);
    final Response response;
    // Site hosts need the account's cookies and redirects; route through the
    // account pool (pinned 1-to-1 to the slot's bound route) when available.
    final bool requireEx = uri.host == 'exhentai.org';
    if (isSiteHost &&
        useAllRoutes &&
        !appendMode &&
        accountPoolService.hasUsableWorker(requireEx: requireEx)) {
      final Set<String> failedAccountIds = <String>{};
      Object? lastError;
      Response? downloaded;
      while (downloaded == null) {
        final AccountLease? lease = accountPoolService.acquireSlot(
          requireEx: requireEx,
          excludeAccountIds: failedAccountIds,
        );
        if (lease == null) {
          if (lastError != null) {
            throw lastError;
          }
          downloaded = await send(null, false);
          break;
        }
        try {
          downloaded = await send(
            lease.boundRoute,
            false,
            cookieContext: lease.cookieContext,
          );
        } on DioException catch (e) {
          final int? status = e.response?.statusCode;
          if (status == 429) {
            await accountPoolService.reportSlotFailure(
              lease.accountId,
              AccountFailureKind.rateLimit429,
            );
            failedAccountIds.add(lease.accountId);
            lastError = e;
          } else if (status == 509) {
            await accountPoolService.reportSlotFailure(
              lease.accountId,
              AccountFailureKind.limit509,
            );
            failedAccountIds.add(lease.accountId);
            lastError = e;
          } else if (isRouteFailure(e)) {
            accountPoolService.reportSlotTransientError(lease.accountId);
            failedAccountIds.add(lease.accountId);
            lastError = e;
          } else {
            rethrow;
          }
        } finally {
          accountPoolService.releaseSlot(lease);
        }
      }
      response = downloaded;
    } else if (useAllRoutes && !appendMode && !isSiteHost) {
      response = await RouteRace<Response>(
        selector: _routeSelector,
        uri: uri,
        hedgeAfter: hedgeAfter,
        cancelToken: cancelToken,
        onProgress: onReceiveProgress,
        onRestart: () {
          log.warning('[Route] download fallback switch: host=${uri.host}');
          onRouteSwitch?.call();
        },
        onSecondRoute: (NetworkRoute slow) => log.download(
          '[Route] ${slow.id} is slow, asking another route too: host=${uri.host}',
        ),
        send: (RouteAttempt attempt) async {
          // Each attempt has a file of its own until one of them is complete.
          final String partPath = '$path.route${attempt.index}';
          final Stopwatch watch = Stopwatch()..start();
          final Response result = await send(
            attempt.route,
            attempt.canFallBack,
            attempt: attempt,
            targetPath: partPath,
          );
          final File part = File(partPath);
          if (!attempt.claim()) {
            await part.delete().catchError((_) => part);
            return result;
          }
          await part.rename(path);
          final int? bytes = int.tryParse(result.headers.value(HttpHeaders.contentLengthHeader) ?? '');
          _routeSelector.succeeded(uri, attempt.route, bytes: bytes, elapsed: watch.elapsed);
          log.download(
            '[Route] download via ${attempt.route.id}: host=${uri.host}, bytes=${bytes ?? -1}, elapsed=${watch.elapsedMilliseconds}ms',
          );
          return result;
        },
      ).run();
    } else {
      response = await send(null, false);
    }

    if (parser == null) {
      return response as T;
    }
    return parser(response.headers, response.data);
  }

  Future<T> voteTag<T>(int gid, String token, int apiuid, String apikey, String tag, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "taggallery",
        'token': token,
        'vote': isVotingUp ? 1 : -1,
        'tags': tag,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> voteComment<T>(int gid, String token, int apiuid, String apikey, int commentId, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "votecomment",
        'token': token,
        'comment_vote': isVotingUp ? 1 : -1,
        'comment_id': commentId,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {'method': "tagsuggest", 'text': keyword},
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestSendComment<T>({
    required String galleryUrl,
    required String content,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        followRedirects: false,
        validateStatus:
            (int? status) => status != null && status >= 200 && status < 400,
      ),
      data: {
        'commenttext_new': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateComment<T>({
    required String galleryUrl,
    required String content,
    required int commentId,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        followRedirects: false,
        validateStatus:
            (int? status) => status != null && status >= 200 && status < 400,
      ),
      data: {
        'edit_comment': commentId,
        'commenttext_edit': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestLookup<T>({
    required String imagePath,
    required String imageName,
    required HtmlParser<T> parser,
  }) async {
    FormData buildFormData() => FormData.fromMap({
      'sfile': MultipartFile.fromFileSync(
        imagePath,
        filename: imageName,
        contentType: MediaType.parse('application/octet-stream'),
      ),
      'f_sfile': "File Search",
      'fs_similar': 'on',
      'fs_exp': 'on',
    });

    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        await _postWithErrorHandler(
          EHConsts.ELookup,
          options: Options(followRedirects: false),
          data: buildFormData(),
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 302) {
          return _parseResponse(e.response!, parser);
        }
        if (attempt == 0 &&
            e.requestOptions.extra.containsKey(domainFrontingExtraKey) &&
            isRouteFailure(e)) {
          final String? host =
              (e.requestOptions.extra[domainFrontingExtraKey] as Map?)?['host']
                  as String?;
          if (host != null) {
            _frontingPausedUntil[host] =
                DateTime.now().add(const Duration(minutes: 10));
            unawaited(_frontedIpUpdater.refreshHost(host));
          }
          log.warning(
            'Domain fronting failed for file search, retrying via normal '
            'connection: ${host ?? EHConsts.ELookup}',
          );
          continue;
        }
        rethrow;
      }

      throw EHSiteException(
        message: 'Look up response error',
        type: EHSiteExceptionType.internalError,
      );
    }

    throw EHSiteException(
      message: 'Look up response error',
      type: EHSiteExceptionType.internalError,
    );
  }

  Future<T> requestUnlockArchive<T>({
    required String url,
    required bool isOriginal,
    CancelToken? cancelToken,
    HtmlParser<T>? parser,
  }) async {
    final Map<String, dynamic> payload = <String, dynamic>{
      'dltype': isOriginal ? 'org' : 'res',
      'dlcheck':
          isOriginal
              ? 'Download Original Archive'
              : 'Download Resample Archive',
    };

    // Prefer account pool workers first (falling back to next worker -> primary)
    // whenever any enabled pool account is available.
    final Uri? uri = Uri.tryParse(url);
    final bool requireEx = uri?.host == 'exhentai.org';
    final String? pinnedAccountId = _archiveUrlAccountIds[url];
    final bool usePool =
        accountPoolService.totalCount > 1 ||
        accountPoolService.pickArchiveSlot(requireEx: requireEx) != null;

    if (!usePool) {
      Response response = await _postWithErrorHandler(
        url,
        data: payload,
        options: Options(contentType: Headers.formUrlEncodedContentType),
        cancelToken: cancelToken,
      );
      return _parseResponse(response, parser);
    }

    final Set<String> triedAccountIds = <String>{};
    Response? lastInsufficientResponse;
    Object? lastError;

    while (true) {
      AccountLease? lease;
      if (pinnedAccountId != null && !triedAccountIds.contains(pinnedAccountId)) {
        lease = accountPoolService.acquireSlotById(pinnedAccountId);
      }
      lease ??= accountPoolService.acquireArchiveSlot(
        requireEx: requireEx,
        excludeAccountIds: triedAccountIds,
      );
      if (lease == null) {
        if (lastInsufficientResponse != null) {
          return _parseResponse(lastInsufficientResponse, parser);
        }
        if (lastError != null) {
          throw lastError;
        }
        Response response = await _postWithErrorHandler(
          url,
          data: payload,
          options: Options(contentType: Headers.formUrlEncodedContentType),
          cancelToken: cancelToken,
        );
        return _parseResponse(response, parser);
      }

      try {
        final Map<String, dynamic> extra = <String, dynamic>{
          networkRouteExtraKey: lease.boundRoute,
          if (lease.cookieContext != null)
            accountSlotExtraKey: lease.cookieContext,
        };
        final Response response = await _postWithErrorHandler(
          url,
          data: payload,
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            extra: extra,
          ),
          cancelToken: cancelToken,
        );
        final String body =
            response.data is String ? response.data as String : '';
        if (body.startsWith(
          'You do not have enough funds to download this archive.',
        )) {
          lastInsufficientResponse = response;
          triedAccountIds.add(lease.accountId);
          continue;
        }
        _archiveUrlAccountIds[url] = lease.accountId;
        return await _parseResponse(response, parser);
      } on EHSiteException catch (e) {
        final AccountFailureKind? kind = _classifySiteFailure(e);
        if (kind == null) {
          rethrow;
        }
        await accountPoolService.reportSlotFailure(lease.accountId, kind);
        triedAccountIds.add(lease.accountId);
        lastError = e;
      } on DioException catch (e) {
        if (e.response?.statusCode == 429) {
          await accountPoolService.reportSlotFailure(
            lease.accountId,
            AccountFailureKind.rateLimit429,
          );
          triedAccountIds.add(lease.accountId);
          lastError = e;
        } else {
          rethrow;
        }
      } finally {
        accountPoolService.releaseSlot(lease);
      }
    }
  }

  Future<T> requestCancelArchive<T>({
    required String url,
    CancelToken? cancelToken,
    HtmlParser<T>? parser,
  }) async {
    final String? pinnedAccountId = _archiveUrlAccountIds.remove(url);
    final AccountLease? lease =
        pinnedAccountId != null
            ? accountPoolService.acquireSlotById(pinnedAccountId)
            : null;
    try {
      final Map<String, dynamic>? extra =
          lease == null
              ? null
              : <String, dynamic>{
                networkRouteExtraKey: lease.boundRoute,
                if (lease.cookieContext != null)
                  accountSlotExtraKey: lease.cookieContext,
              };
      Response response = await _postWithErrorHandler(
        url,
        cancelToken: cancelToken,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          extra: extra,
        ),
        data: {'invalidate_sessions': 1},
      );
      return await _parseResponse(response, parser);
    } finally {
      if (lease != null) {
        accountPoolService.releaseSlot(lease);
      }
    }
  }

  Future<T> requestHHDownload<T>({
    required String url,
    required String resolution,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {'hathdl_xres': resolution},
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestExchangePage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EExchange);

    return _parseResponse(response, parser);
  }

  Future<T> requestHathPage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHathPerks);

    return _parseResponse(response, parser);
  }

  Future<T> requestResetImageLimit<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHome,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {'reset_imagelimit': 'Reset Limit'},
    );

    return _parseResponse(response, parser);
  }

  Future<T> get<T>({
    required String url,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _getWithErrorHandler(
      url,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  Future<T> post<T>({
    required String url,
    data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: data,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  Future<Response> head<T>({required String url, CancelToken? cancelToken, Options? options}) {
    return _dio.head(
      url,
      cancelToken: cancelToken,
      options: options,
    );
  }

  Future<T> _parseResponse<T>(Response response, HtmlParser<T>? parser) async {
    if (parser == null) {
      return response as T;
    }
    return isolateService.run((list) => parser(list[0], list[1]), [response.headers, response.data]);
  }

  Future<Response> _getWithErrorHandler<T>(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    const int maxBanRetries = 2;
    final Uri? uri = Uri.tryParse(url);
    final bool hasPinnedRoute =
        options?.extra?.containsKey(networkRouteExtraKey) == true;

    for (int banAttempt = 0; ; banAttempt++) {
      Response response;
      NetworkRoute? usedRoute;
      int laneGenBefore = _proxyLaneGeneration;

      try {
        Future<Response> send(Options? options) => _dio.get(
          url,
          queryParameters: queryParameters,
          options: options,
          cancelToken: cancelToken,
          onReceiveProgress: onReceiveProgress,
        );

        if (!hasPinnedRoute &&
            uri != null &&
            NetworkSetting.isSiteHost(uri.host)) {
          response = await sendWithRouteFallback<Response>(
            selector: _routeSelector,
            uri: uri,
            split: false,
            send: (NetworkRoute route, _) async {
              usedRoute = route;
              laneGenBefore = _proxyLaneGeneration;
              return send(
                (options ?? Options()).copyWith(
                  extra: {...?options?.extra, networkRouteExtraKey: route},
                ),
              );
            },
          );
        } else {
          response = await send(options);
        }
      } on DioException catch (e) {
        throw _convertExceptionIfGalleryDeleted(e);
      }

      try {
        _emitEHExceptionIfFailed(response);
      } on EHSiteException catch (e) {
        // Otherwise another account could read the same refusal from the cache.
        await _forgetResponse(response);
        if (e.type == EHSiteExceptionType.banned &&
            !hasPinnedRoute &&
            banAttempt < maxBanRetries &&
            usedRoute != null &&
            usedRoute!.id.startsWith('lane-')) {
          final int? laneIndex = int.tryParse(usedRoute!.id.substring(5));
          if (laneIndex != null) {
            final bool rotated = _proxyLaneGeneration != laneGenBefore
                ? true
                : await onLaneBanned?.call(laneIndex, e.message) ?? false;
            if (rotated) {
              log.warning(
                '[Route] retrying ${_sanitizeLogUri(uri!)} after IP ban on '
                '${usedRoute!.id} (${banAttempt + 1}/$maxBanRetries)',
              );
              continue;
            }
          }
        }
        rethrow;
      }

      if (usedRoute != null && uri != null) {
        _routeSelector.succeeded(uri, usedRoute!);
      }

      return response;
    }
  }

  Future<Response> _postWithErrorHandler<T>(
    String url, {
    data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) async {
    Response response;
    try {
      response = await _dio.post(
        url,
        data: data,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      throw _convertExceptionIfGalleryDeleted(e);
    }

    _emitEHExceptionIfFailed(response);

    return response;
  }

  Exception _convertExceptionIfGalleryDeleted(DioException e) {
    if (e.response?.statusCode == 404 && cachedAllHostAndIPs.contains(e.requestOptions.uri.host)) {
      String? errMessage = EHSpiderParser.a404Page2GalleryDeletedHint(e.response!.headers, e.response!.data);
      if (!isEmptyOrNull(errMessage)) {
        return EHSiteException(
          type: EHSiteExceptionType.galleryDeleted,
          message: errMessage!,
          shouldPauseAllDownloadTasks: false,
        );
      }
    }
    if (e.response?.statusCode == 403 && cachedAllHostAndIPs.contains(e.requestOptions.uri.host)) {
      return EHSiteException(
        type: EHSiteExceptionType.cloudflare,
        message: 'cloudflare403'.tr,
        shouldPauseAllDownloadTasks: false,
      );
    }

    return e;
  }

  void _emitEHExceptionIfFailed(Response response) {
    if (!cachedAllHostAndIPs.contains(response.requestOptions.uri.host)) {
      return;
    }

    if (response.data is String) {
      String data = response.data.toString();

      if (data.isEmpty) {
        throw EHSiteException(type: EHSiteExceptionType.blankBody, message: 'sadPanda'.tr, referLink: 'sadPandaReferLink'.tr);
      }

      if (data.startsWith('Your IP address')) {
        throw EHSiteException(type: EHSiteExceptionType.banned, message: response.data);
      }
      if (data.startsWith('This IP address')) {
        throw EHSiteException(type: EHSiteExceptionType.banned, message: response.data);
      }

      if (data.startsWith('You have exceeded your image')) {
        throw EHSiteException(type: EHSiteExceptionType.exceedLimit, message: 'exceedImageLimits'.tr);
      }

      if (data.contains('Page load has been aborted due to a fatal error')) {
        throw EHSiteException(type: EHSiteExceptionType.ehServerError, message: 'ehServerError'.tr, shouldPauseAllDownloadTasks: false);
      }
    }
  }
}

class _GalleryHttpAdapter extends IOHttpClientAdapter {
  _GalleryHttpAdapter(this._createRouteClient);

  final HttpClient Function(NetworkRoute route) _createRouteClient;
  final Map<NetworkRoute, IOHttpClientAdapter> _routes = <NetworkRoute, IOHttpClientAdapter>{};
  bool _retired = false;

  Future<ResponseBody> _send(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final Object? route = options.extra[EHRequest.networkRouteExtraKey];
    if (route is! NetworkRoute || route == NetworkRoute.configured) {
      return super.fetch(options, requestStream, cancelFuture);
    }
    final IOHttpClientAdapter adapter = _routes[route] ??=
        IOHttpClientAdapter(createHttpClient: () => _createRouteClient(route));
    return adapter.fetch(options, requestStream, cancelFuture);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String host =
        options.extra[EHRequest.domainFrontingExtraKey]?['host'] ??
        options.uri.host;
    if (host != 'e-hentai.org' &&
        host != 'exhentai.org' &&
        host != 'api.e-hentai.org') {
      return _fetchWithHandshakeRetry(options, requestStream, cancelFuture);
    }
    final Stopwatch watch = Stopwatch()..start();
    try {
      final response = await _fetchWithHandshakeRetry(
        options,
        requestStream,
        cancelFuture,
      );
      if (!_retired)
        galleryNetworkHealth.recordPage(
          host,
          watch.elapsed,
          response.statusCode,
        );
      return response;
    } catch (_) {
      if (!_retired) galleryNetworkHealth.recordPage(host, watch.elapsed, null);
      rethrow;
    }
  }

  Future<ResponseBody> _fetchWithHandshakeRetry(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    try {
      return await _send(options, requestStream, cancelFuture);
    } catch (error) {
      final cause = error is DioException ? error.error : error;
      final method = options.method.toUpperCase();
      if (requestStream != null ||
          (method != 'GET' && method != 'HEAD') ||
          cause is! HandshakeException ||
          (error is DioException &&
              error.type == DioExceptionType.badCertificate) ||
          cause.toString().toUpperCase().contains(
            'CERTIFICATE_VERIFY_FAILED',
          )) {
        rethrow;
      }

      if (options.cancelToken?.isCancelled ?? false) {
        throw options.cancelToken!.cancelError!;
      }
      return _send(options, null, cancelFuture);
    }
  }

  @override
  void close({bool force = false}) {
    _retired = true;
    for (final IOHttpClientAdapter adapter in _routes.values) {
      adapter.close(force: force);
    }
    super.close(force: force);
  }
}

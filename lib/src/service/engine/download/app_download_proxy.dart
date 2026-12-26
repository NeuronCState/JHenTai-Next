import 'dart:io';

import 'package:j_downloader/j_downloader.dart';

import '../../../network/eh_request.dart';
import '../../../utils/proxy_util.dart';
import 'download_proxy.dart';

/// Maps the app's proxy configuration (the shape returned by
/// `EHRequest.currentProxyConfig`) to engine proxy options.
DownloadProxy downloadProxyFromConfig(ProxyConfig? config) {
  if (config == null || config.type == ProxyType.direct) {
    return const DownloadProxy.direct();
  }
  if (config.type != ProxyType.http) {
    return const DownloadProxy.socks();
  }
  final String address = config.address.trim();
  if (address.isEmpty) {
    return const DownloadProxy.unavailable();
  }
  return DownloadProxy.http(
    address,
    username: config.username?.trim(),
    password: config.password?.trim(),
  );
}

/// The route the app currently uses for [destination].
DownloadProxy appDownloadProxyFor(Uri destination, {bool bypassProxy = false}) {
  if (bypassProxy || shouldBypassProxy(destination)) {
    return const DownloadProxy.direct();
  }
  try {
    return downloadProxyFromConfig(ehRequest.currentProxyConfig(destination));
  } on SocketException {
    return const DownloadProxy.unavailable();
  } on Error {
    // The network layer is not initialised (tools and unit tests).
    return const DownloadProxy.environment();
  }
}

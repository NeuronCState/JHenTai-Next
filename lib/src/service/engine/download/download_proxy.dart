enum DownloadProxyKind {
  /// Whatever a default `HttpClient` / the process environment would do.
  environment,
  direct,
  http,

  /// SOCKS4/5: only the app's own Dart HTTP stack can route it.
  socks,

  /// The app could not determine the route. The Dart HTTP stack reports the
  /// problem itself; native engines must not guess and bypass the proxy.
  unavailable,
}

class DownloadProxy {
  const DownloadProxy._(this.kind, {this.address, this.username, this.password});

  const DownloadProxy.environment() : this._(DownloadProxyKind.environment);

  const DownloadProxy.direct() : this._(DownloadProxyKind.direct);

  /// HTTP proxy at `host:port`, used for both HTTP and HTTPS (CONNECT).
  const DownloadProxy.http(String address, {String? username, String? password})
    : this._(
        DownloadProxyKind.http,
        address: address,
        username: username,
        password: password,
      );

  const DownloadProxy.socks() : this._(DownloadProxyKind.socks);

  const DownloadProxy.unavailable() : this._(DownloadProxyKind.unavailable);

  final DownloadProxyKind kind;
  final String? address;
  final String? username;
  final String? password;

  bool get hasCredentials =>
      (username?.isNotEmpty ?? false) || (password?.isNotEmpty ?? false);

  @override
  String toString() => 'DownloadProxy(${kind.name})';
}

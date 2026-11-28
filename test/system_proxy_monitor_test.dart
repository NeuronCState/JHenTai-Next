import 'dart:async';
import 'dart:io';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/system_proxy_monitor.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';

void main() {
  test(
    'deduplicates reads, retains the last proxy on error and reconnects on network change',
    () async {
      int changes = 0;
      int reads = 0;
      String interfaces = 'en0';
      var read = Completer<SystemProxySettings>();
      final monitor = SystemProxyMonitor(
        onRouteChanged: () => changes++,
        readSettings: () {
          reads++;
          return read.future;
        },
        readInterfaces: () async => interfaces,
      );
      final first = monitor.refresh();
      expect(monitor.refresh(), same(first));
      read.complete(const SystemProxySettings(https: '127.0.0.1:7890'));
      await first;
      expect(reads, 1);
      expect(changes, 1);

      read = Completer<SystemProxySettings>();
      final failed = monitor.refresh();
      read.completeError(const SocketException('test read failure'));
      await failed;
      expect(monitor.readFailed, isTrue);
      expect(monitor.settings?.https, '127.0.0.1:7890');
      expect(changes, 1);

      interfaces = 'en0;utun0';
      read = Completer<SystemProxySettings>();
      final changedInterface = monitor.refresh();
      read.complete(const SystemProxySettings(https: '127.0.0.1:7890'));
      await changedInterface;
      expect(monitor.readFailed, isFalse);
      expect(changes, 2);

      await monitor.refresh(reconnect: true);
      expect(changes, 3);
    },
  );

  test(
    'moves new image requests to the new proxy while the old response finishes',
    () async {
      final oldHeaders = Completer<void>();
      final releaseOldBody = Completer<void>();
      final oldProxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final newProxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serverRequests = <String>[];
      oldProxy.listen((request) async {
        serverRequests.add(request.requestedUri.host);
        request.response.contentLength = 2;
        request.response.add([1]);
        await request.response.flush();
        oldHeaders.complete();
        await releaseOldBody.future;
        request.response.add([2]);
        await request.response.close();
      });
      newProxy.listen((request) async {
        serverRequests.add(request.requestedUri.host);
        request.response.add([3]);
        await request.response.close();
      });
      final previousType = networkSetting.proxyType.value;
      final previousOverrides = HttpOverrides.current;
      addTearDown(() async {
        ExtendedNetworkImageProvider.onNetworkSample = null;
        ExtendedNetworkImageProvider.resetSharedHttpClient();
        HttpOverrides.global = previousOverrides;
        networkSetting.proxyType.value = previousType;
        if (!releaseOldBody.isCompleted) releaseOldBody.complete();
        await Future.wait([
          oldProxy.close(force: true),
          newProxy.close(force: true),
        ]);
      });
      networkSetting.proxyType.value = JProxyType.system;
      int port = oldProxy.port;
      final monitor = SystemProxyMonitor(
        onRouteChanged: ExtendedNetworkImageProvider.resetSharedHttpClient,
        readSettings: () async => SystemProxySettings(http: '127.0.0.1:$port'),
        readInterfaces: () async => '',
      );
      SocksProxy.initProxy(
        findProxy: findProxySettingFunc(() => monitor.settings),
      );
      final samples = <ImageNetworkSample>[];
      ExtendedNetworkImageProvider.onNetworkSample = samples.add;
      await monitor.refresh();

      final provider = ExtendedNetworkImageProvider(
        'http://gallery.invalid/secret?token=secret',
        retries: 0,
        timeLimit: const Duration(seconds: 2),
        printError: false,
      );
      final oldImage = provider.getNetworkImageData();
      await oldHeaders.future.timeout(const Duration(seconds: 2));
      port = newProxy.port;
      await monitor.refresh();
      expect(await provider.getNetworkImageData(), [3]);
      releaseOldBody.complete();
      expect(await oldImage, [1, 2]);
      expect(serverRequests, ['gallery.invalid', 'gallery.invalid']);
      expect(samples, hasLength(1));
      expect(samples.single.origin, 'http://gallery.invalid');
      expect(samples.single.statusCode, 200);
      expect(samples.single.bytes, 1);
    },
  );
}

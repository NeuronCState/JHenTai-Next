import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as p;

typedef _HostImage = ({List<int> bytes, String? mimeType});

void main() {
  const String url = 'https://ehgt.org/t/ab/cd/cover.jpg';
  late Directory cache;
  late int hostRequests;
  late int downloads;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('jh-resolver-lan-');
    hostRequests = 0;
    downloads = 0;
  });
  tearDown(() => cache.delete(recursive: true));

  NativeImageResolver resolver({
    required Future<_HostImage?> Function() host,
    Object? directError,
    bool zeroStorage = false,
  }) => NativeImageResolver(
    cacheDirectoryProvider: () async => cache,
    isZeroStorageMode: () => zeroStorage,
    canAskLanHost: () => true,
    hostHeadStart: const Duration(milliseconds: 50),
    zeroStorageHostTimeout: const Duration(milliseconds: 50),
    lanUrlImageFetcher: (_, _) {
      hostRequests++;
      return host();
    },
    downloadFn: (_, String target, _) async {
      downloads++;
      if (directError != null) {
        throw directError;
      }
      await File(target).writeAsBytes(<int>[1]);
    },
  );

  test('an image on this device needs neither host nor download', () async {
    await File(
      p.join(cache.path, normalizedImageCacheKey(url)),
    ).writeAsBytes(<int>[7]);
    for (final bool zeroStorage in <bool>[false, true]) {
      final NativeImageResolveResult result = await resolver(
        host: () async => null,
        zeroStorage: zeroStorage,
      ).resolveImagePath(url: url);
      expect(await File(result.filePath).readAsBytes(), <int>[7]);
    }
    expect(hostRequests, 0);
    expect(downloads, 0);
  });

  test('an image from the host is stored on this device', () async {
    final NativeImageResolver target = resolver(
      host: () async => (bytes: <int>[2, 3], mimeType: 'image/jpeg'),
    );
    final NativeImageResolveResult first = await target.resolveImagePath(
      url: url,
    );
    expect(await File(first.filePath).readAsBytes(), <int>[2, 3]);
    await target.resolveImagePath(url: url);
    expect(hostRequests, 1);
    expect(downloads, 0);
  });

  test('a silent host is overtaken, cancelled and then skipped', () async {
    LanRequestCancellation? cancellation;
    final NativeImageResolver target = resolver(
      host: () {
        cancellation = LanRequestOptions.current.cancellation;
        return Completer<_HostImage?>().future;
      },
    );
    final NativeImageResolveResult result = await target
        .resolveImagePath(url: url)
        .timeout(const Duration(seconds: 5));
    expect(await File(result.filePath).readAsBytes(), <int>[1]);
    expect(cancellation!.isCancelled, isTrue);
    await target.resolveImagePath(url: 'https://ehgt.org/t/ab/cd/other.jpg');
    expect(hostRequests, 1);
    expect(downloads, 2);
  });

  test('a slow host still delivers when the site is unreachable', () async {
    final NativeImageResolveResult result = await resolver(
      host: () async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return (bytes: <int>[4], mimeType: null);
      },
      directError: const SocketException('blocked'),
    ).resolveImagePath(url: url);
    expect(await File(result.filePath).readAsBytes(), <int>[4]);
  });

  test('fails with the download error when neither source works', () async {
    await expectLater(
      resolver(
        host: () async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return null;
        },
        directError: const SocketException('blocked'),
      ).resolveImagePath(url: url),
      throwsA(isA<SocketException>()),
    );
  });
}

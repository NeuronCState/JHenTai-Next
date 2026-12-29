import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';

void main() {
  test('cachedGalleryToBridgeMap serializes fields accurately', () {
    const CachedGalleryEntry entry = CachedGalleryEntry(
      gid: 424242,
      token: 'abcdef1234',
      title: 'Cached Sample Gallery',
      galleryUrl: 'https://e-hentai.org/g/424242/abcdef1234/',
      category: 'Doujinshi',
      pageCount: 20,
      publishTime: '2026-12-29 12:00',
      coverUrl: 'https://ehgt.org/cover.jpg',
      summaryLanCachedCount: 12,
      hasLanCache: true,
      lanDeviceId: 'peer-1',
      lanDeviceName: 'Mac mini',
    );

    final Map<String, dynamic> map = cachedGalleryToBridgeMap(
      entry,
      retention: const Duration(days: 7),
    );

    expect(map['gid'], 424242);
    expect(map['token'], 'abcdef1234');
    expect(map['title'], 'Cached Sample Gallery');
    expect(map['galleryUrl'], 'https://e-hentai.org/g/424242/abcdef1234/');
    expect(map['category'], 'Doujinshi');
    expect(map['pageCount'], 20);
    expect(map['cachedCount'], 12);
    expect(map['isComplete'], isFalse);
    expect(map['source'], 'lan');
    expect(map['coverUrl'], 'https://ehgt.org/cover.jpg');
    expect(map['lanDeviceId'], 'peer-1');
    expect(map['lanDeviceName'], 'Mac mini');
    expect(map['isMaterializing'], isFalse);
  });
}

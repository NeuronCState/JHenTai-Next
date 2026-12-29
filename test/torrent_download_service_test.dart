import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/service/engine/aria2_downloader.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/torrent_download_service.dart';

void main() {
  group('Aria2TorrentTaskStatus.fromRpcMap', () {
    test('parses bittorrent info name, files, byte counts, and speed', () {
      final status = Aria2TorrentTaskStatus.fromRpcMap(<String, dynamic>{
        'gid': '2089b05ecca3d829',
        'status': 'active',
        'completedLength': '524288',
        'totalLength': '1048576',
        'downloadSpeed': '65536',
        'dir': '/tmp/torrents/sample',
        'bittorrent': <String, dynamic>{
          'info': <String, dynamic>{'name': 'Sample Gallery.zip'},
        },
        'files': <Map<String, dynamic>>[
          <String, dynamic>{'path': '/tmp/torrents/sample/Sample Gallery.zip'},
        ],
      }, fallbackTitle: 'Fallback');

      expect(status.gid, '2089b05ecca3d829');
      expect(status.title, 'Sample Gallery.zip');
      expect(status.status, 'active');
      expect(status.completedBytes, 524288);
      expect(status.totalBytes, 1048576);
      expect(status.downloadSpeed, 65536);
      expect(status.saveDir, '/tmp/torrents/sample');
      expect(status.files, <String>['/tmp/torrents/sample/Sample Gallery.zip']);
      expect(status.errorMessage, isNull);
      expect(status.toBridgeMap()['title'], 'Sample Gallery.zip');
    });

    test('falls back to first file basename then fallbackTitle', () {
      final fromFile = Aria2TorrentTaskStatus.fromRpcMap(<String, dynamic>{
        'gid': 'abc',
        'status': 'complete',
        'completedLength': '10',
        'totalLength': '10',
        'downloadSpeed': '0',
        'dir': '/tmp/d',
        'files': <Map<String, dynamic>>[
          <String, dynamic>{'path': '/tmp/d/chapter1.cbz'},
        ],
      }, fallbackTitle: 'Fallback');
      expect(fromFile.title, 'chapter1.cbz');

      final fromFallback = Aria2TorrentTaskStatus.fromRpcMap(<String, dynamic>{
        'gid': 'def',
        'status': 'waiting',
        'errorMessage': 'tracker timeout',
      }, fallbackTitle: 'Fallback Name');
      expect(fromFallback.title, 'Fallback Name');
      expect(fromFallback.errorMessage, 'tracker timeout');
    });
  });

  group('TorrentDownloadService helpers & persistence', () {
    test('normalizes exhentai torrent URL to ehtracker get URL', () {
      expect(
        TorrentDownloadService.normalizeTorrentUrl(
          'https://exhentai.org/torrent/123/abc.torrent',
        ),
        'https://ehtracker.org/get/123/abc.torrent',
      );
      expect(
        TorrentDownloadService.normalizeTorrentUrl(
          'https://ehtracker.org/get/456/def.torrent',
        ),
        'https://ehtracker.org/get/456/def.torrent',
      );
    });

    test('sanitizes illegal filename characters and enforces fallback', () {
      expect(
        TorrentDownloadService.sanitizeFileName('a/b:c*d?e"f<g>h|i'),
        'a_b_c_d_e_f_g_h_i',
      );
      expect(TorrentDownloadService.sanitizeFileName('   '), 'gallery');
    });

    test('persists tracked tasks across service restart', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp('jh-tor-');
      addTearDown(() => tempDir.delete(recursive: true));

      final Directory saveDir = Directory('${tempDir.path}/42_sample');
      await saveDir.create(recursive: true);
      await File('${saveDir.path}/book.zip').writeAsBytes(<int>[1, 2, 3, 4]);

      final service1 = TorrentDownloadService(
        torrentsRootDirProvider: () => tempDir,
      );
      await service1.recordTaskForTest(
        gid: 'deadbeef00000001',
        title: 'Sample Book',
        saveDir: saveDir.path,
        magnetUrl: 'magnet:?xt=urn:btih:0123456789abcdef',
        galleryId: 42,
      );

      final service2 = TorrentDownloadService(
        torrentsRootDirProvider: () => tempDir,
      );
      final persisted = await service2.readPersistedTasksForTest();
      expect(persisted.length, 1);
      expect(persisted.first['gid'], 'deadbeef00000001');
      expect(persisted.first['title'], 'Sample Book');
      expect(persisted.first['magnetUrl'], 'magnet:?xt=urn:btih:0123456789abcdef');
    });
  });

  group('Aria2DownloadEngine torrent proxy validation', () {
    test('rejects unsupported SOCKS5 proxy explicitly instead of leaking direct', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp('jh-aria-sock-');
      addTearDown(() => tempDir.delete(recursive: true));
      final engine = Aria2DownloadEngine();
      addTearDown(engine.dispose);

      expect(
        () => engine.addMagnetUri(
          magnetUri: 'magnet:?xt=urn:btih:0123456789abcdef',
          saveDir: tempDir,
          proxy: const DownloadProxy.socks(),
        ),
        throwsA(isA<DownloadUnsupportedException>()),
      );
    });
  });

  group('resolveHistoryReadDate', () {
    test('converts UTC ISO-8601 timestamps to local calendar day', () {
      const String utc = '2026-12-28T23:30:00Z';
      final DateTime expectedLocal = DateTime.parse(utc).toLocal();
      expect(
        resolveHistoryReadDate(utc),
        formatHistoryReadDate(expectedLocal),
      );
      expect(resolveHistoryReadDate('2026-12-29 10:00:00.000'), '2026-12-29');
      expect(resolveHistoryReadDate('short'), '');
    });
  });
}

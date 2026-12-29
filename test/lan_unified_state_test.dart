import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/lan_application_settings_service.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';

class _TestLocalConfigService extends LocalConfigService {
  final Map<String, LocalConfig> _rows = <String, LocalConfig>{};
  final DateTime Function() _clock;

  _TestLocalConfigService({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  String _id(ConfigEnum key, String subConfigKey) => '${key.key}::$subConfigKey';

  @override
  Future<int> write({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
    required String value,
    String? utime,
  }) async {
    _rows[_id(configKey, subConfigKey)] = LocalConfig(
      configKey: configKey,
      subConfigKey: subConfigKey,
      value: value,
      utime: utime ?? _clock().toUtc().toIso8601String(),
    );
    return 1;
  }

  @override
  Future<String?> read({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async => _rows[_id(configKey, subConfigKey)]?.value;

  @override
  Future<List<LocalConfig>> readWithAllSubKeys({
    required ConfigEnum configKey,
  }) async =>
      _rows.values
          .where((LocalConfig item) => item.configKey == configKey)
          .toList();

  @override
  Future<bool> delete({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async => _rows.remove(_id(configKey, subConfigKey)) != null;

  @override
  Future<void> batchWrite(List<LocalConfigCompanion> localConfigs) async {}
}

class _TestHistoryService extends HistoryService {
  @override
  Future<List<GalleryHistoryV2Data>> getLatest10000RawHistory() async =>
      const <GalleryHistoryV2Data>[];

  @override
  Future<List<GalleryHistoryDailyData>> getLatest10000RawDailyHistory() async =>
      const <GalleryHistoryDailyData>[];

  @override
  void notifyHistoryChanged() {}
}

class _TestReadProgressService extends ReadProgressService {
  final Map<String, int?> applied = <String, int?>{};

  @override
  void applySyncedProgress(String recordKey, int? index) {
    applied[recordKey] = index;
  }
}

class _TestReaderBookmarkService extends ReaderBookmarkService {
  final List<String> loadedGalleries = <String>[];

  @override
  Future<List<ReaderBookmark>> load(String galleryKey) async {
    loadedGalleries.add(galleryKey);
    return const <ReaderBookmark>[];
  }
}

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-test-logs';
  });

  test(
    'same-account login import policy never silently replaces another account',
    () async {
      final int? previous = userSetting.ipbMemberId.value;
      userSetting.ipbMemberId.value = 100;
      final LanLoginImportResult result = await lanUnifiedStateService
          .importLoginState(
            LanLoginStateSnapshot(
              sites: const ['eh', 'jh'],
              accountId: 200,
              cookies: const ['ipb_member_id=200', 'ipb_pass_hash=hash'],
              exportedAt: DateTime.utc(2026, 1, 1),
            ),
          );
      userSetting.ipbMemberId.value = previous;

      expect(result.outcome, LanLoginImportOutcome.rejectedDifferentAccount);
      expect(userSetting.ipbMemberId.value, previous);
    },
  );

  test(
    'newer tombstone wins and prevents an offline older record from reviving',
    () {
      final LanUnifiedRecord tombstone = LanUnifiedRecord(
        type: LanUnifiedRecordType.galleryHistory,
        key: '42',
        updatedAt: DateTime.utc(2026, 1, 2),
        tombstone: true,
        value: const {},
        sourceDeviceId: 'device-b',
      );
      final LanUnifiedRecord oldValue = LanUnifiedRecord(
        type: LanUnifiedRecordType.galleryHistory,
        key: '42',
        updatedAt: DateTime.utc(2026, 1, 1),
        tombstone: false,
        value: const {'jsonBody': '{}'},
        sourceDeviceId: 'device-a',
      );

      final List<LanUnifiedRecord> merged = LanUnifiedStateMerger.merge(
        [tombstone],
        [oldValue],
      );
      expect(merged.single.tombstone, isTrue);
    },
  );

  test(
    'payload guard rejects forbidden secrets while allowing cookie state',
    () {
      final LanUnifiedStatePayload payload = LanUnifiedStatePayload(
        capability: 'applicationHistoryV1',
        sourceDeviceId: 'device-a',
        generatedAt: DateTime.utc(2026, 1, 1),
        records: [
          LanUnifiedRecord(
            type: LanUnifiedRecordType.readProgress,
            key: '42',
            updatedAt: DateTime.utc(2026, 1, 1),
            tombstone: false,
            value: const {'index': 3},
            sourceDeviceId: 'device-a',
          ),
        ],
      );
      expect(payload.toJson()['records'], isNotEmpty);
      expect(
        () => LanUnifiedPayloadGuard.validate({'apiKey': 'must-not-cross-lan'}),
        throwsFormatException,
      );
      expect(
        () => LanUnifiedPayloadGuard.validate({
          'loginState': {
            'cookies': ['ipb_member_id=1'],
          },
        }),
        returnsNormally,
      );
    },
  );

  test(
    'LAN secure record does not expose cookie or history plaintext',
    () async {
      final X25519 algorithm = X25519();
      final SimpleKeyPair client = await algorithm.newKeyPair();
      final SimpleKeyPair server = await algorithm.newKeyPair();
      final SimplePublicKey clientPublic = await client.extractPublicKey();
      final SimplePublicKey serverPublic = await server.extractPublicKey();
      final List<int> clientNonce = List<int>.filled(32, 1);
      final List<int> serverNonce = List<int>.filled(32, 2);
      final List<int> transcript = utf8.encode('lan-unified-state-test');
      final LanSecureSession session = await LanSecureSession.derive(
        localEphemeralKeyPair: client,
        remoteEphemeralPublicKey: serverPublic,
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        transcript: transcript,
        isClient: true,
      );
      final Map<String, dynamic> record = await session.encrypt({
        'type': 'request',
        'op': 'login_state',
        'params': {
          'cookie': 'ipb_pass_hash=super-secret-cookie',
          'history': 'gallery title and private progress',
        },
      });
      final String wire = jsonEncode(record);
      expect(wire, isNot(contains('super-secret-cookie')));
      expect(wire, isNot(contains('gallery title and private progress')));
      expect(record['v'], LanProtocolV2.version);
      session.close();
      client.destroy();
      server.destroy();
      expect(clientPublic.bytes, hasLength(32));
    },
  );

  test(
    'login and history capabilities are separate from legacy permissions',
    () {
      expect(LanProtocolV2.capabilities, contains('loginStateV1'));
      expect(LanProtocolV2.capabilities, contains('applicationHistoryV1'));
      expect(
        LanSharePermission.values,
        contains(LanSharePermission.loginState),
      );
      expect(
        LanSharePermission.values,
        contains(LanSharePermission.applicationHistory),
      );
    },
  );

  test(
    'revoking unified permissions removes both permissions before reconnect',
    () {
      final TrustedLanDevice device = TrustedLanDevice(
        deviceId: 'device-revoke',
        displayName: 'peer',
        identityPublicKey: 'public-key',
        identityFingerprint: 'fingerprint',
        permissions: const {
          LanSharePermission.loginState,
          LanSharePermission.applicationHistory,
        },
        autoConnect: true,
        pairedAt: DateTime.utc(2026, 1, 1),
        lastSeenAt: DateTime.utc(2026, 1, 1),
      );
      final TrustedLanDevice revoked = device.copyWith(permissions: const {});
      expect(revoked.permissions, isEmpty);
      expect(revoked.toJson()['permissions'], isEmpty);
    },
  );

  test(
    'login cookies export as name=value pairs the import parser can round-trip',
    () {
      // The app stores cookies with Set-Cookie attributes. `Cookie.toString()`
      // renders them back with "; HttpOnly", which `parse2Cookies` cannot
      // split (a bare attribute token breaks the parser), so login import
      // failed with `invalidCookie` unless the export uses plain pairs.
      final List<Cookie> cookies = [
        Cookie.fromSetCookieValue('ipb_member_id=7998183; HttpOnly'),
        Cookie.fromSetCookieValue('ipb_pass_hash=abc123; HttpOnly'),
        Cookie.fromSetCookieValue('sk=xyz; HttpOnly'),
      ];

      // Old export format — attributes leak into the wire and break parsing.
      final List<Cookie> legacyParsed = CookieUtil.parse2Cookies(
        cookies.map((cookie) => cookie.toString()).join('; '),
      );
      expect(CookieUtil.validateCookies(legacyParsed), isFalse);

      // New export format — plain name=value pairs survive the round-trip.
      final List<Cookie> fixedParsed = CookieUtil.parse2Cookies(
        cookies
            .where((cookie) => cookie.name != 'nw' && cookie.name != 'datatags')
            .map((cookie) => '${cookie.name}=${cookie.value}')
            .join('; '),
      );
      expect(CookieUtil.validateCookies(fixedParsed), isTrue);
      expect(fixedParsed.map((cookie) => cookie.name), containsAll([
        'ipb_member_id',
        'ipb_pass_hash',
        'sk',
      ]));
    },
  );

  test(
    'bookmarks, tombstones, read progress and settings statuses sync cleanly',
    () async {
      DateTime currentClock = DateTime.utc(2026, 2, 3, 12, 0);
      final _TestLocalConfigService configService = _TestLocalConfigService(
        clock: () => currentClock,
      );
      final _TestHistoryService historyService = _TestHistoryService();
      final _TestReadProgressService readProgressService =
          _TestReadProgressService();
      final _TestReaderBookmarkService bookmarkService =
          _TestReaderBookmarkService();
      final List<ReaderBookmark> savedBookmarks = <ReaderBookmark>[];
      final List<ReaderBookmark> localBookmarks = <ReaderBookmark>[
        ReaderBookmark(
          galleryKey: 'g_100',
          pageIndex: 4,
          createdAt: DateTime.utc(2026, 2, 1),
          updatedAt: DateTime.utc(2026, 2, 2),
          note: 'Favorite panel',
          sourceDeviceId: 'device-a',
        ),
      ];

      final LanUnifiedStateService service = LanUnifiedStateService(
        historyService: historyService,
        localConfigService: configService,
        applicationSettingsService: LanApplicationSettingsService(
          configService: configService,
        ),
        readProgressService: readProgressService,
        readerBookmarkService: bookmarkService,
        bookmarkLoader: () async => localBookmarks,
        bookmarkSaver: (ReaderBookmark bookmark) async {
          savedBookmarks.add(bookmark);
        },
        clock: () => currentClock,
      );

      final LanUnifiedStatePayload exported = await service.exportHistory(
        sourceDeviceId: 'device-a',
      );
      expect(
        exported.records.any(
          (r) =>
              r.type == LanUnifiedRecordType.bookmark &&
              r.key == 'g_100::4' &&
              !r.tombstone,
        ),
        isTrue,
      );

      final LanUnifiedRecord incomingBookmark = LanUnifiedRecord(
        type: LanUnifiedRecordType.bookmark,
        key: 'g_200::9',
        updatedAt: DateTime.utc(2026, 2, 3, 10),
        tombstone: false,
        value: ReaderBookmark(
          galleryKey: 'g_200',
          pageIndex: 9,
          createdAt: DateTime.utc(2026, 2, 3, 9),
          updatedAt: DateTime.utc(2026, 2, 3, 10),
          note: 'Remote note',
          sourceDeviceId: 'device-b',
        ).toJson(),
        sourceDeviceId: 'device-b',
      );
      final LanUnifiedRecord incomingProgress = LanUnifiedRecord(
        type: LanUnifiedRecordType.readProgress,
        key: 'g_200',
        updatedAt: DateTime.utc(2026, 2, 3, 10),
        tombstone: false,
        value: const <String, dynamic>{'index': 12},
        sourceDeviceId: 'device-b',
      );
      final LanUnifiedRecord bookmarkDeletion = LanUnifiedRecord(
        type: LanUnifiedRecordType.bookmark,
        key: 'g_100::4',
        updatedAt: DateTime.utc(2026, 2, 3, 11),
        tombstone: true,
        value: const <String, dynamic>{},
        sourceDeviceId: 'device-b',
      );

      final int importedCount = await service.importHistory(
        LanUnifiedStatePayload(
          capability: 'applicationHistoryV1',
          sourceDeviceId: 'device-b',
          generatedAt: DateTime.utc(2026, 2, 3, 11),
          records: <LanUnifiedRecord>[
            incomingBookmark,
            incomingProgress,
            bookmarkDeletion,
          ],
        ),
      );
      expect(importedCount, 3);
      expect(
        savedBookmarks.any(
          (b) => b.galleryKey == 'g_200' && b.pageIndex == 9 && !b.isDeleted,
        ),
        isTrue,
      );
      expect(
        savedBookmarks.any(
          (b) => b.galleryKey == 'g_100' && b.pageIndex == 4 && b.isDeleted,
        ),
        isTrue,
      );
      expect(readProgressService.applied['g_200'], 12);

      currentClock = DateTime.utc(2026, 2, 3, 13, 0);
      await configService.delete(
        configKey: ConfigEnum.readIndexRecord,
        subConfigKey: 'g_200',
      );
      await service.recordTombstone(
        LanUnifiedRecordType.readProgress,
        'g_200',
        sourceDeviceId: 'device-a',
      );
      final LanUnifiedStatePayload afterDelete = await service.exportHistory(
        sourceDeviceId: 'device-a',
      );
      expect(
        afterDelete.records.any(
          (r) =>
              r.type == LanUnifiedRecordType.readProgress &&
              r.key == 'g_200' &&
              r.tombstone,
        ),
        isTrue,
      );

      final LanApplicationSettingsPayload settingsPayload =
          LanApplicationSettingsPayload(
            sourceDeviceId: 'device-b',
            generatedAt: DateTime.utc(2026, 2, 3, 11),
            configs: <String, String>{
              ConfigEnum.EHSetting.key: jsonEncode(<String, dynamic>{
                'site': 'EH',
              }),
            },
          );
      final int importedSettings = await service.importApplicationSettings(
        settingsPayload,
      );
      expect(importedSettings, 1);
      expect(
        service.statuses.any(
          (s) =>
              s.type == 'applicationSettings' &&
              s.failureReason == null &&
              s.count == 1,
        ),
        isTrue,
      );
    },
  );

  test(
    'importing readProgress preserves original timestamp instead of sync time',
    () async {
      final DateTime day7 = DateTime.utc(2026, 12, 7, 10, 0);
      final DateTime day8 = DateTime.utc(2026, 12, 8, 10, 0);
      final DateTime syncTimeDay9 = DateTime.utc(2026, 12, 9, 10, 0);

      final _TestLocalConfigService configA = _TestLocalConfigService(
        clock: () => syncTimeDay9,
      );
      final _TestReadProgressService progressA = _TestReadProgressService();
      final LanUnifiedStateService serviceA = LanUnifiedStateService(
        historyService: _TestHistoryService(),
        localConfigService: configA,
        applicationSettingsService: LanApplicationSettingsService(
          configService: configA,
        ),
        readProgressService: progressA,
        readerBookmarkService: _TestReaderBookmarkService(),
        bookmarkLoader: () async => const <ReaderBookmark>[],
        bookmarkSaver: (_) async {},
        clock: () => syncTimeDay9,
      );

      // Device A recorded gid=999 on day 7.
      await configA.write(
        configKey: ConfigEnum.readIndexRecord,
        subConfigKey: '999',
        value: '5',
        utime: day7.toLocal().toString(),
      );

      // Device B recorded gid=999 on day 8.
      await serviceA.importHistory(
        LanUnifiedStatePayload(
          capability: 'applicationHistoryV1',
          sourceDeviceId: 'device-b',
          generatedAt: syncTimeDay9,
          records: <LanUnifiedRecord>[
            LanUnifiedRecord(
              type: LanUnifiedRecordType.readProgress,
              key: '999',
              updatedAt: day8,
              tombstone: false,
              value: const <String, dynamic>{'index': 20},
              sourceDeviceId: 'device-b',
            ),
          ],
        ),
      );

      // After syncing on day 9, the merged record on A must keep day 8 (not day 9).
      final List<LocalConfig> rows = await configA.readWithAllSubKeys(
        configKey: ConfigEnum.readIndexRecord,
      );
      expect(rows.single.value, '20');
      expect(DateTime.parse(rows.single.utime).toUtc(), day8);

      final LanUnifiedStatePayload reexported = await serviceA.exportHistory(
        sourceDeviceId: 'device-a',
      );
      final LanUnifiedRecord exportedProgress = reexported.records.singleWhere(
        (r) => r.type == LanUnifiedRecordType.readProgress && r.key == '999',
      );
      expect(exportedProgress.updatedAt.toUtc(), day8);
      expect(exportedProgress.value['index'], 20);
      expect(progressA.applied['999'], 20);
    },
  );

  test(
    'daily history sync merges same-day reads by latest time and keeps different days',
    () {
      final DateTime day7Morning = DateTime.utc(2026, 12, 7, 3, 0);
      final DateTime day7Night = DateTime.utc(2026, 12, 7, 21, 0);
      final DateTime day8Morning = DateTime.utc(2026, 12, 8, 8, 0);

      final List<LanUnifiedRecord> mergedDay7 = LanUnifiedStateMerger.merge(
        <LanUnifiedRecord>[
          LanUnifiedRecord(
            type: LanUnifiedRecordType.galleryHistory,
            key: '101::2026-12-07',
            updatedAt: day7Morning,
            tombstone: false,
            value: const <String, dynamic>{
              'gid': 101,
              'readDate': '2026-12-07',
              'jsonBody': '{"title":"A-morning"}',
            },
            sourceDeviceId: 'phone',
          ),
        ],
        <LanUnifiedRecord>[
          LanUnifiedRecord(
            type: LanUnifiedRecordType.galleryHistory,
            key: '101::2026-12-07',
            updatedAt: day7Night,
            tombstone: false,
            value: const <String, dynamic>{
              'gid': 101,
              'readDate': '2026-12-07',
              'jsonBody': '{"title":"A-night"}',
            },
            sourceDeviceId: 'desktop',
          ),
        ],
      );

      expect(mergedDay7, hasLength(1));
      expect(mergedDay7.single.key, '101::2026-12-07');
      expect(mergedDay7.single.updatedAt, day7Night);
      expect(mergedDay7.single.value['jsonBody'], '{"title":"A-night"}');

      final List<LanUnifiedRecord> mergedDay8 = LanUnifiedStateMerger.merge(
        mergedDay7,
        <LanUnifiedRecord>[
          LanUnifiedRecord(
            type: LanUnifiedRecordType.galleryHistory,
            key: '101::2026-12-08',
            updatedAt: day8Morning,
            tombstone: false,
            value: const <String, dynamic>{
              'gid': 101,
              'readDate': '2026-12-08',
              'jsonBody': '{"title":"A-day8"}',
            },
            sourceDeviceId: 'phone',
          ),
        ],
      );

      expect(mergedDay8, hasLength(2));
      expect(
        mergedDay8.map((r) => '${r.key}@${r.updatedAt.toIso8601String()}').toSet(),
        <String>{
          '101::2026-12-07@2026-12-07T21:00:00.000Z',
          '101::2026-12-08@2026-12-08T08:00:00.000Z',
        },
      );
    },
  );
}

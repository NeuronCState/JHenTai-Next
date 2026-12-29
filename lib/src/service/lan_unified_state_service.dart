import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart' hide Value;
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/dao/reader_bookmark_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/lan_application_settings_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

LanUnifiedStateService lanUnifiedStateService = LanUnifiedStateService();

class LanUnifiedStateService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  static const String statusChangedId = 'lanUnifiedStateStatus';
  static const String _stateConfigPrefix = 'record::';

  final HistoryService _historyService;
  final LocalConfigService _localConfigService;
  final LanApplicationSettingsService _applicationSettingsService;
  final ReadProgressService _readProgressService;
  final ReaderBookmarkService _readerBookmarkService;
  final Future<List<ReaderBookmark>> Function()? _bookmarkLoaderOverride;
  final Future<void> Function(ReaderBookmark bookmark)? _bookmarkSaverOverride;
  final DateTime Function() _clock;
  final List<LanUnifiedSyncStatus> statuses = <LanUnifiedSyncStatus>[];

  LanUnifiedStateService({
    HistoryService? historyService,
    LocalConfigService? localConfigService,
    LanApplicationSettingsService? applicationSettingsService,
    ReadProgressService? readProgressService,
    ReaderBookmarkService? readerBookmarkService,
    Future<List<ReaderBookmark>> Function()? bookmarkLoader,
    Future<void> Function(ReaderBookmark bookmark)? bookmarkSaver,
    DateTime Function()? clock,
  }) : _historyService = historyService ?? historyServiceGlobal,
       _localConfigService = localConfigService ?? localConfigServiceGlobal,
       _applicationSettingsService =
           applicationSettingsService ?? lanApplicationSettingsService,
       _readProgressService = readProgressService ?? readProgressServiceGlobal,
       _readerBookmarkService =
           readerBookmarkService ?? readerBookmarkServiceGlobal,
       _bookmarkLoaderOverride = bookmarkLoader,
       _bookmarkSaverOverride = bookmarkSaver,
       _clock = clock ?? DateTime.now;

  @override
  List<JHLifeCircleBean> get initDependencies => [
    _historyService,
    _localConfigService,
    _readProgressService,
    ehRequest,
    userSetting,
  ];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> recordTombstone(
    LanUnifiedRecordType type,
    String key, {
    String sourceDeviceId = 'local',
  }) async {
    final LanUnifiedRecord tombstone = LanUnifiedRecord(
      type: type,
      key: key,
      updatedAt: _clock().toUtc(),
      tombstone: true,
      value: const <String, dynamic>{},
      sourceDeviceId: sourceDeviceId,
    );
    await _localConfigService.write(
      configKey: ConfigEnum.lanUnifiedState,
      subConfigKey: '$_stateConfigPrefix${tombstone.storageKey}',
      value: jsonEncode(tombstone.toJson()),
    );
  }

  Future<LanUnifiedStatePayload> exportHistory({
    required String sourceDeviceId,
    Iterable<LanUnifiedRecord> bookmarks = const <LanUnifiedRecord>[],
  }) async {
    try {
      final List<LanUnifiedRecord> current = await _readCurrentRecords(
        sourceDeviceId,
      );
      final List<LanUnifiedRecord> persistedBookmarks =
          await _readLocalBookmarkRecords(sourceDeviceId);
      final List<LanUnifiedRecord> stored = await _readStoredRecords();
      final List<LanUnifiedRecord> records = LanUnifiedStateMerger.merge(
        current,
        <LanUnifiedRecord>[...stored, ...persistedBookmarks, ...bookmarks],
      );
      final LanUnifiedStatePayload payload = LanUnifiedStatePayload(
        capability: 'applicationHistoryV1',
        sourceDeviceId: sourceDeviceId,
        generatedAt: _clock().toUtc(),
        records: records,
      );
      payload.toJson();
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'applicationHistory',
        count: records.length,
      );
      log.info(
        'LAN export history: ${records.length} records for $sourceDeviceId',
      );
      return payload;
    } on Object catch (error) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'applicationHistory',
        count: 0,
        failureReason: _safeFailure(error),
      );
      log.warning('LAN export history failed: $error');
      rethrow;
    }
  }

  Future<int> importHistory(LanUnifiedStatePayload payload) async {
    if (payload.capability != 'applicationHistoryV1') {
      throw const FormatException('LAN payload is not application history');
    }
    payload.toJson();
    try {
      final List<LanUnifiedRecord> localBookmarks =
          await _readLocalBookmarkRecords('local');
      final List<LanUnifiedRecord> merged = LanUnifiedStateMerger.merge(
        <LanUnifiedRecord>[
          ...await _readCurrentRecords('local'),
          ...localBookmarks,
          ...await _readStoredRecords(),
        ],
        payload.records,
      );
      final List<GalleryHistoryV2Data> galleries = <GalleryHistoryV2Data>[];
      final List<GalleryHistoryDailyData> dailyGalleries =
          <GalleryHistoryDailyData>[];
      final Set<String> updatedBookmarkGalleries = <String>{};
      for (final LanUnifiedRecord record in merged) {
        try {
          await _materializeRecord(
            record,
            galleries,
            dailyGalleries,
            updatedBookmarkGalleries: updatedBookmarkGalleries,
          );
        } on Object catch (error) {
          log.warning(
            'LAN skip malformed unified record ${record.storageKey}: $error',
          );
        }
      }
      if (galleries.isNotEmpty) {
        await GalleryHistoryDao.batchReplaceHistory(galleries);
      }
      if (dailyGalleries.isNotEmpty) {
        await GalleryHistoryDao.batchUpsertDailyHistory(dailyGalleries);
      }
      for (final String galleryKey in updatedBookmarkGalleries) {
        await _readerBookmarkService.load(galleryKey);
      }
      final bool containsHistoryRecord = merged.any(
        (record) => record.type == LanUnifiedRecordType.galleryHistory,
      );
      if (containsHistoryRecord) {
        _historyService.notifyHistoryChanged();
      }
      _recordStatus(
        sourceDeviceId: payload.sourceDeviceId,
        type: 'applicationHistory',
        count: payload.records.length,
      );
      log.info(
        'LAN import history: ${payload.records.length} records from '
        '${payload.sourceDeviceId}',
      );
      return payload.records.length;
    } on Object catch (error) {
      _recordStatus(
        sourceDeviceId: payload.sourceDeviceId,
        type: 'applicationHistory',
        count: 0,
        failureReason: _safeFailure(error),
      );
      log.warning('LAN import history failed: $error');
      rethrow;
    }
  }

  Future<LanApplicationSettingsPayload> exportApplicationSettings({
    required String sourceDeviceId,
  }) async {
    try {
      final LanApplicationSettingsPayload payload =
          await _applicationSettingsService.exportSettings(
            sourceDeviceId: sourceDeviceId,
            generatedAt: _clock().toUtc(),
          );
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'applicationSettings',
        count: payload.configs.length,
      );
      return payload;
    } on Object catch (error) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'applicationSettings',
        count: 0,
        failureReason: _safeFailure(error),
      );
      log.warning('LAN export application settings failed: $error');
      rethrow;
    }
  }

  Future<int> importApplicationSettings(
    LanApplicationSettingsPayload payload,
  ) async {
    try {
      final int imported = await _applicationSettingsService.importSettings(
        payload,
      );
      _recordStatus(
        sourceDeviceId: payload.sourceDeviceId,
        type: 'applicationSettings',
        count: imported,
      );
      log.info(
        'LAN import application settings: $imported configs from '
        '${payload.sourceDeviceId}',
      );
      return imported;
    } on Object catch (error) {
      _recordStatus(
        sourceDeviceId: payload.sourceDeviceId,
        type: 'applicationSettings',
        count: 0,
        failureReason: _safeFailure(error),
      );
      log.warning('LAN import application settings failed: $error');
      rethrow;
    }
  }

  Future<LanLoginStateSnapshot?> exportLoginState({
    required String sourceDeviceId,
  }) async {
    if (!userSetting.hasLoggedIn()) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 0,
        failureReason: 'source_not_logged_in',
      );
      log.info('LAN export login state skipped: source not logged in');
      return null;
    }
    final List<Cookie> cookies = ehRequest.cookies.toList();
    if (!CookieUtil.validateCookies(cookies)) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 0,
        failureReason: 'source_cookie_invalid',
      );
      log.warning('LAN export login state skipped: source cookie invalid');
      return null;
    }
    final LanLoginStateSnapshot snapshot = LanLoginStateSnapshot(
      sites: const <String>['eh', 'jh'],
      accountId: userSetting.ipbMemberId.value!,
      cookies:
          cookies
              .where(
                (cookie) => cookie.name != 'nw' && cookie.name != 'datatags',
              )
              // `Cookie.toString()` renders attributes like "; HttpOnly",
              // which the import side's `parse2Cookies` cannot round-trip.
              // Export plain name=value pairs instead.
              .map((cookie) => '${cookie.name}=${cookie.value}')
              .toList(),
      exportedAt: _clock().toUtc(),
      userName: userSetting.userName.value,
      nickName: userSetting.nickName.value,
      avatarImgUrl: userSetting.avatarImgUrl.value,
    );
    _recordStatus(sourceDeviceId: sourceDeviceId, type: 'loginState', count: 1);
    log.info(
      'LAN export login state: account ${snapshot.accountId}, '
      '${snapshot.cookies.length} cookies for $sourceDeviceId',
    );
    return snapshot;
  }

  Future<LanLoginImportResult> importLoginState(
    LanLoginStateSnapshot snapshot, {
    String sourceDeviceId = '',
  }) async {
    final String incomingAccount = snapshot.accountId.toString();
    final String? currentAccount = userSetting.ipbMemberId.value?.toString();
    if (currentAccount != null && currentAccount != incomingAccount) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 0,
        failureReason: 'different_account',
      );
      log.warning(
        'LAN import login state rejected: incoming account $incomingAccount '
        'differs from local $currentAccount',
      );
      return const LanLoginImportResult(
        LanLoginImportOutcome.rejectedDifferentAccount,
        failureReason: 'different_account',
      );
    }
    final List<Cookie> incomingCookies;
    try {
      incomingCookies = CookieUtil.parse2Cookies(snapshot.cookies.join('; '));
      if (snapshot.accountId <= 0 ||
          !CookieUtil.validateCookies(incomingCookies)) {
        throw const FormatException('Invalid login cookie');
      }
    } on Object catch (error) {
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 0,
        failureReason: 'invalid_cookie',
      );
      log.warning(
        'LAN import login state rejected: invalid cookie '
        '(account ${snapshot.accountId})',
      );
      log.trace(error);
      return const LanLoginImportResult(
        LanLoginImportOutcome.invalidCookie,
        failureReason: 'invalid_cookie',
      );
    }

    final List<Cookie> oldCookies = ehRequest.cookies.toList();
    try {
      await ehRequest.storeEHCookies(incomingCookies);
      log.info(
        'LAN import login state: revalidating account ${snapshot.accountId} '
        'against EH forums',
      );
      // Best-effort revalidation: the whole point of LAN login sync is that an
      // offline device adopts a trusted peer's session. If the forums request
      // fails because the network is unreachable (offline phone, Cloudflare
      // block), adopt the peer's cookies anyway — they were exported from a
      // trusted, logged-in host. Only a *reachable* page that proves the
      // cookies are invalid (profile == null) rejects the import.
      Map<String, String?>? profile;
      try {
        profile = await ehRequest.requestForum(
          snapshot.accountId,
          EHSpiderParser.profilePage2UserInfo,
        );
      } on Object catch (error) {
        log.warning(
          'LAN import login state revalidation unavailable '
          '(offline/blocked), adopting trusted peer cookies anyway: $error',
        );
        profile = const <String, String?>{};
      }
      if (profile == null) {
        throw const FormatException('Cookie revalidation failed');
      }
      final String passHash =
          incomingCookies
              .firstWhere((cookie) => cookie.name == 'ipb_pass_hash')
              .value;
      final String displayName =
          profile['userName'] ?? snapshot.userName ?? 'EHUser';
      final String nickName =
          profile['nickName'] ?? snapshot.nickName ?? displayName;
      final String? avatarImgUrl =
          profile['avatarImgUrl'] ?? snapshot.avatarImgUrl;
      await userSetting.saveUserInfo(
        userName: displayName,
        ipbMemberId: snapshot.accountId,
        ipbPassHash: passHash,
      );
      await userSetting.saveUserNameAndAvatarAndNickName(
        userName: displayName,
        avatarImgUrl: avatarImgUrl,
        nickName: nickName,
      );
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 1,
        failureReason: currentAccount == null ? null : 'refreshed',
      );
      log.info(
        'LAN import login state ${currentAccount == null ? 'imported' : 'refreshed'}: '
        'account ${snapshot.accountId}, user $displayName',
      );
      return LanLoginImportResult(
        currentAccount == null
            ? LanLoginImportOutcome.imported
            : LanLoginImportOutcome.refreshed,
      );
    } on Object catch (error) {
      await ehRequest.removeAllCookies();
      if (oldCookies.isNotEmpty) {
        await ehRequest.storeEHCookies(oldCookies);
      }
      _recordStatus(
        sourceDeviceId: sourceDeviceId,
        type: 'loginState',
        count: 0,
        failureReason: _safeFailure(error),
      );
      log.warning(
        'LAN import login state failed, cookies rolled back: '
        '${_safeFailure(error)}',
      );
      return LanLoginImportResult(
        LanLoginImportOutcome.invalidCookie,
        failureReason: _safeFailure(error),
      );
    }
  }

  Future<void> saveBookmarkRecord(LanUnifiedRecord record) async {
    if (record.type != LanUnifiedRecordType.bookmark) {
      throw ArgumentError.value(record.type, 'record', 'Expected bookmark');
    }
    await _localConfigService.write(
      configKey: ConfigEnum.lanUnifiedState,
      subConfigKey: '$_stateConfigPrefix${record.storageKey}',
      value: jsonEncode(record.toJson()),
    );
  }

  Future<List<LanUnifiedRecord>> _readCurrentRecords(
    String sourceDeviceId,
  ) async {
    final List<LanUnifiedRecord> records = <LanUnifiedRecord>[];
    final List<GalleryHistoryV2Data> histories =
        await _historyService.getLatest10000RawHistory();
    for (final GalleryHistoryV2Data history in histories) {
      records.add(
        LanUnifiedRecord(
          type: LanUnifiedRecordType.galleryHistory,
          key: history.gid.toString(),
          updatedAt: _parseTime(history.lastReadTime),
          tombstone: false,
          value: <String, dynamic>{'jsonBody': history.jsonBody},
          sourceDeviceId: sourceDeviceId,
        ),
      );
    }
    final List<GalleryHistoryDailyData> dailyHistories =
        await _historyService.getLatest10000RawDailyHistory();
    for (final GalleryHistoryDailyData daily in dailyHistories) {
      records.add(
        LanUnifiedRecord(
          type: LanUnifiedRecordType.galleryHistory,
          key: '${daily.gid}::${daily.readDate}',
          updatedAt: _parseTime(daily.lastReadTime),
          tombstone: false,
          value: <String, dynamic>{
            'gid': daily.gid,
            'readDate': daily.readDate,
            'jsonBody': daily.jsonBody,
          },
          sourceDeviceId: sourceDeviceId,
        ),
      );
    }
    final List<LocalConfig> progress = await _localConfigService
        .readWithAllSubKeys(configKey: ConfigEnum.readIndexRecord);
    for (final LocalConfig item in progress) {
      final int? index = int.tryParse(item.value);
      if (index == null || item.subConfigKey.isEmpty) {
        continue;
      }
      records.add(
        LanUnifiedRecord(
          type: LanUnifiedRecordType.readProgress,
          key: item.subConfigKey,
          updatedAt: _parseTime(item.utime),
          tombstone: false,
          value: <String, dynamic>{'index': index},
          sourceDeviceId: sourceDeviceId,
        ),
      );
    }
    return records;
  }

  Future<List<LanUnifiedRecord>> _readLocalBookmarkRecords(
    String sourceDeviceId,
  ) async {
    final List<ReaderBookmark> bookmarks;
    try {
      if (_bookmarkLoaderOverride != null) {
        bookmarks = await _bookmarkLoaderOverride();
      } else {
        final List<ReaderBookmarkTableData> rows =
            await ReaderBookmarkDao.selectAll();
        bookmarks = rows
            .map(
              (row) => ReaderBookmark(
                galleryKey: row.galleryKey,
                pageIndex: row.pageIndex,
                createdAt: DateTime.parse(row.createdAt),
                updatedAt: DateTime.parse(row.updatedAt),
                note: row.note,
                sourceDeviceId: row.sourceDeviceId,
                deletedAt:
                    row.deletedAt == null
                        ? null
                        : DateTime.parse(row.deletedAt!),
              ),
            )
            .toList(growable: false);
      }
    } on Object {
      return const <LanUnifiedRecord>[];
    }
    return bookmarks
        .map(
          (ReaderBookmark bookmark) => LanUnifiedRecord(
            type: LanUnifiedRecordType.bookmark,
            key: '${bookmark.galleryKey}::${bookmark.pageIndex}',
            updatedAt: bookmark.updatedAt.toUtc(),
            tombstone: bookmark.isDeleted,
            value: bookmark.toJson(),
            sourceDeviceId: bookmark.sourceDeviceId ?? sourceDeviceId,
          ),
        )
        .toList(growable: false);
  }

  Future<List<LanUnifiedRecord>> _readStoredRecords() async {
    final List<LocalConfig> items = await _localConfigService
        .readWithAllSubKeys(configKey: ConfigEnum.lanUnifiedState);
    return items
        .where((item) => item.subConfigKey.startsWith(_stateConfigPrefix))
        .map((item) {
          try {
            return LanUnifiedRecord.fromJson(
              jsonDecode(item.value) as Map<String, dynamic>,
            );
          } on Object {
            return null;
          }
        })
        .whereType<LanUnifiedRecord>()
        .toList();
  }

  Future<void> _materializeRecord(
    LanUnifiedRecord record,
    List<GalleryHistoryV2Data> galleries,
    List<GalleryHistoryDailyData> dailyGalleries, {
    required Set<String> updatedBookmarkGalleries,
  }) async {
    if (record.type == LanUnifiedRecordType.galleryHistory) {
      final int sepIndex = record.key.indexOf('::');
      if (sepIndex > 0) {
        final int? gid = int.tryParse(record.key.substring(0, sepIndex));
        final String readDate = record.key.substring(sepIndex + 2);
        final String? jsonBody = record.value['jsonBody'] as String?;
        if (gid == null ||
            readDate.isEmpty ||
            (jsonBody == null && !record.tombstone)) {
          throw const FormatException('Invalid daily gallery history record');
        }
        if (record.tombstone) {
          await GalleryHistoryDao.deleteDailyHistory(gid, readDate);
        } else {
          dailyGalleries.add(
            GalleryHistoryDailyData(
              gid: gid,
              readDate: readDate,
              jsonBody: jsonBody!,
              lastReadTime: record.updatedAt.toLocal().toString(),
            ),
          );
        }
      } else {
        final int? gid = int.tryParse(record.key);
        final String? jsonBody = record.value['jsonBody'] as String?;
        if (gid == null || (jsonBody == null && !record.tombstone)) {
          throw const FormatException('Invalid gallery history record');
        }
        if (record.tombstone) {
          await GalleryHistoryDao.deleteHistory(gid);
        } else {
          final DateTime localTime = record.updatedAt.toLocal();
          final String timestamp = localTime.toString();
          galleries.add(
            GalleryHistoryV2Data(
              gid: gid,
              jsonBody: jsonBody!,
              // Match HistoryService.record()'s local DateTime.toString() format
              // so SQLite lexicographical ordering stays consistent across records.
              lastReadTime: timestamp,
            ),
          );
          final String readDate = formatHistoryReadDate(localTime);
          if (readDate.isNotEmpty) {
            dailyGalleries.add(
              GalleryHistoryDailyData(
                gid: gid,
                readDate: readDate,
                jsonBody: jsonBody,
                lastReadTime: timestamp,
              ),
            );
          }
        }
      }
    } else if (record.type == LanUnifiedRecordType.readProgress) {
      if (record.tombstone) {
        await _localConfigService.delete(
          configKey: ConfigEnum.readIndexRecord,
          subConfigKey: record.key,
        );
        _readProgressService.applySyncedProgress(record.key, null);
      } else {
        final int? index = (record.value['index'] as num?)?.toInt();
        if (index == null) {
          throw const FormatException('Invalid read progress record');
        }
        await _localConfigService.write(
          configKey: ConfigEnum.readIndexRecord,
          subConfigKey: record.key,
          value: index.toString(),
          utime: record.updatedAt.toLocal().toString(),
        );
        _readProgressService.applySyncedProgress(record.key, index);
      }
    } else if (record.type == LanUnifiedRecordType.bookmark) {
      final ReaderBookmark parsed = _bookmarkFromRecord(record);
      if (_bookmarkSaverOverride != null) {
        await _bookmarkSaverOverride(parsed);
      } else {
        await _readerBookmarkService.mergeSynced(parsed);
        updatedBookmarkGalleries.add(parsed.galleryKey);
      }
    }
    await _localConfigService.write(
      configKey: ConfigEnum.lanUnifiedState,
      subConfigKey: '$_stateConfigPrefix${record.storageKey}',
      value: jsonEncode(record.toJson()),
    );
  }

  ReaderBookmark _bookmarkFromRecord(LanUnifiedRecord record) {
    if (record.value.containsKey('galleryKey') &&
        record.value.containsKey('pageIndex')) {
      final ReaderBookmark parsed = ReaderBookmark.fromJson(record.value);
      if (record.tombstone && !parsed.isDeleted) {
        return parsed.copyWith(
          updatedAt: record.updatedAt.toUtc(),
          deletedAt: record.updatedAt.toUtc(),
        );
      }
      return parsed;
    }
    final int sep = record.key.lastIndexOf('::');
    if (sep <= 0) {
      throw const FormatException('Invalid bookmark record key');
    }
    final String galleryKey = record.key.substring(0, sep);
    final int? pageIndex = int.tryParse(record.key.substring(sep + 2));
    if (pageIndex == null) {
      throw const FormatException('Invalid bookmark page index');
    }
    return ReaderBookmark(
      galleryKey: galleryKey,
      pageIndex: pageIndex,
      createdAt: record.updatedAt.toUtc(),
      updatedAt: record.updatedAt.toUtc(),
      sourceDeviceId: record.sourceDeviceId,
      deletedAt: record.tombstone ? record.updatedAt.toUtc() : null,
    );
  }

  DateTime _parseTime(String value) =>
      DateTime.tryParse(value)?.toUtc() ??
      DateTime.fromMicrosecondsSinceEpoch(0, isUtc: true);

  void _recordStatus({
    required String sourceDeviceId,
    required String type,
    required int count,
    String? failureReason,
  }) {
    statuses.insert(
      0,
      LanUnifiedSyncStatus(
        sourceDeviceId: sourceDeviceId,
        type: type,
        at: _clock().toUtc(),
        count: count,
        failureReason: failureReason,
      ),
    );
    if (statuses.length > 20) {
      statuses.removeRange(20, statuses.length);
    }
    update([statusChangedId]);
  }

  String _safeFailure(Object error) {
    final String text = error.toString();
    if (text.contains('ipb_pass_hash') || text.contains('Cookie')) {
      return 'sync_failed';
    }
    return text.length > 160 ? text.substring(0, 160) : text;
  }
}

// Aliases make constructor injection in tests explicit while retaining the
// app's existing global-service convention.
final HistoryService historyServiceGlobal = historyService;
final LocalConfigService localConfigServiceGlobal = localConfigService;
final ReadProgressService readProgressServiceGlobal = readProgressService;
final ReaderBookmarkService readerBookmarkServiceGlobal = readerBookmarkService;

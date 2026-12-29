import 'dart:async';
import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'jh_service.dart';
import 'log.dart';

HistoryService historyService = HistoryService();

class HistoryService extends GetxController with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String historyUpdateId = 'historyUpdateId';

  static const int pageSize = 100;

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<int> getPageCount() async {
    int totalCount = await GalleryHistoryDao.selectTotalCount();
    return totalCount == 0 ? 0 : (totalCount - 1) ~/ pageSize + 1;
  }

  Future<int> getTimelinePageCount() async {
    int totalCount = await GalleryHistoryDao.selectDailyTotalCount();
    return totalCount == 0 ? 0 : (totalCount - 1) ~/ pageSize + 1;
  }

  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    List<GalleryHistoryV2Data> historys = await GalleryHistoryDao.selectByPageIndex(pageIndex, pageSize);
    if (historys.isEmpty) {
      return [];
    }

    /// Each row's jsonBody is a JSON object, so joining them with commas yields
    /// a valid JSON array that can be decoded with a single isolate call —
    /// instead of decoding up to [pageSize] rows on the UI isolate.
    final List<dynamic> decoded = await isolateService
        .jsonDecodeAsync('[${historys.map((h) => h.jsonBody).join(',')}]');
    return decoded
        .map((json) => GalleryHistoryModel.fromJson(json as Map<String, dynamic>))
        .toList();
  }

  Future<List<({GalleryHistoryModel model, DateTime lastReadTime})>> getEntriesByPageIndex(int pageIndex) async {
    List<GalleryHistoryV2Data> historys = await GalleryHistoryDao.selectByPageIndex(pageIndex, pageSize);
    if (historys.isEmpty) {
      return [];
    }

    final List<dynamic> decoded = await isolateService
        .jsonDecodeAsync('[${historys.map((h) => h.jsonBody).join(',')}]');
    return List.generate(decoded.length, (i) {
      final GalleryHistoryModel model = GalleryHistoryModel.fromJson(decoded[i] as Map<String, dynamic>);
      final DateTime time =
          DateTime.tryParse(historys[i].lastReadTime)?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return (model: model, lastReadTime: time);
    });
  }

  Future<List<({GalleryHistoryModel model, DateTime lastReadTime, String readDate})>>
      getTimelineEntriesByPageIndex(int pageIndex) async {
    final List<GalleryHistoryDailyData> rows =
        await GalleryHistoryDao.selectDailyByPageIndex(pageIndex, pageSize);
    if (rows.isEmpty) {
      return [];
    }

    final List<dynamic> decoded = await isolateService
        .jsonDecodeAsync('[${rows.map((h) => h.jsonBody).join(',')}]');
    return List.generate(decoded.length, (i) {
      final GalleryHistoryModel model =
          GalleryHistoryModel.fromJson(decoded[i] as Map<String, dynamic>);
      final DateTime time =
          DateTime.tryParse(rows[i].lastReadTime)?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return (model: model, lastReadTime: time, readDate: rows[i].readDate);
    });
  }

  Future<List<GalleryHistoryV2Data>> getLatest10000RawHistory() async {
    return appDb.managers.galleryHistoryV2.orderBy((o) => o.lastReadTime.desc() & o.gid.desc()).limit(10000).get();
  }

  Future<List<GalleryHistoryDailyData>> getLatest10000RawDailyHistory() async {
    return GalleryHistoryDao.selectLatestDaily(10000);
  }

  Future<void> record(GalleryHistoryModel gallery, {DateTime? readAt}) async {
    log.trace('Record history: ${gallery.galleryUrl.gid}');

    try {
      final DateTime now = (readAt ?? DateTime.now()).toLocal();
      final String encoded = jsonEncode(gallery);
      final String timestamp = now.toString();
      await GalleryHistoryDao.replaceHistory(
        GalleryHistoryV2Data(
          gid: gallery.galleryUrl.gid,
          jsonBody: encoded,
          lastReadTime: timestamp,
        ),
      );
      await GalleryHistoryDao.upsertDailyHistory(
        GalleryHistoryDailyData(
          gid: gallery.galleryUrl.gid,
          readDate: formatHistoryReadDate(now),
          jsonBody: encoded,
          lastReadTime: timestamp,
        ),
      );
      _notifyHistoryChanged();
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<void> batchRecord(List<GalleryHistoryV2Data> galleries) async {
    log.trace('Batch record history, size: ${galleries.length}');

    try {
      for (List<GalleryHistoryV2Data> partition in galleries.partition(2000)) {
        await GalleryHistoryDao.batchReplaceHistory(partition);
        final List<GalleryHistoryDailyData> dailyEntries = partition
            .map((h) {
              final DateTime? parsed = DateTime.tryParse(h.lastReadTime)?.toLocal();
              final String readDate =
                  parsed != null ? formatHistoryReadDate(parsed) : '';
              return GalleryHistoryDailyData(
                gid: h.gid,
                readDate: readDate,
                jsonBody: h.jsonBody,
                lastReadTime: h.lastReadTime,
              );
            })
            .where((e) => e.readDate.isNotEmpty)
            .toList();
        if (dailyEntries.isNotEmpty) {
          await GalleryHistoryDao.batchUpsertDailyHistory(dailyEntries);
        }
        await Future.delayed(const Duration(milliseconds: 200));
      }
      if (galleries.isNotEmpty) {
        _notifyHistoryChanged();
      }
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<bool> delete(int gid, {String? readDate}) async {
    log.info('Delete history: $gid${readDate != null ? ' ($readDate)' : ''}');

    bool deleted = false;
    if (readDate != null && readDate.isNotEmpty) {
      final int dailyDeleted =
          await GalleryHistoryDao.deleteDailyHistory(gid, readDate);
      if (dailyDeleted > 0) {
        deleted = true;
        unawaited(
          lanUnifiedStateService
              .recordTombstone(
                LanUnifiedRecordType.galleryHistory,
                '$gid::$readDate',
              )
              .catchError((Object _) {}),
        );
      }
      final List<GalleryHistoryDailyData> remaining =
          await GalleryHistoryDao.selectDailyByGid(gid);
      if (remaining.isEmpty) {
        final int globalDeleted = await GalleryHistoryDao.deleteHistory(gid);
        if (globalDeleted > 0) {
          deleted = true;
          unawaited(
            lanUnifiedStateService
                .recordTombstone(
                  LanUnifiedRecordType.galleryHistory,
                  gid.toString(),
                )
                .catchError((Object _) {}),
          );
        }
      }
    } else {
      final List<GalleryHistoryDailyData> dailyRows =
          await GalleryHistoryDao.selectDailyByGid(gid);
      final int globalDeleted = await GalleryHistoryDao.deleteHistory(gid);
      final int dailyDeleted =
          await GalleryHistoryDao.deleteDailyHistoryByGid(gid);
      deleted = globalDeleted > 0 || dailyDeleted > 0;
      if (globalDeleted > 0) {
        unawaited(
          lanUnifiedStateService
              .recordTombstone(
                LanUnifiedRecordType.galleryHistory,
                gid.toString(),
              )
              .catchError((Object _) {}),
        );
      }
      for (final GalleryHistoryDailyData row in dailyRows) {
        unawaited(
          lanUnifiedStateService
              .recordTombstone(
                LanUnifiedRecordType.galleryHistory,
                '$gid::${row.readDate}',
              )
              .catchError((Object _) {}),
        );
      }
    }

    if (deleted) {
      _notifyHistoryChanged();
    }
    return deleted;
  }

  Future<bool> deleteAll() async {
    log.info('Delete all historys');
    final List<GalleryHistoryV2Data> existing =
        await GalleryHistoryDao.selectAll();
    final List<GalleryHistoryDailyData> existingDaily =
        await GalleryHistoryDao.selectAllDaily();
    final int globalDeleted = await GalleryHistoryDao.deleteAllHistory();
    final int dailyDeleted = await GalleryHistoryDao.deleteAllDailyHistory();
    final bool deleted = globalDeleted > 0 || dailyDeleted > 0;
    if (deleted) {
      for (final GalleryHistoryV2Data item in existing) {
        unawaited(
          lanUnifiedStateService
              .recordTombstone(
                LanUnifiedRecordType.galleryHistory,
                item.gid.toString(),
              )
              .catchError((Object _) {}),
        );
      }
      for (final GalleryHistoryDailyData item in existingDaily) {
        unawaited(
          lanUnifiedStateService
              .recordTombstone(
                LanUnifiedRecordType.galleryHistory,
                '${item.gid}::${item.readDate}',
              )
              .catchError((Object _) {}),
        );
      }
      _notifyHistoryChanged();
    }
    return deleted;
  }

  void notifyHistoryChanged() {
    _notifyHistoryChanged();
  }

  void _notifyHistoryChanged() {
    update([historyUpdateId]);
  }
}

import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

/// Formats a local calendar day as `YYYY-MM-DD`, or `''` for unknown timestamps.
String formatHistoryReadDate(DateTime dt) {
  if (dt.millisecondsSinceEpoch <= 0) {
    return '';
  }
  final DateTime local = dt.toLocal();
  final String y = local.year.toString().padLeft(4, '0');
  final String m = local.month.toString().padLeft(2, '0');
  final String d = local.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Resolves a stored `lastReadTime` string into its local calendar day
/// (`YYYY-MM-DD`), converting UTC (`Z`) or offset ISO-8601 timestamps to local
/// time before extracting the date.
String resolveHistoryReadDate(String lastReadTime) {
  final String trimmed = lastReadTime.trim();
  final DateTime? parsed = DateTime.tryParse(trimmed);
  if (parsed != null) {
    return formatHistoryReadDate(parsed.toLocal());
  }
  return trimmed.length >= 10 ? trimmed.substring(0, 10) : '';
}

/// Per-day history row keyed by `(gid, readDate)`.
class GalleryHistoryDailyData {
  final int gid;
  final String readDate;
  final String jsonBody;
  final String lastReadTime;

  const GalleryHistoryDailyData({
    required this.gid,
    required this.readDate,
    required this.jsonBody,
    required this.lastReadTime,
  });
}

class GalleryHistoryDao {
  static Future<void> createDailyTableOn(AppDb db) async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS gallery_history_daily ('
      'gid INTEGER NOT NULL, '
      'readDate TEXT NOT NULL, '
      'jsonBody TEXT NOT NULL, '
      'lastReadTime TEXT NOT NULL, '
      'PRIMARY KEY (gid, readDate)'
      ')',
    );
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ghd_last_read_time '
      'ON gallery_history_daily (lastReadTime)',
    );
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ghd_read_date '
      'ON gallery_history_daily (readDate, lastReadTime)',
    );
  }

  static Future<void> ensureDailyTable({AppDb? db}) {
    return createDailyTableOn(db ?? appDb);
  }

  static Future<int> selectTotalCount() {
    return appDb.galleryHistoryV2.count().getSingle();
  }

  static Future<int> selectDailyTotalCount({AppDb? db}) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    final QueryRow row = await target
        .customSelect('SELECT COUNT(*) AS c FROM gallery_history_daily')
        .getSingle();
    return (row.data['c'] as num?)?.toInt() ?? 0;
  }

  static Future<List<GalleryHistoryDailyData>> selectDailyByPageIndex(
    int pageIndex,
    int pageSize, {
    AppDb? db,
  }) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    final List<QueryRow> rows = await target
        .customSelect(
          'SELECT gid, readDate, jsonBody, lastReadTime '
          'FROM gallery_history_daily '
          'ORDER BY readDate DESC, lastReadTime DESC, gid DESC '
          'LIMIT ? OFFSET ?',
          variables: [
            Variable.withInt(pageSize),
            Variable.withInt(pageIndex * pageSize),
          ],
        )
        .get();
    return rows.map(_rowToDaily).toList();
  }

  static Future<List<GalleryHistoryDailyData>> selectLatestDaily(
    int limit, {
    AppDb? db,
  }) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    final List<QueryRow> rows = await target
        .customSelect(
          'SELECT gid, readDate, jsonBody, lastReadTime '
          'FROM gallery_history_daily '
          'ORDER BY readDate DESC, lastReadTime DESC, gid DESC '
          'LIMIT ?',
          variables: [Variable.withInt(limit)],
        )
        .get();
    return rows.map(_rowToDaily).toList();
  }

  static Future<List<GalleryHistoryDailyData>> selectDailyByGid(
    int gid, {
    AppDb? db,
  }) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    final List<QueryRow> rows = await target
        .customSelect(
          'SELECT gid, readDate, jsonBody, lastReadTime '
          'FROM gallery_history_daily '
          'WHERE gid = ? '
          'ORDER BY readDate DESC, lastReadTime DESC',
          variables: [Variable.withInt(gid)],
        )
        .get();
    return rows.map(_rowToDaily).toList();
  }

  static Future<List<GalleryHistoryDailyData>> selectAllDaily({
    AppDb? db,
  }) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    final List<QueryRow> rows = await target
        .customSelect(
          'SELECT gid, readDate, jsonBody, lastReadTime '
          'FROM gallery_history_daily '
          'ORDER BY readDate ASC, lastReadTime ASC, gid ASC',
        )
        .get();
    return rows.map(_rowToDaily).toList();
  }

  static Future<void> upsertDailyHistory(
    GalleryHistoryDailyData entry, {
    AppDb? db,
  }) async {
    if (entry.readDate.isEmpty) {
      return;
    }
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    await target.customStatement(
      _upsertDailySql,
      [entry.gid, entry.readDate, entry.jsonBody, entry.lastReadTime],
    );
  }

  static Future<void> batchUpsertDailyHistory(
    List<GalleryHistoryDailyData> entries, {
    AppDb? db,
  }) async {
    final List<GalleryHistoryDailyData> valid =
        entries.where((e) => e.readDate.isNotEmpty).toList();
    if (valid.isEmpty) {
      return;
    }
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    await target.batch((batch) {
      for (final GalleryHistoryDailyData entry in valid) {
        batch.customStatement(
          _upsertDailySql,
          [entry.gid, entry.readDate, entry.jsonBody, entry.lastReadTime],
        );
      }
    });
  }

  static Future<int> deleteDailyHistory(
    int gid,
    String readDate, {
    AppDb? db,
  }) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    return target.customUpdate(
      'DELETE FROM gallery_history_daily WHERE gid = ? AND readDate = ?',
      variables: [Variable.withInt(gid), Variable.withString(readDate)],
    );
  }

  static Future<int> deleteDailyHistoryByGid(int gid, {AppDb? db}) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    return target.customUpdate(
      'DELETE FROM gallery_history_daily WHERE gid = ?',
      variables: [Variable.withInt(gid)],
    );
  }

  static Future<int> deleteAllDailyHistory({AppDb? db}) async {
    final AppDb target = db ?? appDb;
    await createDailyTableOn(target);
    return target.customUpdate('DELETE FROM gallery_history_daily');
  }

  static const String _upsertDailySql =
      'INSERT INTO gallery_history_daily (gid, readDate, jsonBody, lastReadTime) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT(gid, readDate) DO UPDATE SET '
      'jsonBody = CASE WHEN excluded.lastReadTime >= gallery_history_daily.lastReadTime '
      'THEN excluded.jsonBody ELSE gallery_history_daily.jsonBody END, '
      'lastReadTime = CASE WHEN excluded.lastReadTime >= gallery_history_daily.lastReadTime '
      'THEN excluded.lastReadTime ELSE gallery_history_daily.lastReadTime END';

  static GalleryHistoryDailyData _rowToDaily(QueryRow row) {
    return GalleryHistoryDailyData(
      gid: (row.data['gid'] as num).toInt(),
      readDate: row.data['readDate'] as String,
      jsonBody: row.data['jsonBody'] as String,
      lastReadTime: row.data['lastReadTime'] as String,
    );
  }

  static Future<List<GalleryHistoryV2Data>> selectAll() {
    return (appDb.select(appDb.galleryHistoryV2)
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.lastReadTime, mode: OrderingMode.asc),
            (tbl) => OrderingTerm(expression: tbl.gid, mode: OrderingMode.asc),
          ]))
        .get();
  }

  static Future<List<GalleryHistoryV2Data>> selectByGids(Iterable<int> gids) {
    final List<int> list = gids.toList();
    if (list.isEmpty) {
      return Future.value(const <GalleryHistoryV2Data>[]);
    }
    return (appDb.select(appDb.galleryHistoryV2)..where((tbl) => tbl.gid.isIn(list))).get();
  }

  static Future<List<GalleryHistoryV2Data>> selectByPageIndex(int pageIndex, int pageSize) {
    return (appDb.select(appDb.galleryHistoryV2)
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.lastReadTime, mode: OrderingMode.desc),
            (tbl) => OrderingTerm(expression: tbl.gid, mode: OrderingMode.desc),
          ])
          ..limit(pageSize, offset: pageIndex * pageSize))
        .get();
  }

  static Future<int> replaceHistory(GalleryHistoryV2Data history) {
    return appDb.into(appDb.galleryHistoryV2).insertOnConflictUpdate(history);
  }

  static Future<void> batchReplaceHistory(List<GalleryHistoryV2Data> histories) async {
    if (histories.isEmpty) {
      return;
    }

    return appDb.batch((batch) {
      return batch.insertAllOnConflictUpdate(appDb.galleryHistoryV2, histories);
    });
  }

  static Future<int> deleteHistory(int gid) {
    return (appDb.delete(appDb.galleryHistoryV2)..where((tbl) => tbl.gid.equals(gid))).go();
  }

  static Future<int> deleteAllHistory() {
    return appDb.delete(appDb.galleryHistoryV2).go();
  }

  static Future<int> selectTotalCountOld() {
    return appDb.galleryHistory.count().getSingle();
  }

  static Future<List<GalleryHistoryData>> selectLargerThanLastReadTimeAndGidOld(String lastReadTime, int limit) {
    return (appDb.select(appDb.galleryHistory)
          ..where((tbl) => tbl.lastReadTime.isBiggerOrEqualValue(lastReadTime))
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.lastReadTime, mode: OrderingMode.asc),
            (tbl) => OrderingTerm(expression: tbl.gid, mode: OrderingMode.asc),
          ])
          ..limit(limit))
        .get();
  }

  static Future<void> batchDeleteHistoryByGidOld(List<int> gids) {
    return appDb.batch((batch) {
      batch.deleteWhere(appDb.galleryHistory, (tbl) => tbl.gid.isIn(gids));
    });
  }

  static Future<int> deleteAllHistoryOld() {
    return appDb.delete(appDb.galleryHistory).go();
  }
}

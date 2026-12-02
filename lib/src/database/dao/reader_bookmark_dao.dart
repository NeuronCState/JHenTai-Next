import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

class ReaderBookmarkDao {
  static Future<List<ReaderBookmarkTableData>> selectAllActive() {
    return (appDb.select(appDb.readerBookmarkTable)
          ..where((tbl) => tbl.deletedAt.isNull())
          ..orderBy([(tbl) => OrderingTerm.asc(tbl.pageIndex)]))
        .get();
  }

  static Future<List<ReaderBookmarkTableData>> selectAll() {
    return (appDb.select(appDb.readerBookmarkTable)..orderBy([
          (tbl) => OrderingTerm.asc(tbl.galleryKey),
          (tbl) => OrderingTerm.asc(tbl.pageIndex),
        ]))
        .get();
  }

  static Future<List<ReaderBookmarkTableData>> selectByGalleryKey(
    String galleryKey,
  ) {
    return (appDb.select(appDb.readerBookmarkTable)
          ..where((tbl) => tbl.galleryKey.equals(galleryKey))
          ..orderBy([(tbl) => OrderingTerm.asc(tbl.pageIndex)]))
        .get();
  }

  static Future<int> upsert(ReaderBookmarkTableCompanion bookmark) {
    return appDb
        .into(appDb.readerBookmarkTable)
        .insertOnConflictUpdate(bookmark);
  }
}

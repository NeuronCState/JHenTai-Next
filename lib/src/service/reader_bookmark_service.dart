import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:drift/drift.dart';
import 'package:jhentai/src/database/dao/reader_bookmark_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';

abstract class ReaderBookmarkRepository {
  Future<List<ReaderBookmark>> list(String galleryKey);

  Future<void> save(ReaderBookmark bookmark);
}

class DriftReaderBookmarkRepository implements ReaderBookmarkRepository {
  @override
  Future<List<ReaderBookmark>> list(String galleryKey) async =>
      _decode(await ReaderBookmarkDao.selectByGalleryKey(galleryKey));

  Future<List<ReaderBookmark>> listAll() async =>
      _decode(await ReaderBookmarkDao.selectAll());

  List<ReaderBookmark> _decode(List<ReaderBookmarkTableData> rows) =>
      rows
          .map(
            (row) => ReaderBookmark(
              galleryKey: row.galleryKey,
              pageIndex: row.pageIndex,
              createdAt: DateTime.parse(row.createdAt),
              updatedAt: DateTime.parse(row.updatedAt),
              note: row.note,
              sourceDeviceId: row.sourceDeviceId,
              deletedAt:
                  row.deletedAt == null ? null : DateTime.parse(row.deletedAt!),
            ),
          )
          .toList();

  @override
  Future<void> save(ReaderBookmark bookmark) async {
    await ReaderBookmarkDao.upsert(
      ReaderBookmarkTableCompanion.insert(
        galleryKey: bookmark.galleryKey,
        pageIndex: bookmark.pageIndex,
        createdAt: bookmark.createdAt.toUtc().toIso8601String(),
        updatedAt: bookmark.updatedAt.toUtc().toIso8601String(),
        note: Value(bookmark.note),
        sourceDeviceId: Value(bookmark.sourceDeviceId),
        deletedAt: Value(bookmark.deletedAt?.toUtc().toIso8601String()),
      ),
    );
  }
}

class ReaderBookmarkService {
  ReaderBookmarkService({ReaderBookmarkRepository? repository})
    : _repository = repository ?? DriftReaderBookmarkRepository();

  // Persist launch metadata alongside existing local settings, without changing
  // the synchronized bookmark row or Drift schema.
  Future<void> rememberGallery(
    String key,
    Map<String, dynamic> metadata,
  ) async {
    await localConfigService.write(
      configKey: ConfigEnum.readSetting,
      subConfigKey: 'nativeBookmarkGallery:$key',
      value: jsonEncode(metadata),
    );
  }

  Future<Map<String, dynamic>?> galleryMetadata(String key) async {
    final raw = await localConfigService.read(
      configKey: ConfigEnum.readSetting,
      subConfigKey: 'nativeBookmarkGallery:$key',
    );
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  static String canonicalKey(
    String key, {
    Map<String, String> localCovers = const {},
  }) {
    final raw = key.startsWith('url:') ? key.substring(4) : key;
    final uri = Uri.tryParse(raw);
    final segments = uri?.pathSegments ?? const <String>[];
    if (uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        const {'e-hentai.org', 'exhentai.org'}.contains(uri.host) &&
        segments.length >= 3 &&
        segments.first == 'g') {
      final gid = int.tryParse(segments[1]);
      if (gid != null) {
        return 'gid:$gid';
      }
    }
    if (RegExp(r'^\d+$').hasMatch(key)) {
      return 'gid:$key';
    }
    if (key.startsWith('local:')) {
      return 'local:${p.normalize(key.substring(6))}';
    }
    final directory = localCovers[key];
    if (directory != null) {
      return 'local:${p.normalize(directory)}';
    }
    if (p.isAbsolute(key)) {
      return 'local:${p.normalize(p.dirname(key))}';
    }
    return key;
  }

  Map<String, String> get _localCovers => {
    for (final gallery in localGalleryService.allGalleries)
      if (gallery.cover.path != null) gallery.cover.path!: gallery.path,
  };

  static List<ReaderBookmark> mergeAliases(
    Iterable<ReaderBookmark> rows, {
    Map<String, String> localCovers = const {},
  }) {
    final winners = <(String, int), ReaderBookmark>{};
    for (final row in rows) {
      final key = (
        canonicalKey(row.galleryKey, localCovers: localCovers),
        row.pageIndex,
      );
      final previous = winners[key];
      if (previous == null || _wins(row, previous)) {
        winners[key] = row;
      }
    }
    return winners.values.toList();
  }

  static bool _wins(ReaderBookmark candidate, ReaderBookmark current) =>
      candidate.updatedAt.isAfter(current.updatedAt) ||
      (candidate.updatedAt.isAtSameMomentAs(current.updatedAt) &&
          candidate.isDeleted &&
          !current.isDeleted);

  Future<List<ReaderBookmark>> _rows(String canonical, String original) async {
    final repository = _repository;
    if (repository is DriftReaderBookmarkRepository) {
      final covers = _localCovers;
      return (await repository.listAll())
          .where(
            (row) =>
                canonicalKey(row.galleryKey, localCovers: covers) == canonical,
          )
          .toList();
    }
    return [
      ...await repository.list(canonical),
      if (original != canonical) ...await repository.list(original),
    ];
  }

  Future<String?> legacyGalleryUrl(String canonical) async {
    for (final row in await _rows(canonical, canonical)) {
      final key = row.galleryKey;
      final url = key.startsWith('url:') ? key.substring(4) : key;
      if (url.startsWith('https://') || url.startsWith('http://')) {
        return url;
      }
    }
    return null;
  }

  Future<List<ReaderBookmark>> listAllActive() async {
    final rows = await (_repository as DriftReaderBookmarkRepository).listAll();
    final covers = _localCovers;
    return mergeAliases(rows, localCovers: covers)
        .where((row) => !row.isDeleted)
        .map(
          (row) =>
              _withKey(row, canonicalKey(row.galleryKey, localCovers: covers)),
        )
        .toList();
  }

  static ReaderBookmark _withKey(ReaderBookmark row, String key) =>
      ReaderBookmark(
        galleryKey: key,
        pageIndex: row.pageIndex,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        note: row.note,
        sourceDeviceId: row.sourceDeviceId,
        deletedAt: row.deletedAt,
      );

  final ReaderBookmarkRepository _repository;
  final Map<String, List<ReaderBookmark>> _cache = {};
  final Map<String, Future<void>> _mutations = {};

  String _key(String key) => canonicalKey(
    key,
    localCovers:
        _repository is DriftReaderBookmarkRepository ? _localCovers : const {},
  );

  Future<List<ReaderBookmark>> load(String galleryKey) async {
    final key = _key(galleryKey);
    final active =
        mergeAliases(
              await _rows(key, galleryKey),
              localCovers:
                  _repository is DriftReaderBookmarkRepository
                      ? _localCovers
                      : const {},
            )
            .where((row) => !row.isDeleted)
            .map((row) => _withKey(row, key))
            .toList();
    _cache[key] = active;
    return List.unmodifiable(active);
  }

  List<ReaderBookmark> cached(String galleryKey) =>
      List.unmodifiable(_cache[_key(galleryKey)] ?? const <ReaderBookmark>[]);

  Future<T> _mutate<T>(String key, Future<T> Function() action) async {
    final result = (_mutations[key] ?? Future<void>.value()).then(
      (_) =>
          _repository is DriftReaderBookmarkRepository
              ? appDb.transaction(action)
              : action(),
    );
    final tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _mutations[key] = tail;
    try {
      return await result;
    } finally {
      if (identical(_mutations[key], tail)) {
        _mutations.remove(key);
      }
    }
  }

  Future<void> mergeSynced(ReaderBookmark row) {
    final key = _key(row.galleryKey);
    return _mutate(key, () async {
      final previous = _latest(await _rows(key, row.galleryKey), row.pageIndex);
      if (previous == null || _wins(row, previous)) {
        // A legacy URL can be the only launch metadata on a new device.
        await _repository.save(
          row.galleryKey.startsWith('http') ? row : _withKey(row, key),
        );
      }
    });
  }

  ReaderBookmark? _latest(List<ReaderBookmark> rows, int pageIndex) {
    ReaderBookmark? latest;
    for (final row in rows) {
      if (row.pageIndex == pageIndex &&
          (latest == null || _wins(row, latest))) {
        latest = row;
      }
    }
    return latest;
  }

  Future<bool> toggle({
    required String galleryKey,
    required int pageIndex,
    String? sourceDeviceId,
  }) => _edit(galleryKey, pageIndex, sourceDeviceId, removeOnly: false);

  Future<void> remove({
    required String galleryKey,
    required int pageIndex,
    String? sourceDeviceId,
  }) async {
    await _edit(galleryKey, pageIndex, sourceDeviceId, removeOnly: true);
  }

  Future<bool> _edit(
    String galleryKey,
    int pageIndex,
    String? sourceDeviceId, {
    required bool removeOnly,
  }) {
    final key = _key(galleryKey);
    return _mutate(key, () async {
      final List<ReaderBookmark> matchedRows = await _rows(key, galleryKey);
      final List<ReaderBookmark> pageRows =
          matchedRows.where((ReaderBookmark r) => r.pageIndex == pageIndex).toList();
      final existing = _latest(pageRows, pageIndex);
      final adding = existing == null || existing.isDeleted;
      if (removeOnly && adding) {
        await load(galleryKey);
        return false;
      }
      final clock = DateTime.now().toUtc();
      DateTime nextTimestamp = clock;
      for (final ReaderBookmark row in pageRows) {
        if (!nextTimestamp.isAfter(row.updatedAt)) {
          nextTimestamp = row.updatedAt.add(const Duration(microseconds: 1));
        }
      }
      if (!adding) {
        // Tombstone every matching alias row (e.g. legacy URL-keyed or
        // path-keyed rows) so no active duplicate survives deletion.
        bool wroteCanonical = false;
        for (final ReaderBookmark row in pageRows) {
          if (row.galleryKey == key) {
            wroteCanonical = true;
          }
          await _repository.save(
            ReaderBookmark(
              galleryKey: row.galleryKey,
              pageIndex: pageIndex,
              createdAt: row.createdAt,
              updatedAt: nextTimestamp,
              note: row.note,
              sourceDeviceId: sourceDeviceId ?? row.sourceDeviceId,
              deletedAt: nextTimestamp,
            ),
          );
        }
        if (!wroteCanonical) {
          await _repository.save(
            ReaderBookmark(
              galleryKey: key,
              pageIndex: pageIndex,
              createdAt: existing.createdAt,
              updatedAt: nextTimestamp,
              note: existing.note,
              sourceDeviceId: sourceDeviceId ?? existing.sourceDeviceId,
              deletedAt: nextTimestamp,
            ),
          );
        }
      } else {
        await _repository.save(
          ReaderBookmark(
            galleryKey:
                existing == null &&
                        key.startsWith('gid:') &&
                        galleryKey.startsWith('http')
                    ? galleryKey
                    : (existing?.galleryKey ?? key),
            pageIndex: pageIndex,
            createdAt: existing?.createdAt ?? nextTimestamp,
            updatedAt: nextTimestamp,
            note: existing?.note,
            sourceDeviceId: sourceDeviceId ?? existing?.sourceDeviceId,
            deletedAt: null,
          ),
        );
      }
      await load(galleryKey);
      return adding;
    });
  }
}

ReaderBookmarkService readerBookmarkService = ReaderBookmarkService();

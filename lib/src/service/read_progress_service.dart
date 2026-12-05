import 'dart:async';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';

enum DownloadReadFilter { all, read, unread }

ReadProgressService readProgressService = ReadProgressService();

class ReadProgressService extends GetxController with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String readProgressUpdateId = 'readProgress';
  static const String downloadReadFilterId = 'downloadReadFilter';

  DownloadReadFilter downloadReadFilter = DownloadReadFilter.all;
  Set<String> _startedDownloads = {};
  int _downloadFilterRequest = 0;

  Future<void> setDownloadReadFilter(DownloadReadFilter filter) async {
    final request = ++_downloadFilterRequest;
    if (filter != DownloadReadFilter.all) {
      final indices = await loadSavedReadIndices();
      if (request != _downloadFilterRequest) return;
      _startedDownloads = indices.keys.toSet();
    }
    downloadReadFilter = filter;
    updateSafely([downloadReadFilterId]);
  }

  Future<Map<String, int>> loadSavedReadIndices() async {
    final rows = await localConfigService.readWithAllSubKeys(
      configKey: ConfigEnum.readIndexRecord,
    );
    final indices = <String, int>{};
    for (final row in rows) {
      final index = int.tryParse(row.value);
      if (index != null && index >= 0) indices[row.subConfigKey] = index;
    }
    for (final entry in _progressCache.entries) {
      final index = entry.value;
      if (index == null || index < 0) {
        indices.remove(entry.key);
      } else {
        indices[entry.key] = index;
      }
    }
    return indices;
  }

  bool matchesDownloadFilter(int gid, {required bool downloaded}) {
    if (downloadReadFilter == DownloadReadFilter.all) return true;
    if (!downloaded) return false;
    return _startedDownloads.contains(gid.toString()) ==
        (downloadReadFilter == DownloadReadFilter.read);
  }

  bool _updateStartedDownloads(String key, int? index) =>
      index == null || index < 0
          ? _startedDownloads.remove(key)
          : _startedDownloads.add(key);

  void _notifyReadProgress(String key, int? index) {
    final filterChanged =
        downloadReadFilter != DownloadReadFilter.all &&
        _updateStartedDownloads(key, index);
    updateSafely([
      '$readProgressUpdateId::$key',
      if (filterChanged) downloadReadFilterId,
    ]);
  }

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([localConfigService]);

  /// Cache for read progress: gid -> readIndex
  final Map<String, int?> _progressCache = {};

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  /// Get read progress for a gallery with cache
  Future<int> getReadProgress(int gid) async =>
      await getSavedReadIndex(gid) ?? 0;

  Future<int?> getSavedReadIndex(int gid) async {
    // Return from cache if available
    if (_progressCache.containsKey(gid.toString())) {
      return _progressCache[gid.toString()];
    }

    // Read from storage
    final data = await localConfigService.read(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: gid.toString(),
    );

    return _progressCache.putIfAbsent(
      gid.toString(),
      () => int.tryParse(data ?? ''),
    );
  }

  /// Delete read progress for a gallery and notify listeners
  Future<void> deleteReadProgress(String recordKey) async {
    _progressCache[recordKey] = null;
    await localConfigService.delete(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: recordKey,
    );
    unawaited(
      lanUnifiedStateService
          .recordTombstone(LanUnifiedRecordType.readProgress, recordKey)
          .catchError((Object _) {}),
    );
    _notifyReadProgress(recordKey, null);
  }

  /// Update read progress and notify listeners
  Future<void> updateReadProgress(String recordKey, int index) async {
    _progressCache[recordKey] = index;
    await localConfigService.write(
      configKey: ConfigEnum.readIndexRecord,
      subConfigKey: recordKey,
      value: index.toString(),
    );
    _notifyReadProgress(recordKey, index);
  }

  /// Updates the in-memory cache and listeners when LAN sync materializes a
  /// read-progress change directly into [localConfigService].
  void applySyncedProgress(String recordKey, int? index) {
    _progressCache[recordKey] = index;
    _notifyReadProgress(recordKey, index);
  }
}

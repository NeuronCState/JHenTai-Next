import 'dart:collection';
import 'dart:io';

// Retain compatibility with stable Flutter SDKs before the Material package split.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/utils/file_util.dart';

/// Channel & protocol constants shared with Apple native SwiftUI host/package.
const String kNativeBridgeChannelName = 'jhentai/native_bridge';
const String kNativeEventsChannelName = 'jhentai/native_events';
const int kNativeBridgeProtocolVersion = 3;
const String kNativeUiLaunchArg = '--native-ui';

/// Event names emitted over [kNativeEventsChannelName] as
/// `{ "type": <name>, "payload": <Map<String, dynamic>> }`.
class NativeBridgeEvent {
  static const String engineReady = 'engine.ready';
  static const String uiToast = 'ui.toast';
  static const String uiSnack = 'ui.snack';
  static const String settingsChanged = 'settings.changed';
  static const String downloadProgress = 'download.progress';
  static const String aiModelProgress = 'ai.modelProgress';
  static const String lanPairingRequest = 'lan.pairingRequest';
  static const String lanSilentModeChanged = 'lan.silentModeChanged';
}

/// Method names handled on [kNativeBridgeChannelName].
class NativeBridgeMethod {
  // App & Bootstrap
  static const String appGetBootstrapState = 'app.getBootstrapState';
  static const String appSetNativeMode = 'app.setNativeMode';
  static const String appSetAppleVisualStyle = 'app.setAppleVisualStyle';
  static const String appSetThemeMode = 'app.setThemeMode';
  static const String appGetLocalizedStrings = 'app.getLocalizedStrings';
  static const String appCheckUpdate = 'app.checkUpdate';
  static const String appReleaseDownloadAction = 'app.releaseDownloadAction';
  static const String appSaveWindowGeometry = 'app.saveWindowGeometry';
  static const String uiInvokeSnackAction = 'ui.invokeSnackAction';

  // Images
  static const String imageResolveImagePath = 'image.resolveImagePath';

  // Gallery & Search
  static const String galleryFetchList = 'gallery.fetchList';
  static const String galleryFileSearch = 'gallery.fileSearch';
  static const String galleryGetListFilter = 'gallery.getListFilter';
  static const String gallerySaveListFilter = 'gallery.saveListFilter';
  static const String galleryGetQuickSearches = 'gallery.getQuickSearches';
  static const String galleryGetSearchHistory = 'gallery.getSearchHistory';
  static const String galleryGetTagSuggestions = 'gallery.getTagSuggestions';
  static const String galleryClearSearchHistory = 'gallery.clearSearchHistory';
  static const String galleryDeleteSearchHistoryItem =
      'gallery.deleteSearchHistoryItem';
  static const String galleryClearHistory = 'gallery.clearHistory';
  static const String galleryDeleteHistoryItem = 'gallery.deleteHistoryItem';
  static const String gallerySaveQuickSearch = 'gallery.saveQuickSearch';
  static const String galleryDeleteQuickSearch = 'gallery.deleteQuickSearch';

  // Details
  static const String detailsFetch = 'details.fetch';
  static const String detailsFetchThumbnails = 'details.fetchThumbnails';
  static const String detailsFetchComments = 'details.fetchComments';
  static const String detailsToggleFavorite = 'details.toggleFavorite';
  static const String detailsRate = 'details.rate';
  static const String detailsPostComment = 'details.postComment';
  static const String detailsVoteComment = 'details.voteComment';
  static const String detailsStartDownload = 'details.startDownload';
  static const String detailsStartArchiveDownload =
      'details.startArchiveDownload';
  static const String detailsGetHHInfo = 'details.getHHInfo';
  static const String detailsStartHHDownload = 'details.startHHDownload';
  static const String detailsGetTorrents = 'details.getTorrents';
  static const String detailsDownloadTorrentFile =
      'details.downloadTorrentFile';
  static const String detailsDownloadTorrentContent =
      'details.downloadTorrentContent';
  static const String torrentListTasks = 'torrent.listTasks';
  static const String torrentControlTask = 'torrent.controlTask';

  // Reader (v2)
  static const String bookmarksListGalleries = 'bookmarks.listGalleries';
  static const String readerGetThumbnails = 'reader.getThumbnails';
  static const String readerGetLanThumbnails = 'reader.getLanThumbnails';
  static const String readerListBookmarks = 'reader.listBookmarks';
  static const String readerOpenSession = 'reader.openSession';
  static const String readerGetPageImage = 'reader.getPageImage';
  static const String readerPrefetchPages = 'reader.prefetchPages';
  static const String readerSaveProgress = 'reader.saveProgress';
  static const String readerToggleBookmark = 'reader.toggleBookmark';
  static const String readerRemoveBookmark = 'reader.removeBookmark';
  static const String readerCloseSession = 'reader.closeSession';
  static const String readerCancelTranslation = 'reader.cancelTranslation';
  static const String readerCancelPageLoad = 'reader.cancelPageLoad';
  static const String readerSetContinuousTranslation =
      'reader.setContinuousTranslation';
  static const String readerPrepareTranslation = 'reader.prepareTranslation';
  static const String readerPredictColorLut = 'reader.predictColorLut';
  static const String readerEnhanceHdrtvnet = 'reader.enhanceHdrtvnet';
  static const String readerExtractPageSpeechText =
      'reader.extractPageSpeechText';

  // Downloads
  static const String downloadGetSummary = 'download.getSummary';
  static const String downloadPauseGallery = 'download.pauseGallery';
  static const String downloadResumeGallery = 'download.resumeGallery';
  static const String downloadRepairGallery = 'download.repairGallery';
  static const String downloadRetryGallery = 'download.retryGallery';
  static const String downloadReDownloadGallery = 'download.reDownloadGallery';
  static const String downloadDeleteGallery = 'download.deleteGallery';
  static const String downloadChangeGalleryGroup =
      'download.changeGalleryGroup';
  static const String downloadGetGroups = 'download.getGroups';
  static const String downloadPauseAll = 'download.pauseAll';
  static const String downloadResumeAll = 'download.resumeAll';
  static const String downloadPauseArchive = 'download.pauseArchive';
  static const String downloadResumeArchive = 'download.resumeArchive';
  static const String downloadDeleteArchive = 'download.deleteArchive';
  static const String downloadRefreshLocalGalleries =
      'download.refreshLocalGalleries';
  static const String downloadSearchDownloads = 'download.searchDownloads';
  static const String downloadMaterializeCachedGallery =
      'download.materializeCachedGallery';

  // Settings
  static const String settingsGetSnapshot = 'settings.getSnapshot';
  static const String settingsUpdate = 'settings.update';
  static const String settingsGetDetailedSection =
      'settings.getDetailedSection';
  static const String settingsUpdateDetailedSection =
      'settings.updateDetailedSection';

  // Account & Auth (v3)
  static const String accountGetStatus = 'account.getStatus';
  static const String accountLoginWithCookies = 'account.loginWithCookies';
  static const String accountGetCookies = 'account.getCookies';
  static const String accountLogout = 'account.logout';
  static const String accountGetAccountPool = 'account.getAccountPool';
  static const String accountAccountPoolAction = 'account.accountPoolAction';

  // EH & Tag Sets (v3)
  static const String ehGetTagSets = 'eh.getTagSets';
  static const String ehUpdateTagSet = 'eh.updateTagSet';
  static const String ehDeleteTagSet = 'eh.deleteTagSet';
  static const String ehGetImageLimits = 'eh.getImageLimits';
  static const String ehResetImageLimits = 'eh.resetImageLimits';

  // Blocking Rules (v3)
  static const String blockingGetRules = 'blocking.getRules';
  static const String blockingAddRule = 'blocking.addRule';
  static const String blockingDeleteRule = 'blocking.deleteRule';
  static const String blockingToggleRule = 'blocking.toggleRule';

  // Network & Proxy (v3)
  static const String networkGetProxyConfig = 'network.getProxyConfig';
  static const String networkSaveProxyConfig = 'network.saveProxyConfig';
  static const String networkGetImageRoutes = 'network.getImageRoutes';
  static const String networkImageRouteAction = 'network.imageRouteAction';

  // LAN Sharing (v3 + Handoff)
  static const String lanRemoteDownloadGallery = 'lan.remoteDownloadGallery';
  static const String lanMoveCacheToHost = 'lan.moveCacheToHost';
  static const String lanMigrateModelsToHost = 'lan.migrateModelsToHost';
  static const String lanMigrateDownloadsToHost = 'lan.migrateDownloadsToHost';
  static const String lanGetStatus = 'lan.getStatus';
  static const String lanSetEnabled = 'lan.setEnabled';
  static const String lanUpdateConfig = 'lan.updateConfig';
  static const String lanFetchPeerGalleries = 'lan.fetchPeerGalleries';
  static const String lanTrustPeer = 'lan.trustPeer';
  static const String lanRevokePeer = 'lan.revokePeer';
  static const String lanReconnectPeer = 'lan.reconnectPeer';
  static const String lanRespondPairingRequest = 'lan.respondPairingRequest';
  static const String lanTriggerHandoffSync = 'lan.triggerHandoffSync';
  static const String lanGetHostDashboardStats = 'lan.getHostDashboardStats';
  static const String lanSetSilentMode = 'lan.setSilentMode';

  // Download Subpages & Archive Bot (v3)
  static const String downloadGetExtraScanPaths = 'download.getExtraScanPaths';
  static const String downloadAddExtraScanPath = 'download.addExtraScanPath';
  static const String downloadRemoveExtraScanPath =
      'download.removeExtraScanPath';
  static const String archiveBotGetStatus = 'archiveBot.getStatus';
  static const String archiveBotSaveConfig = 'archiveBot.saveConfig';
  static const String archiveBotCheckIn = 'archiveBot.checkIn';

  // AI / Inference / Translation / Super-Res (v3 + Model Management)
  static const String aiGetStatus = 'ai.getStatus';
  static const String aiUpdateConfig = 'ai.updateConfig';
  static const String aiTranslateGalleryText = 'ai.translateGalleryText';
  static const String aiListModels = 'ai.listModels';
  static const String aiDownloadModel = 'ai.downloadModel';
  static const String aiCancelModelDownload = 'ai.cancelModelDownload';
  static const String aiDeleteModel = 'ai.deleteModel';
  static const String aiSelectModel = 'ai.selectModel';
  static const String aiSpeakText = 'ai.speakText';
  static const String aiStopSpeech = 'ai.stopSpeech';
  static const String aiTranscribeReferenceAudio =
      'ai.transcribeReferenceAudio';
  static const String lanCancelTask = 'lan.cancelTask';
  static const String lanCancelAllTasks = 'lan.cancelAllTasks';

  // Cloud Sync, Logs & Deep Links (v3)
  static const String cloudGetStatus = 'cloud.getStatus';
  static const String cloudListConfigs = 'cloud.listConfigs';
  static const String cloudUploadConfig = 'cloud.uploadConfig';
  static const String cloudDownloadConfig = 'cloud.downloadConfig';
  static const String logsListFiles = 'logs.listFiles';
  static const String logsReadFile = 'logs.readFile';
  static const String logsClearAll = 'logs.clearAll';
  static const String logsUploadToLan = 'logs.uploadToLan';
  static const String galleryResolveImagePageUrl =
      'gallery.resolveImagePageUrl';
}

/// Parses formatted EH total count values (e.g. `"1,465,200"`, `"50,000+"`, or
/// integer values) into a clean `int?` so Swift never fails decoding `Int?`.
int? parseBridgeTotalCount(Object? raw) {
  if (raw == null) {
    return null;
  }
  if (raw is int) {
    return raw;
  }
  if (raw is num) {
    return raw.toInt();
  }
  final String digits = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) {
    return null;
  }
  return int.tryParse(digits);
}

String themeModeToBridgeString(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.light:
      return 'light';
    case ThemeMode.dark:
      return 'dark';
    case ThemeMode.system:
      return 'system';
  }
}

ThemeMode parseBridgeThemeMode(Object? raw) {
  if (raw is int && raw >= 0 && raw < ThemeMode.values.length) {
    return ThemeMode.values[raw];
  }
  switch (raw?.toString().toLowerCase()) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    case 'system':
    default:
      return ThemeMode.system;
  }
}

RanklistType parseBridgeRanklistType(String? raw) {
  switch (raw?.toLowerCase()) {
    case 'alltime':
    case 'all_time':
      return RanklistType.allTime;
    case 'year':
      return RanklistType.year;
    case 'month':
      return RanklistType.month;
    case 'yesterday':
    case 'day':
    default:
      return RanklistType.day;
  }
}

Map<String, dynamic> galleryTagToBridgeMap(GalleryTag tag) {
  return <String, dynamic>{
    'namespace': tag.tagData.namespace,
    'key': tag.tagData.key,
    'translatedNamespace': tag.tagData.translatedNamespace,
    'tagName': tag.tagData.tagName,
    'color': tag.color?.toARGB32(),
    'backgroundColor': tag.backgroundColor?.toARGB32(),
  };
}

Map<String, dynamic> tagDataToBridgeMap(TagData tag) {
  return <String, dynamic>{
    'namespace': tag.namespace,
    'key': tag.key,
    'translatedNamespace': tag.translatedNamespace,
    'tagName': tag.tagName,
    'intro': tag.intro,
  };
}

Map<String, dynamic> galleryToBridgeMap(Gallery gallery) {
  return <String, dynamic>{
    'gid': gallery.gid,
    'token': gallery.token,
    'galleryUrl': gallery.galleryUrl.url,
    'title': gallery.title,
    'category': gallery.category,
    'coverUrl': gallery.cover.url,
    'coverWidth': gallery.cover.width,
    'coverHeight': gallery.cover.height,
    'coverPath': gallery.cover.path,
    'pageCount': gallery.pageCount,
    'rating': gallery.rating,
    'hasRated': gallery.hasRated,
    'isFavorite': gallery.isFavorite,
    'favoriteTagIndex': gallery.favoriteTagIndex,
    'favoriteTagName': gallery.favoriteTagName,
    'language': gallery.language,
    'uploader': gallery.uploader,
    'publishTime': gallery.publishTime,
    'isExpunged': gallery.isExpunged,
    'tags': gallery.sortedTags.map(galleryTagToBridgeMap).toList(),
  };
}

Map<String, dynamic> galleryHistoryToBridgeMap(
  GalleryHistoryModel history, {
  DateTime? lastReadTime,
  String? readDate,
}) {
  final bool hasValidTime =
      lastReadTime != null && lastReadTime.millisecondsSinceEpoch > 0;
  final String? resolvedReadDate =
      (readDate != null && readDate.isNotEmpty)
          ? readDate
          : (hasValidTime ? formatHistoryReadDate(lastReadTime) : null);
  return <String, dynamic>{
    'gid': history.galleryUrl.gid,
    'token': history.galleryUrl.token,
    'galleryUrl': history.galleryUrl.url,
    'title': history.title,
    'category': history.category,
    'coverUrl': history.coverUrl,
    'coverWidth': null,
    'coverHeight': null,
    'coverPath': null,
    'pageCount': history.pageCount,
    'rating': history.rating,
    'hasRated': false,
    'isFavorite': false,
    'favoriteTagIndex': null,
    'favoriteTagName': null,
    'language': history.language,
    'uploader': history.uploader,
    'publishTime': history.publishTime,
    'lastReadTime': hasValidTime ? lastReadTime.toIso8601String() : null,
    'readDate': resolvedReadDate?.isEmpty == true ? null : resolvedReadDate,
    'isExpunged': history.isExpunged,
    'tags': history.tags
        .map((String rawTag) {
          final int colon = rawTag.indexOf(':');
          final String ns = colon >= 0 ? rawTag.substring(0, colon) : '';
          final String key = colon >= 0 ? rawTag.substring(colon + 1) : rawTag;
          return <String, dynamic>{
            'namespace': ns,
            'key': key,
            'translatedNamespace': null,
            'tagName': null,
            'color': null,
            'backgroundColor': null,
          };
        })
        .toList(),
  };
}

Map<String, dynamic> thumbnailToBridgeMap(GalleryThumbnail thumb) {
  return <String, dynamic>{
    'href': thumb.href,
    'thumbUrl': thumb.thumbUrl,
    'isLarge': thumb.isLarge,
    'thumbWidth': thumb.thumbWidth,
    'thumbHeight': thumb.thumbHeight,
    'offset': thumb.offSet,
  };
}

Map<String, dynamic> commentToBridgeMap(GalleryComment comment) {
  return <String, dynamic>{
    'id': comment.id,
    'username': comment.username,
    'score': comment.score,
    'contentText': comment.content.text.trim(),
    'contentHtml': comment.content.innerHtml,
    'time': comment.time,
    'lastEditTime': comment.lastEditTime,
    'fromMe': comment.fromMe,
    'votedUp': comment.votedUp,
    'votedDown': comment.votedDown,
  };
}

Map<String, dynamic> galleryDetailToBridgeMap(GalleryDetail detail) {
  final Map<String, List<Map<String, dynamic>>> groupedTags =
      <String, List<Map<String, dynamic>>>{};
  detail.tags.forEach((String ns, List<GalleryTag> tags) {
    groupedTags[ns] = tags.map(galleryTagToBridgeMap).toList();
  });

  return <String, dynamic>{
    'gid': detail.galleryUrl.gid,
    'token': detail.galleryUrl.token,
    'galleryUrl': detail.galleryUrl.url,
    'rawTitle': detail.rawTitle,
    'japaneseTitle': detail.japaneseTitle,
    'category': detail.category,
    'coverUrl': detail.cover.url,
    'coverWidth': detail.cover.width,
    'coverHeight': detail.cover.height,
    'pageCount': detail.pageCount,
    'rating': detail.rating,
    'realRating': detail.realRating,
    'hasRated': detail.hasRated,
    'ratingCount': detail.ratingCount,
    'isFavorite': detail.isFavorite,
    'favoriteTagIndex': detail.favoriteTagIndex,
    'favoriteTagName': detail.favoriteTagName,
    'favoriteCount': detail.favoriteCount,
    'language': detail.language,
    'uploader': detail.uploader,
    'publishTime': detail.publishTime,
    'isExpunged': detail.isExpunged,
    'size': detail.size,
    'torrentCount': detail.torrentCount,
    'thumbnailsPageCount': detail.thumbnailsPageCount,
    'tags': groupedTags,
    'thumbnails': detail.thumbnails.map(thumbnailToBridgeMap).toList(),
    'comments': detail.comments.map(commentToBridgeMap).toList(),
  };
}

Map<String, dynamic> downloadedGalleryToBridgeMap(GalleryDownloadInfo info) {
  String? absoluteCoverPath;
  final String? relPath = info.coverImage?.path;
  if (relPath != null && relPath.isNotEmpty) {
    try {
      absoluteCoverPath =
          DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
        relPath,
      );
    } catch (_) {
      absoluteCoverPath = relPath;
    }
  }

  return <String, dynamic>{
    'gid': info.gid,
    'token': info.token,
    'title': info.title,
    'category': info.category,
    'pageCount': info.pageCount,
    'downloadedCount': info.downloadProgress.curCount,
    'status': info.downloadProgress.downloadStatus.name,
    'group': info.group,
    'coverUrl': info.coverImage?.url ?? '',
    'coverPath': absoluteCoverPath,
    'insertTime': info.insertTime,
    'speed': info.downloadProgress.downloadStatus == DownloadStatus.downloading
        ? info.speedComputer.speed
        : null,
  };
}

Map<String, dynamic> downloadedArchiveToBridgeMap(
  ArchiveDownloadedData archive,
  ArchiveDownloadInfo? info,
) {
  final ArchiveStatus status =
      info?.archiveStatus ?? ArchiveStatus.fromCode(archive.archiveStatusCode);
  return <String, dynamic>{
    'gid': archive.gid,
    'token': archive.token,
    'title': archive.title,
    'category': archive.category,
    'pageCount': archive.pageCount,
    'size': info?.size ?? archive.size,
    'downloadedBytes': info?.speedComputer.downloadedBytes ?? 0,
    'status': status.name,
    'group': info?.group ?? archive.groupName,
    'coverUrl': archive.coverUrl,
    'insertTime': archive.insertTime,
    'speed': status == ArchiveStatus.downloading
        ? info?.speedComputer.speed
        : null,
  };
}

Map<String, dynamic> localGalleryToBridgeMap(
  LocalGallery gallery, {
  bool isFromEHViewer = false,
  int pageCount = 0,
}) {
  String? absoluteCoverPath;
  final String? relPath = gallery.cover.path;
  if (relPath != null && relPath.isNotEmpty) {
    try {
      absoluteCoverPath =
          DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
        relPath,
      );
    } catch (_) {
      absoluteCoverPath = relPath;
    }
  }

  return <String, dynamic>{
    'title': gallery.title,
    'path': gallery.path,
    'pageCount': pageCount > 0 ? pageCount : countLocalGalleryPages(gallery.path),
    'coverPath': absoluteCoverPath,
    'isFromEHViewer': isFromEHViewer,
    'modifiedMillis': gallery.modified.millisecondsSinceEpoch,
  };
}

int countLocalGalleryPages(String path) {
  if (path.isEmpty) {
    return 0;
  }
  try {
    final Directory dir = Directory(path);
    if (!dir.existsSync()) {
      return 0;
    }
    var count = 0;
    for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
      if (entity is File && FileUtil.isImageExtension(entity.path)) {
        count++;
      }
    }
    return count;
  } catch (_) {
    return 0;
  }
}

/// Parses a flexible bridge `searchConfig` JSON map into JHenTai's [SearchConfig].
/// Tolerates partial maps (missing fields default to standard [SearchConfig] values)
/// and both enum names (`"gallery"`) and integer indices for `searchType`.
SearchConfig parseBridgeSearchConfig(
  Map<String, dynamic>? raw, {
  SearchType defaultSearchType = SearchType.gallery,
  String? categoryFilter,
}) {
  final SearchConfig config = SearchConfig(searchType: defaultSearchType);

  if (raw != null) {
    final Object? rawType = raw['searchType'];
    if (rawType is int && rawType >= 0 && rawType < SearchType.values.length) {
      config.searchType = SearchType.values[rawType];
    } else if (rawType is String) {
      for (final SearchType t in SearchType.values) {
        if (t.name.toLowerCase() == rawType.toLowerCase()) {
          config.searchType = t;
          break;
        }
      }
    }

    if (raw['includeDoujinshi'] is bool) {
      config.includeDoujinshi = raw['includeDoujinshi'] as bool;
    }
    if (raw['includeManga'] is bool) {
      config.includeManga = raw['includeManga'] as bool;
    }
    if (raw['includeArtistCG'] is bool) {
      config.includeArtistCG = raw['includeArtistCG'] as bool;
    }
    if (raw['includeGameCg'] is bool) {
      config.includeGameCg = raw['includeGameCg'] as bool;
    }
    if (raw['includeWestern'] is bool) {
      config.includeWestern = raw['includeWestern'] as bool;
    }
    if (raw['includeNonH'] is bool) {
      config.includeNonH = raw['includeNonH'] as bool;
    }
    if (raw['includeImageSet'] is bool) {
      config.includeImageSet = raw['includeImageSet'] as bool;
    }
    if (raw['includeCosplay'] is bool) {
      config.includeCosplay = raw['includeCosplay'] as bool;
    }
    if (raw['includeAsianPorn'] is bool) {
      config.includeAsianPorn = raw['includeAsianPorn'] as bool;
    }
    if (raw['includeMisc'] is bool) {
      config.includeMisc = raw['includeMisc'] as bool;
    }
    if (raw['keyword'] is String) {
      final String kw = (raw['keyword'] as String).trim();
      config.keyword = kw.isEmpty ? null : kw;
    }
    if (raw['language'] is String) {
      final String lang = (raw['language'] as String).trim();
      config.language = lang.isEmpty ? null : lang;
    }
    if (raw['searchExpungedGalleries'] is bool) {
      config.onlySearchExpungedGalleries =
          raw['searchExpungedGalleries'] as bool;
    } else if (raw['onlySearchExpungedGalleries'] is bool) {
      config.onlySearchExpungedGalleries =
          raw['onlySearchExpungedGalleries'] as bool;
    }
    if (raw['onlyShowGalleriesWithTorrents'] is bool) {
      config.onlyShowGalleriesWithTorrents =
          raw['onlyShowGalleriesWithTorrents'] as bool;
    }
    if (raw['pageAtLeast'] is num) {
      config.pageAtLeast = (raw['pageAtLeast'] as num).toInt();
    }
    if (raw['pageAtMost'] is num) {
      config.pageAtMost = (raw['pageAtMost'] as num).toInt();
    }
    if (raw['minimumRating'] is num) {
      config.minimumRating = (raw['minimumRating'] as num).toInt();
    }
    if (raw['disableFilterForLanguage'] is bool) {
      config.disableFilterForLanguage = raw['disableFilterForLanguage'] as bool;
    }
    if (raw['disableFilterForUploader'] is bool) {
      config.disableFilterForUploader = raw['disableFilterForUploader'] as bool;
    }
    if (raw['disableFilterForTags'] is bool) {
      config.disableFilterForTags = raw['disableFilterForTags'] as bool;
    }
    if (raw['searchFavoriteCategoryIndex'] is num) {
      config.searchFavoriteCategoryIndex =
          (raw['searchFavoriteCategoryIndex'] as num).toInt();
    }
    if (raw['tags'] is List) {
      final List<TagData> parsedTags = <TagData>[];
      for (final Object? item in raw['tags'] as List) {
        if (item is Map) {
          final Map<String, dynamic> map = Map<String, dynamic>.from(item);
          parsedTags.add(
            TagData(
              namespace: map['namespace']?.toString() ?? '',
              key: map['key']?.toString() ?? '',
              translatedNamespace: map['translatedNamespace']?.toString(),
              tagName: map['tagName']?.toString(),
              fullTagName: map['fullTagName']?.toString(),
              intro: map['intro']?.toString(),
              links: map['links']?.toString(),
            ),
          );
        }
      }
      if (parsedTags.isNotEmpty) {
        config.tags = parsedTags;
      }
    }
  }

  if (categoryFilter != null && categoryFilter.isNotEmpty) {
    _applySingleCategoryFilter(config, categoryFilter);
  }

  return config;
}

void _applySingleCategoryFilter(SearchConfig config, String category) {
  final String normalized = category.trim().toLowerCase().replaceAll(' ', '');
  if (normalized == 'all') {
    config.enableAllCategories();
    return;
  }
  config.disableAllCategories();
  switch (normalized) {
    case 'doujinshi':
      config.includeDoujinshi = true;
      break;
    case 'manga':
      config.includeManga = true;
      break;
    case 'artistcg':
      config.includeArtistCG = true;
      break;
    case 'gamecg':
      config.includeGameCg = true;
      break;
    case 'western':
      config.includeWestern = true;
      break;
    case 'non-h':
    case 'nonh':
      config.includeNonH = true;
      break;
    case 'imageset':
      config.includeImageSet = true;
      break;
    case 'cosplay':
      config.includeCosplay = true;
      break;
    case 'asianporn':
      config.includeAsianPorn = true;
      break;
    case 'misc':
      config.includeMisc = true;
      break;
    default:
      config.enableAllCategories();
      break;
  }
}

/// Converts a [SearchConfig] into a JSON-safe map (ensuring nested [TagData]
/// instances are serialized to maps rather than raw Drift objects).
Map<String, dynamic> searchConfigToBridgeMap(SearchConfig config) {
  final Map<String, dynamic> map = config.toJson();
  if (config.tags != null) {
    map['tags'] = config.tags!.map(tagDataToBridgeMap).toList();
  }
  return map;
}

/// Helper to safely cast platform channel maps (`Map<Object?, Object?>`) to
/// `Map<String, dynamic>`.
Map<String, dynamic> coerceBridgeMap(Object? raw) {
  if (raw == null) {
    return <String, dynamic>{};
  }
  if (raw is Map<String, dynamic>) {
    return raw;
  }
  if (raw is Map) {
    final Map<String, dynamic> result = <String, dynamic>{};
    raw.forEach((Object? key, Object? value) {
      if (key != null) {
        result[key.toString()] = _coerceBridgeValue(value);
      }
    });
    return result;
  }
  return <String, dynamic>{};
}

dynamic _coerceBridgeValue(Object? value) {
  if (value is Map) {
    return coerceBridgeMap(value);
  }
  if (value is List) {
    return value.map(_coerceBridgeValue).toList();
  }
  return value;
}

/// Converts a linked hash map of tags to a plain JSON-safe map.
Map<String, List<Map<String, dynamic>>> tagMapToBridgeMap(
  LinkedHashMap<String, List<GalleryTag>> tags,
) {
  final Map<String, List<Map<String, dynamic>>> out =
      <String, List<Map<String, dynamic>>>{};
  tags.forEach((String k, List<GalleryTag> v) {
    out[k] = v.map(galleryTagToBridgeMap).toList();
  });
  return out;
}

/// Converts a [CachedGalleryEntry] to a JSON-safe bridge map for SwiftUI.
Map<String, dynamic> cachedGalleryToBridgeMap(
  CachedGalleryEntry entry, {
  required Duration retention,
}) {
  final ({int daysLeft, bool expired})? countdown = computeCacheExpiryCountdown(
    cachedAt: entry.earliestLocalCachedAt,
    retention: retention,
  );
  return <String, dynamic>{
    'gid': entry.gid,
    'token': entry.token,
    'title': entry.title,
    'galleryUrl': entry.galleryUrl,
    'category': entry.category,
    'pageCount': entry.pageCount,
    'cachedCount': entry.cachedCount,
    'isComplete': entry.isComplete,
    'source': entry.source.name,
    'coverUrl': entry.coverImage?.url,
    'coverPath': entry.pages[0]?.localFilePath,
    'lanDeviceId': entry.lanDeviceId,
    'lanDeviceName': entry.lanDeviceName,
    'daysLeft': countdown?.daysLeft,
    'expired': countdown?.expired ?? false,
    'isMaterializing':
        cachedGalleryService.materializingGids.contains(entry.gid),
  };
}

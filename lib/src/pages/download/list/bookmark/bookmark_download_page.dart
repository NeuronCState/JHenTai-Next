import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/notification/tap_menu_button_notification.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/read_page_info_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:path/path.dart' as p;

class BookmarkDownloadPage extends StatefulWidget {
  const BookmarkDownloadPage({Key? key}) : super(key: key);

  @override
  State<BookmarkDownloadPage> createState() => _BookmarkDownloadPageState();
}

class _BookmarkDownloadPageState extends State<BookmarkDownloadPage> {
  List<Map<String, dynamic>> _galleries = const <Map<String, dynamic>>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadBookmarks();
  }

  Future<void> _loadBookmarks() async {
    try {
      final Map<String, dynamic> response =
          await nativeBridgeService.v3Handlers.handleBookmarksListGalleries();
      final List<dynamic> rawList =
          (response['galleries'] as List<dynamic>?) ?? const <dynamic>[];
      final List<Map<String, dynamic>> next = rawList
          .whereType<Map>()
          .map(Map<String, dynamic>.from)
          .toList(growable: false);
      if (!mounted) {
        return;
      }
      setState(() {
        _galleries = next;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() => _loading = false);
    }
  }

  Future<void> _openBookmarkPage(
    Map<String, dynamic> gallery,
    int pageIndex,
  ) async {
    final String galleryKey = gallery['galleryKey']?.toString() ?? '';
    final String source = gallery['source']?.toString() ?? 'online';
    final int? gid = (gallery['gid'] as num?)?.toInt();
    final String? token = gallery['token']?.toString();
    final String? galleryUrl = gallery['galleryUrl']?.toString();
    final String? localPath = gallery['localPath']?.toString();
    final String title = gallery['title']?.toString() ?? galleryKey;
    final int pageCount = (gallery['pageCount'] as num?)?.toInt() ?? 0;

    ReadPageInfo? readPageInfo;

    if (source == 'downloaded' && gid != null) {
      final GalleryDownloadInfo? info =
          galleryDownloadService.galleryDownloadInfos[gid];
      if (info != null) {
        readPageInfo = await buildDownloadedGalleryReadPageInfo(
          info,
          initialIndex: pageIndex,
        );
      }
    } else if (source == 'archive' && gid != null) {
      ArchiveDownloadedData? archive;
      for (final ArchiveDownloadedData item in archiveDownloadService.archives) {
        if (item.gid == gid) {
          archive = item;
          break;
        }
      }
      if (archive != null) {
        readPageInfo = await buildArchiveReadPageInfo(
          archive,
          initialIndex: pageIndex,
        );
      }
    } else if (source == 'local' || galleryKey.startsWith('local:')) {
      final String targetPath = p.normalize(
        localPath ??
            (galleryKey.startsWith('local:')
                ? galleryKey.substring(6)
                : ''),
      );
      LocalGallery? matchedLocal;
      for (final LocalGallery item in localGalleryService.allGalleries) {
        if (p.normalize(item.path) == targetPath) {
          matchedLocal = item;
          break;
        }
      }
      if (matchedLocal != null) {
        readPageInfo = await buildLocalGalleryReadPageInfo(
          matchedLocal,
          initialIndex: pageIndex,
        );
      }
    }

    if (readPageInfo == null &&
        gid != null &&
        token != null &&
        token.isNotEmpty &&
        pageCount > 0) {
      final SuperResolutionInfo? srInfo = superResolutionService.get(
        gid,
        SuperResolutionType.gallery,
      );
      readPageInfo = ReadPageInfo(
        mode: ReadMode.online,
        gid: gid,
        token: token,
        galleryTitle: title,
        galleryUrl: galleryUrl,
        initialIndex: pageIndex.clamp(0, pageCount - 1),
        pageCount: pageCount,
        readProgressRecordStorageKey: gid.toString(),
        useSuperResolution: srInfo != null,
      );
    }

    if (readPageInfo != null) {
      await toRoute(Routes.read, arguments: readPageInfo);
      await _loadBookmarks();
      return;
    }

    if (galleryUrl != null && galleryUrl.isNotEmpty) {
      try {
        await toRoute(
          Routes.details,
          arguments: DetailsPageArgument(
            galleryUrl: GalleryUrl.parse(galleryUrl),
          ),
        );
        await _loadBookmarks();
        return;
      } catch (_) {}
    }

    toast('failed'.tr);
  }

  Future<void> _removeBookmark(String galleryKey, int pageIndex) async {
    await readerBookmarkService.remove(
      galleryKey: galleryKey,
      pageIndex: pageIndex,
    );
    await _loadBookmarks();
  }

  @override
  Widget build(BuildContext context) {
    final bool showMenuOrBack = styleSetting.isInV2Layout;
    final bool atTop = isRouteAtTop(Routes.download);

    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        leading: showMenuOrBack
            ? (ThemeConfig.isApple
                ? EHAppleIconButton(
                    icon: Icon(
                      atTop ? Icons.arrow_back : Icons.menu,
                      size: 20,
                    ),
                    onPressed: () {
                      if (atTop) {
                        backRoute(currentRoute: Routes.download);
                      } else {
                        TapMenuButtonNotification().dispatch(context);
                      }
                    },
                  )
                : IconButton(
                    onPressed: () {
                      if (atTop) {
                        backRoute(currentRoute: Routes.download);
                      } else {
                        TapMenuButtonNotification().dispatch(context);
                      }
                    },
                    icon: Icon(atTop ? Icons.arrow_back : Icons.menu),
                  ))
            : null,
        title: const DownloadPageSegmentControl(
          galleryType: DownloadPageGalleryType.bookmarks,
        ),
        actions: [
          if (ThemeConfig.isApple)
            EHAppleIconButton(
              icon: const Icon(Icons.refresh, size: 20),
              tooltip: 'refresh'.tr,
              onPressed: _loadBookmarks,
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'refresh'.tr,
              onPressed: _loadBookmarks,
            ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_galleries.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadBookmarks,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(
            bottom: UIConfig.liquidGlassNavContentInset(context) + 16,
          ),
          children: [
            SizedBox(height: MediaQuery.sizeOf(context).height * 0.28),
            Icon(
              Icons.bookmark_border,
              size: 48,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Center(
              child: Text(
                'noBookmarks'.tr,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadBookmarks,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          12,
          12,
          12,
          UIConfig.liquidGlassNavContentInset(context) + 16,
        ),
        itemCount: _galleries.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (BuildContext context, int index) {
          return _BookmarkGalleryCard(
            gallery: _galleries[index],
            onTapPage: (int pageIndex) =>
                _openBookmarkPage(_galleries[index], pageIndex),
            onRemovePage: (int pageIndex) => _removeBookmark(
              _galleries[index]['galleryKey']?.toString() ?? '',
              pageIndex,
            ),
          );
        },
      ),
    );
  }
}

class _BookmarkGalleryCard extends StatelessWidget {
  final Map<String, dynamic> gallery;
  final ValueChanged<int> onTapPage;
  final ValueChanged<int> onRemovePage;

  const _BookmarkGalleryCard({
    required this.gallery,
    required this.onTapPage,
    required this.onRemovePage,
  });

  String _sourceLabel(String source) => switch (source) {
    'downloaded' => 'gallery'.tr,
    'archive' => 'archive'.tr,
    'local' => 'local'.tr,
    _ => 'home'.tr,
  };

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String title =
        gallery['title']?.toString() ??
        gallery['galleryKey']?.toString() ??
        '';
    final String source = gallery['source']?.toString() ?? 'online';
    final List<int> pageIndices = ((gallery['pageIndices'] as List?) ?? const [])
        .map((dynamic e) => (e as num?)?.toInt())
        .whereType<int>()
        .toList(growable: false);

    return Card(
      elevation: ThemeConfig.isApple ? 0 : 1,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ThemeConfig.isApple ? 14 : 10),
        side: ThemeConfig.isApple
            ? BorderSide(
                color: colorScheme.outlineVariant.withValues(alpha: 0.45),
              )
            : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildCover(context),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.secondaryContainer.withValues(
                            alpha: 0.7,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _sourceLabel(source),
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: colorScheme.onSecondaryContainer,
                              ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.bookmark,
                        size: 14,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '${pageIndices.length}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final int pageIndex in pageIndices)
                        _BookmarkPageChip(
                          pageIndex: pageIndex,
                          onTap: () => onTapPage(pageIndex),
                          onRemove: () => onRemovePage(pageIndex),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String? coverPath =
        gallery['coverPath']?.toString() ??
        gallery['coverFilePath']?.toString() ??
        gallery['localCoverPath']?.toString();
    final String? coverUrl = gallery['coverUrl']?.toString();

    final Widget fallback = Container(
      width: 64,
      height: 90,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        Icons.bookmark,
        color: colorScheme.onSurfaceVariant,
        size: 24,
      ),
    );

    if (coverPath != null && coverPath.isNotEmpty) {
      final File file = File(coverPath);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.file(
            file,
            width: 64,
            height: 90,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => fallback,
          ),
        );
      }
    }

    if (coverUrl != null && coverUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: EHImage(
          galleryImage: GalleryImage(url: coverUrl),
          containerWidth: 64,
          containerHeight: 90,
          fit: BoxFit.cover,
        ),
      );
    }

    return fallback;
  }
}

class _BookmarkPageChip extends StatelessWidget {
  final int pageIndex;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _BookmarkPageChip({
    required this.pageIndex,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Material(
      color: colorScheme.primaryContainer.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(left: 10, right: 6, top: 4, bottom: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'P.${pageIndex + 1}',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.close,
                    size: 14,
                    color: colorScheme.onPrimaryContainer.withValues(
                      alpha: 0.8,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

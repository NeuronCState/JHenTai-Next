import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_translated_text.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Displays galleries discovered in the local image cache and/or on connected
/// trusted LAN peers alongside downloaded and local libraries.
///
/// Full caches appear as completed items marked with a "Cached" badge; partial
/// caches display a progress bar matching the download card style. Each entry
/// offers a "Save to local" action that materializes ONLY the already-cached
/// pages into local download storage (leaving incomplete ones paused so the
/// user can resume downloading the missing pages later).
class CachedGallerySection extends StatefulWidget {
  const CachedGallerySection({super.key, this.bottomInset = 0});

  final double bottomInset;

  @override
  State<CachedGallerySection> createState() => _CachedGallerySectionState();
}

class _CachedGallerySectionState extends State<CachedGallerySection> {
  static const double _minListHeight = 96.0;

  bool _expanded = true;
  double? _listHeight;

  @override
  void initState() {
    super.initState();
    _restoreHeight();
    cachedGalleryService.refresh();
  }

  Future<void> _restoreHeight() async {
    try {
      final String? raw = await localConfigService.read(
        configKey: ConfigEnum.cachedGallerySectionHeight,
      );
      final double? parsed = raw == null ? null : double.tryParse(raw);
      if (parsed != null && parsed >= _minListHeight && mounted) {
        setState(() => _listHeight = parsed);
      }
    } on Object {
      // Safe fallback when config service is unavailable in isolated tests.
    }
  }

  void _persistHeight() {
    final double? height = _listHeight;
    if (height == null) {
      return;
    }
    localConfigService.write(
      configKey: ConfigEnum.cachedGallerySectionHeight,
      value: height.toStringAsFixed(1),
    );
  }

  void _openEntry(CachedGalleryEntry entry) {
    if (entry.galleryUrl.isEmpty || entry.token.isEmpty) {
      toast('lanGalleryOpenFailed'.tr);
      return;
    }
    toRoute(
      Routes.read,
      arguments: ReadPageInfo(
        mode: ReadMode.online,
        gid: entry.gid,
        token: entry.token,
        galleryTitle: entry.title,
        galleryUrl: entry.galleryUrl,
        sourceDeviceId: entry.lanDeviceId,
        initialIndex: 0,
        pageCount: entry.pageCount > 0 ? entry.pageCount : entry.cachedCount,
        readProgressRecordStorageKey: entry.gid.toString(),
        useSuperResolution: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GetBuilder<CachedGalleryService>(
      id: CachedGalleryService.cachedGalleriesChangedId,
      builder: (service) {
        final List<CachedGalleryEntry> entries = service.entries;
        if (entries.isEmpty) {
          return const SizedBox.shrink();
        }
        final double screenHeight = MediaQuery.sizeOf(context).height;
        final double defaultListHeight = (screenHeight * 0.36).clamp(
          140.0,
          320.0,
        );
        final double maxAllowedHeight = (screenHeight * 0.72).clamp(
          240.0,
          720.0,
        );
        final double effectiveListHeight = (_listHeight ?? defaultListHeight)
            .clamp(_minListHeight, maxAllowedHeight);
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(
              top: BorderSide(
                color: Theme.of(context).dividerColor.withValues(alpha: 0.65),
                width: 0.5,
              ),
            ),
          ),
          padding: EdgeInsets.only(bottom: widget.bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MouseRegion(
                cursor: SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (DragUpdateDetails details) {
                    setState(() {
                      if (!_expanded && details.delta.dy < 0) {
                        _expanded = true;
                      }
                      final double base = _listHeight ?? defaultListHeight;
                      _listHeight = (base - details.delta.dy).clamp(
                        _minListHeight,
                        maxAllowedHeight,
                      );
                    });
                  },
                  onVerticalDragEnd: (_) => _persistHeight(),
                  child: SizedBox(
                    height: 10,
                    width: double.infinity,
                    child: Center(
                      child: Container(
                        width: 36,
                        height: 3,
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.outline.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _buildHeader(context, service, entries.length),
              if (_expanded)
                SizedBox(
                  height: effectiveListHeight,
                  child: ListView.builder(
                    padding: const EdgeInsets.only(bottom: 4),
                    itemCount: entries.length,
                    itemBuilder:
                        (context, index) => _buildEntryCard(
                          context,
                          service,
                          entries[index],
                        ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    CachedGalleryService service,
    int count,
  ) {
    return InkWell(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        color:
            ThemeConfig.isApple
                ? Theme.of(
                  context,
                ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.42)
                : UIConfig.groupListColor(context),
        child: Row(
          children: [
            const Icon(Icons.cached, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${'cachedGalleries'.tr} ($count)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (service.isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'refresh'.tr,
                icon: const Icon(Icons.refresh),
                onPressed: () => service.refresh(force: true),
              ),
            Icon(
              _expanded ? Icons.expand_more : Icons.expand_less,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryCard(
    BuildContext context,
    CachedGalleryService service,
    CachedGalleryEntry entry,
  ) {
    final bool busy = service.materializingGids.contains(entry.gid);
    final double? progress = entry.progress;
    final String badgeText = switch (entry.source) {
      CachedGallerySource.local => 'cached'.tr,
      CachedGallerySource.lan => 'lanCached'.tr,
      CachedGallerySource.mixed => 'mixedCached'.tr,
    };
    final Color badgeColor = switch (entry.source) {
      CachedGallerySource.local => Theme.of(context).colorScheme.primary,
      CachedGallerySource.lan => Colors.teal,
      CachedGallerySource.mixed => Colors.indigo,
    };

    final ({int daysLeft, bool expired})? expiry = computeCacheExpiryCountdown(
      cachedAt: entry.earliestLocalCachedAt,
      retention: networkSetting.effectiveCacheImageExpireDuration,
    );
    final String? expiryText =
        expiry == null
            ? null
            : expiry.expired
            ? 'cacheExpired'.tr
            : 'cacheExpiresInDays'.trParams({
              'days': '${expiry.daysLeft}',
            });

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openEntry(entry),
      child: Container(
        height: UIConfig.downloadPageCardHeight,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              width: 0.5,
              color: Theme.of(context).dividerColor.withValues(alpha: 0.55),
            ),
          ),
        ),
        child: Row(
          children: [
            _buildCover(context, entry),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(
                  left: 8,
                  right: 4,
                  top: 6,
                  bottom: 6,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    EHTranslatedText(
                      entry.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: UIConfig.downloadPageCardTitleSize,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: badgeColor.withValues(alpha: 0.45),
                              width: 0.5,
                            ),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: badgeColor,
                            ),
                          ),
                        ),
                        if (expiryText != null) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.schedule,
                            size: 11,
                            color:
                                expiry!.expired
                                    ? Theme.of(context).colorScheme.error
                                    : UIConfig.downloadPageCardTextColor(
                                      context,
                                    ),
                          ),
                          const SizedBox(width: 2),
                          Text(
                            expiryText,
                            style: TextStyle(
                              fontSize: 10,
                              color:
                                  expiry.expired
                                      ? Theme.of(context).colorScheme.error
                                      : UIConfig.downloadPageCardTextColor(
                                        context,
                                      ),
                            ),
                          ),
                        ],
                        if (entry.lanDeviceName != null &&
                            entry.lanDeviceName!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              entry.lanDeviceName!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: UIConfig.downloadPageCardTextColor(
                                  context,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        if (entry.isComplete) ...[
                          Icon(
                            Icons.check_circle_outline,
                            size: 13,
                            color: badgeColor,
                          ),
                          const SizedBox(width: 3),
                        ],
                        Text(
                          entry.pageCount > 0
                              ? '${entry.cachedCount}/${entry.pageCount}'
                              : 'cachedPagesCount'.trParams({
                                'count': '${entry.cachedCount}',
                              }),
                          style: TextStyle(
                            fontSize: UIConfig.downloadPageCardTextSize,
                            color: UIConfig.downloadPageCardTextColor(context),
                          ),
                        ),
                      ],
                    ),
                    if (!entry.isComplete && progress != null)
                      SizedBox(
                        height: 3,
                        child:
                            ThemeConfig.isApple
                                ? GlassProgressIndicator.linear(
                                  value: progress,
                                  color:
                                      UIConfig.downloadPageProgressIndicatorColor(
                                        context,
                                      ),
                                )
                                : LinearProgressIndicator(
                                  value: progress,
                                  color:
                                      UIConfig.downloadPageProgressIndicatorColor(
                                        context,
                                      ),
                                ),
                      ).marginOnly(top: 4),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed:
                    busy ? null : () => service.materializeGallery(entry),
                icon:
                    busy
                        ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : Icon(
                          Icons.save_alt,
                          size: 16,
                          color: UIConfig.resumePauseButtonColor(context),
                        ),
                label: Text(
                  'saveCacheToLocal'.tr,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: UIConfig.resumePauseButtonColor(context),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context, CachedGalleryEntry entry) {
    final CachedGalleryPage? first = entry.pages[0];
    if (first != null && first.localFilePath != null) {
      return Image.file(
        File(first.localFilePath!),
        width: UIConfig.downloadPageCoverWidth,
        height: UIConfig.downloadPageCoverHeight,
        fit: BoxFit.fitWidth,
        errorBuilder:
            (_, __, ___) => _coverPlaceholder(context),
      );
    }
    if (entry.coverBytes != null && entry.coverBytes!.isNotEmpty) {
      return Image.memory(
        entry.coverBytes is Uint8List
            ? entry.coverBytes! as Uint8List
            : Uint8List.fromList(entry.coverBytes!),
        width: UIConfig.downloadPageCoverWidth,
        height: UIConfig.downloadPageCoverHeight,
        fit: BoxFit.fitWidth,
        errorBuilder:
            (_, __, ___) => _coverPlaceholder(context),
      );
    }
    final GalleryImage? cover = entry.coverImage;
    if (cover != null && cover.url.isNotEmpty) {
      return EHImage(
        galleryImage: cover,
        containerWidth: UIConfig.downloadPageCoverWidth,
        containerHeight: UIConfig.downloadPageCoverHeight,
        fit: BoxFit.fitWidth,
        maxBytes: 2 * 1024 * 1024,
      );
    }
    return _coverPlaceholder(context);
  }

  Widget _coverPlaceholder(BuildContext context) {
    return Container(
      width: UIConfig.downloadPageCoverWidth,
      height: UIConfig.downloadPageCoverHeight,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Center(child: Icon(Icons.cached, size: 24)),
    );
  }
}

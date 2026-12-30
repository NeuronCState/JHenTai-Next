import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/utils/read_page_info_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_translated_text.dart';

/// Displays local (non-JHenTai-downloaded) galleries inside the merged Gallery
/// tab alongside downloaded and cached galleries.
class LocalGallerySection extends StatefulWidget {
  const LocalGallerySection({super.key, this.bottomInset = 0});

  final double bottomInset;

  @override
  State<LocalGallerySection> createState() => _LocalGallerySectionState();
}

class _LocalGallerySectionState extends State<LocalGallerySection> {
  bool _expanded = true;

  @override
  void initState() {
    super.initState();
    localGalleryService.refreshLocalGalleries();
  }

  Future<void> _openLocal(LocalGallery gallery) async {
    toRoute(
      Routes.read,
      arguments: await buildLocalGalleryReadPageInfo(gallery),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GetBuilder<LocalGalleryService>(
      id: localGalleryService.galleryCountChangedId,
      builder: (service) {
        final List<LocalGallery> galleries = service.allGalleries;
        if (galleries.isEmpty) {
          return const SizedBox.shrink();
        }
        final double maxListHeight =
            (MediaQuery.sizeOf(context).height * 0.28).clamp(110.0, 260.0);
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
              InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  color:
                      ThemeConfig.isApple
                          ? Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.42)
                          : UIConfig.groupListColor(context),
                  child: Row(
                    children: [
                      const Icon(Icons.folder_outlined, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${'local'.tr} (${galleries.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        tooltip: 'refresh'.tr,
                        icon: const Icon(Icons.refresh),
                        onPressed: service.refreshLocalGalleries,
                      ),
                      Icon(
                        _expanded ? Icons.expand_more : Icons.expand_less,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded)
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxListHeight),
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 4),
                    itemCount: galleries.length,
                    itemBuilder:
                        (context, index) =>
                            _buildItem(context, galleries[index]),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildItem(BuildContext context, LocalGallery gallery) {
    const Color badgeColor = Colors.blueGrey;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openLocal(gallery),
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
            EHImage(
              galleryImage: gallery.cover,
              containerWidth: UIConfig.downloadPageCoverWidth,
              containerHeight: UIConfig.downloadPageCoverHeight,
              fit: BoxFit.fitWidth,
              maxBytes: 2 * 1024 * 1024,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(
                  left: 8,
                  right: 8,
                  top: 6,
                  bottom: 6,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    EHTranslatedText(
                      gallery.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: UIConfig.downloadPageCardTitleSize,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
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
                        'local'.tr,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: badgeColor,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      gallery.modified.millisecondsSinceEpoch > 0
                          ? '${gallery.modified.year}-${gallery.modified.month.toString().padLeft(2, '0')}-${gallery.modified.day.toString().padLeft(2, '0')}'
                          : gallery.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: UIConfig.downloadPageCardTextSize,
                        color: UIConfig.downloadPageCardTextColor(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

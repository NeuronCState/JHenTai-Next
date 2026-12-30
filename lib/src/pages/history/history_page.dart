import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/consts/locale_consts.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/eh_translated_text.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../base/base_page.dart';
import 'history_page_logic.dart';
import 'history_page_state.dart';

class HistoryPage extends BasePage {
  HistoryPage({
    Key? key,
    bool showMenuButton = false,
    bool showTitle = false,
    String? name,
  }) : super(
         key: key,
         showMenuButton: showMenuButton,
         showTitle: showTitle,
         showJumpButton: true,
         showScroll2TopButton: true,
         name: name,
       );

  @override
  HistoryPageLogic get logic =>
      Get.put<HistoryPageLogic>(HistoryPageLogic(), permanent: true);

  @override
  HistoryPageState get state => Get.find<HistoryPageLogic>().state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<HistoryService>(
      id: HistoryService.historyUpdateId,
      init: historyService,
      builder: (_) => super.build(context),
    );
  }

  @override
  List<Widget> buildAppBarActions() {
    final ListMode activeMode = logic.currentListMode;
    return [
      if (ThemeConfig.isApple)
        EHGlassMenu(
          triggerBuilder: (BuildContext context, VoidCallback toggle) =>
              EHAppleIconButton(
            tooltip: 'pageListStyle'.tr,
            icon: Icon(
              activeMode == ListMode.timeline
                  ? Icons.timeline
                  : Icons.view_list_outlined,
              size: 22,
            ),
            onPressed: toggle,
          ),
          items: [
            _buildGlassModeMenuItem(
              ListMode.timeline,
              'historyTimelineMode'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(ListMode.flat, 'flat'.tr, activeMode),
            _buildGlassModeMenuItem(
              ListMode.flatWithoutTags,
              'flatWithoutTags'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(
              ListMode.listWithTags,
              'listWithTags'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(
              ListMode.listWithoutTags,
              'listWithoutTags'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(
              ListMode.waterfallFlowSmall,
              'waterfallFlowSmall'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(
              ListMode.waterfallFlowMedium,
              'waterfallFlowMedium'.tr,
              activeMode,
            ),
            _buildGlassModeMenuItem(
              ListMode.waterfallFlowBig,
              'waterfallFlowBig'.tr,
              activeMode,
            ),
          ],
        )
      else
        PopupMenuButton<ListMode>(
          tooltip: 'pageListStyle'.tr,
          initialValue: activeMode,
          onSelected: logic.selectListMode,
          itemBuilder: (BuildContext context) => [
            _buildModeMenuItem(ListMode.timeline, 'historyTimelineMode'.tr, activeMode),
            _buildModeMenuItem(ListMode.flat, 'flat'.tr, activeMode),
            _buildModeMenuItem(ListMode.flatWithoutTags, 'flatWithoutTags'.tr, activeMode),
            _buildModeMenuItem(ListMode.listWithTags, 'listWithTags'.tr, activeMode),
            _buildModeMenuItem(ListMode.listWithoutTags, 'listWithoutTags'.tr, activeMode),
            _buildModeMenuItem(ListMode.waterfallFlowSmall, 'waterfallFlowSmall'.tr, activeMode),
            _buildModeMenuItem(ListMode.waterfallFlowMedium, 'waterfallFlowMedium'.tr, activeMode),
            _buildModeMenuItem(ListMode.waterfallFlowBig, 'waterfallFlowBig'.tr, activeMode),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Icon(
              activeMode == ListMode.timeline ? Icons.timeline : Icons.view_list_outlined,
              size: 25,
            ),
          ),
        ),
      const SizedBox(width: 4),
      EHAppleIconButton(
        icon: const Icon(Icons.delete_outline_outlined, size: 27),
        onPressed: logic.handleTapDeleteButton,
      ),
      if (state.galleries.isNotEmpty) const SizedBox(width: 8),
      ...super.buildAppBarActions(),
    ];
  }

  GlassMenuItem _buildGlassModeMenuItem(
    ListMode mode,
    String label,
    ListMode activeMode,
  ) {
    final bool selected = mode == activeMode;
    return GlassMenuItem(
      title: label,
      isSelected: selected,
      trailing: selected ? const Icon(CupertinoIcons.check_mark, size: 16) : null,
      onTap: () => logic.selectListMode(mode),
    );
  }

  PopupMenuItem<ListMode> _buildModeMenuItem(
    ListMode mode,
    String label,
    ListMode activeMode,
  ) {
    final bool selected = mode == activeMode;
    return PopupMenuItem<ListMode>(
      value: mode,
      child: Row(
        children: [
          Icon(
            selected ? Icons.check : null,
            size: 18,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  @override
  Widget buildGalleryCollection(BuildContext context) {
    if (!logic.isTimelineActive) {
      return super.buildGalleryCollection(context);
    }
    return _buildTimelineCollection(context);
  }

  Widget _buildTimelineCollection(BuildContext context) {
    final List<_TimelineDayGroup> groups = _buildTimelineDayGroups(
      state.galleries,
      state.galleryReadTimes,
      state.galleryReadDates,
      state.lastReadTimes,
    );
    bool loadMoreScheduled = false;

    void scheduleLoadMore(int index) {
      if (state.loadingState != LoadingState.idle ||
          state.refreshState == LoadingState.loading ||
          loadMoreScheduled ||
          index < groups.length - 2) {
        return;
      }
      loadMoreScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        loadMoreScheduled = false;
        if (!logic.isClosed &&
            state.loadingState == LoadingState.idle &&
            state.refreshState != LoadingState.loading) {
          logic.loadMore();
        }
      });
    }

    return SliverList(
      key: const ValueKey('historyTimelineSliver'),
      delegate: SliverChildBuilderDelegate(
        (BuildContext context, int index) {
          scheduleLoadMore(index);
          final _TimelineDayGroup group = groups[index];
          return _TimelineDayRow(
            group: group,
            isFirst: index == 0,
            isLast: index == groups.length - 1,
            onTapGallery: logic.handleTapGalleryCard,
            onLongPressGallery: (Gallery g, Offset pos) =>
                logic.handleLongPressCard(context, g, position: pos),
            onSecondaryTapGallery: (Gallery g, Offset pos) =>
                logic.handleSecondaryTapCard(context, g, position: pos),
          );
        },
        childCount: groups.length,
      ),
    );
  }

  List<_TimelineDayGroup> _buildTimelineDayGroups(
    List<Gallery> galleries,
    List<DateTime> galleryReadTimes,
    List<String> galleryReadDates,
    Map<int, DateTime> lastReadTimes,
  ) {
    final DateTime now = DateTime.now();
    final String todayKey = formatHistoryReadDate(now);
    final String yesterdayKey =
        formatHistoryReadDate(now.subtract(const Duration(days: 1)));

    String formatDayLabel(String dayKey) {
      if (dayKey.isEmpty) {
        return 'unknownDate'.tr;
      }
      if (dayKey == todayKey) {
        return '${'today'.tr} · $dayKey';
      }
      if (dayKey == yesterdayKey) {
        return '${'yesterday'.tr} · $dayKey';
      }
      return dayKey;
    }

    final List<_TimelineDayGroup> groups = [];
    final Map<String, int> groupIndexByKey = {};

    for (int i = 0; i < galleries.length; i++) {
      final Gallery gallery = galleries[i];
      final DateTime? time = i < galleryReadTimes.length
          ? galleryReadTimes[i]
          : lastReadTimes[gallery.gid];
      final String explicitDate =
          i < galleryReadDates.length ? galleryReadDates[i] : '';
      final String dayKey = explicitDate.isNotEmpty
          ? explicitDate
          : (time != null ? formatHistoryReadDate(time) : '');
      final String mapKey = dayKey.isEmpty ? 'unknown' : dayKey;
      final _TimelineGalleryItem item = _TimelineGalleryItem(
        gallery: gallery,
        time: time,
        readDate: dayKey.isEmpty ? null : dayKey,
      );

      final int? existingIndex = groupIndexByKey[mapKey];
      if (existingIndex != null) {
        groups[existingIndex].items.add(item);
      } else {
        groupIndexByKey[mapKey] = groups.length;
        groups.add(
          _TimelineDayGroup(
            dateLabel: formatDayLabel(dayKey),
            items: [item],
          ),
        );
      }
    }
    return groups;
  }
}

class _TimelineGalleryItem {
  final Gallery gallery;
  final DateTime? time;
  final String? readDate;

  const _TimelineGalleryItem({
    required this.gallery,
    required this.time,
    required this.readDate,
  });
}

class _TimelineDayGroup {
  final String dateLabel;
  final List<_TimelineGalleryItem> items;

  _TimelineDayGroup({
    required this.dateLabel,
    required this.items,
  });
}

class _TimelineDayRow extends StatelessWidget {
  const _TimelineDayRow({
    required this.group,
    required this.isFirst,
    required this.isLast,
    required this.onTapGallery,
    required this.onLongPressGallery,
    required this.onSecondaryTapGallery,
  });

  final _TimelineDayGroup group;
  final bool isFirst;
  final bool isLast;
  final void Function(Gallery) onTapGallery;
  final void Function(Gallery, Offset) onLongPressGallery;
  final void Function(Gallery, Offset) onSecondaryTapGallery;

  @override
  Widget build(BuildContext context) {
    final Color lineColor = Theme.of(context).dividerColor;
    final Color accentColor = Theme.of(context).colorScheme.primary;
    final double rightPadding = ThemeConfig.isApple ? 8 : 12;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool isWide = constraints.maxWidth >= 560;
        if (isWide) {
          const double dateWidth = 116;
          const double axisWidth = 24;
          final double contentWidth =
              (constraints.maxWidth - dateWidth - axisWidth - rightPadding)
                  .clamp(120.0, double.infinity);
          final double cardWidth = contentWidth < 144 ? contentWidth : 144;

          return Stack(
            children: [
              Positioned(
                left: dateWidth + (axisWidth / 2) - 1,
                top: isFirst ? 20 : 0,
                bottom: isLast ? null : 0,
                height: isLast ? 20 : null,
                child: Container(width: 2, color: lineColor),
              ),
              Positioned(
                left: dateWidth + (axisWidth / 2) - 5,
                top: 15,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: accentColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: UIConfig.backGroundColor(context),
                      width: 2,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(
                  right: rightPadding,
                  bottom: isLast ? 8 : 16,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: dateWidth,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8, right: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              group.dateLabel,
                              textAlign: TextAlign.right,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).textTheme.titleMedium?.color,
                              ),
                            ),
                            const SizedBox(height: 4),
                            _buildCountPill(accentColor),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: axisWidth),
                    Expanded(
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: group.items
                            .map(
                              (item) => _TimelineGalleryCard(
                                item: item,
                                cardWidth: cardWidth,
                                onTap: onTapGallery,
                                onLongPress: onLongPressGallery,
                                onSecondaryTap: onSecondaryTapGallery,
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }

        final double wrapWidth =
            (constraints.maxWidth - 24).clamp(110.0, double.infinity);
        final double cardWidth = ((wrapWidth - 8) / 2).clamp(110.0, 148.0);

        return Padding(
          padding: EdgeInsets.fromLTRB(12, 4, 12, isLast ? 8 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: accentColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      group.dateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).textTheme.titleMedium?.color,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildCountPill(accentColor),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: group.items
                    .map(
                      (item) => _TimelineGalleryCard(
                        item: item,
                        cardWidth: cardWidth,
                        onTap: onTapGallery,
                        onLongPress: onLongPressGallery,
                        onSecondaryTap: onSecondaryTapGallery,
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCountPill(Color accentColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '${group.items.length}',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: accentColor,
        ),
      ),
    );
  }
}

class _TimelineGalleryCard extends StatelessWidget {
  const _TimelineGalleryCard({
    required this.item,
    required this.cardWidth,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTap,
  });

  final _TimelineGalleryItem item;
  final double cardWidth;
  final void Function(Gallery) onTap;
  final void Function(Gallery, Offset) onLongPress;
  final void Function(Gallery, Offset) onSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final Gallery gallery = item.gallery;
    final DateTime? time = item.time;
    final String timeText =
        time != null && time.millisecondsSinceEpoch > 0
            ? '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}'
            : '--:--';
    final bool downloaded =
        galleryDownloadService.containGallery(gallery.gid) ||
        archiveDownloadService.containArchive(gallery.gid);
    final double coverHeight = cardWidth / 0.72;
    final Color categoryColor =
        UIConfig.galleryCategoryColor[gallery.category] ??
        Theme.of(context).colorScheme.primary;
    final String langAbbr =
        LocaleConsts.language2Abbreviation[gallery.language] ?? '';

    return SizedBox(
      width: cardWidth,
      child: GestureDetector(
        onTap: () => onTap(gallery),
        onLongPressStart: (details) =>
            onLongPress(gallery, details.globalPosition),
        onSecondaryTapDown: (details) =>
            onSecondaryTap(gallery, details.globalPosition),
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(context)
                .colorScheme
                .surfaceContainerHighest
                .withValues(alpha: 0.42),
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.all(6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: cardWidth - 12,
                height: coverHeight - 12,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    EHImage(
                      galleryImage: gallery.cover,
                      fit: BoxFit.cover,
                      containerWidth: cardWidth - 12,
                      containerHeight: coverHeight - 12,
                      cacheWidth:
                          performanceSetting.enableCoverDecodeOptimization.isTrue
                              ? ((cardWidth - 12) *
                                      MediaQuery.devicePixelRatioOf(context) *
                                      2)
                                  .round()
                                  .clamp(1, 2048)
                              : null,
                      cacheHeight:
                          performanceSetting.enableCoverDecodeOptimization.isTrue
                              ? ((coverHeight - 12) *
                                      MediaQuery.devicePixelRatioOf(context) *
                                      2)
                                  .round()
                                  .clamp(1, 2048)
                              : null,
                      containerColor:
                          UIConfig.waterFallFlowCardBackGroundColor(context),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          timeText,
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    if (downloaded || langAbbr.isNotEmpty)
                      Positioned(
                        bottom: 4,
                        right: 4,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (downloaded)
                              Container(
                                margin: const EdgeInsets.only(right: 3),
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Icon(
                                  Icons.download,
                                  size: 10,
                                  color: Colors.white,
                                ),
                              ),
                            if (langAbbr.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: categoryColor,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  langAbbr,
                                  style: TextStyle(
                                    fontSize: 9,
                                    color: UIConfig
                                        .waterFallFlowCardLanguageChipTextColor(
                                          categoryColor,
                                        ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              EHTranslatedText(
                gallery.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      gallery.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: categoryColor,
                      ),
                    ),
                  ),
                  if (gallery.pageCount != null)
                    Text(
                      '${gallery.pageCount}P',
                      style: TextStyle(
                        fontSize: 10,
                        color: UIConfig.galleryCardTextColor(context),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

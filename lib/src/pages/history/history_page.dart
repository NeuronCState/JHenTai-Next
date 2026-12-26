import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_gallery_list_card_.dart';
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
  HistoryPageLogic get logic => Get.put<HistoryPageLogic>(HistoryPageLogic(), permanent: true);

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
    return [
      EHAppleIconButton(
        icon: Icon(
          state.isTimelineMode ? Icons.view_list_outlined : Icons.timeline,
          size: 25,
        ),
        tooltip: state.isTimelineMode ? 'historyNormalMode'.tr : 'historyTimelineMode'.tr,
        onPressed: logic.toggleTimelineMode,
      ),
      const SizedBox(width: 4),
      EHAppleIconButton(icon: const Icon(Icons.delete_outline_outlined, size: 27), onPressed: logic.handleTapDeleteButton),
      if (state.galleries.isNotEmpty) const SizedBox(width: 8),
      ...super.buildAppBarActions(),
    ];
  }

  @override
  Widget buildGalleryCollection(BuildContext context) {
    if (!state.isTimelineMode) {
      return super.buildGalleryCollection(context);
    }
    return _buildTimelineCollection(context);
  }

  Widget _buildTimelineCollection(BuildContext context) {
    final List<_TimelineEntry> rows = _buildTimelineEntries(
      state.galleries,
      state.lastReadTimes,
    );
    bool loadMoreScheduled = false;

    void scheduleLoadMore(int index) {
      if (state.loadingState != LoadingState.idle ||
          state.refreshState == LoadingState.loading ||
          loadMoreScheduled ||
          index < rows.length - 4) {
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

    final ListMode configuredMode =
        styleSetting.pageListMode[state.route] ?? styleSetting.listMode.value;
    final ListMode cardMode =
        (configuredMode == ListMode.listWithTags ||
                configuredMode == ListMode.flat)
            ? ListMode.listWithTags
            : ListMode.listWithoutTags;
    final bool withTags = cardMode == ListMode.listWithTags;

    return SliverList(
      key: const ValueKey('historyTimelineSliver'),
      delegate: SliverChildBuilderDelegate(
        (BuildContext context, int index) {
          scheduleLoadMore(index);
          final _TimelineEntry entry = rows[index];
          final Color lineColor = Theme.of(context).dividerColor;
          final Color accentColor = Theme.of(context).colorScheme.primary;

          if (entry.isHeader) {
            return _TimelineDateHeader(
              label: entry.dateLabel!,
              count: entry.count!,
              accentColor: accentColor,
              lineColor: lineColor,
              isFirst: index == 0,
            );
          }

          final Gallery gallery = entry.gallery!;
          final bool isLast = index == rows.length - 1;
          final bool nextIsHeader = !isLast && rows[index + 1].isHeader;
          final DateTime? time = entry.time;
          final String timeText =
              time != null && time.millisecondsSinceEpoch > 0
                  ? '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}'
                  : '--:--';

          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 56,
                  child: Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      Positioned(
                        top: 0,
                        bottom: (isLast || nextIsHeader) ? null : 0,
                        height: (isLast || nextIsHeader) ? 24 : null,
                        child: Container(width: 2, color: lineColor),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: accentColor.withValues(alpha: 0.8),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              timeText,
                              style: TextStyle(
                                fontSize: 10,
                                color: UIConfig.galleryCardTextColor(context),
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: ThemeConfig.isApple ? 4 : 10,
                      bottom: 8,
                    ),
                    child: EHGalleryListCard(
                      gallery: gallery,
                      downloaded:
                          galleryDownloadService.containGallery(gallery.gid) ||
                          archiveDownloadService.containArchive(gallery.gid),
                      listMode: cardMode,
                      handleTapCard: logic.handleTapGalleryCard,
                      handleLongPressCard: (g, pos) =>
                          logic.handleLongPressCard(context, g, position: pos),
                      handleSecondaryTapCard: (g, pos) =>
                          logic.handleSecondaryTapCard(context, g, position: pos),
                      withTags: withTags,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
        childCount: rows.length,
      ),
    );
  }

  List<_TimelineEntry> _buildTimelineEntries(
    List<Gallery> galleries,
    Map<int, DateTime> lastReadTimes,
  ) {
    final DateTime now = DateTime.now();
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime yesterday = today.subtract(const Duration(days: 1));

    String formatDayKey(DateTime? dt) {
      if (dt == null || dt.millisecondsSinceEpoch <= 0) {
        return 'unknownDate'.tr;
      }
      final DateTime day = DateTime(dt.year, dt.month, dt.day);
      final String dateStr =
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      if (day == today) {
        return '${'today'.tr} · $dateStr';
      }
      if (day == yesterday) {
        return '${'yesterday'.tr} · $dateStr';
      }
      return dateStr;
    }

    final List<_TimelineEntry> result = [];
    String? currentLabel;
    int headerIndex = -1;
    int groupCount = 0;

    for (final Gallery gallery in galleries) {
      final DateTime? time = lastReadTimes[gallery.gid];
      final String label = formatDayKey(time);
      if (label != currentLabel) {
        if (headerIndex >= 0) {
          result[headerIndex] = result[headerIndex].withCount(groupCount);
        }
        currentLabel = label;
        headerIndex = result.length;
        groupCount = 0;
        result.add(_TimelineEntry.header(label, 0));
      }
      groupCount++;
      result.add(_TimelineEntry.item(gallery, time));
    }
    if (headerIndex >= 0) {
      result[headerIndex] = result[headerIndex].withCount(groupCount);
    }
    return result;
  }
}

class _TimelineEntry {
  final bool isHeader;
  final String? dateLabel;
  final int? count;
  final Gallery? gallery;
  final DateTime? time;

  const _TimelineEntry._({
    required this.isHeader,
    this.dateLabel,
    this.count,
    this.gallery,
    this.time,
  });

  factory _TimelineEntry.header(String label, int count) =>
      _TimelineEntry._(isHeader: true, dateLabel: label, count: count);

  factory _TimelineEntry.item(Gallery gallery, DateTime? time) =>
      _TimelineEntry._(isHeader: false, gallery: gallery, time: time);

  _TimelineEntry withCount(int count) =>
      _TimelineEntry.header(dateLabel!, count);
}

class _TimelineDateHeader extends StatelessWidget {
  const _TimelineDateHeader({
    required this.label,
    required this.count,
    required this.accentColor,
    required this.lineColor,
    required this.isFirst,
  });

  final String label;
  final int count;
  final Color accentColor;
  final Color lineColor;
  final bool isFirst;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          SizedBox(
            width: 56,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (!isFirst)
                  Positioned(
                    top: 0,
                    bottom: 22,
                    child: Container(width: 2, color: lineColor),
                  ),
                Positioned(
                  top: 22,
                  bottom: 0,
                  child: Container(width: 2, color: lineColor),
                ),
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: accentColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: UIConfig.backGroundColor(context),
                      width: 2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).textTheme.titleMedium?.color,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';

import '../../model/gallery.dart';
import '../../service/history_service.dart';
import '../../setting/style_setting.dart';
import '../../utils/convert_util.dart';
import '../../service/log.dart';
import '../base/old_base_page_logic.dart';
import 'history_page_state.dart';

class HistoryPageLogic extends OldBasePageLogic {
  @override
  final HistoryPageState state = HistoryPageState();

  @override
  bool get useSearchConfig => false;

  ListMode get currentListMode {
    final ListMode? configured = styleSetting.pageListMode[state.route];
    if (configured != null) {
      return configured;
    }
    return state.isTimelineMode ? ListMode.timeline : styleSetting.listMode.value;
  }

  bool get isTimelineActive => currentListMode == ListMode.timeline;

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    log.info('Get history by page index $pageIndex');

    final List<Gallery> galleries = [];
    final int pageCount;
    if (isTimelineActive) {
      pageCount = await historyService.getTimelinePageCount();
      final entries = await historyService.getTimelineEntriesByPageIndex(pageIndex);
      for (final entry in entries) {
        final Gallery gallery = galleryHistoryModel2Gallery(entry.model);
        galleries.add(gallery);
        state.lastReadTimes[gallery.gid] = entry.lastReadTime;
        state.galleryReadTimes.add(entry.lastReadTime);
        state.galleryReadDates.add(entry.readDate);
      }
    } else {
      pageCount = await historyService.getPageCount();
      final entries = await historyService.getEntriesByPageIndex(pageIndex);
      for (final entry in entries) {
        final Gallery gallery = galleryHistoryModel2Gallery(entry.model);
        galleries.add(gallery);
        state.lastReadTimes[gallery.gid] = entry.lastReadTime;
        state.galleryReadTimes.add(entry.lastReadTime);
        state.galleryReadDates.add('');
      }
    }

    return [
      galleries,
      pageCount,
      pageIndex >= 1 ? pageIndex - 1 : null,
      pageIndex < pageCount - 1 ? pageIndex + 1 : null,
    ];
  }

  Future<void> selectListMode(ListMode mode) async {
    final bool wasTimeline = isTimelineActive;
    state.isTimelineMode = mode == ListMode.timeline;
    await styleSetting.savePageListMode(state.route, mode);
    if (wasTimeline != (mode == ListMode.timeline)) {
      await handleClearAndRefresh();
    } else {
      updateSafely([bodyId]);
    }
  }

  void toggleTimelineMode() {
    final bool nextTimeline = !isTimelineActive;
    state.isTimelineMode = nextTimeline;
    if (nextTimeline) {
      styleSetting.pageListMode[state.route] = ListMode.timeline;
    } else if (styleSetting.pageListMode[state.route] == ListMode.timeline) {
      styleSetting.pageListMode[state.route] = styleSetting.listMode.value;
    }
    updateSafely();
  }

  @override
  Future<void> handleClearAndRefresh() async {
    state.lastReadTimes.clear();
    state.galleryReadTimes.clear();
    state.galleryReadDates.clear();
    return super.handleClearAndRefresh();
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    state.lastReadTimes.clear();
    state.galleryReadTimes.clear();
    state.galleryReadDates.clear();
    return super.handleRefresh(updateId: updateId);
  }

  @override
  Future<void> jumpPageByIndex(int pageIndex) async {
    state.lastReadTimes.clear();
    state.galleryReadTimes.clear();
    state.galleryReadDates.clear();
    return super.jumpPageByIndex(pageIndex);
  }

  Future<void> handleTapDeleteButton() async {
    bool? result = await Get.dialog(
      EHDialog(title: 'deleteAll'.tr + '?', content: 'clearHistoryHint'.tr),
    );

    if (result == true) {
      await historyService.deleteAll();
      handleClearAndRefresh();
    }
  }

  @override
  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: [
        EHContextMenuAction(
          text: 'delete'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => delete(gallery.gid),
        ),
      ],
    );
  }

  @override
  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    handleLongPressCard(context, gallery, position: position);
  }

  Future<void> delete(int gid, {String? readDate}) async {
    await historyService.delete(gid, readDate: readDate);
    if (readDate != null && readDate.isNotEmpty) {
      for (int i = state.galleries.length - 1; i >= 0; i--) {
        if (state.galleries[i].gid == gid &&
            i < state.galleryReadDates.length &&
            state.galleryReadDates[i] == readDate) {
          state.galleries.removeAt(i);
          state.galleryReadDates.removeAt(i);
          if (i < state.galleryReadTimes.length) {
            state.galleryReadTimes.removeAt(i);
          }
        }
      }
    } else {
      for (int i = state.galleries.length - 1; i >= 0; i--) {
        if (state.galleries[i].gid == gid) {
          state.galleries.removeAt(i);
          if (i < state.galleryReadDates.length) {
            state.galleryReadDates.removeAt(i);
          }
          if (i < state.galleryReadTimes.length) {
            state.galleryReadTimes.removeAt(i);
          }
        }
      }
      state.lastReadTimes.remove(gid);
    }
    updateSafely([bodyId]);
  }
}

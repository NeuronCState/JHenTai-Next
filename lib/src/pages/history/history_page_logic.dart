import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';

import '../../model/gallery.dart';
import '../../service/history_service.dart';
import '../../utils/convert_util.dart';
import '../../service/log.dart';
import '../base/old_base_page_logic.dart';
import 'history_page_state.dart';

class HistoryPageLogic extends OldBasePageLogic {
  @override
  final HistoryPageState state = HistoryPageState();

  @override
  bool get useSearchConfig => false;

  @override
  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex) async {
    log.info('Get history by page index $pageIndex');

    int pageCount = await historyService.getPageCount();
    final entries = await historyService.getEntriesByPageIndex(pageIndex);
    final List<Gallery> galleries = [];
    for (final entry in entries) {
      final Gallery gallery = galleryHistoryModel2Gallery(entry.model);
      galleries.add(gallery);
      state.lastReadTimes[gallery.gid] = entry.lastReadTime;
    }

    return [
      galleries,
      pageCount,
      pageIndex >= 1 ? pageIndex - 1 : null,
      pageIndex < pageCount - 1 ? pageIndex + 1 : null,
    ];
  }

  void toggleTimelineMode() {
    state.isTimelineMode = !state.isTimelineMode;
    updateSafely();
  }

  @override
  Future<void> handleClearAndRefresh() async {
    state.lastReadTimes.clear();
    return super.handleClearAndRefresh();
  }

  @override
  Future<void> handleRefresh({String? updateId}) async {
    state.lastReadTimes.clear();
    return super.handleRefresh(updateId: updateId);
  }

  @override
  Future<void> jumpPageByIndex(int pageIndex) async {
    state.lastReadTimes.clear();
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

  Future<void> delete(int gid) async {
    await historyService.delete(gid);
    state.galleries.removeWhere((g) => g.gid == gid);
    state.lastReadTimes.remove(gid);
    updateSafely([bodyId]);
  }
}

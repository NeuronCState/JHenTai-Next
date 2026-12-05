import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/widget/eh_wheel_scroll_listener.dart';
import 'package:photo_view/photo_view.dart';
// CachedPageView keeps the existing preload distance on earlier Flutter SDKs.
// ignore: implementation_imports
import 'package:photo_view/src/core/cached_page_view.dart';

import '../../../../setting/read_setting.dart';
import '../base/base_layout.dart';
import 'horizontal_page_layout_logic.dart';
import 'horizontal_page_layout_state.dart';

class HorizontalPageLayout extends BaseLayout {
  HorizontalPageLayout({Key? key}) : super(key: key);

  @override
  final HorizontalPageLayoutLogic logic = Get.put<HorizontalPageLayoutLogic>(HorizontalPageLayoutLogic(), permanent: true);

  final HorizontalPageLayoutState state = Get.find<HorizontalPageLayoutLogic>().state;

  @override
  Widget buildBody(BuildContext context) {
    final cache =
        readPageState.readPageInfo.mode == ReadMode.online
            ? readSetting.preloadPageCount.value.toDouble()
            : readSetting.preloadPageCountLocal.value.toDouble();
    final followSwipe = readSetting.followSwipe;
    return PhotoViewGestureDetectorScope(
      axis: Axis.horizontal,
      child: CachedPageView.builder(
        itemCount: readPageState.readPageInfo.pageCount,
        physics:
            followSwipe
                ? const ClampingScrollPhysics()
                : const NeverScrollableScrollPhysics(),
        controller: logic.pageController,
        cacheExtent: cache,
        reverse: logic.readPageLogic.isInRight2LeftDirection,
        itemBuilder:
            (context, index) => EHReaderZoom(
              onPointerScroll:
                  logic.readPageLogic.isInFitWidthReadDirection
                      ? null
                      : logic.onPointerScroll,
              onInstantSwipe:
                  followSwipe
                      ? null
                      : (leftward) =>
                          leftward ? logic.toRight() : logic.toLeft(),
              scaleStateCycle: logic.scaleStateCycle,
              child: _buildPageItem(context, index),
            ),
      ),
    );
  }

  Widget _buildPageItem(BuildContext context, int index) {
    Widget item = readPageState.readPageInfo.mode == ReadMode.online ? buildItemInOnlineMode(context, index) : buildItemInLocalMode(context, index);

    if (logic.readPageLogic.isInFitWidthReadDirection) {
      item = Center(child: SingleChildScrollView(primary: false, child: item));
    }

    return item;
  }
}

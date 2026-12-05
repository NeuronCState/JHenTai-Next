import 'package:flutter/widgets.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'base_layout_logic.dart';

/// Shared by layouts which display images in a scrollable list rather than pages
mixin ListLayoutLogicMixin on BaseLayoutLogic {
  ScrollOffsetController get scrollOffsetController;

  List<ItemPosition> getCurrentVisibleItems();

  int? visibleReadIndex(List<ItemPosition> positions) =>
      continuousListReadIndex(
        positions,
        readPageState.readPageInfo.pageCount,
        atEnd: isAtBoundary(true, visibleItems: positions),
      );

  /// Mouse wheel scrolls the list directly rather than turns page, so tell read page when it can't scroll further
  void onWheelScroll(bool next) {
    if (isAtBoundary(next)) {
      readPageLogic.handleTurnPageBeyondBoundary(next);
    }
  }

  /// Whether the list can't be scrolled further to the end if [next] is true, or to the start otherwise
  bool isAtBoundary(bool next, {List<ItemPosition>? visibleItems}) {
    final positions = visibleItems ?? getCurrentVisibleItems();
    if (positions.isEmpty) {
      return false;
    }

    try {
      ScrollPosition position = scrollOffsetController.position;
      if (next) {
        return positions.last.index == readPageState.readPageInfo.pageCount - 1 && position.extentAfter <= 1;
      }
      return positions.first.index == 0 && position.extentBefore <= 1;
    } catch (_) {
      /// list is not attached
      return false;
    }
  }
}

/// Prefer the last page when it fits in the viewport, or its bottom edge
/// reaches the end of the scroll extent on a page taller than the viewport.
int? continuousListReadIndex(
  List<ItemPosition> positions,
  int pageCount, {
  required bool atEnd,
}) {
  final last = positions.lastOrNull;
  if (last == null) {
    return null;
  }
  const tolerance = 0.001;
  final lastPageFullyVisible =
      last.itemLeadingEdge >= -tolerance &&
      last.itemTrailingEdge <= 1 + tolerance;
  if (last.index == pageCount - 1 && (atEnd || lastPageFullyVisible)) {
    return last.index;
  }
  return positions.first.index;
}

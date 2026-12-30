import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/mixin/scroll_status_listener.dart';
import 'package:jhentai/src/mixin/scroll_status_listener_state.dart';
import 'package:jhentai/src/mixin/window_widget_mixin.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/reader_floating_ball_position.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_mouse_button_listener.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:jhentai/src/widget/tap_zone_guide_overlay.dart';
import 'package:jhentai/src/service/reader_translation_setup_service.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:window_manager/window_manager.dart';

import '../../config/edition_config.dart';
import '../../config/ui_config.dart';
import '../../config/theme_config.dart';
import '../../service/gallery_download/gallery_download_service.dart';
import '../../setting/fish_audio_setting.dart';
import '../../setting/image_translation_setting.dart';
import '../../setting/keyboard_shortcut_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/route_util.dart';
import '../../utils/screen_size_util.dart';
import '../../widget/eh_image.dart';
import '../../widget/eh_keyboard_listener.dart';
import '../../widget/eh_read_page_stack.dart';
import '../../widget/eh_thumbnail.dart';
import '../../widget/reader_thumbnail_layout.dart';
import '../../widget/eh_wheel_speed_controller_for_read_page.dart';
import '../../widget/reader_floating_translation_ball.dart';
import '../../widget/loading_state_indicator.dart';
import 'layout/horizontal_double_column/horizontal_double_column_layout.dart';
import 'layout/vertical_list/vertical_list_layout.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
/// Actions offered by the read-page top-right translate button dropdown.
enum _ImageTranslationMenuAction {
  start,
  retranslate,
  toggleOverlay,
  toggleFloatingBall,
  settings,
}

/// Actions offered by the read-page top-right voice button dropdown.
enum _VoiceMenuAction { speak, respeak, toggleFloatingBall, settings }

/// Hosts the read page of one gallery, and replaces it with the one of another gallery when user switches to the previous or next
/// gallery, so that the route is kept and there is no page transition.
class ReadPage extends StatefulWidget {
  const ReadPage({super.key});

  @override
  State<ReadPage> createState() => _ReadPageHostState();
}

class _ReadPageHostState extends State<ReadPage> {
  /// Null while switching gallery
  ReadPageInfo? readPageInfo = Get.arguments;

  /// [ReadPageLogic] and layout logics are singletons, so dispose those of the old gallery in one frame, and create new ones in the
  /// next frame.
  void switchGallery(ReadPageInfo newReadPageInfo) {
    setState(() => readPageInfo = null);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => readPageInfo = newReadPageInfo);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (readPageInfo == null) {
      return ColoredBox(
        color: readSetting.readerBackground.value.color,
        child: const SizedBox.expand(),
      );
    }

    return _ReadPageBody(
        key: ObjectKey(readPageInfo),
        readPageInfo: readPageInfo!,
        onSwitchGallery: switchGallery);
  }
}

class _ReadPageBody extends StatefulWidget {
  final ReadPageInfo readPageInfo;
  final ValueChanged<ReadPageInfo> onSwitchGallery;

  const _ReadPageBody(
      {super.key, required this.readPageInfo, required this.onSwitchGallery});

  @override
  State<_ReadPageBody> createState() => _ReadPageBodyState();
}

class _ReadPageBodyState extends State<_ReadPageBody>
    with ScrollStatusListener, WindowListener, WindowWidgetMixin {
  late final ReadPageLogic logic;
  late final ReadPageState state;

  @override
  void initState() {
    logic = Get.put<ReadPageLogic>(
        ReadPageLogic(readPageInfo: widget.readPageInfo));
    logic.switchGalleryHandler = widget.onSwitchGallery;
    state = logic.state;

    super.initState();
  }

  @override
  void dispose() {
    /// Normally [ReadPageLogic] is deleted by GetX when the route is disposed. But the route is kept when switching gallery, delete
    /// it now to make room for the one of the new gallery.
    if (logic.isSwitchingGallery) {
      Get.delete<ReadPageLogic>(force: true);
    }

    super.dispose();
  }

  /// Anchors the image-translation dropdown menu below the top-right button.
  final GlobalKey _imageTranslationMenuKey = GlobalKey();

  /// Anchors the voice dropdown menu below the top-right voice button.
  final GlobalKey _voiceMenuKey = GlobalKey();

  @override
  ScrollStatusListerState get scrollStatusListerState => state;

  @override
  Brightness? get titleBarBrightness =>
      readSetting.readerBackground.value == ReaderBackground.white
          ? Brightness.light
          : Brightness.dark;

  @override
  Color? get titleBarColor => readSetting.readerBackground.value.color;

  @override
  double get fullScreenTopPadding => 0;

  @override
  Widget build(BuildContext context) {
    final child = Obx(() {
      final background = readSetting.readerBackground.value;
      final lightBackground = background == ReaderBackground.white;
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
          statusBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: lightBackground ? Brightness.dark : Brightness.light,
          statusBarIconBrightness: lightBackground ? Brightness.dark : Brightness.light,
          statusBarBrightness: lightBackground ? Brightness.light : Brightness.dark,
        ),
        child: StreamBuilder<dynamic>(
          stream: keyboardShortcutSetting.bindings.stream,
          initialData: keyboardShortcutSetting.bindings,
          builder: (_, __) => EHMouseButtonListener(
            mouseHandlers: keyboardShortcutSetting.buildMouseHandlerMap(
              onToNext: logic.toNext,
              onToPrev: logic.toPrev,
              onToLeft: logic.toLeft,
              onToRight: logic.toRight,
              onBack: backRoute,
              onToggleMenu: logic.toggleMenu,
              onToggleFirstPageAlone: logic.handleM,
              onToggleFullScreen: toggleFullScreen,
              onReloadCurrentImage: logic.reloadCurrentImage,
            ),
            child: EHKeyboardListener(
              focusNode: state.focusNode,
              keyHandlers: {
                LogicalKeyboardKey.escape: backRoute,
                ...keyboardShortcutSetting.buildHandlerMap(
                  onToNext: logic.toNext,
                  onToPrev: logic.toPrev,
                  onToLeft: logic.toLeft,
                  onToRight: logic.toRight,
                  onBack: backRoute,
                  onToggleMenu: logic.toggleMenu,
                  onToggleFirstPageAlone: logic.handleM,
                  onToggleFullScreen: toggleFullScreen,
                  onReloadCurrentImage: logic.reloadCurrentImage,
                ),
              },
              child: DefaultTextStyle(
                style: DefaultTextStyle.of(context).style.copyWith(
                      color: background.foreground,
                      fontSize: 12,
                      decoration: TextDecoration.none,
                    ),
                child: Container(
                  color: background.color,
                  child: Stack(
                    children: [
                      EHReadPageStack(
                        children: [
                          buildGestureRegion(),
                          buildLayout(),
                          GetBuilder<ReadPageLogic>(
                            id: logic.guideOverlayId,
                            builder: (_) => state.showTapZoneGuide
                                ? TapZoneGuideOverlay(
                                    onDismiss: logic.dismissTapZoneGuide)
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                      buildRightBottomInfo(context),
                      buildSwitchGalleryHint(context),
                      buildTopMenu(context),
                      buildTranslationProgress(context),
                      buildBottomMenu(context),
                      buildRelatedGallerySidebar(context),
                      buildFloatingTranslationBall(context),
                      buildFloatingVoiceBall(context),
                      buildFloatingBookmarkBall(context),
                      buildFloatingSuperResBall(context),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });

    return GetBuilder<ReadPageLogic>(
      id: logic.pageId,
      builder: (_) {
        if (readSetting.enableImmersiveMode.isFalse) {
          return buildWindow(child: child);
        }
        return child;
      },
    );
  }

  @override
  bool get macOSContentReservesTrafficLights => true;

  @override
  Widget buildWindow({required Widget child}) {
    return GetPlatform.isWindows
        ? buildWindowsTitle(child)
        : GetPlatform.isLinux
            ? buildLinuxTitle(child)
            : GetPlatform.isMacOS
                ? buildMaxOSTitle(child)
                : child;
  }

  /// Main region to display images
  Widget buildLayout() {
    Widget child = GetBuilder<ReadPageLogic>(
      id: logic.layoutId,
      builder: (_) {
        return LayoutBuilder(
          builder: (context, constraints) {
            logic.clearImageContainerSized();
            state.displayRegionSize = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );

            if (logic.effectiveReadDirection == ReadDirection.top2bottomList) {
              return VerticalListLayout();
            }
            if (logic.isInListReadDirection) {
              return HorizontalListLayout();
            }
            if (logic.isInDoubleColumnReadDirection) {
              return HorizontalDoubleColumnLayout();
            }
            return HorizontalPageLayout();
          },
        );
      },
    );

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        logic.handleScrollNotification(notification);
        return false;
      },
      child: wrapScrollListener(child),
    );
  }

  /// Tell user which gallery will be opened when turning page beyond the first or last page
  Widget buildSwitchGalleryHint(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: max(MediaQuery.of(context).viewPadding.bottom,
              UIConfig.readPageBottomSpacingHeight) +
          56,
      child: IgnorePointer(
        child: GetBuilder<ReadPageLogic>(
          id: logic.switchGalleryHintId,
          builder: (_) {
            SwitchGalleryHint? hint = state.switchGalleryHint;

            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: hint == null
                  ? const SizedBox.shrink()
                  : _buildSwitchGalleryHintCard(hint),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSwitchGalleryHintCard(SwitchGalleryHint hint) {
    String boundaryText =
        hint.next ? 'alreadyLastPage'.tr : 'alreadyFirstPage'.tr;
    String actionText = hint.gallery == null
        ? (hint.next ? 'noNextGallery'.tr : 'noPrevGallery'.tr)
        : (hint.next
            ? 'turnPageAgainToReadNextGallery'.tr
            : 'turnPageAgainToReadPrevGallery'.tr);

    return Center(
      key: ValueKey('${hint.next}::${hint.gallery?.title}'),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.symmetric(horizontal: 24),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.85),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hint.gallery == null
                  ? Icons.block
                  : (hint.next ? Icons.skip_next : Icons.skip_previous),
              color: UIConfig.readPageForeGroundColor,
              size: 28,
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$boundaryText · $actionText',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (hint.gallery != null)
                    Text(
                      hint.gallery!.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ).marginOnly(top: 4),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// right-bottom info
  Widget buildRightBottomInfo(BuildContext context) {
    final bool appleGlass = ThemeConfig.isApple;
    return Positioned(
      bottom: appleGlass ? max(10, MediaQuery.paddingOf(context).bottom) : 0,
      right: appleGlass ? max(12, MediaQuery.paddingOf(context).right) : 0,
      child: StreamBuilder<bool>(
        stream: readSetting.showStatusInfo.stream,
        initialData: readSetting.showStatusInfo.value,
        builder: (_, snapshot) {
          if (snapshot.data != true) {
            return const SizedBox();
          }

          final Widget row = Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _buildPageNoInfo().marginOnly(right: 10),
              _buildCurrentTime().marginOnly(right: 10),
              if (!GetPlatform.isDesktop) _buildBatteryLevel(),
            ],
          );

          Widget child = DefaultTextStyle(
            style: DefaultTextStyle.of(context).style.copyWith(
                  color: UIConfig.readPageForeGroundColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.none,
                ),
            child: appleGlass
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0x991C1C1E),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18),
                            width: 0.6,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: row,
                      ),
                    ),
                  )
                : Container(
                    decoration: BoxDecoration(
                      color: UIConfig.readPageRightBottomRegionColor,
                      borderRadius:
                          const BorderRadius.only(topLeft: Radius.circular(8)),
                    ),
                    alignment: Alignment.center,
                    padding: EdgeInsets.only(
                      right: readSetting.enableImmersiveMode.isTrue
                          ? 32
                          : max(32, MediaQuery.paddingOf(context).right + 8),
                      bottom: 1,
                      top: 3,
                      left: 6,
                    ),
                    child: row,
                  ),
          );

          return GetBuilder<ReadPageLogic>(
            id: logic.rightBottomInfoId,
            builder: (_) => state.isMenuOpen ? child.fadeOut() : child.fadeIn(),
          );
        },
      ),
    );
  }

  Widget _buildPageNoInfo() {
    return GetBuilder<ReadPageLogic>(
      id: logic.pageNoId,
      builder: (_) => Text(
        '${state.readPageInfo.currentImageIndex + 1}/${state.readPageInfo.pageCount}',
      ),
    );
  }

  Widget _buildCurrentTime() {
    return GetBuilder<ReadPageLogic>(
      id: logic.currentTimeId,
      builder: (_) => Text(DateFormat('HH:mm').format(DateTime.now())),
    );
  }

  Widget _buildBatteryLevel() {
    return GetBuilder<ReadPageLogic>(
      id: logic.batteryId,
      builder: (_) => Text('${state.batteryLevel}%'),
    );
  }

  /// gesture for turn page and pop menu
  Widget buildGestureRegion() {
    return GetBuilder<ReadPageLogic>(
      id: logic.tapZoneId,
      builder: (_) {
        TapZoneConfig config = readSetting.tapZoneConfig;
        List<int> columnFlex = [
          config.leftColumnWidthRatio,
          config.middleColumnWidthRatio,
          config.rightColumnWidthRatio,
        ];
        List<int> rowFlex = [
          config.topRowHeightRatio,
          config.middleRowHeightRatio,
          config.bottomRowHeightRatio,
        ];
        Widget buildCell(int index) => Expanded(
              flex: columnFlex[index % 3],
              child: GestureDetector(
                onTap: () => logic.handleTapZone(index),
                behavior: HitTestBehavior.opaque,
              ),
            );

        return Column(
          children: [
            for (int row = 0; row < 3; row++)
              Expanded(
                flex: rowFlex[row],
                child: Row(
                  children: [
                    for (int col = 0; col < 3; col++) buildCell(row * 3 + col),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  /// top menu
  Widget buildTopMenu(BuildContext context) {
    return GetBuilder<ReadPageLogic>(
      id: logic.topMenuId,
      builder: (_) {
        // Slide the whole app bar (leading/title/actions together) in from the
        // top instead of animating its height. Growing the height only animates
        // the middle/trailing slots; the leading is laid out at full toolbar
        // height and pops in place.
        final bool appleGlass = ThemeConfig.isApple;
        final double topInset = context.mediaQuery.padding.top;
        final double menuHeight = UIConfig.appBarHeight + (appleGlass ? 8 : topInset);
        final double topOffset = appleGlass ? topInset + 8 : 0;
        final double sideInset = appleGlass ? 12 : 0;
        final Widget appBar = EHAppBar(
            primary: !appleGlass,
            toolbarHeight: appleGlass ? menuHeight : null,
            backgroundColor: appleGlass ? Colors.transparent : UIConfig.readPageMenuColor,
            title: Text(
              state.readPageInfo.galleryTitle,
              style: const TextStyle(color: UIConfig.readPageButtonColor),
            ),
            // The AppBar forces the leading slot to exactly `leadingWidth`
            // (56 by default), so on macOS widen it and inset the back button
            // to clear the traffic-light window buttons.
            leadingWidth: GetPlatform.isMacOS && ThemeConfig.isApple
                ? UIConfig.desktopMacOSTrafficLightLeftInset + kToolbarHeight
                : null,
            leading: GetPlatform.isMacOS && ThemeConfig.isApple
                ? const Padding(
                    padding: EdgeInsets.only(
                      left: UIConfig.desktopMacOSTrafficLightLeftInset,
                    ),
                    child: BackButton(color: UIConfig.readPageButtonColor),
                  )
                : const BackButton(color: UIConfig.readPageButtonColor),
            actions: [
              if (appleGlass &&
                  GetPlatform.isDesktop &&
                  state.readPageInfo.adjacentGalleryFinder != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UIConfig.readPageTopMenuActionHPadding,
                  ),
                  child: Tooltip(
                    message: 'readerAdjacentGalleries'.tr,
                    child: IconButton(
                      icon: Icon(
                        Icons.view_sidebar_outlined,
                        size: 22,
                        color: state.isRelatedSidebarOpen
                            ? UIConfig.readPageActiveButtonColor(context)
                            : UIConfig.readPageButtonColor,
                      ),
                      onPressed: logic.toggleRelatedSidebar,
                    ),
                  ),
                ),
              if (!isLiteEdition &&
                  GetPlatform.isDesktop &&
                  state.readPageInfo.gid != null &&
                  (state.readPageInfo.mode == ReadMode.downloaded ||
                      state.readPageInfo.mode == ReadMode.archive) &&
                  state.readPageInfo.useSuperResolution)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UIConfig.readPageTopMenuActionHPadding,
                  ),
                  child: EHAppleTextButton(
                    child: GetBuilder<SuperResolutionService>(
                      id: '${SuperResolutionService.superResolutionId}::${state.readPageInfo.gid}',
                      builder: (_) => Text(
                        'AI' + logic.getSuperResolutionProgress(),
                        style: TextStyle(
                          fontSize: 18,
                          color: state.useSuperResolution
                              ? UIConfig.readPageActiveButtonColor(
                                  context,
                                )
                              : UIConfig.readPageButtonColor,
                        ),
                      ),
                    ),
                    onPressed: logic.handleTapSuperResolutionButton,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(40, 40),
                    ),
                  ),
                ),
              if (logic.isInDoubleColumnReadDirection)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UIConfig.readPageTopMenuActionHPadding,
                  ),
                  child: EHAppleElevatedButton(
                    child: Icon(
                      Icons.looks_one,
                      // ElevatedButton M3 default iconSize (18) shrinks a bare child Icon; pin size explicitly
                      size: 24,
                      color: state.displayFirstPageAlone
                          ? UIConfig.readPageActiveButtonColor(context)
                          : UIConfig.readPageButtonColor,
                    ),
                    onPressed: logic.toggleDisplayFirstPageAlone,
                    style: ElevatedButton.styleFrom(
                      elevation: 0,
                      padding: const EdgeInsets.all(0),
                      surfaceTintColor: Colors.transparent,
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      minimumSize: const Size(40, 40),
                    ),
                  ),
                ),
              GetBuilder<ReadPageLogic>(
                id: logic.autoModeId,
                builder: (_) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UIConfig.readPageTopMenuActionHPadding,
                  ),
                  child: EHAppleElevatedButton(
                    child: Icon(
                      Icons.schedule,
                      size: 24,
                      color: state.autoMode
                          ? UIConfig.readPageActiveButtonColor(context)
                          : UIConfig.readPageButtonColor,
                    ),
                    onPressed: logic.toggleAutoMode,
                    style: ElevatedButton.styleFrom(
                      elevation: 0,
                      padding: const EdgeInsets.all(0),
                      surfaceTintColor: Colors.transparent,
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      minimumSize: const Size(40, 40),
                    ),
                  ),
                ),
              ),
              if (!imageTranslationSetting.isUnavailableInLite)
              GetBuilder<ReadPageLogic>(
                id: logic.translationMenuId,
                builder: (_) {
                  final bool overlayVisible = state.showImageTranslationOverlay;
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UIConfig.readPageTopMenuActionHPadding,
                    ),
                    child: Tooltip(
                      message: 'imageTextTranslation'.tr,
                      child: ThemeConfig.isApple
                          ? EHGlassMenu(
                              triggerBuilder: (context, toggle) =>
                                  EHAppleElevatedButton(
                                key: _imageTranslationMenuKey,
                                child: const Icon(
                                  Icons.translate,
                                  size: 24,
                                  color: UIConfig.readPageButtonColor,
                                ),
                                // GlassMenu's own gesture opens the menu.
                                onPressed: toggle,
                                style: ElevatedButton.styleFrom(
                                  elevation: 0,
                                  padding: const EdgeInsets.all(0),
                                  surfaceTintColor: Colors.transparent,
                                  backgroundColor: Colors.transparent,
                                  shadowColor: Colors.transparent,
                                  minimumSize: const Size(40, 40),
                                ),
                              ),
                              items: [
                                GlassMenuItem(
                                  title: (logic.isTranslationOn
                                          ? 'readerTranslationTurnOff'
                                          : 'readerTranslationTurnOn')
                                      .tr,
                                  icon: const Icon(Icons.play_arrow),
                                  onTap: () =>
                                      _handleImageTranslationMenuAction(
                                    context,
                                    _ImageTranslationMenuAction.start,
                                  ),
                                ),
                                GlassMenuItem(
                                  title: 'imageTranslationRetranslate'.tr,
                                  icon: const Icon(Icons.refresh),
                                  onTap: () =>
                                      _handleImageTranslationMenuAction(
                                    context,
                                    _ImageTranslationMenuAction.retranslate,
                                  ),
                                ),
                                GlassMenuItem(
                                  title: (overlayVisible
                                          ? 'imageTranslationHide'
                                          : 'imageTranslationShow')
                                      .tr,
                                  icon: Icon(
                                    overlayVisible
                                        ? Icons.visibility_off
                                        : Icons.visibility,
                                  ),
                                  onTap: () =>
                                      _handleImageTranslationMenuAction(
                                    context,
                                    _ImageTranslationMenuAction.toggleOverlay,
                                  ),
                                ),
                                if (!GetPlatform.isDesktop)
                                GlassMenuItem(
                                  title: (readSetting
                                          .enableTranslationFloatingBall.value
                                      ? 'imageTranslationFloatingBallHide'
                                      : 'imageTranslationFloatingBallShow')
                                      .tr,
                                  icon: Icon(
                                    readSetting
                                            .enableTranslationFloatingBall.value
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_unchecked,
                                  ),
                                  onTap: () =>
                                      _handleImageTranslationMenuAction(
                                    context,
                                    _ImageTranslationMenuAction
                                        .toggleFloatingBall,
                                  ),
                                ),
                                GlassMenuItem(
                                  title: 'imageTranslationSettings'.tr,
                                  icon: const Icon(Icons.settings),
                                  onTap: () =>
                                      _handleImageTranslationMenuAction(
                                    context,
                                    _ImageTranslationMenuAction.settings,
                                  ),
                                ),
                              ],
                            )
                          : EHAppleElevatedButton(
                              key: _imageTranslationMenuKey,
                              child: const Icon(
                                Icons.translate,
                                size: 24,
                                color: UIConfig.readPageButtonColor,
                              ),
                              onPressed: () =>
                                  _showImageTranslationMenu(context),
                              style: ElevatedButton.styleFrom(
                                elevation: 0,
                                padding: const EdgeInsets.all(0),
                                surfaceTintColor: Colors.transparent,
                                backgroundColor: Colors.transparent,
                                shadowColor: Colors.transparent,
                                minimumSize: const Size(40, 40),
                              ),
                            ),
                    ),
                  );
                },
              ),
              if (!isLiteEdition) _buildVoiceTopBarButton(context),
              if (readSetting.enableBottomMenu.isFalse)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UIConfig.readPageTopMenuActionHPadding,
                  ),
                  child: EHAppleElevatedButton(
                    child: const Icon(
                      Icons.settings,
                      size: 24,
                      color: UIConfig.readPageButtonColor,
                    ),
                    onPressed: () => logic.openReadSetting(context),
                    style: ElevatedButton.styleFrom(
                      elevation: 0,
                      padding: const EdgeInsets.all(0),
                      surfaceTintColor: Colors.transparent,
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      minimumSize: const Size(40, 40),
                    ),
                  ),
                ),
            ],
        );
        return AnimatedPositioned(
          duration: const Duration(milliseconds: 200),
          curve: Curves.ease,
          top: state.isMenuOpen ? topOffset : -(menuHeight + topOffset + 12),
          left: sideInset,
          right: sideInset,
          height: menuHeight,
          child: appleGlass
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(22),
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xB81C1C1E),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18),
                            width: 0.7,
                          ),
                        ),
                        child: appBar,
                      ),
                    ),
                  ),
                )
              : appBar,
        );
      },
    );
  }

  /// Single translation entry point: expands a small dropdown menu anchored
  /// under the top-right translate button (same pattern as the settings-page
  /// dropdowns). Rendered by the active theme's popup menu styling — with the
  /// Apple visual style enabled the menu matches the settings-page dropdowns
  /// (solid gray surface, 10dp radius). Uses the root navigator so the menu is
  /// not misplaced when the read page sits in a nested Navigator (desktop
  /// detail panel).
  Future<void> _showImageTranslationMenu(BuildContext context) async {
    final RenderBox buttonBox = _imageTranslationMenuKey.currentContext!
        .findRenderObject()! as RenderBox;
    final Rect buttonRect =
        buttonBox.localToGlobal(Offset.zero) & buttonBox.size;
    final bool overlayVisible = state.showImageTranslationOverlay;

    final _ImageTranslationMenuAction? selected =
        await showMenu<_ImageTranslationMenuAction>(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromRect(
        buttonRect,
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: [
        _translationMenuItem(
          _ImageTranslationMenuAction.start,
          logic.isTranslationOn ? Icons.stop : Icons.play_arrow,
          (logic.isTranslationOn
                  ? 'readerTranslationTurnOff'
                  : 'readerTranslationTurnOn')
              .tr,
        ),
        _translationMenuItem(
          _ImageTranslationMenuAction.retranslate,
          Icons.refresh,
          'imageTranslationRetranslate'.tr,
        ),
        const PopupMenuDivider(),
        _translationMenuItem(
          _ImageTranslationMenuAction.toggleOverlay,
          overlayVisible ? Icons.visibility_off : Icons.visibility,
          overlayVisible
              ? 'imageTranslationHide'.tr
              : 'imageTranslationShow'.tr,
        ),
        if (!GetPlatform.isDesktop)
        _translationMenuItem(
          _ImageTranslationMenuAction.toggleFloatingBall,
          readSetting.enableTranslationFloatingBall.value
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked,
          (readSetting.enableTranslationFloatingBall.value
                  ? 'imageTranslationFloatingBallHide'
                  : 'imageTranslationFloatingBallShow')
              .tr,
        ),
        _translationMenuItem(
          _ImageTranslationMenuAction.settings,
          Icons.settings,
          'imageTranslationSettings'.tr,
        ),
      ],
    );
    if (selected == null) {
      return;
    }
    _handleImageTranslationMenuAction(context, selected);
  }

  void _handleImageTranslationMenuAction(
    BuildContext context,
    _ImageTranslationMenuAction action,
  ) {
    switch (action) {
      case _ImageTranslationMenuAction.start:
        logic.toggleContinuousTranslation();
        break;
      case _ImageTranslationMenuAction.retranslate:
        logic.retranslateCurrentImage(context);
        break;
      case _ImageTranslationMenuAction.settings:
        logic.openImageTranslationConfig(context);
        break;
      case _ImageTranslationMenuAction.toggleOverlay:
        logic.toggleImageTranslationOverlay();
        break;
      case _ImageTranslationMenuAction.toggleFloatingBall:
        logic.toggleTranslationFloatingBall();
        break;
    }
  }

  Widget _buildVoiceTopBarButton(BuildContext context) {
    return GetBuilder<FishAudioSpeechService>(
      init: fishAudioSpeechService,
      global: false,
      id: FishAudioSpeechService.speechStateId,
      builder: (FishAudioSpeechService speech) => Obx(() {
        final bool ballVisible = fishAudioSetting.enableVoiceFloatingBall.value;
        final bool busy = speech.isBusy;
        return Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: UIConfig.readPageTopMenuActionHPadding,
          ),
          child: Tooltip(
            message: 'readerVoiceSettings'.tr,
            child: ThemeConfig.isApple
                ? EHGlassMenu(
                    triggerBuilder: (context, toggle) => EHAppleElevatedButton(
                      key: _voiceMenuKey,
                      onPressed: toggle,
                      style: ElevatedButton.styleFrom(
                        elevation: 0,
                        padding: const EdgeInsets.all(0),
                        surfaceTintColor: Colors.transparent,
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        minimumSize: const Size(40, 40),
                      ),
                      child: Icon(
                        busy ? Icons.stop_circle : Icons.record_voice_over,
                        size: 24,
                        color: UIConfig.readPageButtonColor,
                      ),
                    ),
                    items: [
                      GlassMenuItem(
                        title: (busy ? 'readerVoiceStop' : 'readerVoiceSpeak')
                            .tr,
                        icon: Icon(busy ? Icons.stop : Icons.play_arrow),
                        onTap: () => _handleVoiceMenuAction(
                          context,
                          _VoiceMenuAction.speak,
                        ),
                      ),
                      GlassMenuItem(
                        title: 'readerVoiceRespeak'.tr,
                        icon: const Icon(Icons.refresh),
                        onTap: () => _handleVoiceMenuAction(
                          context,
                          _VoiceMenuAction.respeak,
                        ),
                      ),
                      GlassMenuItem(
                        title: (ballVisible
                                ? 'readerVoiceFloatingBallHide'
                                : 'readerVoiceFloatingBallShow')
                            .tr,
                        icon: Icon(
                          ballVisible
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                        ),
                        onTap: () => _handleVoiceMenuAction(
                          context,
                          _VoiceMenuAction.toggleFloatingBall,
                        ),
                      ),
                      GlassMenuItem(
                        title: 'readerVoiceSettings'.tr,
                        icon: const Icon(Icons.settings),
                        onTap: () => _handleVoiceMenuAction(
                          context,
                          _VoiceMenuAction.settings,
                        ),
                      ),
                    ],
                  )
                : EHAppleElevatedButton(
                    key: _voiceMenuKey,
                    onPressed: () => _showVoiceMenu(context),
                    style: ElevatedButton.styleFrom(
                      elevation: 0,
                      padding: const EdgeInsets.all(0),
                      surfaceTintColor: Colors.transparent,
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      minimumSize: const Size(40, 40),
                    ),
                    child: Icon(
                      busy ? Icons.stop_circle : Icons.record_voice_over,
                      size: 24,
                      color: UIConfig.readPageButtonColor,
                    ),
                  ),
          ),
        );
      }),
    );
  }

  Future<void> _showVoiceMenu(BuildContext context) async {
    final RenderBox buttonBox =
        _voiceMenuKey.currentContext!.findRenderObject()! as RenderBox;
    final Rect buttonRect =
        buttonBox.localToGlobal(Offset.zero) & buttonBox.size;
    final bool busy = fishAudioSpeechService.isBusy;
    final bool ballVisible = fishAudioSetting.enableVoiceFloatingBall.value;

    final _VoiceMenuAction? selected = await showMenu<_VoiceMenuAction>(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromRect(
        buttonRect,
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: [
        _voiceMenuItem(
          _VoiceMenuAction.speak,
          busy ? Icons.stop : Icons.play_arrow,
          (busy ? 'readerVoiceStop' : 'readerVoiceSpeak').tr,
        ),
        _voiceMenuItem(
          _VoiceMenuAction.respeak,
          Icons.refresh,
          'readerVoiceRespeak'.tr,
        ),
        const PopupMenuDivider(),
        _voiceMenuItem(
          _VoiceMenuAction.toggleFloatingBall,
          ballVisible
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked,
          (ballVisible
                  ? 'readerVoiceFloatingBallHide'
                  : 'readerVoiceFloatingBallShow')
              .tr,
        ),
        _voiceMenuItem(
          _VoiceMenuAction.settings,
          Icons.settings,
          'readerVoiceSettings'.tr,
        ),
      ],
    );
    if (selected == null) {
      return;
    }
    _handleVoiceMenuAction(context, selected);
  }

  void _handleVoiceMenuAction(BuildContext context, _VoiceMenuAction action) {
    switch (action) {
      case _VoiceMenuAction.speak:
        logic.toggleSpeakCurrentPage(context);
        break;
      case _VoiceMenuAction.respeak:
        logic.toggleSpeakCurrentPage(context, forceRegenerate: true);
        break;
      case _VoiceMenuAction.toggleFloatingBall:
        logic.toggleVoiceFloatingBall();
        break;
      case _VoiceMenuAction.settings:
        logic.openFishAudioVoiceConfig(context);
        break;
    }
  }

  PopupMenuItem<_VoiceMenuAction> _voiceMenuItem(
    _VoiceMenuAction action,
    IconData icon,
    String label,
  ) {
    return PopupMenuItem(
      value: action,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 10),
          Flexible(
            child: Text(label, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<_ImageTranslationMenuAction> _translationMenuItem(
    _ImageTranslationMenuAction action,
    IconData icon,
    String label,
  ) {
    return PopupMenuItem(
      value: action,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Flexible(
            child: Text(label, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  /// Floating progress banner shown while batch translation runs.
  Widget buildTranslationProgress(BuildContext context) {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 8,
      left: 0,
      right: 0,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildTranslationDownloadProgress(),
            GetBuilder<ImageTranslationService>(
          id: ImageTranslationService.batchProgressId,
          builder: (_) {
            // Pages translated ahead of time should not distract from reading.
            if (!imageTranslationService.isBatchTranslating ||
                logic.continuousTranslation.isWorkingAhead) {
              return const SizedBox.shrink();
            }
            return Material(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(18),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: ThemeConfig.isApple
                          ? GlassProgressIndicator.circular(
                              strokeWidth: 2,
                              color: Colors.white,
                            )
                          : const CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'translationProgress'.trParams({
                        'current': '${imageTranslationService.batchCompleted}',
                        'total': '${imageTranslationService.batchTotal}',
                        'stage': _translationStageLabel(
                          imageTranslationService.currentStage,
                        ),
                      }),
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                    const SizedBox(width: 4),
                    InkWell(
                      onTap: logic.isTranslationOn
                          ? logic.toggleContinuousTranslation
                          : imageTranslationService.cancelBatch,
                      borderRadius: BorderRadius.circular(12),
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(Icons.close, color: Colors.white, size: 16),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
            ),
          ],
        ),
      ),
    );
  }

  /// Shown while the models for translation are downloading.
  Widget _buildTranslationDownloadProgress() {
    return GetBuilder<ReaderTranslationSetupService>(
      init: readerTranslationSetupService,
      global: false,
      autoRemove: false,
      id: ReaderTranslationSetupService.updateId,
      builder: (ReaderTranslationSetupService setup) {
        if (!setup.isDownloading || !logic.isTranslationOn) {
          return const SizedBox.shrink();
        }
        return Material(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'readerTranslationDownloading'.trParams({
                    'progress': '${(setup.progress * 100).floor()}',
                  }),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                const SizedBox(width: 4),
                InkWell(
                  onTap: logic.toggleContinuousTranslation,
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(Icons.close, color: Colors.white, size: 16),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget buildFloatingTranslationBall(BuildContext context) {
    // The setting defaults to on, so desktop cannot tell an explicit opt-in
    // apart: keep the ball off there.
    if (GetPlatform.isDesktop ||
        imageTranslationSetting.isUnavailableInLite) {
      return const SizedBox.shrink();
    }
    return Obx(
      () => readSetting.enableTranslationFloatingBall.isFalse
          ? const SizedBox.shrink()
          : GetBuilder<ImageTranslationService>(
              id: ImageTranslationService.batchProgressId,
              builder: (_) => ReaderFloatingTranslationBall(
                isTranslating: logic.isTranslationOn,
                positionStore: logic.readerFloatingBallPositionStore,
                onTap: logic.toggleContinuousTranslation,
              ),
            ),
    );
  }

  Widget buildFloatingVoiceBall(BuildContext context) {
    if (isLiteEdition) return const SizedBox.shrink();
    return Obx(
      () => fishAudioSetting.enableVoiceFloatingBall.isFalse
          ? const SizedBox.shrink()
          : GetBuilder<FishAudioSpeechService>(
              init: fishAudioSpeechService,
              global: false,
              id: FishAudioSpeechService.speechStateId,
              builder: (FishAudioSpeechService speech) =>
                  ReaderFloatingTranslationBall(
                isTranslating: speech.isSynthesizing,
                icon: speech.isPlaying ? Icons.stop : Icons.record_voice_over,
                semanticLabel: 'readerVoiceSettings'.tr,
                defaultPosition: const ReaderFloatingBallPosition(x: 1, y: 0.66),
                positionStore: logic.readerVoiceFloatingBallPositionStore,
                onTap: () => logic.toggleSpeakCurrentPage(context),
                onLongPress: () => logic.openFishAudioVoiceConfig(context),
              ),
            ),
    );
  }

  Widget buildFloatingBookmarkBall(BuildContext context) {
    if (GetPlatform.isDesktop) return const SizedBox.shrink();
    return Obx(
      () => readSetting.enableBookmarkFloatingBall.isFalse
          ? const SizedBox.shrink()
          : GetBuilder<ReadPageLogic>(
              id: logic.readerBookmarkFloatingBallId,
              builder: (_) => ReaderFloatingTranslationBall(
                isTranslating: false,
                icon: Icons.bookmark,
                semanticLabel: 'bookmarkNavigation'.tr,
                positionStore: logic.readerBookmarkFloatingBallPositionStore,
                onTap: logic.jumpToNextBookmark,
              ),
            ),
    );
  }

  String _translationStageLabel(ImageTranslationStage stage) {
    switch (stage) {
      case ImageTranslationStage.idle:
        return 'translationStageIdle'.tr;
      case ImageTranslationStage.downloading:
        return 'translationStageIdle'.tr;
      case ImageTranslationStage.recognizing:
        return 'translationStageRecognizing'.tr;
      case ImageTranslationStage.translating:
        return 'translationStageTranslating'.tr;
      case ImageTranslationStage.masking:
        return 'translationStageMasking'.tr;
      case ImageTranslationStage.embedding:
        return 'translationStageEmbedding'.tr;
      case ImageTranslationStage.done:
        return 'translationStageDone'.tr;
    }
  }

  Widget buildFloatingSuperResBall(BuildContext context) {
    if (isLiteEdition) return const SizedBox.shrink();
    return Obx(
      () => readSetting.enableSuperResolutionFloatingBall.isFalse
          ? const SizedBox.shrink()
          : GetBuilder<ReadPageLogic>(
              id: logic.superResFloatingBallId,
              builder: (_) => ReaderFloatingTranslationBall(
                isTranslating: state.isSuperResolvingCurrentPage,
                icon: Icons.auto_awesome,
                semanticLabel: 'superResolutionFloatingBall'.tr,
                defaultPosition: const ReaderFloatingBallPosition(x: 1, y: 0.50),
                positionStore: logic.readerSuperResFloatingBallPositionStore,
                onTap: logic.toggleOrRunCurrentPageSuperResolution,
              ),
            ),
    );
  }

  Widget buildRelatedGallerySidebar(BuildContext context) {
    if (!ThemeConfig.isApple ||
        !GetPlatform.isDesktop ||
        state.readPageInfo.adjacentGalleryFinder == null) {
      return const SizedBox.shrink();
    }
    return GetBuilder<ReadPageLogic>(
      id: logic.relatedSidebarId,
      builder: (_) {
        final AdjacentGallery? prev =
            state.readPageInfo.adjacentGalleryFinder?.call(false);
        final AdjacentGallery? next =
            state.readPageInfo.adjacentGalleryFinder?.call(true);
        return AnimatedPositioned(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          left: state.isRelatedSidebarOpen ? 12 : -280,
          top: UIConfig.appBarHeight + context.mediaQuery.padding.top + 24,
          bottom: 24,
          width: 260,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xCC1C1C1E),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                    width: 0.7,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
                      child: Row(
                        children: [
                          Text(
                            'readerAdjacentGalleries'.tr,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            iconSize: 16,
                            color: Colors.white70,
                            icon: const Icon(Icons.close),
                            onPressed: logic.toggleRelatedSidebar,
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: Colors.white12),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.all(8),
                        children: [
                          if (prev != null)
                            ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              leading: const Icon(
                                Icons.arrow_upward,
                                size: 16,
                                color: Colors.white70,
                              ),
                              title: Text(
                                'previousGallery'.tr,
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                ),
                              ),
                              subtitle: Text(
                                prev.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () => logic.switchToAdjacentGallery(false),
                            ),
                          Container(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'currentGallery'.tr,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 11,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  state.readPageInfo.galleryTitle,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (next != null)
                            ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              leading: const Icon(
                                Icons.arrow_downward,
                                size: 16,
                                color: Colors.white70,
                              ),
                              title: Text(
                                'nextGallery'.tr,
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                ),
                              ),
                              subtitle: Text(
                                next.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () => logic.switchToAdjacentGallery(true),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// bottom menu
  Widget buildBottomMenu(BuildContext context) {
    final bool appleGlass = ThemeConfig.isApple;
    return GetBuilder<ReadPageLogic>(
      id: logic.bottomMenuId,
      builder: (_) => Obx(
        () {
          final double bottomPadding = appleGlass
              ? 10
              : max(MediaQuery.of(context).viewPadding.bottom,
                  UIConfig.readPageBottomSpacingHeight);
          final double hiddenOffset = (readSetting.showThumbnails.isTrue
                  ? -UIConfig.readPageBottomThumbnailsRegionHeight
                  : 0) -
              UIConfig.readPageBottomSliderHeight -
              (readSetting.enableBottomMenu.isTrue
                  ? UIConfig.readPageBottomActionHeight
                  : 0) -
              bottomPadding -
              (appleGlass ? MediaQuery.of(context).viewPadding.bottom + 24 : 0);
          final Widget body = SafeArea(
            top: false,
            bottom: false,
            left: readSetting.enableImmersiveMode.isFalse,
            right: readSetting.enableImmersiveMode.isFalse,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (readSetting.showThumbnails.isTrue)
                  Offstage(
                      offstage: !state.isMenuOpen,
                      child: _buildThumbnails(context)),
                _buildSlider(),
                if (readSetting.enableBottomMenu.isTrue) _buildBottomAction(),
                SizedBox(height: bottomPadding),
              ],
            ),
          );
          return AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.ease,
            bottom: state.isMenuOpen
                ? (appleGlass
                    ? max(10, MediaQuery.of(context).viewPadding.bottom)
                    : 0)
                : hiddenOffset,
            left: appleGlass ? 12 : 0,
            right: appleGlass ? 12 : 0,
            child: appleGlass
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.30),
                          blurRadius: 18,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xB81C1C1E),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.18),
                              width: 0.7,
                            ),
                          ),
                          child: body,
                        ),
                      ),
                    ),
                  )
                : ColoredBox(
                    color: UIConfig.readPageMenuColor,
                    child: body,
                  ),
          );
        },
      ),
    );
  }

  Widget _buildThumbnails(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: UIConfig.readPageBottomThumbnailsRegionHeight,
      child: EHWheelSpeedControllerForReadPage(
        scrollOffsetController: state.thumbnailsScrollOffsetController,
        stopScrollWhenCtrlPressed: false,
        child: ScrollablePositionedList.separated(
          scrollDirection: Axis.horizontal,
          reverse: logic.isInRight2LeftDirection,
          physics: const ClampingScrollPhysics(),
          minCacheExtent: 1 * fullScreenWidth,
          initialScrollIndex: state.readPageInfo.initialIndex,
          itemCount: state.readPageInfo.pageCount,
          itemScrollController: state.thumbnailsScrollController,
          itemPositionsListener: state.thumbnailPositionsListener,
          scrollOffsetController: state.thumbnailsScrollOffsetController,
          itemBuilder: (_, index) => GetBuilder<ReadPageLogic>(
            id: logic.thumbnailItemId(index),
            builder: (_) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                ReaderThumbnailFrame(
                  height: UIConfig.readPageThumbnailHeight,
                  imageWidth: _thumbnailImageWidth(index),
                  imageHeight: _thumbnailImageHeight(index),
                  image: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => logic.jump2ImageIndex(index),
                    child: state.readPageInfo.mode == ReadMode.online
                        ? _buildThumbnailInOnlineMode(
                            context,
                            index,
                          )
                        : _buildThumbnailInLocalMode(
                            context,
                            index,
                          ),
                  ),
                ),
                const SizedBox(height: 4),
                GetBuilder<ReadPageLogic>(
                  builder: (_) => Center(
                    child: Container(
                      width: 24,
                      decoration: BoxDecoration(
                        color: state.readPageInfo.currentImageIndex == index
                            ? UIConfig
                                .readPageBottomCurrentImageHighlightBackgroundColor(
                                context,
                              )
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        (index + 1).toString(),
                        style: TextStyle(
                          fontSize: 9,
                          color: state.readPageInfo.currentImageIndex == index
                              ? UIConfig
                                  .readPageBottomCurrentImageHighlightForegroundColor(
                                  context,
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
          separatorBuilder: (_, __) => const SizedBox(width: 6),
        ),
      ).enableMouseDrag(withScrollBar: false),
    );
  }

  double? _thumbnailImageWidth(int index) {
    if (state.readPageInfo.mode == ReadMode.online) {
      return state.thumbnails[index]?.thumbWidth;
    }
    return state.images[index]?.width;
  }

  double? _thumbnailImageHeight(int index) {
    if (state.readPageInfo.mode == ReadMode.online) {
      return state.thumbnails[index]?.thumbHeight;
    }
    return state.images[index]?.height;
  }

  Widget _buildThumbnailInOnlineMode(BuildContext context, int index) {
    return GetBuilder<ReadPageLogic>(
      id: '${logic.onlineImageId}::$index',
      builder: (_) {
        final Uint8List? lanThumbnail = state.lanThumbnails[index];
        if (lanThumbnail != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(lanThumbnail, gaplessPlayback: true),
          );
        }
        if (state.thumbnails[index] == null) {
          if (state.parseImageHrefsStates[index] == LoadingState.idle) {
            logic.beginToParseImageHref(index);
          }

          return Center(child: UIConfig.loadingAnimation(context));
        }

        return LayoutBuilder(
          builder: (_, constraints) => EHThumbnail(
            thumbnail: state.thumbnails[index]!,
            containerHeight: constraints.maxHeight,
            containerWidth: constraints.maxWidth,
            borderRadius: BorderRadius.circular(8),
          ),
        );
      },
    );
  }

  Widget _buildThumbnailInLocalMode(BuildContext context, int index) {
    return GetBuilder<GalleryDownloadService>(
      id: '${galleryDownloadService.downloadImageId}::${state.readPageInfo.gid}::$index',
      builder: (_) {
        if (state.images[index]?.downloadStatus != DownloadStatus.downloaded) {
          return Center(child: UIConfig.loadingAnimation(context));
        }
        return LayoutBuilder(
          builder: (_, constraints) => EHImage(
            galleryImage: state.images[index]!,
            containerHeight: constraints.maxHeight,
            containerWidth: constraints.maxWidth,
            borderRadius: BorderRadius.circular(8),
            maxBytes: 1024 * 50,
            disableAnimation: true,
          ),
        );
      },
    );
  }

  Widget _buildSlider() {
    return GetBuilder<ReadPageLogic>(
      id: logic.sliderId,
      builder: (_) => SizedBox(
        height: UIConfig.readPageBottomSliderHeight,
        width: double.infinity,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              logic.isInRight2LeftDirection
                  ? state.readPageInfo.pageCount.toString()
                  : (state.readPageInfo.currentImageIndex + 1).toString(),
            ).marginOnly(left: 36, right: 4),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ExcludeFocus(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final bool reverse = logic.isInRight2LeftDirection;
                        // Keep the bookmark hit target centered on the same
                        // track as the slider thumb. The old 12px target was
                        // especially hard to hit on desktop.
                        const double bookmarkMarkerSize = 28;
                        final double usableWidth = max(
                          1,
                          constraints.maxWidth - bookmarkMarkerSize,
                        );
                        final bookmarks = state.readerBookmarks
                            .where(
                              (bookmark) =>
                                  !bookmark.isDeleted &&
                                  bookmark.pageIndex >= 0 &&
                                  bookmark.pageIndex <
                                      state.readPageInfo.pageCount,
                            )
                            .toList()
                          ..sort(
                            (a, b) => a.pageIndex.compareTo(b.pageIndex),
                          );
                        return Stack(
                          children: [
                            Material(
                              color: Colors.transparent,
                              child: RotatedBox(
                                quarterTurns: reverse ? 2 : 0,
                                child: EHAppleSlider(
                                  min: 1,
                                  max: state.readPageInfo.pageCount.toDouble(),
                                  value: state.readPageInfo.currentImageIndex +
                                      1.0,
                                  thumbColor: UIConfig.readPageForeGroundColor,
                                  onChanged: logic.handleSlide,
                                  onChangeEnd: logic.handleSlideEnd,
                                ),
                              ),
                            ),
                            for (final bookmark in bookmarks)
                              Positioned(
                                left: (reverse
                                        ? 1 -
                                            bookmark.pageIndex /
                                                max(
                                                  1,
                                                  state.readPageInfo.pageCount -
                                                      1,
                                                )
                                        : bookmark.pageIndex /
                                            max(
                                              1,
                                              state.readPageInfo.pageCount - 1,
                                            )) *
                                    usableWidth,
                                top: -2,
                                child: Tooltip(
                                  message: '${bookmark.pageIndex + 1}',
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => logic.jumpToBookmark(
                                      bookmark.pageIndex,
                                    ),
                                    onLongPress: () => logic.togglePageBookmark(
                                      bookmark.pageIndex,
                                    ),
                                    onSecondaryTap: () => logic.togglePageBookmark(
                                      bookmark.pageIndex,
                                    ),
                                    child: const SizedBox(
                                      width: bookmarkMarkerSize,
                                      height: bookmarkMarkerSize,
                                      child: Center(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: Colors.amber,
                                            shape: BoxShape.circle,
                                          ),
                                          child: SizedBox(
                                            width: 8,
                                            height: 8,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            Text(
              logic.isInRight2LeftDirection
                  ? (state.readPageInfo.currentImageIndex + 1).toString()
                  : state.readPageInfo.pageCount.toString(),
            ).marginOnly(right: 36, left: 4),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomAction() {
    final ReadDirection effectiveDirection = logic.effectiveReadDirection;

    return SizedBox(
      height: UIConfig.readPageBottomActionHeight,
      width: double.infinity,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          GetBuilder<ReadPageLogic>(
            id: logic.readerBookmarkId,
            builder: (_) => IconButton(
              tooltip: logic.isPageBookmarked(
                state.readPageInfo.currentImageIndex,
              )
                  ? 'removeBookmark'.tr
                  : 'addBookmark'.tr,
              icon: Icon(
                logic.isPageBookmarked(state.readPageInfo.currentImageIndex)
                    ? Icons.bookmark
                    : Icons.bookmark_border,
                color: UIConfig.readPageButtonColor,
              ),
              onPressed: logic.toggleCurrentPageBookmark,
            ),
          ),
          ThemeConfig.isApple
              ? EHGlassMenu(
                  trigger: const Icon(
                    Icons.height,
                    color: UIConfig.readPageButtonColor,
                  ),
                  items: [
                    for (final e in ReadDirection.values)
                      GlassMenuItem(
                        title: e.name.tr,
                        onTap: () => logic.saveReadDirection(e),
                      ),
                  ],
                )
              : Material(
                  color: Colors.transparent,
                  child: PopupMenuButton<ReadDirection>(
                    initialValue: effectiveDirection,
                    icon: const Icon(
                      Icons.height,
                      color: UIConfig.readPageButtonColor,
                    ),
                    itemBuilder: (_) => ReadDirection.values
                        .map(
                          (e) => PopupMenuItem<ReadDirection>(
                            child: Text(e.name.tr),
                            value: e,
                          ),
                        )
                        .toList(),
                    onSelected: (ReadDirection value) =>
                        logic.saveReadDirection(value),
                  ),
                ),
          if (GetPlatform.isMobile)
          ThemeConfig.isApple
              ? EHGlassMenu(
                  trigger: const Icon(
                    Icons.screen_rotation,
                    color: UIConfig.readPageButtonColor,
                  ),
                  items: [
                    for (final e in DeviceDirection.values)
                      GlassMenuItem(
                        title: e.name.tr,
                        onTap: () {
                          readSetting.saveDeviceDirection(e);
                          logic.onEffectiveSettingChanged();
                        },
                      ),
                  ],
                )
              : Material(
                  color: Colors.transparent,
                  child: PopupMenuButton<DeviceDirection>(
                    initialValue: readSetting.deviceDirection.value,
                    icon: const Icon(
                      Icons.screen_rotation,
                      color: UIConfig.readPageButtonColor,
                    ),
                    itemBuilder: (_) => DeviceDirection.values
                        .map(
                          (e) => PopupMenuItem<DeviceDirection>(
                            child: Text(e.name.tr),
                            value: e,
                          ),
                        )
                        .toList(),
                    onSelected: (DeviceDirection value) {
                      readSetting.saveDeviceDirection(value);
                      logic.onEffectiveSettingChanged();
                    },
                  ),
                ),
          GestureDetector(
            child: AbsorbPointer(
              child: ThemeConfig.isApple
                  ? EHGlassMenu(
                      trigger: const Icon(
                        Icons.settings,
                        color: UIConfig.readPageButtonColor,
                      ),
                      items: [],
                    )
                  : Material(
                      color: Colors.transparent,
                      child: PopupMenuButton(
                        icon: const Icon(
                          Icons.settings,
                          color: UIConfig.readPageButtonColor,
                        ),
                        itemBuilder: (_) => [],
                      ),
                    ),
            ),
            onTap: () => logic.openReadSetting(context),
          ),
        ],
      ),
    );
  }
}

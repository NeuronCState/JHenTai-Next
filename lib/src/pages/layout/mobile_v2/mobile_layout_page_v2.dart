import 'package:flutter/rendering.dart';
import 'package:collection/collection.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_state.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/notification/tap_menu_button_notification.dart';
import 'package:jhentai/src/pages/search/quick_search/quick_search_page.dart';
import 'package:jhentai/src/pages/setting/setting_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/app_icons.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/horizontal_safe_area.dart';
import 'package:jhentai/src/widget/will_pop_interceptor.dart';
import 'package:jhentai/src/widget/eh_apple_content_shift_drawer.dart';

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../../model/tab_bar_icon.dart';
import '../../../network/eh_request.dart';
import '../../../setting/preference_setting.dart';
import '../../../setting/style_setting.dart';
import '../../../widget/eh_alert_dialog.dart';
import 'notification/tap_tab_bat_button_notification.dart';

class MobileLayoutPageV2 extends StatelessWidget {
  final MobileLayoutPageV2Logic logic =
      Get.put(MobileLayoutPageV2Logic(), permanent: true);
  final MobileLayoutPageV2State state =
      Get.find<MobileLayoutPageV2Logic>().state;

  /// Codex-style content-shift drawer (Apple mode only): the current page is
  /// pulled right, revealing the sidebar underneath on a deeper layer.
  static const double _drawerWidth = 278;
  GlobalKey<EHAppleContentShiftDrawerState> get _drawerKey =>
      state.appleDrawerKey;
  void _toggleDrawer() => _drawerKey.currentState?.toggle();

  void _handleAppleDrawerItemTap(int index) {
    logic.handleTapTabBarButton(index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _drawerKey.currentState?.close();
    });
  }

  MobileLayoutPageV2({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => WillPopInterceptor(
        child: Scaffold(
          key: MobileLayoutPageV2State.scaffoldKey,
          // Apple mode uses the custom content-shift drawer, so the Material
          // drawer/gesture are disabled.
          drawerEdgeDragWidth: ThemeConfig.isApple
              ? 0
              : preferenceSetting.drawerGestureEdgeWidth.value.toDouble(),
          drawer: ThemeConfig.isApple ? null : buildLeftDrawer(context),
          drawerEnableOpenDragGesture: ThemeConfig.isApple
              ? false
              : preferenceSetting.enableLeftMenuDrawerGesture.isTrue,
          endDrawer: buildRightDrawer(),
          endDrawerEnableOpenDragGesture:
              preferenceSetting.enableQuickSearchDrawerGesture.isTrue,
          body: ThemeConfig.isApple
              ? _buildAppleBody(context)
              : HorizontalSafeArea(child: buildBody()),
          bottomNavigationBar: ThemeConfig.isApple
              ? null
              : (preferenceSetting.effectiveHideBottomBar
                  ? null
                  : buildBottomNavigationBar(context)),
        ),
      ),
    );
  }

  /// The left sidebar panel (avatar + tab list). Used both by the Material
  /// [Drawer] (non-Apple) and the codex-style content-shift drawer (Apple).
  /// [onItemTapped] fires after a sidebar entry is selected. In Apple mode the
  /// top shows a JHenTai-Next wordmark instead of the avatar/login tile, and the
  /// Settings/Download entries are hidden (they live in the bottom tab bar).
  Widget buildLeftDrawerPanel(
    BuildContext context, {
    ValueChanged<int>? onItemTapped,
  }) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Displayed indices map back to the full state.icons list the logic uses.
    final List<int> visibleIndices = ThemeConfig.isApple
        ? [
            for (var i = 0; i < state.icons.length; i++)
              if (state.icons[i].name != TabBarIconNameEnum.download &&
                  state.icons[i].name != TabBarIconNameEnum.setting)
                i,
          ]
        : [for (var i = 0; i < state.icons.length; i++) i];

    return GetBuilder<MobileLayoutPageV2Logic>(
      id: logic.tabBarId,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (ThemeConfig.isApple)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 22),
                child: Text(
                  'JHenTai-Next',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              )
            else
              const EHUserAvatar(),
            Expanded(
              child: ScrollConfiguration(
                behavior: UIConfig.leftDrawerPhysicsBehaviour,
                child: ListView.builder(
                  key: const PageStorageKey('leftDrawer'),
                  controller: state.scrollController,
                  itemCount: visibleIndices.length,
                  scrollCacheExtent: ScrollCacheExtent.pixels(1000),
                  itemBuilder: (context, displayIndex) {
                    final int index = visibleIndices[displayIndex];
                    final TabBarIcon icon = state.icons[index];
                    return ListTile(
                      dense: true,
                      title: Text(icon.name.name.tr,
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 14)),
                      selected: state.selectedDrawerTabIndex == index,
                      selectedTileColor:
                          UIConfig.mobileDrawerSelectedTileColor(context),
                      leading: icon.unselectedIcon,
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadiusDirectional.only(
                            topEnd: Radius.circular(32),
                            bottomEnd: Radius.circular(32)),
                      ),
                      onTap: () {
                        if (onItemTapped != null) {
                          onItemTapped(index);
                        } else {
                          logic.handleTapTabBarButton(index);
                        }
                      },
                    ).marginOnly(right: 8, top: 2);
                  },
                ),
              ),
            ),
            const Divider(height: 12, indent: 12, endIndent: 12),
            _buildDrawerLanStatusTile(context),
            const SizedBox(height: 4),
            ListTile(
              dense: true,
              leading: Icon(dark ? Icons.light_mode : Icons.dark_mode),
              title: Text((dark ? 'switchToLightTheme' : 'switchToDarkTheme').tr),
              onTap: () => styleSetting.saveThemeMode(dark ? ThemeMode.light : ThemeMode.dark),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDrawerLanStatusTile(BuildContext context) {
    return Obx(() {
      final bool settingEnabled = advancedSetting.enableLanSharing.value;
      return GetBuilder<LanDeviceTrustService>(
        id: LanDeviceTrustService.devicesChangedId,
        builder: (service) {
          final bool enabled = service.isEnabled || settingEnabled;
          final List<TrustedLanDevice> connected = enabled
              ? service.trustedDevices
                  .where(
                    (device) =>
                        service.connectionFor(device.deviceId).state ==
                        LanPeerConnectionState.connected,
                  )
                  .toList()
              : const <TrustedLanDevice>[];
          final Color dotColor = !enabled
              ? Colors.red
              : (connected.isNotEmpty ? Colors.green : Colors.blue);
          final String subtitle = !enabled
              ? 'lanOff'.tr
              : (connected.isNotEmpty
                  ? connected.map((d) => d.displayName).join('、')
                  : 'lanWaitingConnection'.tr);
          final ColorScheme colorScheme = Theme.of(context).colorScheme;
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Material(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: Theme.of(context).dividerColor.withValues(alpha: 0.65),
                  width: 0.5,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  if (Scaffold.maybeOf(context)?.isDrawerOpen == true) {
                    Navigator.of(context).pop();
                  } else {
                    _drawerKey.currentState?.close();
                  }
                  toRoute(Routes.lanSharing);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: colorScheme.surface.withValues(alpha: 0.75),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              enabled ? Icons.wifi : Icons.wifi_off,
                              size: 18,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          Positioned(
                            right: -1,
                            bottom: -1,
                            child: Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: dotColor,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: colorScheme.surface,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'lanSharing'.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        AppIcons.chevronRight,
                        size: 16,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    });
  }

  Widget buildLeftDrawer(BuildContext context) {
    return Drawer(
      width: _drawerWidth,
      // Apple style: a translucent surface so the body behind shows through.
      backgroundColor: ThemeConfig.isApple
          ? Theme.of(context).colorScheme.surface.withValues(alpha: 0.88)
          : null,
      child: buildLeftDrawerPanel(context),
    );
  }

  /// Codex-style content-shift drawer for Apple mode: the page is pulled right
  /// (live with the finger, or via the hamburger), the sidebar stays on a
  /// deeper layer underneath, and a shadow separates the two surfaces.
  Widget _buildAppleBody(BuildContext context) {
    final bool keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    AppleNativeShellService.instance.setHomeActive(true);
    AppleNativeShellService.instance.setKeyboardOpen(keyboardVisible);
    AppleNativeShellService.instance.setSelectedIndex(
      state.selectedNavigationIndex,
    );
    return EHAppleContentShiftDrawer(
      key: _drawerKey,
      width: _drawerWidth,
      gestureEnabled: preferenceSetting.enableLeftMenuDrawerGesture.isTrue,
      edgeDragWidth: preferenceSetting.drawerGestureEdgeWidth.value.toDouble(),
      onOpenChanged: AppleNativeShellService.instance.setDrawerOpen,
      panel: buildLeftDrawerPanel(
        context,
        onItemTapped: _handleAppleDrawerItemTap,
      ),
      content: Stack(
        fit: StackFit.expand,
        children: [
          EHGlassBottomBarScope(
            hasFloatingBottomBar:
                !preferenceSetting.effectiveHideBottomBar && !keyboardVisible,
            child: HorizontalSafeArea(child: buildBody()),
          ),
          // On iOS runtime, the real UIKit UITabBarController owns the floating
          // bar so it natively tracks iOS 26 Liquid Glass and iPhone Duo
          // placement; keep the Flutter fallback on other platforms & tests.
          if (!AppleNativeShellService.useNativeTabShell &&
              !preferenceSetting.effectiveHideBottomBar &&
              !keyboardVisible)
            SafeArea(
              top: false,
              bottom: false,
              child: buildLiquidGlassBottomNavigationBar(context),
            ),
        ],
      ),
    );
  }

  Widget buildRightDrawer() {
    return Drawer(
        width: 278,
        child: QuickSearchPage(
            scrollController: quickSearchService.drawerScrollController));
  }

  Widget buildBottomNavigationBar(BuildContext context) {
    return GetBuilder<MobileLayoutPageV2Logic>(
      id: logic.bottomNavigationBarId,
      builder: (_) => Theme(
        data: Theme.of(context).copyWith(splashColor: Colors.transparent),
        child: NavigationBar(
          selectedIndex: state.selectedNavigationIndex,
          onDestinationSelected: logic.handleTapNavigationBarButton,
          destinations: [
            NavigationDestination(
                icon: const Icon(Icons.home), label: 'home'.tr),
            NavigationDestination(
                icon: const Icon(Icons.download), label: 'download'.tr),
            NavigationDestination(
                icon: const Icon(Icons.settings), label: 'setting'.tr),
          ],
        ),
      ),
    );
  }

  Widget buildLiquidGlassBottomNavigationBar(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedItemColor = isDark ? Colors.white : Colors.black;
    final unselectedItemColor = isDark ? Colors.white70 : Colors.black54;

    return GetBuilder<MobileLayoutPageV2Logic>(
      id: logic.bottomNavigationBarId,
      builder: (_) => Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            UIConfig.liquidGlassNavBarBottomMargin(context),
          ),
          child: GlassTabBar.bottom(
            tabs: [
              GlassTab(
                icon: Icon(AppIcons.home),
                activeIcon: Icon(AppIcons.homeFill),
                label: 'mainSite'.tr,
              ),
              GlassTab(
                icon: Icon(AppIcons.download),
                activeIcon: Icon(AppIcons.downloadFill),
                label: 'download'.tr,
              ),
              GlassTab(
                icon: Icon(AppIcons.settings),
                activeIcon: Icon(AppIcons.settingsFill),
                label: 'setting'.tr,
              ),
            ],
            selectedIndex: state.selectedNavigationIndex,
            onTabSelected: logic.handleTapNavigationBarButton,
            selectedIconColor: selectedItemColor,
            unselectedIconColor: unselectedItemColor,
            selectedLabelColor: selectedItemColor,
            unselectedLabelColor: unselectedItemColor,
            barHeight: UIConfig.liquidGlassNavBarHeight,
            // Deepen the bar in dark mode so it separates from the dark body.
            settings: LiquidGlassSettings(
              glassColor:
                  isDark ? const Color(0xCC1E1E1E) : const Color(0x8CFFFFFF),
            ),
          ),
        ),
      ),
    );
  }

  Widget buildBody() {
    return NotificationListener<TapTabBarButtonNotification>(
      child: NotificationListener<TapMenuButtonNotification>(
        child: GetBuilder<MobileLayoutPageV2Logic>(
          id: logic.bodyId,
          builder: (_) => Stack(
            children: [
              Offstage(
                  offstage: state.selectedNavigationIndex != 0,
                  child: buildHomeBody()),
              Offstage(
                  offstage: state.selectedNavigationIndex != 1,
                  child: const DownloadPage()),
              Offstage(
                  offstage: state.selectedNavigationIndex != 2,
                  child: const SettingPage()),
            ],
          ),
        ),
        onNotification: (_) {
          if (ThemeConfig.isApple) {
            _toggleDrawer();
          } else {
            MobileLayoutPageV2State.scaffoldKey.currentState?.openDrawer();
          }
          return true;
        },
      ),
      onNotification: (notification) {
        logic.handleTapTabBarButtonByRouteName(notification.routeName);
        return true;
      },
    );
  }

  /// use [shouldRender] to implement lazy load with [Offstage]
  Widget buildHomeBody() {
    return Stack(
      children: state.icons
          .where((icon) => icon.shouldRender)
          .mapIndexed(
            (index, icon) => Offstage(
              offstage: state.selectedDrawerTabOrder != index,
              child: icon.page.call(),
            ),
          )
          .toList(),
    );
  }
}

class EHUserAvatar extends StatelessWidget {
  const EHUserAvatar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 120,
      alignment: Alignment.center,
      child: Obx(
        () => ListTile(
          leading: GestureDetector(
            child: CircleAvatar(
              radius: 32,
              backgroundColor: UIConfig.loginAvatarBackGroundColor(context),
              foregroundImage: userSetting.avatarImgUrl.value != null
                  ? ExtendedNetworkImageProvider(
                      userSetting.avatarImgUrl.value!,
                      cache: true)
                  : null,
              child: Icon(
                  userSetting.hasLoggedIn()
                      ? Icons.face_retouching_natural
                      : Icons.face,
                  color: UIConfig.loginAvatarForeGroundColor(context),
                  size: 32),
            ),
          ),
          title: Text(userSetting.nickName.value ??
              userSetting.userName.value ??
              'tap2Login'.tr),
          onTap: () async {
            if (!userSetting.hasLoggedIn()) {
              toRoute(Routes.login);
              return;
            }
            bool? result =
                await Get.dialog(EHDialog(title: '${'logout'.tr} ?'));
            if (result == true) {
              await ehRequest.requestLogout();
            }
          },
        ),
      ),
    );
  }
}

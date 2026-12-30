import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import '../../config/ui_config.dart';
import '../../setting/user_setting.dart';
import '../../utils/app_icons.dart';
import '../../utils/route_util.dart';
import '../layout/mobile_v2/notification/tap_menu_button_notification.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingPage extends StatelessWidget {
  final bool showMenuButton;

  const SettingPage({Key? key, this.showMenuButton = false}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: !ThemeConfig.isApple,
        title: Text('setting'.tr),
        leading:
            showMenuButton
                ? EHAppleIconButton(
                  icon: Icon(AppIcons.menu, size: 20),
                  onPressed:
                      () => TapMenuButtonNotification().dispatch(context),
                )
                : null,
      ),
      body: Obx(() {
        // Read the login state in this observer's closure.  Calling the
        // helper indirectly from the tile factory made the dependency
        // invisible to GetX in some desktop builds, which turned this
        // whole settings body into a no-op Obx and surfaced the red error
        // overlay.
        final bool isLoggedIn = userSetting.ipbMemberId.value != null;
        final String? availableTag =
            appReleaseCheckService.availableUpdate.value?.tagName;
        return ThemeConfig.isApple
            ? _buildAppleSettings(
              context,
              isLoggedIn: isLoggedIn,
              availableTag: availableTag,
            )
            : _buildMaterialSettings(
              context,
              isLoggedIn: isLoggedIn,
              availableTag: availableTag,
            );
      }),
    );
  }

  Widget _buildMaterialSettings(
    BuildContext context, {
    required bool isLoggedIn,
    String? availableTag,
  }) => ListView(
    padding: EdgeInsets.only(
      top: 12,
      bottom: UIConfig.liquidGlassNavContentInset(context),
    ),
    children: [
      if (availableTag != null) _buildUpdateBanner(context, availableTag),
      for (final (int index, List<ListTile> tiles)
          in _settingGroups(
            appleStyle: false,
            isLoggedIn: isLoggedIn,
            availableTag: availableTag,
          ).indexed) ...[
        if (index > 0) const Divider(height: 16),
        ...tiles,
      ],
    ],
  );

  /// Account, appearance and reading, connection and downloads, the rest.
  List<List<ListTile>> _settingGroups({
    required bool appleStyle,
    required bool isLoggedIn,
    String? availableTag,
  }) {
    final List<ListTile> tiles = _settingTiles(
      appleStyle: appleStyle,
      isLoggedIn: isLoggedIn,
      availableTag: availableTag,
    );
    final int first = isLoggedIn ? 2 : 1;
    return <List<ListTile>>[
      tiles.sublist(0, first),
      tiles.sublist(first, first + 3),
      tiles.sublist(first + 3, first + 6),
      tiles.sublist(first + 6),
    ];
  }

  Widget _buildAppleSettings(
    BuildContext context, {
    required bool isLoggedIn,
    String? availableTag,
  }) {
    final List<List<ListTile>> groups = _settingGroups(
      appleStyle: true,
      isLoggedIn: isLoggedIn,
      availableTag: availableTag,
    );
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        14,
        16,
        14,
        24 + UIConfig.liquidGlassNavContentInset(context),
      ),
      itemCount: groups.length + (availableTag == null ? 0 : 1),
      separatorBuilder: (_, __) => const SizedBox(height: 16),
      itemBuilder: (_, index) {
        if (availableTag != null) {
          if (index == 0) {
            return _buildUpdateBanner(context, availableTag);
          }
          index -= 1;
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.56),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: Theme.of(context).dividerColor.withValues(alpha: 0.55),
              width: 0.5,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Material(
              type: MaterialType.transparency,
              child: _buildAppleGroup(context, groups[index]),
            ),
          ),
        );
      },
    );
  }

  Widget _buildUpdateBanner(BuildContext context, String tagName) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      margin: ThemeConfig.isApple
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(12, 0, 12, 8),
      color: colors.primaryContainer,
      child: ListTile(
        leading: Icon(Icons.system_update_alt, color: colors.primary),
        title: Text(
          '${'newVersionAvailable'.tr}: $tagName',
          style: TextStyle(
            color: colors.onPrimaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
        trailing: TextButton(
          onPressed: () => toRoute(Routes.appRelease),
          child: Text('viewUpdate'.tr),
        ),
        onTap: () => toRoute(Routes.appRelease),
      ),
    );
  }

  Widget _buildAppleGroup(BuildContext context, List<ListTile> tiles) => Column(
    children: [
      for (var index = 0; index < tiles.length; index++) ...[
        tiles[index],
        if (index < tiles.length - 1)
          Divider(
            height: 0.5,
            indent: 56,
            color: Theme.of(context).dividerColor.withValues(alpha: 0.7),
          ),
      ],
    ],
  );

  List<ListTile> _settingTiles({
    required bool appleStyle,
    required bool isLoggedIn,
    String? availableTag,
  }) => [
    _settingTile(
      _settingIcon(Icons.account_circle, CupertinoIcons.person_crop_circle),
      'account',
      'account',
      appleStyle,
    ),
    if (isLoggedIn)
      _settingTile(
        _settingIcon(Icons.mood, CupertinoIcons.smiley),
        'EH',
        'EH',
        appleStyle,
      ),
    _settingTile(
      _settingIcon(Icons.style, CupertinoIcons.paintbrush),
      'style',
      'style',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.local_library, CupertinoIcons.book),
      'read',
      'read',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.stars, CupertinoIcons.star),
      'preference',
      'preference',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.wifi, CupertinoIcons.wifi),
      'network',
      'network',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.download, CupertinoIcons.cloud_download),
      'download',
      'download',
      appleStyle,
    ),
    if (!imageTranslationSetting.isUnavailableInLite)
      _settingTile(
      _settingIcon(Icons.memory, CupertinoIcons.cube),
      'inferenceSetting',
      'inference',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.mouse, CupertinoIcons.slider_horizontal_3),
      'mouseWheel',
      'mouse_wheel',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.settings_suggest, CupertinoIcons.settings),
      'advanced',
      'advanced',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.security, CupertinoIcons.lock_shield),
      'security',
      'security',
      appleStyle,
    ),
    _settingTile(
      _settingIcon(Icons.info, CupertinoIcons.info),
      'about',
      'about',
      appleStyle,
      subtitle:
          availableTag == null
              ? null
              : '${'newVersionAvailable'.tr} · $availableTag',
    ),
  ];

  IconData _settingIcon(IconData materialIcon, IconData appleIcon) =>
      ThemeConfig.isApple ? appleIcon : materialIcon;

  ListTile _settingTile(
    IconData icon,
    String label,
    String route,
    bool appleStyle, {
    String? subtitle,
  }) => ListTile(
    leading: Icon(icon),
    title: Text(label.tr),
    subtitle: subtitle == null ? null : Text(subtitle),
    minVerticalPadding: appleStyle ? 10 : null,
    trailing: appleStyle ? const Icon(Icons.chevron_right, size: 19) : null,
    onTap: () => toRoute(Routes.settingPrefix + route),
  );
}

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/app_icons.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';

import '../../../model/jh_layout.dart';
import '../../../routes/routes.dart';
import '../../../utils/route_util.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingStylePage extends StatelessWidget {
  const SettingStylePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('styleSetting'.tr)),
      body: Obx(
        () => EHAppleSettingsListView(
          showMaterialSections: true,
          groups: [
            EHAppleSettingsGroup(
              title: 'settingSecTheme'.tr,
              children: [
                _buildBrightness(),
                if (ThemeConfig.isApple)
                  _buildAppleAccentPreset(context)
                else
                  _buildThemeColor(),
                _buildUiStyleMode(),
                _buildLayout(context),
              ],
            ),
            EHAppleSettingsGroup(
              title: 'settingSecList'.tr,
              children: [
                _buildListMode(),
                if (styleSetting.isInWaterFlowListMode)
                  _buildCrossAxisCountInWaterFallFlow().fadeIn(),
                _buildPageListMode(),
                if (!styleSetting.isInWaterFlowListMode)
                  _buildMoveCover2RightSide().fadeIn(),
              ],
            ),
            EHAppleSettingsGroup(
              title: 'settingSecColumns'.tr,
              children: [
                _buildCrossAxisCountInGridDownloadPageForGroup(),
                _buildCrossAxisCountInGridDownloadPageForGallery(),
                _buildCrossAxisCountInDetailPage(),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBrightness() {
    return ListTile(
      title: Text('themeMode'.tr),
      trailing: EHCodexStyleDropdown<ThemeMode>(
        value: styleSetting.themeMode.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (ThemeMode? newValue) =>
            styleSetting.saveThemeMode(newValue!),
        items: [
          DropdownMenuItem(child: Text('light'.tr), value: ThemeMode.light),
          DropdownMenuItem(child: Text('dark'.tr), value: ThemeMode.dark),
          DropdownMenuItem(
              child: Text('followSystem'.tr), value: ThemeMode.system),
        ],
      ),
    );
  }

  Widget _buildThemeColor() {
    return ListTile(
      title: Text('themeColor'.tr),
      trailing: Icon(AppIcons.chevronRight),
      onTap: () => toRoute(Routes.themeColor),
    );
  }

  Widget _buildAppleAccentPreset(BuildContext context) {
    final Brightness brightness = Theme.of(context).brightness;
    final AppleAccentPreset active = styleSetting.appleAccentPreset.value;
    final Map<AppleAccentPreset, String> labels = <AppleAccentPreset, String>{
      AppleAccentPreset.monochrome: 'colorMono'.tr,
      AppleAccentPreset.system: 'colorSystem'.tr,
      AppleAccentPreset.indigo: 'colorIndigo'.tr,
      AppleAccentPreset.purple: 'colorPurple'.tr,
      AppleAccentPreset.pink: 'colorPink'.tr,
      AppleAccentPreset.orange: 'colorOrange'.tr,
      AppleAccentPreset.green: 'colorGreen'.tr,
    };

    return ListTile(
      title: Text('appleAccentColor'.tr),
      subtitle: Text(labels[active] ?? ''),
      trailing: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: AppleAccentPreset.values.map((AppleAccentPreset preset) {
          final bool selected = preset == active;
          final Color swatch =
              ThemeConfig.appleAccentColor(brightness, preset: preset);
          final Color checkColor =
              ThemeConfig.appleOnAccentColor(brightness, preset: preset);
          return Tooltip(
            message: labels[preset] ?? preset.name,
            child: GestureDetector(
              onTap: () => styleSetting.saveAppleAccentPreset(preset),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: swatch,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? Theme.of(context).colorScheme.onSurface
                        : Theme.of(context).dividerColor,
                    width: selected ? 2 : 0.75,
                  ),
                ),
                child: selected
                    ? Icon(CupertinoIcons.check_mark, size: 12, color: checkColor)
                    : null,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildUiStyleMode() {
    return ListTile(
      title: Text('uiStyleMode'.tr),
      trailing: EHCodexStyleDropdown<UiStyleMode>(
        value: styleSetting.uiStyleMode,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (UiStyleMode? newValue) {
          if (newValue != null) {
            styleSetting.saveUiStyleMode(newValue);
          }
        },
        items: StyleSetting.availableUiStyleModes
            .map(
              (UiStyleMode mode) => DropdownMenuItem<UiStyleMode>(
                value: mode,
                child: Text(_uiStyleModeLabel(mode)),
              ),
            )
            .toList(),
      ),
    );
  }

  String _uiStyleModeLabel(UiStyleMode mode) {
    switch (mode) {
      case UiStyleMode.defaultFlutter:
        return 'uiStyleDefaultFlutter'.tr;
      case UiStyleMode.appleFlutter:
        return 'uiStyleAppleFlutter'.tr;
      case UiStyleMode.appleSwiftUI:
        return 'uiStyleAppleSwiftUI'.tr;
    }
  }

  Widget _buildListMode() {
    return ListTile(
      title: Text('listStyle'.tr),
      trailing: EHCodexStyleDropdown<ListMode>(
        value: styleSetting.listMode.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (ListMode? newValue) => styleSetting.saveListMode(newValue!),
        items: [
          DropdownMenuItem(child: Text('flat'.tr), value: ListMode.flat),
          DropdownMenuItem(
              child: Text('flatWithoutTags'.tr),
              value: ListMode.flatWithoutTags),
          DropdownMenuItem(
              child: Text('listWithTags'.tr), value: ListMode.listWithTags),
          DropdownMenuItem(
              child: Text('listWithoutTags'.tr),
              value: ListMode.listWithoutTags),
          DropdownMenuItem(
              child: Text('waterfallFlowSmall'.tr),
              value: ListMode.waterfallFlowSmall),
          DropdownMenuItem(
              child: Text('waterfallFlowMedium'.tr),
              value: ListMode.waterfallFlowMedium),
          DropdownMenuItem(
              child: Text('waterfallFlowBig'.tr),
              value: ListMode.waterfallFlowBig),
        ],
      ),
    );
  }

  Widget _buildCrossAxisCountInWaterFallFlow() {
    return ListTile(
      title: Text('crossAxisCountInWaterFallFlow'.tr),
      trailing: EHCodexStyleDropdown<int?>(
        value: styleSetting.crossAxisCountInWaterFallFlow.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: styleSetting.saveCrossAxisCountInWaterFallFlow,
        items: [
          DropdownMenuItem(child: Text('auto'.tr), value: null),
          DropdownMenuItem(child: Text('2'.tr), value: 2),
          DropdownMenuItem(child: Text('3'.tr), value: 3),
          DropdownMenuItem(child: Text('4'.tr), value: 4),
          DropdownMenuItem(child: Text('5'.tr), value: 5),
          DropdownMenuItem(child: Text('6'.tr), value: 6),
        ],
      ),
    );
  }

  Widget _buildCrossAxisCountInGridDownloadPageForGroup() {
    return ListTile(
      title: Text('crossAxisCountInGridDownloadPageForGroup'.tr),
      trailing: EHCodexStyleDropdown<int?>(
        value: styleSetting.crossAxisCountInGridDownloadPageForGroup.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: styleSetting.saveCrossAxisCountInGridDownloadPageForGroup,
        items: [
          DropdownMenuItem(child: Text('auto'.tr), value: null),
          DropdownMenuItem(child: Text('2'.tr), value: 2),
          DropdownMenuItem(child: Text('3'.tr), value: 3),
          DropdownMenuItem(child: Text('4'.tr), value: 4),
          DropdownMenuItem(child: Text('5'.tr), value: 5),
          DropdownMenuItem(child: Text('6'.tr), value: 6),
        ],
      ),
    );
  }

  Widget _buildCrossAxisCountInGridDownloadPageForGallery() {
    return ListTile(
      title: Text('crossAxisCountInGridDownloadPageForGallery'.tr),
      trailing: EHCodexStyleDropdown<int?>(
        value: styleSetting.crossAxisCountInGridDownloadPageForGallery.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: styleSetting.saveCrossAxisCountInGridDownloadPageForGallery,
        items: [
          DropdownMenuItem(child: Text('auto'.tr), value: null),
          DropdownMenuItem(child: Text('2'.tr), value: 2),
          DropdownMenuItem(child: Text('3'.tr), value: 3),
          DropdownMenuItem(child: Text('4'.tr), value: 4),
          DropdownMenuItem(child: Text('5'.tr), value: 5),
          DropdownMenuItem(child: Text('6'.tr), value: 6),
        ],
      ),
    );
  }

  Widget _buildCrossAxisCountInDetailPage() {
    return ListTile(
      title: Text('crossAxisCountInDetailPage'.tr),
      trailing: EHCodexStyleDropdown<int?>(
        value: styleSetting.crossAxisCountInDetailPage.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: styleSetting.saveCrossAxisCountInDetailPage,
        items: [
          DropdownMenuItem(child: Text('auto'.tr), value: null),
          DropdownMenuItem(child: Text('2'.tr), value: 2),
          DropdownMenuItem(child: Text('3'.tr), value: 3),
          DropdownMenuItem(child: Text('4'.tr), value: 4),
          DropdownMenuItem(child: Text('5'.tr), value: 5),
          DropdownMenuItem(child: Text('6'.tr), value: 6),
        ],
      ),
    );
  }

  Widget _buildPageListMode() {
    return ListTile(
      title: Text('pageListStyle'.tr),
      trailing: Icon(AppIcons.chevronRight),
      onTap: () => toRoute(Routes.pageListStyle),
    );
  }

  Widget _buildMoveCover2RightSide() {
    return EHAppleSwitchListTile(
      title: Text('moveCover2RightSide'.tr),
      subtitle: Text('needRestart'.tr),
      value: styleSetting.moveCover2RightSide.value,
      onChanged: styleSetting.saveMoveCover2RightSide,
    );
  }

  Widget _buildLayout(BuildContext context) {
    return Column(
      children: [
        EHAppleSwitchListTile(
          title: Text('layoutFollowOrientation'.tr),
          subtitle: Text('layoutFollowOrientationHint'.tr),
          value: styleSetting.layoutFollowOrientation.value,
          onChanged: switchLayoutFollowOrientation,
        ),
        if (styleSetting.layoutFollowOrientation.isFalse)
          ListTile(
            title: Text('layoutMode'.tr),
            subtitle: Text(JHLayout.allLayouts
                .firstWhere((e) => e.mode == styleSetting.layout.value)
                .desc),
            trailing: _buildLayoutSelector(
              context,
              value: styleSetting.actualLayout,
              isSupported: (layout) => layout.isSupported(),
              onChanged: switchLayoutMode,
            ),
          ),
        if (styleSetting.layoutFollowOrientation.isTrue)
          ListTile(
            title: Text('portraitLayout'.tr),
            subtitle: Text(JHLayout.allLayouts
                .firstWhere((e) => e.mode == styleSetting.portraitLayout.value)
                .desc),
            trailing: _buildLayoutSelector(
              context,
              value: styleSetting.portraitLayout.value,
              isSupported: (layout) =>
                  layout.isSupportedIn(Orientation.portrait),
              onChanged: switchPortraitLayoutMode,
            ),
          ).fadeIn(),
        if (styleSetting.layoutFollowOrientation.isTrue)
          ListTile(
            title: Text('landscapeLayout'.tr),
            subtitle: Text(JHLayout.allLayouts
                .firstWhere((e) => e.mode == styleSetting.landscapeLayout.value)
                .desc),
            trailing: _buildLayoutSelector(
              context,
              value: styleSetting.landscapeLayout.value,
              isSupported: (layout) =>
                  layout.isSupportedIn(Orientation.landscape),
              onChanged: switchLandscapeLayoutMode,
            ),
          ).fadeIn(),
      ],
    );
  }

  Widget _buildLayoutSelector(
    BuildContext context, {
    required LayoutMode value,
    required bool Function(JHLayout layout) isSupported,
    required ValueChanged<LayoutMode> onChanged,
  }) {
    return EHCodexStyleDropdown<LayoutMode>(
      value: value,
      elevation: 4,
      alignment: AlignmentDirectional.centerEnd,
      onChanged: (LayoutMode? newValue) => onChanged(newValue!),
      items: JHLayout.allLayouts
          .map((e) => DropdownMenuItem(
                enabled: isSupported(e),
                child: Text(e.name,
                    style: isSupported(e)
                        ? null
                        : TextStyle(
                            color: UIConfig
                                .settingPageLayoutSelectorUnSupportColor(
                                    context))),
                value: e.mode,
              ))
          .toList(),
    );
  }
}

import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';

/// Opens an in-place Apple frosted-glass quick settings sheet for the reader
/// so users can adjust direction, smart auto-spread, background, auto-turn
/// interval, floating balls, and color enhancement without leaving the page.
Future<void> showReaderQuickSettingsSheet(
  BuildContext context,
  ReadPageLogic logic,
) {
  final bool useDialog = MediaQuery.sizeOf(context).width >= 600;
  if (useDialog) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.25),
      builder: (BuildContext dialogContext) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380, maxHeight: 620),
          child: _GlassSheetSurface(
            borderRadius: 20,
            child: _ReaderQuickSettingsBody(
              logic: logic,
              onOpenFullSettings: () {
                Navigator.of(dialogContext).pop();
                logic.openFullReadSetting(context);
              },
              onClose: () => Navigator.of(dialogContext).pop(),
            ),
          ),
        ),
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
          ),
          child: _GlassSheetSurface(
            borderRadius: 24,
            child: _ReaderQuickSettingsBody(
              logic: logic,
              onOpenFullSettings: () {
                Navigator.of(sheetContext).pop();
                logic.openFullReadSetting(context);
              },
              onClose: () => Navigator.of(sheetContext).pop(),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GlassSheetSurface extends StatelessWidget {
  const _GlassSheetSurface({
    required this.borderRadius,
    required this.child,
  });

  final double borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Radius radius = Radius.circular(borderRadius);
    return ClipRRect(
      borderRadius: BorderRadius.all(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Material(
          color: isDark ? const Color(0xE01C1C1E) : const Color(0xEBF5F5F7),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(radius),
            side: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.16)
                  : Colors.white.withValues(alpha: 0.85),
              width: 0.7,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _ReaderQuickSettingsBody extends StatelessWidget {
  const _ReaderQuickSettingsBody({
    required this.logic,
    required this.onOpenFullSettings,
    required this.onClose,
  });

  final ReadPageLogic logic;
  final VoidCallback onOpenFullSettings;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(
            children: <Widget>[
              Text(
                'readerQuickSettings'.tr,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              IconButton(
                iconSize: 18,
                icon: const Icon(CupertinoIcons.xmark_circle_fill),
                color: scheme.onSurfaceVariant,
                onPressed: onClose,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: Obx(
            () => ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              children: <Widget>[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('readDirection'.tr),
                  trailing: EHCodexStyleDropdown<ReadDirection>(
                    value: ReadSetting.normalizeReadDirection(
                      logic.effectiveReadDirection,
                    ),
                    onChanged: (ReadDirection? next) {
                      if (next != null) {
                        logic.saveReadDirection(next);
                      }
                    },
                    items: ReadSetting.selectableReadDirections
                        .map(
                          (ReadDirection d) => DropdownMenuItem<ReadDirection>(
                            value: d,
                            child: Text(d.name.tr),
                          ),
                        )
                        .toList(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'readerBackground'.tr,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const Spacer(),
                      for (final ReaderBackground bg
                          in ReaderBackground.values) ...<Widget>[
                        const SizedBox(width: 10),
                        GestureDetector(
                          onTap: () => readSetting.saveReaderBackground(bg),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: bg.color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: readSetting.readerBackground.value == bg
                                    ? scheme.primary
                                    : scheme.outline,
                                width: readSetting.readerBackground.value == bg
                                    ? 2.5
                                    : 1,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'autoModeInterval'.tr,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const Spacer(),
                      Text(
                        '${readSetting.autoModeInterval.value.toStringAsFixed(1)}s',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                EHAppleSlider(
                  min: 1.0,
                  max: 10.0,
                  divisions: 18,
                  value: readSetting.autoModeInterval.value.clamp(1.0, 10.0),
                  onChanged: (double value) {
                    readSetting.saveAutoModeInterval(value);
                  },
                ),
                EHAppleSwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('showThumbnails'.tr),
                  value: readSetting.showThumbnails.value,
                  onChanged: readSetting.saveShowThumbnails,
                ),
                EHAppleSwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('showStatusInfo'.tr),
                  value: readSetting.showStatusInfo.value,
                  onChanged: readSetting.saveShowStatusInfo,
                ),
                if (!isLiteEdition) ...<Widget>[
                  const Divider(height: 16),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      'readerColorEnhancement'.tr,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  EHAppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('adaptive3DLut'.tr),
                    value: readSetting.enableAdaptive3DLUT.value,
                    onChanged: readSetting.saveEnableAdaptive3DLUT,
                  ),
                  EHAppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('hdrtvnetEnhance'.tr),
                    value: readSetting.enableHDRTVNet.value,
                    onChanged: readSetting.saveEnableHDRTVNet,
                  ),
                  EHAppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('superResolutionFloatingBall'.tr),
                    value: readSetting.enableSuperResolutionFloatingBall.value,
                    onChanged:
                        readSetting.saveEnableSuperResolutionFloatingBall,
                  ),
                ],
                if (!GetPlatform.isDesktop) ...<Widget>[
                  EHAppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('imageTranslationFloatingBallShow'.tr),
                    value: readSetting.enableTranslationFloatingBall.value,
                    onChanged: readSetting.saveEnableTranslationFloatingBall,
                  ),
                  EHAppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('bookmarkNavigation'.tr),
                    value: readSetting.enableBookmarkFloatingBall.value,
                    onChanged: readSetting.saveEnableBookmarkFloatingBall,
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: onOpenFullSettings,
              icon: const Icon(CupertinoIcons.gear, size: 16),
              label: Text('allReadSettings'.tr),
            ),
          ),
        ),
      ],
    );
  }
}

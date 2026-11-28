import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_glass_dialog.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

class EHDialog extends StatefulWidget {
  final String title;
  final String? content;
  final bool showCancelButton;

  const EHDialog({
    Key? key,
    required this.title,
    this.content,
    this.showCancelButton = true,
  }) : super(key: key);

  @override
  State<EHDialog> createState() => _EHDialogState();
}

class _EHDialogState extends State<EHDialog> {
  bool _nativeAlertRequested = false;

  @override
  void initState() {
    super.initState();
    if (AppleNativeShellService.useNativeControls) {
      _nativeAlertRequested = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final bool? result = await AppleNativeShellService.instance.showAlert(
          title: widget.title,
          message: widget.content,
          cancelTitle: widget.showCancelButton ? 'cancel'.tr : null,
          confirmTitle: 'OK'.tr,
        );
        if (mounted) {
          Navigator.of(context).pop(result);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_nativeAlertRequested) {
      return const SizedBox.shrink();
    }
    if (ThemeConfig.isApple) {
      return EHGlassDialog(
        settings: UIConfig.glassDialogSettings(context),
        title: widget.title,
        message: widget.content,
        actions: [
          if (widget.showCancelButton)
            GlassDialogAction(label: 'cancel'.tr, onPressed: backRoute),
          GlassDialogAction(
            label: 'OK'.tr,
            onPressed: () => backRoute(result: true),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(widget.title),
      content: widget.content == null ? null : Text(widget.content!),
      actions: [
        if (widget.showCancelButton)
          EHAppleTextButton(onPressed: backRoute, child: Text('cancel'.tr)),
        EHAppleTextButton(
          child: Text('OK'.tr),
          onPressed: () => backRoute(result: true),
        ),
      ],
      actionsPadding: const EdgeInsets.only(left: 24, right: 24, bottom: 12),
    );
  }
}

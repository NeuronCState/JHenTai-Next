import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/widget/eh_apple_toast_snack.dart';

FToast _fToast = FToast();

void initToast(BuildContext context) {
  _fToast.init(context);
}

void toast(String msg, {bool isCenter = true, bool isShort = true}) {
  if (nativeBridgeService.isNativeMode || Get.context == null) {
    nativeBridgeService.emitToast(msg, isCenter: isCenter, isShort: isShort);
    return;
  }
  if (_fToast.context == null) {
    return;
  }

  final bool appleStyle = ThemeConfig.isApple;
  Widget toastWidget = appleStyle
      ? buildAppleGlassToast(
          Get.context!,
          msg,
          onTap: () => _fToast.removeCustomToast(),
        )
      : Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(25.0),
            color: UIConfig.toastBackGroundColor(Get.context!),
          ),
          child: Text(
            msg,
            style: TextStyle(color: UIConfig.toastTextColor(Get.context!)),
          ),
        );

  _fToast.removeCustomToast();
  _fToast.showToast(
    child: toastWidget,
    toastDuration: Duration(seconds: isShort ? 1 : 2),
    positionedToastBuilder: (context, child) {
      if (appleStyle) {
        return Positioned(
          top: MediaQuery.paddingOf(context).top + 10,
          left: 16,
          right: 16,
          child: Center(child: child),
        );
      }
      if (isCenter) {
        return Positioned(
          top: 50,
          bottom: 50,
          left: 24,
          right: 24,
          child: child,
        );
      }
      return Positioned(
        bottom: 150.0,
        left: 24.0,
        right: 24.0,
        child: child,
      );
    },
  );
}

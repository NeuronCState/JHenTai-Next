import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/mixin/window_widget_mixin.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:local_auth_windows/local_auth_windows.dart';
import 'package:pinput/pinput.dart';
import 'package:window_manager/window_manager.dart';

import '../config/ui_config.dart';

class LockPage extends StatefulWidget {
  final bool verifyOnly;

  const LockPage({Key? key, this.verifyOnly = false}) : super(key: key);

  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> with WindowListener, WindowWidgetMixin {
  String hintText = 'localizedReason'.tr;
  bool _isAuthenticating = false;

  TextEditingController controller = TextEditingController();

  @override
  void initState() {
    if (securitySetting.enableBiometricAuth.isTrue) {
      SchedulerBinding.instance.addPostFrameCallback((_) => biometricAuth());
    }
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return buildWindow(
      child: PopScope(
        canPop: widget.verifyOnly,
        child: Material(
          child: ColoredBox(
            color: UIConfig.backGroundColor(context),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (securitySetting.enablePasswordAuth.isTrue)
                  Pinput(
                    length: 4,
                    controller: controller,
                    pinAnimationType: PinAnimationType.fade,
                    obscureText: true,
                    preFilledWidget: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Container(
                          width: UIConfig.lockPagePinCodeRegionWidth,
                          height: UIConfig.lockPageCursorHeight,
                          color: UIConfig.lockPageFilledDashColor(context),
                        )
                      ],
                    ),
                    cursor: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Container(
                          width: UIConfig.lockPagePinCodeRegionWidth,
                          height: UIConfig.lockPageCursorHeight,
                          color: UIConfig.lockPageUnfilledDashColor(context),
                        )
                      ],
                    ),
                    defaultPinTheme: const PinTheme(
                      width: UIConfig.lockPagePinCodeRegionWidth,
                      height: UIConfig.lockPagePinCodeRegionWidth,
                      textStyle: TextStyle(fontSize: 24),
                    ),
                    onCompleted: (String value) {
                      if (keyToMd5(value) != securitySetting.encryptedPassword.value) {
                        setState(() {
                          controller.clear();
                          hintText = 'passwordErrorHint'.tr;
                        });
                        return;
                      }

                      unlock();
                    },
                    closeKeyboardWhenCompleted: false,
                  ),
                Container(
                  padding: const EdgeInsets.only(top: 32),
                  alignment: Alignment.center,
                  child: Text(hintText),
                ),
                if (securitySetting.enableBiometricAuth.isTrue)
                  EHAppleIconButton(
                    onPressed: biometricAuth,
                    size: 56,
                    iconSize: 32,
                    icon: const Icon(Icons.fingerprint),
                  ).marginOnly(top: 24),
                if (widget.verifyOnly)
                  TextButton(
                    onPressed: () => Get.back(result: false),
                    child: Text('cancel'.tr),
                  ).marginOnly(top: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> biometricAuth() async {
    if (_isAuthenticating) {
      return;
    }
    _isAuthenticating = true;
    try {
      bool success = await LocalAuthentication().authenticate(
        /**
         * @see [local_auth_windows example](https://github.com/flutter/packages/blob/main/packages/local_auth/local_auth_windows/example/lib/main.dart)
         */
        localizedReason: 'localizedReason'.tr,
        authMessages: [
          AndroidAuthMessages(
            signInTitle: 'localizedReason'.tr,
            biometricHint: '',
            cancelButton: 'cancel'.tr,
          ),
          IOSAuthMessages(
            localizedFallbackTitle: 'localizedReason'.tr,
            cancelButton: 'cancel'.tr,
          ),
          const WindowsAuthMessages(),
        ],
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false,
        ),
      );

      if (!success || !mounted) {
        return;
      }

      unlock();
    } on PlatformException catch (e) {
      log.warning('Biometric auth failed: ${e.code} ${e.message}');
      if (mounted) {
        setState(() {
          hintText = (e.message?.trim().isNotEmpty == true)
              ? e.message!.trim()
              : 'localizedReason'.tr;
        });
      }
    } catch (e) {
      log.warning('Biometric auth failed: $e');
    } finally {
      _isAuthenticating = false;
    }
  }

  void unlock() {
    if (widget.verifyOnly) {
      Get.back(result: true);
      return;
    }

    /// on launch
    if (isEmptyOrNull(Get.routing.previous)) {
      offRoute(Routes.home);
    }

    /// on resume
    else {
      backRoute();
    }
  }
}

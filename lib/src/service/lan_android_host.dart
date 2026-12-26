import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../utils/toast_util.dart';
import 'log.dart';

/// Android keeps LAN hosting alive with a `connectedDevice` foreground service
/// and a Wi-Fi multicast lock. Every call is a no-op on other platforms; iOS
/// has no background hosting.
class LanAndroidHost {
  static const MethodChannel channel = MethodChannel(
    'top.jtmonster.jhentai/lan_host',
  );

  final bool Function() _isAndroid;

  /// Invoked by the notification's stop action.
  Future<void> Function()? onStopRequested;

  bool _handlerInstalled = false;
  bool _toldAboutNotifications = false;

  LanAndroidHost({bool Function()? isAndroid})
    : _isAndroid = isAndroid ?? (() => Platform.isAndroid);

  /// Safe to repeat. Android refuses a start from the background; the next
  /// call after the app resumes succeeds.
  Future<void> start() async {
    if (!_isAndroid()) {
      return;
    }
    try {
      _installHandler();
      await channel.invokeMethod<bool>('start', <String, String>{
        'title': 'lanHostNotificationTitle'.tr,
        'text': 'lanHostNotificationText'.tr,
        'stop': 'lanHostNotificationStop'.tr,
      });
    } on Object catch (error) {
      _warn('LAN foreground service start failed: $error');
    }
  }

  Future<void> stop() async {
    if (!_isAndroid()) {
      return;
    }
    try {
      await channel.invokeMethod<void>('stop');
    } on Object catch (error) {
      _warn('LAN foreground service stop failed: $error');
    }
  }

  void _installHandler() {
    if (_handlerInstalled) {
      return;
    }
    channel.setMethodCallHandler(handleCall);
    _handlerInstalled = true;
  }

  Future<void> handleCall(MethodCall call) async {
    switch (call.method) {
      case 'stopRequested':
        await onStopRequested?.call();
      case 'notificationPermissionDenied':
        if (!_toldAboutNotifications) {
          _toldAboutNotifications = true;
          toast('lanHostNotificationsDenied'.tr);
        }
    }
  }

  void _warn(String message) {
    unawaited(log.warning(message).catchError((Object _) {}));
  }
}

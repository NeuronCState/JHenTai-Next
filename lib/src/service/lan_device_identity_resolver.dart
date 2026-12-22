import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';

/// Device model display name and hardware-bound identifier resolved from the
/// host OS for LAN discovery and persistent trust matching.
class LanDeviceIdentityInfo {
  final String? deviceModelName;
  final String? hardwareIdentifier;

  const LanDeviceIdentityInfo({
    this.deviceModelName,
    this.hardwareIdentifier,
  });
}

/// Returns `true` when [name] is blank or a generic placeholder hostname such
/// as `localhost` that should be replaced with the real device model name.
bool isGenericLanHostname(String? name) {
  if (name == null) {
    return true;
  }
  final String normalized = name.trim().toLowerCase();
  if (normalized.isEmpty) {
    return true;
  }
  return normalized == 'localhost' ||
      normalized == 'localhost.localdomain' ||
      normalized == 'unknown';
}

/// Derives a deterministic, device-bound LAN ID (`jht_<32 base64url chars>`)
/// from a platform-specific hardware/vendor identifier. Returns `null` when
/// [hardwareIdentifier] is missing or empty.
String? deriveDeviceBoundLanId({
  required String platform,
  required String? hardwareIdentifier,
}) {
  final String trimmed = hardwareIdentifier?.trim() ?? '';
  if (trimmed.isEmpty) {
    return null;
  }
  final Digest digest = sha256.convert(
    utf8.encode('jhentai.lan.device.v1:$platform:$trimmed'),
  );
  final String encoded = base64UrlEncode(digest.bytes).replaceAll('=', '');
  return 'jht_${encoded.substring(0, 32)}';
}

/// Maps Apple `utsname.machine` identifiers to readable marketing names,
/// falling back to the raw machine string when an identifier is newer than the
/// built-in table.
String friendlyAppleDeviceModel(String? machine, {String? fallback}) {
  final String raw = machine?.trim() ?? '';
  if (raw.isEmpty) {
    return fallback?.trim() ?? '';
  }
  final String? known = _appleDeviceModels[raw];
  if (known != null) {
    return known;
  }
  final String fb = fallback?.trim() ?? '';
  if (fb.isNotEmpty && !isGenericLanHostname(fb) && fb != raw) {
    return fb;
  }
  if (raw.startsWith('MacBookPro')) {
    return 'MacBook Pro';
  }
  if (raw.startsWith('MacBookAir')) {
    return 'MacBook Air';
  }
  if (raw.startsWith('MacBook')) {
    return 'MacBook';
  }
  if (raw.startsWith('Macmini')) {
    return 'Mac mini';
  }
  if (raw.startsWith('MacStudio')) {
    return 'Mac Studio';
  }
  if (raw.startsWith('MacPro')) {
    return 'Mac Pro';
  }
  if (raw.startsWith('iMac')) {
    return 'iMac';
  }
  if (raw == 'x86_64' || raw == 'arm64') {
    if (fb.isNotEmpty && !isGenericLanHostname(fb)) {
      return fb;
    }
    return 'Apple Simulator';
  }
  return raw;
}

const Map<String, String> _appleDeviceModels = <String, String>{
  // Macs (Apple Silicon)
  'Mac14,2': 'MacBook Air',
  'Mac14,3': 'Mac mini',
  'Mac14,5': 'MacBook Pro',
  'Mac14,6': 'MacBook Pro',
  'Mac14,7': 'MacBook Pro',
  'Mac14,8': 'Mac Pro',
  'Mac14,9': 'MacBook Pro',
  'Mac14,10': 'MacBook Pro',
  'Mac14,12': 'Mac mini',
  'Mac14,13': 'Mac Studio',
  'Mac14,14': 'Mac Studio',
  'Mac14,15': 'MacBook Air',
  'Mac15,3': 'MacBook Pro',
  'Mac15,4': 'iMac',
  'Mac15,5': 'iMac',
  'Mac15,6': 'MacBook Pro',
  'Mac15,7': 'MacBook Pro',
  'Mac15,8': 'MacBook Pro',
  'Mac15,9': 'MacBook Pro',
  'Mac15,10': 'MacBook Pro',
  'Mac15,11': 'MacBook Pro',
  'Mac15,12': 'MacBook Air',
  'Mac15,13': 'MacBook Air',
  'Mac15,14': 'Mac Studio',
  'Mac16,1': 'MacBook Pro',
  'Mac16,2': 'iMac',
  'Mac16,3': 'iMac',
  'Mac16,5': 'MacBook Pro',
  'Mac16,6': 'MacBook Pro',
  'Mac16,7': 'MacBook Pro',
  'Mac16,8': 'MacBook Pro',
  'Mac16,9': 'Mac Studio',
  'Mac16,10': 'Mac mini',
  'Mac16,11': 'Mac mini',
  'Mac16,12': 'MacBook Air',
  'Mac16,13': 'MacBook Air',
  // iPhones (12 through 18 / Air)
  'iPhone13,1': 'iPhone 12 mini',
  'iPhone13,2': 'iPhone 12',
  'iPhone13,3': 'iPhone 12 Pro',
  'iPhone13,4': 'iPhone 12 Pro Max',
  'iPhone14,2': 'iPhone 13 Pro',
  'iPhone14,3': 'iPhone 13 Pro Max',
  'iPhone14,4': 'iPhone 13 mini',
  'iPhone14,5': 'iPhone 13',
  'iPhone14,6': 'iPhone SE (3rd)',
  'iPhone14,7': 'iPhone 14',
  'iPhone14,8': 'iPhone 14 Plus',
  'iPhone15,2': 'iPhone 14 Pro',
  'iPhone15,3': 'iPhone 14 Pro Max',
  'iPhone15,4': 'iPhone 15',
  'iPhone15,5': 'iPhone 15 Plus',
  'iPhone16,1': 'iPhone 15 Pro',
  'iPhone16,2': 'iPhone 15 Pro Max',
  'iPhone17,1': 'iPhone 16 Pro',
  'iPhone17,2': 'iPhone 16 Pro Max',
  'iPhone17,3': 'iPhone 16',
  'iPhone17,4': 'iPhone 16 Plus',
  'iPhone17,5': 'iPhone 16e',
  'iPhone18,1': 'iPhone 17 Pro',
  'iPhone18,2': 'iPhone 17 Pro Max',
  'iPhone18,3': 'iPhone 17',
  'iPhone18,4': 'iPhone Air',
  // iPads (recent Air / Pro / mini)
  'iPad13,16': 'iPad Air (5th)',
  'iPad13,17': 'iPad Air (5th)',
  'iPad13,18': 'iPad (10th)',
  'iPad13,19': 'iPad (10th)',
  'iPad14,1': 'iPad mini (6th)',
  'iPad14,2': 'iPad mini (6th)',
  'iPad14,3': 'iPad Pro 11 (4th)',
  'iPad14,4': 'iPad Pro 11 (4th)',
  'iPad14,5': 'iPad Pro 12.9 (6th)',
  'iPad14,6': 'iPad Pro 12.9 (6th)',
  'iPad14,8': 'iPad Air 11 (M2)',
  'iPad14,9': 'iPad Air 11 (M2)',
  'iPad14,10': 'iPad Air 13 (M2)',
  'iPad14,11': 'iPad Air 13 (M2)',
  'iPad16,1': 'iPad mini (7th)',
  'iPad16,2': 'iPad mini (7th)',
  'iPad16,3': 'iPad Pro 11 (M4)',
  'iPad16,4': 'iPad Pro 11 (M4)',
  'iPad16,5': 'iPad Pro 13 (M4)',
  'iPad16,6': 'iPad Pro 13 (M4)',
};

/// Resolves the local device's friendly hardware model name and a persistent
/// hardware/vendor identifier. Safe to call in headless tests (returns empty
/// fields when platform channels are unavailable).
Future<LanDeviceIdentityInfo> resolveLanDeviceIdentity() async {
  try {
    final DeviceInfoPlugin plugin = DeviceInfoPlugin();
    if (Platform.isIOS) {
      final IosDeviceInfo info = await plugin.iosInfo;
      final String model = friendlyAppleDeviceModel(
        info.utsname.machine,
        fallback: info.model,
      );
      return LanDeviceIdentityInfo(
        deviceModelName: isGenericLanHostname(model) ? null : model,
        hardwareIdentifier: info.identifierForVendor,
      );
    }
    if (Platform.isMacOS) {
      final MacOsDeviceInfo info = await plugin.macOsInfo;
      final String model = friendlyAppleDeviceModel(info.model);
      return LanDeviceIdentityInfo(
        deviceModelName: isGenericLanHostname(model) ? null : model,
        hardwareIdentifier: info.systemGUID,
      );
    }
    if (Platform.isAndroid) {
      final AndroidDeviceInfo info = await plugin.androidInfo;
      final String brand = info.brand.trim();
      final String rawModel = info.model.trim();
      final String model =
          brand.isNotEmpty &&
                  rawModel.isNotEmpty &&
                  !rawModel.toLowerCase().startsWith(brand.toLowerCase())
              ? '$brand $rawModel'
              : (rawModel.isNotEmpty ? rawModel : brand);
      return LanDeviceIdentityInfo(
        deviceModelName: isGenericLanHostname(model) ? null : model,
        hardwareIdentifier: '${info.id}:${info.board}:${info.model}',
      );
    }
    if (Platform.isWindows) {
      final WindowsDeviceInfo info = await plugin.windowsInfo;
      final String candidate =
          info.productName.trim().isNotEmpty
              ? info.productName.trim()
              : info.computerName.trim();
      return LanDeviceIdentityInfo(
        deviceModelName: isGenericLanHostname(candidate) ? null : candidate,
        hardwareIdentifier: info.deviceId,
      );
    }
    if (Platform.isLinux) {
      final LinuxDeviceInfo info = await plugin.linuxInfo;
      final String candidate =
          (info.prettyName.trim().isNotEmpty ? info.prettyName : info.name)
              .trim();
      return LanDeviceIdentityInfo(
        deviceModelName: isGenericLanHostname(candidate) ? null : candidate,
        hardwareIdentifier: info.machineId,
      );
    }
  } on Object {
    // Headless unit tests or restricted sandboxes fall back gracefully.
  }
  return const LanDeviceIdentityInfo();
}

import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:get/get.dart';
import 'package:path/path.dart';
import 'package:permission_handler/permission_handler.dart';

import '../service/log.dart';

Future<void> requestStoragePermission() async {
  if (!GetPlatform.isMacOS && !GetPlatform.isLinux) {
    try {
      await Permission.manageExternalStorage.request().isGranted;
      log.info(await Permission.manageExternalStorage.status);
    } on Exception catch (e) {
      log.error('Request manageExternalStorage permission failed!', e);
    }

    try {
      await Permission.storage.request().isGranted;
      log.info(await Permission.storage.status);
    } on Exception catch (e) {
      log.error('Request storage permission failed!', e);
    }
  }
}

Future<PermissionStatus> requestAlbumPermission() async {
  if (Platform.isAndroid) {
    final deviceInfo = await DeviceInfoPlugin().androidInfo;
    // MediaStore can create images without storage access on Android 10+.
    return deviceInfo.version.sdkInt < 29 ? Permission.storage.request() : PermissionStatus.granted;
  }
  if (Platform.isIOS) {
    // Saving to a named album requires looking up and editing the collection.
    return Permission.photos.request();
  }
  return PermissionStatus.denied;
}

bool checkPermissionForPath(String path) {
  try {
    File file = File(join(path, 'JHenTaiTest'));
    file.createSync(recursive: true);
    file.deleteSync();
  } on FileSystemException catch (e) {
    log.error('${'invalidPath'.tr}:$path', e);
    log.uploadError(e, extraInfos: {'path': path});
    return false;
  }

  return true;
}

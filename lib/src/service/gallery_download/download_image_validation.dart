import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart' as path;

Future<bool> hasDownloadedImageBytes(File file, {Headers? headers}) async {
  final contentTypes = headers?[Headers.contentTypeHeader] ?? const <String>[];
  if (contentTypes.any((value) {
    final type = value.split(';').first.trim().toLowerCase();
    return type.startsWith('text/') ||
        type == 'application/json' ||
        type == 'application/xhtml+xml' ||
        type == 'application/xml';
  })) {
    return false;
  }
  try {
    return await file.length() > 0;
  } on FileSystemException {
    return false;
  }
}

Future<bool> canDecodeDownloadedImage(File file) async {
  if (!await hasDownloadedImageBytes(file)) {
    return false;
  }
  try {
    final codec = await ui.instantiateImageCodec(
      await file.readAsBytes(),
      targetWidth: 64,
      allowUpscaling: false,
    );
    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      return true;
    } finally {
      codec.dispose();
    }
  } on Exception {
    return false;
  }
}

/// Stage an old gallery page beside the destination and validate the actual
/// bytes being reused before publishing them.
Future<bool> copyVerifiedDownloadedImage(File source, String destination) async {
  Directory? staging;
  try {
    staging = await File(destination).parent.createTemp('.upgrade-');
    final staged = await source.copy(path.join(staging.path, 'page'));
    if (!await canDecodeDownloadedImage(staged)) {
      return false;
    }
    await FileUtil.moveFileAtomic(staged.path, destination);
    return true;
  } on FileSystemException {
    return false;
  } finally {
    try {
      await staging?.delete(recursive: true);
    } on FileSystemException {
      // Cleanup failure does not invalidate a successfully published page.
    }
  }
}

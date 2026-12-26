import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import 'download_engine.dart';
import 'download_job.dart';

Future<String> fileSha256(String path) => Isolate.run(() => _hash(path));

Future<String> _hash(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();

/// Size and modification time; changes when the file is replaced or edited.
Future<String?> fileStamp(File file) async {
  final FileStat stat = await file.stat();
  return stat.type == FileSystemEntityType.file
      ? '${stat.size}:${stat.modified.millisecondsSinceEpoch}'
      : null;
}

/// Whether [file] already satisfies the request's size and SHA-256. Without a
/// SHA-256 there is no way to tell, so the answer is no.
Future<bool> isVerifiedFile(DownloadRequest request, File file) async {
  final String? expected = request.sha256;
  if (expected == null || !await file.exists()) {
    return false;
  }
  if (request.expectedSize != null &&
      await file.length() != request.expectedSize) {
    return false;
  }
  return await fileSha256(file.path) == expected.toLowerCase();
}

/// Verifies [partial] and renames it over the target. A failed check deletes
/// [partial] and leaves the existing target untouched.
Future<void> publishDownload(
  DownloadRequest request,
  File partial,
  AbortSignal abort, {
  int? resolvedSize,
}) async {
  final int? size = request.expectedSize ?? resolvedSize;
  final int length = await partial.length();
  if (size != null && length != size) {
    await partial.delete();
    throw DownloadChecksumException('size mismatch: $length != $size');
  }
  final String? expected = request.sha256;
  if (expected != null) {
    final String actual = await fileSha256(partial.path);
    if (actual != expected.toLowerCase()) {
      await partial.delete();
      throw const DownloadChecksumException('SHA-256 mismatch');
    }
  }
  abort.check();
  await partial.rename(request.targetFile.path);
}

Future<Map<String, dynamic>?> readJsonFile(File file) async {
  try {
    return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

/// Replaces [file] in one rename so a kill cannot leave it half written.
Future<void> writeJsonFile(File file, Map<String, dynamic> value) async {
  final File temporary = File('${file.path}.tmp');
  await temporary.writeAsString(jsonEncode(value), flush: true);
  await temporary.rename(file.path);
}

Future<void> deleteIfExists(File file) async {
  try {
    await file.delete();
  } on PathNotFoundException {
    // Already gone.
  }
}

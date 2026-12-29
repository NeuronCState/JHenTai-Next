import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;

/// Cross-platform native image decoder powered by Flutter's built-in C++ Skia
/// codec (`libjpeg-turbo` / `libpng` / `libwebp` SIMD on macOS, iOS, Android,
/// Windows, and Linux).
///
/// Falls back to pure-Dart `package:image` when running in a headless isolate
/// or unit test where `dart:ui` codecs are unavailable.
Future<image.Image?> decodeImageFast(
  Uint8List bytes, {
  int? maxLongEdge,
}) async {
  try {
    final ({
      int width,
      int height,
      ByteData rgba,
      int originalWidth,
      int originalHeight,
    })?
    decoded = await _decodeRgbaWithSkia(bytes, maxLongEdge: maxLongEdge);
    if (decoded != null) {
      return image.Image.fromBytes(
        width: decoded.width,
        height: decoded.height,
        bytes: decoded.rgba.buffer,
        bytesOffset: decoded.rgba.offsetInBytes,
        numChannels: 4,
        order: image.ChannelOrder.rgba,
      );
    }
  } on Object {
    // Headless isolate or exotic codec; fall back to pure-Dart image package.
  }
  final image.Image? fallback = image.decodeImage(bytes);
  if (fallback == null || maxLongEdge == null || maxLongEdge <= 0) {
    return fallback;
  }
  final int longEdge = math.max(fallback.width, fallback.height);
  if (longEdge <= maxLongEdge) {
    return fallback;
  }
  final double ratio = maxLongEdge / longEdge;
  return image.copyResize(
    fallback,
    width: math.max(1, (fallback.width * ratio).round()),
    height: math.max(1, (fallback.height * ratio).round()),
    interpolation: image.Interpolation.average,
  );
}

/// Decodes [bytes] via native Skia into tightly-packed 8-bit RGB plus an
/// optional alpha plane (`null` when every pixel is opaque). Returns `null`
/// when `dart:ui` codecs are unavailable (e.g. headless background isolate).
Future<
  ({
    Uint8List rgb,
    Uint8List? alpha,
    int width,
    int height,
    int originalWidth,
    int originalHeight,
  })?
>
decodeRgbFast(Uint8List bytes, {int? maxLongEdge}) async {
  final ({
    int width,
    int height,
    ByteData rgba,
    int originalWidth,
    int originalHeight,
  })?
  decoded;
  try {
    decoded = await _decodeRgbaWithSkia(bytes, maxLongEdge: maxLongEdge);
  } on Object {
    return null;
  }
  if (decoded == null) {
    return null;
  }
  final int width = decoded.width;
  final int height = decoded.height;
  final int pixelCount = width * height;
  final Uint8List src = decoded.rgba.buffer.asUint8List(
    decoded.rgba.offsetInBytes,
    decoded.rgba.lengthInBytes,
  );
  if (src.length < pixelCount * 4) {
    return null;
  }
  final Uint8List rgb = Uint8List(pixelCount * 3);
  final Uint8List alpha = Uint8List(pixelCount);
  int opaque = 255;
  for (int i = 0, s = 0, d = 0; i < pixelCount; i++, s += 4, d += 3) {
    rgb[d] = src[s];
    rgb[d + 1] = src[s + 1];
    rgb[d + 2] = src[s + 2];
    final int a = src[s + 3];
    alpha[i] = a;
    opaque &= a;
  }
  return (
    rgb: rgb,
    alpha: opaque == 255 ? null : alpha,
    width: width,
    height: height,
    originalWidth: decoded.originalWidth,
    originalHeight: decoded.originalHeight,
  );
}

Future<
  ({
    int width,
    int height,
    ByteData rgba,
    int originalWidth,
    int originalHeight,
  })?
>
_decodeRgbaWithSkia(Uint8List bytes, {int? maxLongEdge}) async {
  // `dart:ui` codecs (`ImmutableBuffer`, `ImageDescriptor`, `Codec`) rely on
  // Flutter's root UI isolate (`UIDartState` / `tonic::DartWrappable`).
  // Calling `ImmutableBuffer.dispose()` on a background `DartWorker` isolate
  // crashes the process with SIGSEGV (`EXC_BAD_ACCESS` in
  // `tonic::DartWrappable::ClearDartWrapper`). Guard via `RootIsolateToken`.
  if (RootIsolateToken.instance == null) {
    return null;
  }
  int? targetWidth;
  int? targetHeight;
  int originalWidth = 0;
  int originalHeight = 0;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? img;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    originalWidth = descriptor.width;
    originalHeight = descriptor.height;
    if (originalWidth <= 0 || originalHeight <= 0) {
      return null;
    }
    if (maxLongEdge != null && maxLongEdge > 0) {
      final int longEdge = math.max(originalWidth, originalHeight);
      if (longEdge > maxLongEdge) {
        final double ratio = maxLongEdge / longEdge;
        targetWidth = math.max(1, (originalWidth * ratio).round());
        targetHeight = math.max(1, (originalHeight * ratio).round());
      }
    }
    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final ui.FrameInfo frame = await codec.getNextFrame();
    img = frame.image;
    final ByteData? rgba = await img.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (rgba == null) {
      return null;
    }
    return (
      width: img.width,
      height: img.height,
      rgba: rgba,
      originalWidth: originalWidth,
      originalHeight: originalHeight,
    );
  } finally {
    img?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

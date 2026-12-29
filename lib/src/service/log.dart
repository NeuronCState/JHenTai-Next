import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;

import '../exception/upload_exception.dart';
import 'jh_service.dart';
import '../utils/byte_util.dart';

LogService log = LogService();

class LogService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const Duration maxLogRetention = Duration(days: 7);

  String? logDirPath;
  bool _prunedOldLogs = false;

  Logger? _consoleLogger;
  Logger? _verboseFileLogger;
  Logger? _warningFileLogger;
  Logger? _downloadFileLogger;
  Logger? _perfFileLogger;

  LogPrinter devPrinter = PrettyPrinter(
    stackTraceBeginIndex: 0,
    methodCount: 6,
    levelEmojis: {Level.trace: '✔ '},
  );
  LogPrinter prodPrinterWithBox = PrettyPrinter(
    stackTraceBeginIndex: 0,
    methodCount: 6,
    colors: false,
    printTime: true,
    levelEmojis: {Level.trace: '✔ '},
  );
  LogPrinter prodPrinterWithoutBox = _TimestampedSimplePrinter();

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService];

  @override
  Future<void> doInitBean() async {
    await _initLogDir();

    PlatformDispatcher.instance.onError = (error, stack) {
      if (error is NotUploadException) {
        return true;
      }

      log.error('Global Error', error, stack);
      return false;
    };

    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exception is NotUploadException) {
        return;
      }

      log.error('Global Error', details.exception, details.stack);
    };
  }

  @override
  Future<void> doAfterBeanReady() async {}

  /// For actions that print params
  Future<void> trace(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.t(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.t(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  /// For actions that is invisible to user
  Future<void> debug(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.d(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.d(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  /// For actions that is visible to user
  Future<void> info(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.i(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.i(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  Future<void> warning(
    Object msg, [
    Object? error,
    bool withStack = false,
  ]) async {
    await _initLogger();
    _consoleLogger?.w(
      msg,
      error: error,
      stackTrace: withStack ? null : StackTrace.empty,
    );
    _verboseFileLogger?.w(
      msg,
      error: error,
      stackTrace: withStack ? null : StackTrace.empty,
    );
    _warningFileLogger?.w(
      msg,
      error: error,
      stackTrace: withStack ? null : StackTrace.empty,
    );
  }

  Future<void> error(
    Object msg, [
    Object? error,
    StackTrace? stackTrace,
  ]) async {
    await _initLogger();
    _consoleLogger?.e(msg, error: error, stackTrace: stackTrace);
    _verboseFileLogger?.e(msg, error: error, stackTrace: stackTrace);
    _warningFileLogger?.e(msg, error: error, stackTrace: stackTrace);
  }

  Future<void> download(Object msg) async {
    await _initLogger();
    _consoleLogger?.t(msg, stackTrace: StackTrace.empty);
    _downloadFileLogger?.t(msg, stackTrace: StackTrace.empty);
  }

  Future<void> perf(Object msg) async {
    await _initLogger();
    if (kDebugMode) {
      _consoleLogger?.d(msg, stackTrace: StackTrace.empty);
    }
    _perfFileLogger?.i(msg, stackTrace: StackTrace.empty);
  }

  Future<void> uploadError(
    dynamic throwable, {
    dynamic stackTrace,
    Map<String, dynamic>? extraInfos,
  }) async {
    /// sentry is removed
  }

  Future<String> getSize() async {
    return compute((logDirPath) {
      Directory logDirectory = Directory(logDirPath!);
      return logDirectory
          .exists()
          .then<int>((exist) {
            if (!exist) {
              return 0;
            }

            return logDirectory.list().fold<int>(
              0,
              (previousValue, element) =>
                  previousValue += (element as File).lengthSync(),
            );
          })
          .then<String>((totalBytes) => byte2String(totalBytes.toDouble()));
    }, logDirPath);
  }

  Future<void> clear() async {
    await _verboseFileLogger?.close();
    await _warningFileLogger?.close();
    await _downloadFileLogger?.close();
    await _perfFileLogger?.close();

    _verboseFileLogger = null;
    _warningFileLogger = null;
    _downloadFileLogger = null;
    _perfFileLogger = null;

    if (await Directory(logDirPath!).exists()) {
      await Directory(logDirPath!).delete(recursive: true);
    }
  }

  Future<bool> _initLogDir() async {
    if (logDirPath == null) {
      try {
        logDirPath = path.join(pathService.tempDir.path, 'logs');
      } on Error {
        // PathService.tempDir is not initialized yet (e.g. unit tests or very early startup).
        return false;
      }
    }
    final Directory logDirectory = Directory(logDirPath!);
    if (!await logDirectory.exists()) {
      await logDirectory.create(recursive: true);
    }
    if (!_prunedOldLogs) {
      _prunedOldLogs = true;
      unawaited(_pruneOldLogs(logDirectory));
    }
    return true;
  }

  Future<void> _pruneOldLogs(Directory logDirectory) async {
    try {
      final DateTime cutoff = DateTime.now().subtract(maxLogRetention);
      await for (final FileSystemEntity entity in logDirectory.list(
        recursive: true,
      )) {
        if (entity is! File) {
          continue;
        }
        try {
          final FileStat stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
          }
        } on Object {
          // Best-effort pruning; ignore locked or concurrently deleted files.
        }
      }
    } on Object {
      // Best-effort pruning.
    }
  }

  /// Collects recent local log files (newest first) for LAN upload so desktop
  /// agents can inspect mobile logs directly.
  Future<List<Map<String, String>>> collectRecentLogs({
    int maxFiles = 10,
    int maxBytesPerFile = 256 * 1024,
  }) async {
    if (!await _initLogDir()) {
      return const <Map<String, String>>[];
    }
    final Directory logDirectory = Directory(logDirPath!);
    final List<({File file, DateTime modified})> entries =
        <({File file, DateTime modified})>[];
    await for (final FileSystemEntity entity in logDirectory.list()) {
      if (entity is! File || !entity.path.endsWith('.log')) {
        continue;
      }
      try {
        final FileStat stat = await entity.stat();
        if (stat.size > 0) {
          entries.add((file: entity, modified: stat.modified));
        }
      } on Object {
        // Skip unreadable entries.
      }
    }
    entries.sort((a, b) => b.modified.compareTo(a.modified));
    final List<Map<String, String>> result = <Map<String, String>>[];
    for (final entry in entries.take(maxFiles)) {
      try {
        final RandomAccessFile raf = await entry.file.open();
        try {
          final int totalLen = await raf.length();
          final int readLen =
              totalLen > maxBytesPerFile ? maxBytesPerFile : totalLen;
          if (totalLen > maxBytesPerFile) {
            await raf.setPosition(totalLen - readLen);
          }
          final List<int> slice = await raf.read(readLen);
          result.add(<String, String>{
            'name': path.basename(entry.file.path),
            'content': utf8.decode(slice, allowMalformed: true),
            'modifiedAt': entry.modified.toIso8601String(),
          });
        } finally {
          await raf.close();
        }
      } on Object {
        // Skip files that cannot be read.
      }
    }
    return result;
  }

  Future<void> _initLogger() async {
    _consoleLogger ??= Logger(printer: devPrinter);

    if (!await _initLogDir()) {
      await _consoleLogger!.init;
      return;
    }
    String fileName = DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());

    _verboseFileLogger ??= Logger(
      printer: HybridPrinter(
        prodPrinterWithBox,
        trace: prodPrinterWithoutBox,
        debug: prodPrinterWithoutBox,
        info: prodPrinterWithoutBox,
      ),
      filter: EHLogFilter(),
      output: FileOutput(file: File(path.join(logDirPath!, '$fileName.log'))),
    );
    _warningFileLogger ??= Logger(
      level: Level.warning,
      printer: prodPrinterWithBox,
      filter: ProductionFilter(),
      output: FileOutput(
        file: File(path.join(logDirPath!, '${fileName}_error.log')),
      ),
    );
    if (advancedSetting.enableVerboseLogging.isTrue) {
      _downloadFileLogger ??= Logger(
        printer: prodPrinterWithoutBox,
        filter: ProductionFilter(),
        output: FileOutput(
          file: File(path.join(logDirPath!, '${fileName}_download.log')),
        ),
      );
    }
    _perfFileLogger ??= Logger(
      printer: prodPrinterWithoutBox,
      filter: ProductionFilter(),
      output: FileOutput(
        file: File(path.join(logDirPath!, '${fileName}_flutter_perf.log')),
      ),
    );

    await Future.wait([
      _consoleLogger!.init,
      _verboseFileLogger!.init,
      if (_warningFileLogger != null) _warningFileLogger!.init,
      if (_downloadFileLogger != null) _downloadFileLogger!.init,
      if (_perfFileLogger != null) _perfFileLogger!.init,
    ]);
  }
}

class _TimestampedSimplePrinter extends LogPrinter {
  static String _labelFor(Level level) => switch (level) {
    Level.trace => 'TRACE',
    Level.debug => 'DEBUG',
    Level.info => 'INFO',
    Level.warning => 'WARN',
    Level.error => 'ERROR',
    Level.fatal => 'FATAL',
    _ => level.name.toUpperCase(),
  };

  @override
  List<String> log(LogEvent event) {
    final String ts = DateFormat('HH:mm:ss.SSS').format(event.time);
    final String level = _labelFor(event.level);
    final String iso = Isolate.current.debugName ?? 'unknown';
    final String prefix = '$ts [$level] [pid:$pid iso:$iso]';
    final List<String> lines = <String>['$prefix ${event.message}'];
    if (event.error != null) {
      lines.add('$prefix error: ${event.error}');
    }
    final StackTrace? stack = event.stackTrace;
    if (stack != null && stack != StackTrace.empty) {
      lines.add(stack.toString());
    }
    return lines;
  }
}

class EHLogFilter extends LogFilter {
  @override
  bool shouldLog(LogEvent event) {
    if (advancedSetting.enableVerboseLogging.isTrue) {
      return event.level.index >= level!.index;
    }
    return event.level.index >= level!.index && event.level != Level.trace;
  }
}

T callWithParamsUploadIfErrorOccurs<T>(
  T Function() func, {
  dynamic params,
  T? defaultValue,
}) {
  try {
    return func.call();
  } on Exception catch (e) {
    if (e is DioException || e is EHSiteException) {
      rethrow;
    }

    log.error('operationFailed'.tr, e);
    log.uploadError(e, extraInfos: {'params': params});
    if (defaultValue == null) {
      throw NotUploadException(e);
    }
    return defaultValue;
  } on Error catch (e) {
    log.error('operationFailed'.tr, e);
    log.uploadError(e, extraInfos: {'params': params});
    if (defaultValue == null) {
      throw NotUploadException(e);
    }
    return defaultValue;
  }
}

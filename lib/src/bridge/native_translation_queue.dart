import 'dart:async';

/// Lower values run first.
enum NativeTranslationPriority {
  /// The page on screen, and speech text extraction.
  interactive,

  /// Batch translation and anything else off screen.
  background,
}

/// Runs heavy OCR/translation jobs one at a time, by priority and FIFO within
/// a priority. Priorities are read when a slot frees up, so a queued page that
/// has since come on screen moves ahead.
class NativeTranslationQueue {
  final List<_TranslationJob> _pending = <_TranslationJob>[];
  bool _busy = false;

  /// Completes when [run] finishes (with its error, if any), or normally
  /// without running it when [drop] removes the job first.
  Future<void> add({
    required String owner,
    required NativeTranslationPriority Function() priority,
    required Future<void> Function() run,
  }) {
    final _TranslationJob job = _TranslationJob(owner, priority, run);
    _pending.add(job);
    _pump();
    return job.done.future;
  }

  /// Discards the queued (not yet running) jobs of [owner].
  void drop(String owner) {
    _pending.removeWhere((_TranslationJob job) {
      if (job.owner != owner) {
        return false;
      }
      job.done.complete();
      return true;
    });
  }

  Future<void> _pump() async {
    if (_busy) {
      return;
    }
    _busy = true;
    // Jobs never start synchronously inside add().
    await null;
    while (_pending.isNotEmpty) {
      int next = 0;
      for (int i = 1; i < _pending.length; i++) {
        if (_pending[i].priority().index < _pending[next].priority().index) {
          next = i;
        }
      }
      final _TranslationJob job = _pending.removeAt(next);
      try {
        await job.run();
        job.done.complete();
      } catch (error, stack) {
        job.done.completeError(error, stack);
      }
    }
    _busy = false;
  }
}

class _TranslationJob {
  _TranslationJob(this.owner, this.priority, this.run);

  final String owner;
  final NativeTranslationPriority Function() priority;
  final Future<void> Function() run;
  final Completer<void> done = Completer<void>();
}

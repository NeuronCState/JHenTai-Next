import 'package:fake_async/fake_async.dart';
import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/reader_image_retry_controller.dart';

void main() {
  test('repeated failed builds queue one retry and consume one attempt', () {
    fakeAsync((clock) {
      final ReaderImageRetryController controller =
          ReaderImageRetryController();
      int retries = 0;
      for (int i = 0; i < 20; i++) {
        controller.schedule(
          index: 1,
          maxAttempts: 3,
          delay: const Duration(seconds: 1),
          enabled: () => true,
          onRetry: () => retries++,
        );
      }
      expect(controller.attemptsFor(1), 1);
      clock.elapse(const Duration(seconds: 1));
      expect(retries, 1);
      controller.dispose();
    });
  });

  test(
    'completion or manual reload cancels stale pending retry and resets budget',
    () {
      fakeAsync((clock) {
        final ReaderImageRetryController controller =
            ReaderImageRetryController();
        int retries = 0;
        controller.schedule(
          index: 1,
          maxAttempts: 1,
          delay: const Duration(seconds: 1),
          enabled: () => true,
          onRetry: () => retries++,
        );
        controller.reset(1);
        clock.elapse(const Duration(seconds: 5));
        expect(retries, 0);
        expect(controller.attemptsFor(1), 0);
        controller.dispose();
      });
    },
  );

  test(
    'setting disabled before or after scheduling prevents automatic reload',
    () {
      fakeAsync((clock) {
        final ReaderImageRetryController controller =
            ReaderImageRetryController();
        bool enabled = false;
        int retries = 0;
        bool schedule() => controller.schedule(
          index: 1,
          maxAttempts: 2,
          delay: const Duration(seconds: 1),
          enabled: () => enabled,
          onRetry: () => retries++,
        );
        expect(schedule(), isFalse);
        expect(controller.attemptsFor(1), 0);
        enabled = true;
        expect(schedule(), isTrue);
        enabled = false;
        clock.elapse(const Duration(seconds: 1));
        expect(retries, 0);
        controller.dispose();
      });
    },
  );

  test('retry budget is bounded and disposing cancels every page', () {
    fakeAsync((clock) {
      final ReaderImageRetryController controller =
          ReaderImageRetryController();
      int retries = 0;
      bool schedule(int index) => controller.schedule(
        index: index,
        maxAttempts: 1,
        delay: const Duration(seconds: 1),
        enabled: () => true,
        onRetry: () => retries++,
      );
      expect(schedule(1), isTrue);
      clock.elapse(const Duration(seconds: 1));
      expect(retries, 1);
      expect(schedule(1), isFalse);
      expect(schedule(2), isTrue);
      controller.dispose();
      clock.elapse(const Duration(seconds: 5));
      expect(retries, 1);
      expect(schedule(3), isFalse);
    });
  });

  test('only expired URLs request a single expensive refresh', () {
    ReaderImageRetryPlan? plan(
      int? status, {
      bool used = false,
      Duration? delay,
    }) => ReaderImageRetryPlan.forFailure(
      error: ExtendedImageNetworkException(
        url: 'https://example.com/image',
        statusCode: status,
        retryAfter: delay,
      ),
      attempts: 0,
      urlRefreshUsed: used,
    );
    for (final int status in <int>[403, 404, 410]) {
      expect(plan(status)!.refreshUrl, isTrue);
      expect(plan(status, used: true), isNull);
    }
    for (final int? status in <int?>[null, 408, 500, 502, 503, 504]) {
      expect(plan(status)!.refreshUrl, isFalse);
    }
    expect(
      plan(429, delay: const Duration(minutes: 2))!.delay,
      const Duration(minutes: 2),
    );
    expect(plan(429)!.refreshUrl, isFalse);
    expect(plan(509), isNull);
    expect(plan(401), isNull);
  });

  test(
    'configured retry interval applies after failure, with bounded backoff',
    () {
      ReaderImageRetryPlan plan(int attempts) =>
          ReaderImageRetryPlan.forFailure(
            error: const ExtendedImageNetworkException(
              url: 'https://example.com/image',
              statusCode: 503,
            ),
            attempts: attempts,
            urlRefreshUsed: false,
            retryInterval: const Duration(seconds: 2),
          )!;
      expect(plan(0).delay, const Duration(seconds: 2));
      expect(plan(1).delay, const Duration(seconds: 4));
      expect(plan(4).delay, const Duration(seconds: 8));
    },
  );
}

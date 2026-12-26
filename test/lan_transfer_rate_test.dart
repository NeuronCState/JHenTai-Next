import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/lan_transfer_rate.dart';

void main() {
  late int now;
  late LanTransferRate rate;

  setUp(() {
    now = 0;
    rate = LanTransferRate(nowMs: () => now);
  });

  test('a steady transfer reads as its real rate', () {
    for (now = 0; now < 10000; now += 50) {
      rate.add(50 * 1024);
    }
    expect(rate.bytesPerSecond, closeTo(1000 * 1024, 100 * 1024));
  });

  test('falls to zero once the transfer has stopped', () {
    rate.add(10 * 1024 * 1024);
    expect(rate.bytesPerSecond, 10 * 1024 * 1024);
    now = 2000;
    expect(rate.bytesPerSecond, 5 * 1024 * 1024);
    now = LanTransferRate.windowMs;
    expect(rate.bytesPerSecond, 0);
  });

  test('keepalives read as idle', () {
    for (now = 0; now < 10000; now += 1000) {
      rate.add(200);
    }
    expect(rate.bytesPerSecond, 0);
  });
}

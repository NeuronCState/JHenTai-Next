import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/pages/setting/network/lan/setting_lan_sharing_page.dart';
import 'package:jhentai/src/service/lan_device_identity_resolver.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';

class _InMemoryTrustRepo implements LanTrustRepository {
  String? localDeviceId;
  String? localIdentitySeed;
  String? localDeviceName;
  final Map<String, TrustedLanDevice> devices = <String, TrustedLanDevice>{};
  final Map<String, LanDeviceCredentials> credentials =
      <String, LanDeviceCredentials>{};

  @override
  Future<LanDeviceCredentials?> credentialsFor(String deviceId) async =>
      credentials[deviceId];

  @override
  Future<String> ensureLocalDeviceId(String Function() generator) async =>
      localDeviceId ??= generator();

  @override
  Future<void> init() async {}

  @override
  Future<List<TrustedLanDevice>> loadDevices() async =>
      devices.values.toList();

  @override
  Future<String?> readLocalDeviceName() async => localDeviceName;

  @override
  Future<String?> readLocalIdentitySeed() async => localIdentitySeed;

  @override
  Future<void> revokeDevice(String deviceId) async {
    devices.remove(deviceId);
    credentials.remove(deviceId);
  }

  @override
  Future<void> saveDevice(
    TrustedLanDevice device, {
    required String remoteAccessToken,
    required String inboundAccessToken,
  }) async {
    devices[device.deviceId] = device;
    credentials[device.deviceId] = LanDeviceCredentials(
      remoteAccessToken: remoteAccessToken,
      inboundAccessToken: inboundAccessToken,
    );
  }

  @override
  Future<void> saveLocalDeviceName(String name) async {
    localDeviceName = name;
  }

  @override
  Future<void> saveLocalIdentitySeed(String seed) async {
    localIdentitySeed = seed;
  }

  @override
  Future<void> updateDevice(TrustedLanDevice device) async {
    devices[device.deviceId] = device;
  }
}

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-test-logs';
  });

  testWidgets(
    'SettingLanSharingPage exposes all permissions and applicationSettings sync status',
    (WidgetTester tester) async {
      final LanDeviceTrustService originalTrust = lanDeviceTrustService;
      final LanUnifiedStateService originalUnified = lanUnifiedStateService;
      Get.testMode = true;

      final _InMemoryTrustRepo repo = _InMemoryTrustRepo();
      await repo.saveDevice(
        TrustedLanDevice(
          deviceId: 'trusted-ui-1',
          displayName: 'Test Mac',
          identityPublicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          identityFingerprint:
              '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          permissions: const {
            LanSharePermission.downloads,
            LanSharePermission.imageCache,
          },
          autoConnect: true,
          pairedAt: DateTime.utc(2026, 1, 1),
          lastSeenAt: DateTime.utc(2026, 1, 1),
        ),
        remoteAccessToken: 'remote',
        inboundAccessToken: 'inbound',
      );
      final LanDeviceTrustService testTrust = LanDeviceTrustService(
        repository: repo,
        secureRandom: Random(1234),
        // testWidgets runs in a FakeAsync zone. The default resolver queries
        // the real host (platform plugin / process), which never completes
        // there and hung doInitBean forever.
        deviceIdentityResolver:
            () async => const LanDeviceIdentityInfo(deviceModelName: 'Test'),
      );
      await testTrust.doInitBean();

      final LanUnifiedStateService testUnified = LanUnifiedStateService();
      Get.put<LanUnifiedStateService>(testUnified, permanent: true);
      testUnified.statuses.add(
        LanUnifiedSyncStatus(
          sourceDeviceId: 'trusted-ui-1',
          type: 'applicationSettings',
          at: DateTime.utc(2026, 1, 2),
          count: 10,
        ),
      );

      lanDeviceTrustService = testTrust;
      lanUnifiedStateService = testUnified;

      try {
        await tester.pumpWidget(
          const GetMaterialApp(home: SettingLanSharingPage()),
        );
        await tester.pumpAndSettle();

        // Scroll to and verify unified applicationSettings status key is shown.
        await tester.scrollUntilVisible(
          find.text('lanUnifiedStateSettings'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('lanUnifiedStateSettings'), findsOneWidget);

        // Expand the trusted device tile and verify all 8 permissions have switches.
        await tester.scrollUntilVisible(
          find.text('Test Mac'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Mac'));
        await tester.pumpAndSettle();

        for (final LanSharePermission permission
            in LanSharePermission.values) {
          final String keyText = 'lanPermission_${permission.name}';
          final Finder switchFinder = find.widgetWithText(
            EHAppleSwitchListTile,
            keyText,
          );
          await tester.scrollUntilVisible(
            switchFinder,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(switchFinder, findsOneWidget);
        }
      } finally {
        testTrust.onClose();
        await Get.delete<LanDeviceTrustService>(force: true);
        await Get.delete<LanUnifiedStateService>(force: true);
        lanDeviceTrustService = originalTrust;
        lanUnifiedStateService = originalUnified;
      }
    },
  );
}

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/eh_cookie_manager.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/image_route_service.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/proxy_core/proxy_subscription_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';

class _InMemorySecretStore implements LanSecretStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _MemoryLocalConfigService extends LocalConfigService {
  final Map<String, String> store = <String, String>{};

  @override
  Future<String?> read({
    required configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async {
    return store['${configKey.key}:$subConfigKey'];
  }

  @override
  Future<int> write({
    required configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
    required String value,
    String? utime,
  }) async {
    store['${configKey.key}:$subConfigKey'] = value;
    return 1;
  }

  @override
  Future<bool> delete({
    required configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async {
    return store.remove('${configKey.key}:$subConfigKey') != null;
  }
}

void main() {
  group('NetworkSetting concurrency limits', () {
    test('maxLaneConcurrency and maxRouteConcurrency are raised to 8', () {
      expect(NetworkSetting.maxLaneConcurrency, 8);
      expect(NetworkSetting.maxRouteConcurrency, 8);
    });

    test('route retestInterval is 2 hours for both local and subscription services', () {
      expect(ImageRouteService.retestInterval, const Duration(hours: 2));
      expect(
        ProxySubscriptionService.retestInterval,
        const Duration(hours: 2),
      );
    });
  });

  group('AccountPoolService slot numbering & max-8 cap', () {
    test(
      'primary takes #1 when logged in, pool workers take #2..#8, cap enforced at 8',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'PrimaryUser',
          primaryHasIgneousOverride: () => true,
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await service.load();

        expect(service.totalCount, 1);
        expect(service.slots.single.slotNumber, 1);
        expect(service.slots.single.isPrimary, isTrue);

        // Add 7 pool workers -> slots #2..#8 (total 8).
        for (int i = 2; i <= 8; i++) {
          final AccountPoolSlot added = await service.addAccountByCookies(
            'ipb_member_id=${2000 + i}; ipb_pass_hash=hash_$i; igneous=ig_$i',
            userName: 'Worker$i',
            fetchProfile: false,
          );
          expect(added.slotNumber, i);
          expect(added.hasIgneous, isTrue);
        }

        expect(service.totalCount, 8);
        expect(
          service.slots.map((AccountPoolSlot s) => s.slotNumber).toList(),
          <int>[1, 2, 3, 4, 5, 6, 7, 8],
        );

        // 9th account must be rejected with poolFull.
        await expectLater(
          service.addAccountByCookies(
            'ipb_member_id=9999; ipb_pass_hash=overflow',
            fetchProfile: false,
          ),
          throwsA(
            isA<AccountPoolException>().having(
              (AccountPoolException e) => e.code,
              'code',
              'poolFull',
            ),
          ),
        );

        // Duplicate primary memberId must be rejected.
        await expectLater(
          service.addAccountByCookies(
            'ipb_member_id=1000; ipb_pass_hash=dup',
            fetchProfile: false,
          ),
          throwsA(
            isA<AccountPoolException>().having(
              (AccountPoolException e) => e.code,
              'code',
              'duplicatePrimary',
            ),
          ),
        );
      },
    );

    test(
      'deleting an account never renumbers remaining accounts and new adds reuse lowest free slot',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Main',
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await service.load();

        final AccountPoolSlot s2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2',
          userName: 'Two',
          fetchProfile: false,
        );
        final AccountPoolSlot s3 = await service.addAccountByCookies(
          'ipb_member_id=2003; ipb_pass_hash=h3',
          userName: 'Three',
          fetchProfile: false,
        );
        final AccountPoolSlot s4 = await service.addAccountByCookies(
          'ipb_member_id=2004; ipb_pass_hash=h4',
          userName: 'Four',
          fetchProfile: false,
        );
        expect(<int>[s2.slotNumber, s3.slotNumber, s4.slotNumber], <int>[
          2,
          3,
          4,
        ]);

        // Delete #3 -> #2 and #4 MUST keep their permanent slot numbers.
        await service.removeAccount(s3.id);
        expect(
          service.slots.map((AccountPoolSlot s) => s.slotNumber).toList(),
          <int>[1, 2, 4],
        );
        expect(service.slotById(s2.id)!.slotNumber, 2);
        expect(service.slotById(s4.id)!.slotNumber, 4);

        // Delete #2 as well -> remaining are #1 and #4.
        await service.removeAccount(s2.id);
        expect(
          service.slots.map((AccountPoolSlot s) => s.slotNumber).toList(),
          <int>[1, 4],
        );

        // Add new account -> must reuse lowest free slot (#2), then next reuses #3.
        final AccountPoolSlot reused2 = await service.addAccountByCookies(
          'ipb_member_id=2010; ipb_pass_hash=h10',
          userName: 'Reused2',
          fetchProfile: false,
        );
        final AccountPoolSlot reused3 = await service.addAccountByCookies(
          'ipb_member_id=2011; ipb_pass_hash=h11',
          userName: 'Reused3',
          fetchProfile: false,
        );
        expect(reused2.slotNumber, 2);
        expect(reused3.slotNumber, 3);
        expect(service.slotById(s4.id)!.slotNumber, 4);
      },
    );

    test(
      'when primary is not logged in, pool accounts can occupy #1..#8',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => false,
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await service.load();

        for (int i = 1; i <= 8; i++) {
          final AccountPoolSlot added = await service.addAccountByCookies(
            'ipb_member_id=${3000 + i}; ipb_pass_hash=p$i',
            fetchProfile: false,
          );
          expect(added.slotNumber, i);
        }
        expect(service.totalCount, 8);
      },
    );

    test(
      'encrypted file vault persists pool cookies outside SQLite and reloads cleanly',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'jh_account_pool_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final AccountPoolService service1 = AccountPoolService(
          dataDirectory: tempDir,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Main',
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await service1.load();
        await service1.addAccountByCookies(
          'ipb_member_id=5555; ipb_pass_hash=super_secret_hash; igneous=secret_ig; sk=secret_sk',
          userName: 'VaultUser',
          fetchProfile: false,
        );

        // Verify encrypted vault files exist and do NOT contain plaintext secrets.
        final Directory secretsDir = Directory(
          '${tempDir.path}/account-pool-secrets',
        );
        expect(await secretsDir.exists(), isTrue);
        final File vaultFile = File('${secretsDir.path}/credentials.v1.enc');
        expect(await vaultFile.exists(), isTrue);
        final String rawEncrypted = await vaultFile.readAsString();
        expect(rawEncrypted.contains('super_secret_hash'), isFalse);
        expect(rawEncrypted.contains('secret_ig'), isFalse);
        expect(rawEncrypted.contains('secret_sk'), isFalse);

        // Reload into a brand-new service instance from the same directory.
        final AccountPoolService service2 = AccountPoolService(
          dataDirectory: tempDir,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Main',
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await service2.load();
        expect(service2.totalCount, 2);
        final AccountPoolSlot restored = service2.slotById('pool_5555')!;
        expect(restored.slotNumber, 2);
        expect(restored.userName, 'VaultUser');
        expect(restored.hasIgneous, isTrue);
      },
    );
  });

  group('1-to-1 IP binding exclusivity & stickiness', () {
    test(
      'never assigns two accounts to the same exit IP and never hops existing bindings',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        List<AccountRouteCandidate> routes = <AccountRouteCandidate>[
          AccountRouteCandidate(
            route: NetworkRoute.lane(0),
            nodeName: 'Tokyo-1',
            exitIp: '203.0.113.10',
            isProxyLane: true,
          ),
          AccountRouteCandidate(
            route: NetworkRoute.lane(1),
            nodeName: 'Tokyo-1-Dup',
            exitIp: '203.0.113.10', // Same exit IP as lane-0!
            isProxyLane: true,
          ),
          AccountRouteCandidate(
            route: NetworkRoute.lane(2),
            nodeName: 'Osaka-1',
            exitIp: '203.0.113.20',
            isProxyLane: true,
          ),
        ];

        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Primary',
          routeCandidatesOverride: () => routes,
        );
        await service.load();

        final AccountPoolSlot a2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2',
          userName: 'Acc2',
          fetchProfile: false,
        );
        final AccountPoolSlot a3 = await service.addAccountByCookies(
          'ipb_member_id=2003; ipb_pass_hash=h3',
          userName: 'Acc3',
          fetchProfile: false,
        );

        final AccountPoolSlot p1 = service.slotById(
          AccountPoolService.primaryAccountId,
        )!;
        final AccountPoolSlot s2 = service.slotById(a2.id)!;
        final AccountPoolSlot s3 = service.slotById(a3.id)!;

        // Primary gets lane-0 (203.0.113.10).
        expect(p1.boundRouteId, 'lane-0');
        expect(p1.boundExitIp, '203.0.113.10');

        // Acc2 MUST skip lane-1 (duplicate exit IP) and bind lane-2 (203.0.113.20).
        expect(s2.boundRouteId, 'lane-2');
        expect(s2.boundExitIp, '203.0.113.20');

        // Acc3 has no distinct IP left -> MUST remain unbound (noRoute), never sharing IP!
        expect(s3.boundRouteId, isNull);
        expect(s3.status, AccountPoolStatus.noRoute);

        // Reorder routes + add a new distinct route (lane-3):
        // Existing bindings (#1 on lane-0, #2 on lane-2) MUST stay sticky (no hopping!),
        // and #3 gets the newly added lane-3.
        routes = <AccountRouteCandidate>[
          AccountRouteCandidate(
            route: NetworkRoute.lane(3),
            nodeName: 'Singapore-1',
            exitIp: '203.0.113.30',
            isProxyLane: true,
          ),
          AccountRouteCandidate(
            route: NetworkRoute.lane(2),
            nodeName: 'Osaka-1',
            exitIp: '203.0.113.20',
            isProxyLane: true,
          ),
          AccountRouteCandidate(
            route: NetworkRoute.lane(0),
            nodeName: 'Tokyo-1',
            exitIp: '203.0.113.10',
            isProxyLane: true,
          ),
        ];
        service.rebindRoutes();

        expect(
          service.slotById(AccountPoolService.primaryAccountId)!.boundRouteId,
          'lane-0',
        );
        expect(service.slotById(a2.id)!.boundRouteId, 'lane-2');
        expect(service.slotById(a3.id)!.boundRouteId, 'lane-3');
        expect(service.slotById(a3.id)!.status, AccountPoolStatus.active);

        // Route-to-account lookup for network page rows.
        expect(
          service.assignedAccountLabelForRouteId('lane-0'),
          '#1 Primary',
        );
        expect(service.assignedAccountLabelForNodeName('Osaka-1'), '#2 Acc2');
        expect(
          service.assignedAccountLabelForNodeName('Singapore-1'),
          '#3 Acc3',
        );
      },
    );

    test(
      'IPv6 /64 prefix deduplication prevents two accounts from sharing the same /64',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final List<AccountRouteCandidate> routes = <AccountRouteCandidate>[
          AccountRouteCandidate(
            route: NetworkRoute.lane(0),
            nodeName: 'V6-A',
            exitIp: '2001:db8:abcd:0001::1',
            isProxyLane: true,
          ),
          AccountRouteCandidate(
            route: NetworkRoute.lane(1),
            nodeName: 'V6-B',
            exitIp: '2001:db8:abcd:0001::2', // Same /64!
            isProxyLane: true,
          ),
        ];

        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          routeCandidatesOverride: () => routes,
        );
        await service.load();
        final AccountPoolSlot a2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2',
          fetchProfile: false,
        );

        expect(
          service.slotById(AccountPoolService.primaryAccountId)!.boundRouteId,
          'lane-0',
        );
        expect(service.slotById(a2.id)!.boundRouteId, isNull);
        expect(service.slotById(a2.id)!.status, AccountPoolStatus.noRoute);
      },
    );
  });

  group('Daily UTC bonus claim, Credits/GP, and Image Limit parsing', () {
    test(
      'parses Credits, GP, Image Limit, and Dawn bonus accurately',
      () {
        const String exchangeHtml = '''
        <html><body>
          <div><div id="buyform"></div></div>
          <div>Available: 12,345 Credits</div>
          <div><div id="sellform"></div></div>
          <div>Available: 54k GP</div>
        </body></html>
        ''';
        final ({int? credits, int? gp}) assets =
            AccountPoolParsers.parseCreditsAndGp(exchangeHtml);
        expect(assets.credits, 12345);
        expect(assets.gp, 54000);

        const String homeHtml = '''
        <html><body>
          <div class="stuffbox">
            <div class="homebox">
              <p>You are currently at <strong>320</strong> towards a limit of <strong>5,000</strong>.</p>
            </div>
          </div>
        </body></html>
        ''';
        final ({int? used, int? max}) limit =
            AccountPoolParsers.parseImageLimit(homeHtml);
        expect(limit.used, 320);
        expect(limit.max, 5000);

        const String newsHtml = '''
        <html><body>
          <div id="eventpane">
            <div>
              <p>It is the dawn of a new day!</p>
              <p>You gain 30 EXP, 2,100 Credits , 2,000 GP and 76 Hath!</p>
            </div>
          </div>
        </body></html>
        ''';
        final dawn = AccountPoolParsers.parseNewsDawnEvent(newsHtml);
        expect(dawn.dawnInfo, contains('2,100 Credits'));
        expect(dawn.gainedCredits, 2100);
        expect(dawn.gainedGp, 2000);
      },
    );

    test(
      'claims once per UTC day via each account own bound route & cookies and updates Credits/GP/ImageLimit',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        DateTime fakeNow = DateTime.utc(2026, 12, 27, 8, 0, 0);
        final List<({String accountId, String routeId, String url})> calls =
            <({String accountId, String routeId, String url})>[];

        final AccountPoolService service = AccountPoolService(
          vault: vault,
          now: () => fakeNow,
          primaryAutoClaimOverride: () => true,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Primary',
          routeCandidatesOverride: () => <AccountRouteCandidate>[
            AccountRouteCandidate(
              route: NetworkRoute.lane(0),
              nodeName: 'Node-0',
              exitIp: '198.51.100.1',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(1),
              nodeName: 'Node-1',
              exitIp: '198.51.100.2',
              isProxyLane: true,
            ),
          ],
          httpGetOverride: ({
            required String url,
            required AccountCookieContext cookieContext,
            required NetworkRoute route,
          }) async {
            calls.add((
              accountId: cookieContext.accountId,
              routeId: route.id,
              url: url,
            ));
            if (url.contains('news.php')) {
              return (
                statusCode: 200,
                body:
                    '<div id="eventpane"><div><p>Dawn</p><p>You gain 30 EXP, 1,500 Credits and 2,000 GP!</p></div></div>',
                headers: Headers(),
              );
            }
            if (url.contains('exchange.php')) {
              final bool isPrimary = cookieContext.isPrimary;
              return (
                statusCode: 200,
                body:
                    '<div><div id="buyform"></div></div><div>${isPrimary ? "10,000" : "4,200"} Credits</div>'
                    '<div><div id="sellform"></div></div><div>${isPrimary ? "50,000" : "8,500"} GP</div>',
                headers: Headers(),
              );
            }
            if (url.contains('home.php')) {
              final bool isPrimary = cookieContext.isPrimary;
              return (
                statusCode: 200,
                body:
                    '<p>You are currently at <strong>${isPrimary ? "150" : "40"}</strong> towards a limit of <strong>5,000</strong>.</p>',
                headers: Headers(),
              );
            }
            return (statusCode: 200, body: '', headers: Headers());
          },
        );
        await service.load();

        final AccountPoolSlot w2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2',
          userName: 'Worker2',
          fetchProfile: false,
        );

        await service.claimDailyBonusAll();

        // Primary used lane-0; Worker2 used lane-1.
        expect(
          calls.where((c) => c.accountId == 'primary' && c.url.contains('news.php')).single.routeId,
          'lane-0',
        );
        expect(
          calls.where((c) => c.accountId == w2.id && c.url.contains('news.php')).single.routeId,
          'lane-1',
        );

        final AccountPoolSlot p1 = service.slotById('primary')!;
        final AccountPoolSlot s2 = service.slotById(w2.id)!;
        expect(p1.lastClaimUtcDay, '2026-12-27');
        expect(p1.credits, 10000);
        expect(p1.gp, 50000);
        expect(p1.imageLimitUsed, 150);
        expect(p1.imageLimitMax, 5000);

        expect(s2.lastClaimUtcDay, '2026-12-27');
        expect(s2.credits, 4200);
        expect(s2.gp, 8500);
        expect(s2.imageLimitUsed, 40);
        expect(s2.imageLimitMax, 5000);

        // Calling again on the same UTC day makes NO new news.php requests.
        final int countBefore = calls.length;
        await service.claimDailyBonusAll();
        expect(calls.length, countBefore);

        // Advance to next UTC day -> claims again!
        fakeNow = DateTime.utc(2026, 12, 28, 0, 5, 0);
        await service.claimDailyBonusAll();
        expect(
          calls.where((c) => c.url.contains('news.php')).length,
          4, // 2 accounts * 2 UTC days
        );
        expect(service.slotById('primary')!.lastClaimUtcDay, '2026-12-28');
        expect(service.slotById(w2.id)!.lastClaimUtcDay, '2026-12-28');
      },
    );
  });

  group('EHCookieManager per-slot cookie isolation', () {
    test(
      'pool slot request injects ONLY slot cookies and Set-Cookie never pollutes primary EHCookieManager',
      () async {
        final _MemoryLocalConfigService localConfig =
            _MemoryLocalConfigService();
        final EHCookieManager manager = EHCookieManager(localConfig);
        await manager.storeEHCookies(<Cookie>[
          Cookie('ipb_member_id', '1000'),
          Cookie('ipb_pass_hash', 'primary_hash'),
          Cookie('igneous', 'primary_ig'),
        ]);

        final List<Cookie> slotCookies = <Cookie>[
          Cookie('nw', '1'),
          Cookie('datatags', '1'),
          Cookie('ipb_member_id', '2002'),
          Cookie('ipb_pass_hash', 'worker_hash'),
          Cookie('igneous', 'worker_ig'),
        ];
        final List<Cookie> slotReceivedSetCookies = <Cookie>[];

        final AccountCookieContext slotCtx = AccountCookieContext(
          accountId: 'pool_2002',
          slotNumber: 2,
          isPrimary: false,
          readCookies: () => List<Cookie>.from(slotCookies),
          onSetCookies: (List<Cookie> incoming) async {
            slotReceivedSetCookies.addAll(incoming);
          },
        );

        // 1. Outgoing request with pool slot context -> ONLY worker cookies injected.
        final RequestOptions reqOptions = RequestOptions(
          path: 'https://exhentai.org/s/abc123/1-1',
          extra: <String, dynamic>{
            EHCookieManager.accountSlotExtraKey: slotCtx,
          },
        );
        final RequestInterceptorHandler reqHandler =
            RequestInterceptorHandler();
        manager.onRequest(reqOptions, reqHandler);

        final String? sentCookieHeader =
            reqOptions.headers[HttpHeaders.cookieHeader]?.toString();
        expect(sentCookieHeader, isNotNull);
        expect(sentCookieHeader, contains('ipb_member_id=2002'));
        expect(sentCookieHeader, contains('ipb_pass_hash=worker_hash'));
        expect(sentCookieHeader, contains('igneous=worker_ig'));
        expect(sentCookieHeader, isNot(contains('primary_hash')));
        expect(sentCookieHeader, isNot(contains('primary_ig')));

        // 2. Response with Set-Cookie on pool slot -> written ONLY to slotCtx, never primary!
        final Response<dynamic> resp = Response<dynamic>(
          requestOptions: reqOptions,
          statusCode: 200,
          headers: Headers.fromMap(<String, List<String>>{
            HttpHeaders.setCookieHeader: <String>[
              'igneous=rotated_worker_ig; path=/',
              'sk=new_worker_sk; path=/',
              '__utmp=ignored',
            ],
          }),
        );
        final ResponseInterceptorHandler respHandler =
            ResponseInterceptorHandler();
        await manager.onResponse(resp, respHandler);

        expect(
          slotReceivedSetCookies.map((Cookie c) => '${c.name}=${c.value}'),
          containsAll(<String>[
            'igneous=rotated_worker_ig',
            'sk=new_worker_sk',
          ]),
        );
        expect(
          slotReceivedSetCookies.any((Cookie c) => c.name == '__utmp'),
          isFalse,
        );

        // Primary EHCookieManager MUST remain completely untouched!
        expect(
          manager.cookies.firstWhere((Cookie c) => c.name == 'ipb_member_id').value,
          '1000',
        );
        expect(
          manager.cookies.firstWhere((Cookie c) => c.name == 'ipb_pass_hash').value,
          'primary_hash',
        );
        expect(
          manager.cookies.firstWhere((Cookie c) => c.name == 'igneous').value,
          'primary_ig',
        );
        expect(
          manager.cookies.any((Cookie c) => c.name == 'sk'),
          isFalse,
        );
      },
    );
  });

  group('509 / 429 / ban / authExpired slot isolation & adaptive backoff', () {
    test(
      'isolates failing slot without affecting healthy slots and falls back cleanly',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        DateTime fakeNow = DateTime.utc(2026, 12, 27, 10, 0, 0);
        final AccountPoolService service = AccountPoolService(
          vault: vault,
          now: () => fakeNow,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Primary',
          primaryHasIgneousOverride: () => true,
          routeCandidatesOverride: () => <AccountRouteCandidate>[
            AccountRouteCandidate(
              route: NetworkRoute.lane(0),
              nodeName: 'Node-0',
              exitIp: '198.51.100.10',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(1),
              nodeName: 'Node-1',
              exitIp: '198.51.100.11',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(2),
              nodeName: 'Node-2',
              exitIp: '198.51.100.12',
              isProxyLane: true,
            ),
          ],
        );
        await service.load();

        final AccountPoolSlot w2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2; igneous=ig2',
          userName: 'Worker2',
          fetchProfile: false,
        );
        final AccountPoolSlot w3 = await service.addAccountByCookies(
          'ipb_member_id=2003; ipb_pass_hash=h3', // No igneous (EH only)
          userName: 'Worker3',
          fetchProfile: false,
        );

        // Worker2 hits 509 -> ONLY Worker2 goes into cooldown; Primary & Worker3 stay active.
        await service.reportSlotFailure(w2.id, AccountFailureKind.limit509);
        expect(service.slotById(w2.id)!.status, AccountPoolStatus.cooldown);
        expect(service.slotById(w2.id)!.cooldownUntilMs, isNotNull);
        expect(service.slotById('primary')!.status, AccountPoolStatus.active);
        expect(service.slotById(w3.id)!.status, AccountPoolStatus.active);

        // EX request must skip cooled-down Worker2 and non-igneous Worker3 -> picks Primary!
        final AccountLease? exLease = service.acquireSlot(requireEx: true);
        expect(exLease, isNotNull);
        expect(exLease!.accountId, 'primary');
        expect(exLease.boundRoute, NetworkRoute.lane(0));
        service.releaseSlot(exLease);

        // Worker3 gets banned -> ONLY Worker3 becomes banned.
        await service.reportSlotFailure(w3.id, AccountFailureKind.banned);
        expect(service.slotById(w3.id)!.status, AccountPoolStatus.banned);
        expect(service.slotById('primary')!.status, AccountPoolStatus.active);

        // Advance past 30-min 509 cooldown -> Worker2 automatically recovers to active!
        fakeNow = fakeNow.add(const Duration(minutes: 31));
        expect(service.slotById(w2.id)!.status, AccountPoolStatus.active);

        // Transient error throttles ONLY Worker2's adaptive concurrency, not Primary's.
        service.reportSlotTransientError(w2.id);
        expect(service.adaptiveConcurrencyLimitFor(w2.id), 2);
        expect(service.adaptiveConcurrencyLimitFor('primary'), 4);

        // Healthy slot is preferred while Worker2 is under short adaptive backoff.
        final AccountLease? preferred = service.acquireSlot(requireEx: true);
        expect(preferred, isNotNull);
        expect(preferred!.accountId, 'primary');
        service.releaseSlot(preferred);
      },
    );
  });

  group('LAN sync export/import hooks', () {
    test(
      'exportPoolForLan and importPoolFromLan preserve fixed slots, cap at 8, and deduplicate memberIds',
      () async {
        final _InMemorySecretStore vaultA = _InMemorySecretStore();
        final AccountPoolService deviceA = AccountPoolService(
          vault: vaultA,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await deviceA.load();
        await deviceA.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2; igneous=ig2',
          userName: 'Alice',
          fetchProfile: false,
        );
        final AccountPoolSlot slot3 = await deviceA.addAccountByCookies(
          'ipb_member_id=2003; ipb_pass_hash=h3',
          userName: 'Bob',
          fetchProfile: false,
        );
        final AccountPoolSlot slot4 = await deviceA.addAccountByCookies(
          'ipb_member_id=2004; ipb_pass_hash=h4',
          userName: 'Carol',
          fetchProfile: false,
        );
        await deviceA.removeAccount(slot3.id); // Leave gap at #3; Carol stays #4.
        expect(deviceA.slotById(slot4.id)!.slotNumber, 4);

        final List<Map<String, dynamic>> exported =
            await deviceA.exportPoolForLan();
        // Two accounts and the deletion of the third.
        expect(exported.where((e) => e.containsKey('cookies')).length, 2);
        expect(exported.where((e) => e.containsKey('deletedAt')).length, 1);

        // Import onto Device B (same primary logged in).
        final _InMemorySecretStore vaultB = _InMemorySecretStore();
        final AccountPoolService deviceB = AccountPoolService(
          vault: vaultB,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          routeCandidatesOverride: () => const <AccountRouteCandidate>[],
        );
        await deviceB.load();
        final int imported = await deviceB.importPoolFromLan(exported);
        expect(imported, 2);
        expect(deviceB.slotById('pool_2002')!.slotNumber, 2);
        expect(deviceB.slotById('pool_2004')!.slotNumber, 4);
        expect(deviceB.slotById('pool_2002')!.hasIgneous, isTrue);

        // Importing the same entries again changes nothing.
        final int reimported = await deviceB.importPoolFromLan(exported);
        expect(reimported, 0);
        expect(deviceB.totalCount, 3); // primary + 2 workers

        // Ensure JSON bridge output exposes all required fields.
        final Map<String, dynamic> bridgeState = deviceB.toBridgeState();
        expect(bridgeState['maxAccounts'], 8);
        expect(bridgeState['totalCount'], 3);
        final List<dynamic> accounts = bridgeState['accounts'] as List<dynamic>;
        final Map<String, dynamic> first =
            accounts.first as Map<String, dynamic>;
        expect(
          first.keys,
          containsAll(<String>[
            'slotNumber',
            'id',
            'isPrimary',
            'userName',
            'ipbMemberId',
            'hasIgneous',
            'enabled',
            'status',
            'credits',
            'gp',
            'imageLimitUsed',
            'imageLimitMax',
            'lastClaimUtcDay',
            'boundRouteId',
            'boundNodeName',
            'boundExitIp',
            'cooldownUntilMs',
          ]),
        );
        // Never leak cookies/pass_hash in bridge JSON!
        final String serialized = jsonEncode(bridgeState);
        expect(serialized.contains('h2'), isFalse);
        expect(serialized.contains('ig2'), isFalse);
      },
    );
  });

  group('One account per exit IP and state that belongs to its account', () {
    AccountRouteCandidate lane(int index, String? ip) => AccountRouteCandidate(
      route: NetworkRoute.lane(index),
      nodeName: 'Node-$index',
      exitIp: ip,
      isProxyLane: true,
    );
    const String page = '<html><body>10 Credits</body></html>';

    late _InMemorySecretStore vault;
    late List<AccountRouteCandidate> routes;
    late DateTime now;
    int? primary;
    late Future<String> Function(String url, AccountCookieContext context) answer;

    AccountPoolService create([_InMemorySecretStore? store]) =>
        AccountPoolService(
          vault: store ?? vault,
          now: () => now,
          isPrimaryLoggedInOverride: () => primary != null,
          primaryMemberIdOverride: () => primary,
          primaryAutoClaimOverride: () => false,
          routeCandidatesOverride: () => routes,
          httpGetOverride:
              ({required url, required cookieContext, required route}) async => (
                statusCode: 200,
                body: await answer(url, cookieContext),
                headers: Headers(),
              ),
        );
    Future<AccountPoolSlot> add(AccountPoolService service, int id) =>
        service.addAccountByCookies(
          'ipb_member_id=$id; ipb_pass_hash=h$id',
          fetchProfile: false,
        );

    setUp(() {
      vault = _InMemorySecretStore();
      routes = <AccountRouteCandidate>[lane(0, '1.1.1.1')];
      now = DateTime.utc(2026, 12, 27, 8);
      primary = null;
      answer = (_, __) async => page;
    });

    test('the primary takes the only IP over from a worker', () async {
      final AccountPoolService service = create();
      await add(service, 2002);
      expect(service.slotById('pool_2002')!.boundRouteId, 'lane-0');
      expect(service.primarySiteRoutes, isNull);
      primary = 1000;
      service.rebindRoutes();
      expect(service.slotById('primary')!.boundRouteId, 'lane-0');
      expect(service.slotById('pool_2002')!.status, AccountPoolStatus.noRoute);
      expect(service.hasUsableWorker(requireEx: false), isFalse);
    });

    test('no worker is used while the primary IP is unknown', () async {
      primary = 1000;
      routes = <AccountRouteCandidate>[lane(0, null)];
      final AccountPoolService service = create();
      await add(service, 2002);
      expect(service.slotById('pool_2002')!.boundRouteId, isNull);
      expect(service.acquireSlot(requireEx: false)!.isPrimary, isTrue);
    });

    test('site requests of the primary avoid the exits of workers', () async {
      primary = 1000;
      routes = <AccountRouteCandidate>[
        lane(0, '1.1.1.1'),
        lane(1, '1.1.1.2'),
      ];
      final AccountPoolService service = create();
      await add(service, 2002);
      expect(service.primarySiteRoutes, <NetworkRoute>[NetworkRoute.lane(0)]);
      routes = <AccountRouteCandidate>[...routes, lane(2, '1.1.1.3')];
      service.rebindRoutes();
      expect(service.primarySiteRoutes, <NetworkRoute>[
        NetworkRoute.lane(0),
        NetworkRoute.lane(2),
      ]);
    });

    test('an account that becomes the primary leaves the pool', () async {
      final AccountPoolService service = create();
      await add(service, 2002);
      primary = 2002;
      service.rebindRoutes();
      expect(service.slots.single.isPrimary, isTrue);
    });

    test('eight workers and a primary all keep different numbers', () async {
      final AccountPoolService service = create();
      for (int i = 0; i < 8; i++) {
        await add(service, 2000 + i);
      }
      primary = 1000;
      service.rebindRoutes();
      expect(service.slots.map((s) => s.slotNumber).toSet().length, 9);
      final AccountPoolService again = create();
      await again.load();
      expect(again.totalCount, 9);
    });

    test('another primary starts with a fresh state', () async {
      primary = 1000;
      final AccountPoolService service = create();
      await service.load();
      await service.reportSlotFailure('primary', AccountFailureKind.authExpired);
      expect(service.slotById('primary')!.status, AccountPoolStatus.authExpired);
      primary = 1001;
      service.rebindRoutes();
      expect(service.slotById('primary')!.status, AccountPoolStatus.active);
    });

    test('a refused address or an empty answer is no claimed bonus', () async {
      final AccountPoolService service = create();
      await add(service, 2002);
      answer = (_, __) async => '';
      await service.claimDailyBonusAll();
      expect(service.slotById('pool_2002')!.lastClaimUtcDay, isNull);
      expect(service.slotById('pool_2002')!.status, AccountPoolStatus.active);
      answer = (_, __) async => 'Your IP address has been temporarily banned';
      await service.claimDailyBonusAll();
      expect(service.slotById('pool_2002')!.lastClaimUtcDay, isNull);
      expect(service.slotById('pool_2002')!.status, AccountPoolStatus.banned);
    });

    test('the automatic claim leaves the primary to its setting', () async {
      primary = 1000;
      final AccountPoolService service = create();
      await service.load();
      await service.claimDailyBonusAll();
      expect(service.slotById('primary')!.lastClaimUtcDay, isNull);
      await service.claimDailyBonusAll(force: true);
      expect(service.slotById('primary')!.lastClaimUtcDay, '2026-12-27');
    });

    test('an empty page pauses an account but does not sign it out', () async {
      final AccountPoolService service = create();
      await add(service, 2002);
      await service.reportSlotFailure('pool_2002', AccountFailureKind.blankPage);
      expect(service.slotById('pool_2002')!.status, AccountPoolStatus.cooldown);
      now = now.add(const Duration(minutes: 6));
      expect(service.slotById('pool_2002')!.status, AccountPoolStatus.active);
    });

    test('a new account fetches its ExHentai cookie', () async {
      answer = (String url, AccountCookieContext context) async {
        if (url.startsWith('https://exhentai.org')) {
          await context.onSetCookies(<Cookie>[Cookie('igneous', 'abc')]);
        }
        return page;
      };
      final AccountPoolService service = create();
      final AccountPoolSlot slot = await service.addAccountByCookies(
        'ipb_member_id=2002; ipb_pass_hash=h',
      );
      expect(slot.hasIgneous, isTrue);
      expect(service.hasUsableWorker(requireEx: true), isTrue);
    });

    test('a sign-out answer does not replace the saved login', () {
      const AccountPoolCredentials saved = AccountPoolCredentials(
        ipbMemberId: 2002,
        ipbPassHash: 'hash',
        igneous: 'ig',
      );
      final AccountPoolCredentials merged = saved.mergeSetCookies(<Cookie>[
        Cookie('ipb_member_id', '0'),
        Cookie('ipb_pass_hash', '0'),
        Cookie('igneous', 'deleted'),
      ]);
      expect(merged.ipbMemberId, 2002);
      expect(merged.ipbPassHash, 'hash');
      expect(merged.igneous, 'ig');
    });

    test('one damaged account costs no other', () async {
      final AccountPoolService first = create();
      for (final int id in <int>[2001, 2002, 2003]) {
        await add(first, id);
      }
      final String good = vault.data['pool-cookies:pool_2002']!;
      vault.data['pool-cookies:pool_2002'] = '{"ipb_';
      final AccountPoolService second = create();
      await second.load();
      expect(second.totalCount, 2);
      await second.setAccountEnabled('pool_2003', false);
      vault.data['pool-cookies:pool_2002'] = good;
      final AccountPoolService third = create();
      await third.load();
      expect(third.totalCount, 3);
    });

    test('LAN sync keeps deletions and the newer change', () async {
      final _InMemorySecretStore otherVault = _InMemorySecretStore();
      final AccountPoolService a = create();
      final AccountPoolService b = create(otherVault);
      await add(a, 2002);
      await add(a, 2003);
      await b.importPoolFromLan(await a.exportPoolForLan());
      expect(b.totalCount, 2);

      now = now.add(const Duration(minutes: 1));
      await a.removeAccount('pool_2002');
      await a.setAccountEnabled('pool_2003', false);
      await a.importPoolFromLan(await b.exportPoolForLan());
      expect(a.slots.single.enabled, isFalse);
      await b.importPoolFromLan(await a.exportPoolForLan());
      expect(b.slots.single.id, 'pool_2003');
      expect(b.slots.single.enabled, isFalse);

      now = now.add(const Duration(minutes: 1));
      await add(b, 2002);
      await a.importPoolFromLan(await b.exportPoolForLan());
      expect(a.totalCount, 2);
    });
  });

  group('Credits -> GP exchange & Archive Pool priority', () {
    test(
      'parseGpExchangePage extracts lowest Ask price, balances, and #buyform hidden fields',
      () {
        const String html = '''
        <html><body>
          <div>
            <form id="buyform" method="post" action="https://e-hentai.org/exchange.php?t=gp">
              <input type="hidden" name="token" value="csrf_abc" />
              <input type="text" name="bid" value="250" />
              <input type="text" name="count" value="1" />
              <input type="submit" name="submit" value="Buy GP" />
            </form>
          </div>
          <div>Available: 1,250 Credits</div>
          <div><div id="sellform"></div></div>
          <div>Available: 3,000 GP</div>
          <table id="ask" class="et">
            <tr><td>50 kGP @ 240 Credits</td></tr>
            <tr><td>20 kGP @ 210 Credits</td></tr>
            <tr><td>100 kGP @ 260 Credits</td></tr>
          </table>
        </body></html>
        ''';

        final GpExchangePageInfo info = AccountPoolParsers.parseGpExchangePage(
          html,
        );
        expect(info.credits, 1250);
        expect(info.gp, 3000);
        expect(info.lowestAskCreditsPerKgp, 210);
        expect(info.buyFormFields['token'], 'csrf_abc');
        expect(info.buyFormFields['submit'], 'Buy GP');
      },
    );

    test(
      'exchangeCreditsToGp posts lowest Ask on account own bound route and autoExchange persists & triggers on claim',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final List<({String accountId, String routeId, Map<String, dynamic> data})>
        posts =
            <({String accountId, String routeId, Map<String, dynamic> data})>[];
        bool exchanged = false;

        AccountPoolService createService() => AccountPoolService(
          vault: vault,
          now: () => DateTime.utc(2026, 12, 27, 12, 0, 0),
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Primary',
          routeCandidatesOverride: () => <AccountRouteCandidate>[
            AccountRouteCandidate(
              route: NetworkRoute.lane(0),
              nodeName: 'Node-0',
              exitIp: '198.51.100.1',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(1),
              nodeName: 'Node-1',
              exitIp: '198.51.100.2',
              isProxyLane: true,
            ),
          ],
          httpGetOverride: ({
            required String url,
            required AccountCookieContext cookieContext,
            required NetworkRoute route,
          }) async {
            if (url.contains('news.php')) {
              return (
                statusCode: 200,
                body:
                    '<div id="eventpane"><div><p>Dawn</p><p>You gain 1,000 Credits and 500 GP!</p></div></div>',
                headers: Headers(),
              );
            }
            if (url.contains('exchange.php')) {
              final String c = exchanged ? '200' : '1,000';
              final String g = exchanged ? '7,000' : '3,000';
              return (
                statusCode: 200,
                body:
                    '<div><form id="buyform"><input type="hidden" name="x" value="1" /><input type="submit" name="submit" value="Buy GP" /></form></div>'
                    '<div>Available: $c Credits</div>'
                    '<div><div id="sellform"></div></div>'
                    '<div>Available: $g GP</div>'
                    '<table id="ask"><tr><td>10 kGP @ 200 Credits</td></tr></table>',
                headers: Headers(),
              );
            }
            return (
              statusCode: 200,
              body: '<p>You are currently at <strong>10</strong> towards a limit of <strong>5,000</strong>.</p>',
              headers: Headers(),
            );
          },
          httpPostOverride: ({
            required String url,
            required Map<String, dynamic> data,
            required AccountCookieContext cookieContext,
            required NetworkRoute route,
          }) async {
            posts.add((
              accountId: cookieContext.accountId,
              routeId: route.id,
              data: Map<String, dynamic>.from(data),
            ));
            exchanged = true;
            return (
              statusCode: 200,
              body:
                  '<div><div id="buyform"></div></div><div>Available: 0 Credits</div>'
                  '<div><div id="sellform"></div></div><div>Available: 8,000 GP</div>',
              headers: Headers(),
            );
          },
        );

        final AccountPoolService service = createService();
        await service.load();
        final AccountPoolSlot worker = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2',
          userName: 'Bob',
          fetchProfile: false,
        );

        // Toggle autoExchangeCreditsToGp on both primary and worker, verify persistence.
        await service.setAutoExchangeCreditsToGp('primary', true);
        await service.setAutoExchangeCreditsToGp(worker.id, true);
        expect(service.slotById('primary')!.autoExchangeCreditsToGp, isTrue);
        expect(service.slotById(worker.id)!.autoExchangeCreditsToGp, isTrue);

        final AccountPoolService reloaded = createService();
        await reloaded.load();
        expect(reloaded.slotById('primary')!.autoExchangeCreditsToGp, isTrue);
        expect(reloaded.slotById(worker.id)!.autoExchangeCreditsToGp, isTrue);

        // Claim daily bonus on worker -> automatically exchanges 1,000 Credits -> 5k GP @ 200 on lane-1!
        await reloaded.claimDailyBonus(worker.id);
        expect(posts.length, 1);
        expect(posts.single.accountId, worker.id);
        expect(posts.single.routeId, 'lane-1');
        expect(posts.single.data['bid'], '200');
        expect(posts.single.data['count'], '5');
        expect(posts.single.data['x'], '1');
        expect(reloaded.slotById(worker.id)!.credits, 0);
        expect(reloaded.slotById(worker.id)!.gp, 8000);
      },
    );

    test(
      'totalAvailableCredits/Gp aggregates enabled slots and pickArchiveSlot prefers workers over primary',
      () async {
        final _InMemorySecretStore vault = _InMemorySecretStore();
        final AccountPoolService service = AccountPoolService(
          vault: vault,
          isPrimaryLoggedInOverride: () => true,
          primaryMemberIdOverride: () => 1000,
          primaryUserNameOverride: () => 'Main',
          primaryHasIgneousOverride: () => true,
          routeCandidatesOverride: () => <AccountRouteCandidate>[
            AccountRouteCandidate(
              route: NetworkRoute.lane(0),
              nodeName: 'Node-0',
              exitIp: '198.51.100.10',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(1),
              nodeName: 'Node-1',
              exitIp: '198.51.100.11',
              isProxyLane: true,
            ),
            AccountRouteCandidate(
              route: NetworkRoute.lane(2),
              nodeName: 'Node-2',
              exitIp: '198.51.100.12',
              isProxyLane: true,
            ),
          ],
          httpGetOverride: ({
            required String url,
            required AccountCookieContext cookieContext,
            required NetworkRoute route,
          }) async {
            if (url.contains('exchange.php')) {
              final (int c, int g) = switch (cookieContext.accountId) {
                'primary' => (5000, 90000),
                'pool_2002' => (1200, 4000),
                _ => (800, 15000),
              };
              return (
                statusCode: 200,
                body:
                    '<div><div id="buyform"></div></div><div>$c Credits</div>'
                    '<div><div id="sellform"></div></div><div>$g GP</div>',
                headers: Headers(),
              );
            }
            return (statusCode: 200, body: '<html><body>ok</body></html>', headers: Headers());
          },
        );
        await service.load();

        final AccountPoolSlot w2 = await service.addAccountByCookies(
          'ipb_member_id=2002; ipb_pass_hash=h2; igneous=ig2',
          userName: 'Worker2',
          fetchProfile: false,
        );
        final AccountPoolSlot w3 = await service.addAccountByCookies(
          'ipb_member_id=2003; ipb_pass_hash=h3; igneous=ig3',
          userName: 'Worker3',
          fetchProfile: false,
        );

        await service.refreshAll();

        // Total spendable across all 3 enabled accounts:
        // Credits: 5000 + 1200 + 800 = 7000
        // GP: 90000 + 4000 + 15000 = 109000
        expect(service.totalAvailableCredits, 7000);
        expect(service.totalAvailableGp, 109000);

        // Even though primary has 90,000 GP, pickArchiveSlot MUST prefer worker with highest GP (Worker3: 15,000 GP)!
        final AccountPoolSlot? picked = service.pickArchiveSlot();
        expect(picked, isNotNull);
        expect(picked!.id, w3.id);
        expect(service.preferredArchiveAccount, '#3 Worker3');

        // Bridge state exposes totals and preferredArchiveAccount.
        final Map<String, dynamic> state = service.toBridgeState();
        expect(state['totalAvailableCredits'], 7000);
        expect(state['totalAvailableGp'], 109000);
        expect(state['preferredArchiveAccount'], '#3 Worker3');

        // Disable Worker3 -> total excludes disabled Worker3, and pickArchiveSlot selects Worker2!
        await service.setAccountEnabled(w3.id, false);
        expect(service.totalAvailableCredits, 6200);
        expect(service.totalAvailableGp, 94000);
        expect(service.pickArchiveSlot()!.id, w2.id);

        // Disable Worker2 as well -> falls back to primary!
        await service.setAccountEnabled(w2.id, false);
        expect(service.pickArchiveSlot()!.id, 'primary');
        expect(service.preferredArchiveAccount, '#1 Main');
      },
    );
  });
}

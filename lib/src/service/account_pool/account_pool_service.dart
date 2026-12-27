import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show Headers, Response;
import 'package:flutter/foundation.dart';
import 'package:get/get.dart' hide Response;
import 'package:path/path.dart' as p;

import '../../consts/eh_consts.dart';
import '../../network/eh_request.dart';
import '../../network/network_route.dart';
import '../../setting/network_setting.dart';
import '../../setting/preference_setting.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../image_route_service.dart';
import '../jh_service.dart';
import '../lan_trust_repository.dart';
import '../log.dart';
import '../path_service.dart';
import '../proxy_core/proxy_exit_checker.dart';
import '../proxy_core/proxy_subscription_service.dart';
import 'account_pool_models.dart';

export 'account_pool_models.dart';

final AccountPoolService accountPoolService = AccountPoolService();

typedef AccountPoolHttpGet =
    Future<({int statusCode, String body, Headers headers})> Function({
      required String url,
      required AccountCookieContext cookieContext,
      required NetworkRoute route,
    });

typedef AccountPoolHttpPost =
    Future<({int statusCode, String body, Headers headers})> Function({
      required String url,
      required Map<String, dynamic> data,
      required AccountCookieContext cookieContext,
      required NetworkRoute route,
    });

/// Multi-Account Pool service supporting up to [maxTotalAccounts] (8) accounts
/// (primary `#1` + pool workers `#2..#8`, or `#1..#8` when primary is not
/// logged in), with:
/// - Permanent fixed slot numbers (deleting never renumbers; adding reuses
///   the lowest free slot in `1..8`).
/// - Encrypted file vault storage (`account-pool-secrets`) completely isolated
///   from the main SQLite config DB and LAN sync.
/// - Strict 1-to-1 IP binding across active routes (`configured`, `direct`,
///   `lane-0..lane-7`): no two accounts are ever bound to the same exit IP.
///   Accounts without an exit IP of their own stay unused.
/// - Per-account daily UTC bonus claiming (Dawn of a New Day) & Credits/GP
///   tracking via each account's own bound route and cookies.
/// - Per-slot 509/429/ban/authExpired isolation with graceful fallback.
class AccountPoolService extends ChangeNotifier
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  AccountPoolService({
    LanSecretStore? vault,
    Directory? dataDirectory,
    DateTime Function()? now,
    AccountPoolHttpGet? httpGetOverride,
    AccountPoolHttpPost? httpPostOverride,
    bool Function()? isPrimaryLoggedInOverride,
    int? Function()? primaryMemberIdOverride,
    String? Function()? primaryUserNameOverride,
    bool Function()? primaryHasIgneousOverride,
    List<AccountRouteCandidate> Function()? routeCandidatesOverride,
    bool Function()? primaryAutoClaimOverride,
  }) : _vaultOverride = vault,
       _dataDirectoryOverride = dataDirectory,
       _now = now ?? DateTime.now,
       _httpGetOverride = httpGetOverride,
       _httpPostOverride = httpPostOverride,
       _isPrimaryLoggedInOverride = isPrimaryLoggedInOverride,
       _primaryMemberIdOverride = primaryMemberIdOverride,
       _primaryUserNameOverride = primaryUserNameOverride,
       _primaryHasIgneousOverride = primaryHasIgneousOverride,
       _routeCandidatesOverride = routeCandidatesOverride,
       _primaryAutoClaimOverride = primaryAutoClaimOverride;

  static const int maxTotalAccounts = 8;
  static const String primaryAccountId = 'primary';

  static const String _indexKey = 'pool-accounts-index';
  static const String _primaryMetaKey = 'primary-account-meta';
  static const String _deletedKey = 'pool-accounts-deleted';
  static String _cookieKey(String id) => 'pool-cookies:$id';

  static const Duration _cooldown509 = Duration(minutes: 30);
  static const Duration _cooldown429 = Duration(minutes: 5);
  static const Duration _cooldownBlankPage = Duration(minutes: 5);
  static const Duration _cooldownBanned = Duration(minutes: 60);

  final LanSecretStore? _vaultOverride;
  final Directory? _dataDirectoryOverride;
  final DateTime Function() _now;
  final AccountPoolHttpGet? _httpGetOverride;
  final AccountPoolHttpPost? _httpPostOverride;
  final bool Function()? _isPrimaryLoggedInOverride;
  final int? Function()? _primaryMemberIdOverride;
  final String? Function()? _primaryUserNameOverride;
  final bool Function()? _primaryHasIgneousOverride;
  final List<AccountRouteCandidate> Function()? _routeCandidatesOverride;
  final bool Function()? _primaryAutoClaimOverride;

  Directory get _dataDirectory =>
      _dataDirectoryOverride ?? pathService.jhLanSecretDir.parent;

  /// Pool account cookies & metadata live ONLY in this encrypted vault.
  /// Never written to SQLite config DB, never logged. LAN sync sends them only
  /// to trusted devices with the account pool permission.
  late final LanSecretStore _vault =
      _vaultOverride ??
      EncryptedFileLanSecretStore(
        directory: Directory(
          p.join(_dataDirectory.path, 'account-pool-secrets'),
        ),
      );

  /// Pool worker records keyed by account `id`.
  final Map<String, _PoolAccountRecord> _poolRecords =
      <String, _PoolAccountRecord>{};

  /// Decrypted in-memory credentials keyed by account `id` (never logged).
  final Map<String, AccountPoolCredentials> _credentials =
      <String, AccountPoolCredentials>{};

  /// Runtime metadata for primary slot `#1` (credits, gp, lastClaimUtcDay, etc.).
  _PrimaryRuntimeState _primaryState = _PrimaryRuntimeState();

  /// Active in-flight request count per account ID for load balancing.
  final Map<String, int> _inFlight = <String, int>{};

  /// Per-slot adaptive concurrency & transient backoff state so a slow or
  /// failing slot throttles independently without dragging down healthy slots.
  final Map<String, _SlotAdaptiveState> _adaptive =
      <String, _SlotAdaptiveState>{};
  int _rrCursor = 0;

  Timer? _initialClaimTimer;
  Timer? _periodicClaimTimer;
  Timer? _periodicQuotaTimer;
  bool _claimingAll = false;
  Future<void>? _loading;

  /// Until the index was read, writing it would replace accounts not seen yet.
  bool _loaded = false;

  /// Index entries whose cookies could not be read. They are written back
  /// unchanged, so that one damaged account never costs any other.
  final List<Object?> _unreadableRecords = <Object?>[];

  /// When accounts were deleted, by member id, so that LAN sync does not bring
  /// them back.
  final Map<int, int> _deletedAt = <int, int>{};

  /// The routes the primary's ordinary site requests may take, see
  /// [primarySiteRoutes].
  List<NetworkRoute>? _primarySiteRoutes;

  bool get isPrimaryLoggedIn =>
      _isPrimaryLoggedInOverride?.call() ?? userSetting.hasLoggedIn();

  int? get _primaryMemberId =>
      _primaryMemberIdOverride?.call() ?? userSetting.ipbMemberId.value;

  String? get _primaryUserName {
    if (_primaryUserNameOverride != null) {
      return _primaryUserNameOverride();
    }
    return userSetting.nickName.value ?? userSetting.userName.value;
  }

  bool get _primaryHasIgneous {
    if (_primaryHasIgneousOverride != null) {
      return _primaryHasIgneousOverride();
    }
    try {
      return ehRequest.cookies.any(
        (Cookie c) =>
            c.name == EHConsts.igneousCookieName &&
            c.value.isNotEmpty &&
            c.value != 'mystery',
      );
    } catch (_) {
      return false;
    }
  }

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..addAll(<JHLifeCircleBean>[
        pathService,
        userSetting,
        ehRequest,
        networkSetting,
        imageRouteService,
        proxySubscriptionService,
      ]);

  @override
  Future<void> doInitBean() async {
    await load();
  }

  @override
  Future<void> doAfterBeanReady() async {
    imageRouteService.addListener(rebindRoutes);
    proxySubscriptionService.addListener(rebindRoutes);
    everAll(<RxInterface<dynamic>>[
      userSetting.ipbMemberId,
      userSetting.userName,
      userSetting.nickName,
    ], (_) => rebindRoutes());
    rebindRoutes();

    _initialClaimTimer?.cancel();
    _initialClaimTimer = Timer(
      const Duration(seconds: 15),
      () => unawaited(claimDailyBonusAll()),
    );
    _periodicClaimTimer?.cancel();
    _periodicClaimTimer = Timer.periodic(
      const Duration(minutes: 15),
      (_) => unawaited(claimDailyBonusAll()),
    );
    _periodicQuotaTimer?.cancel();
    _periodicQuotaTimer = Timer.periodic(
      const Duration(hours: 2),
      (_) {
        if (_poolRecords.isNotEmpty) {
          unawaited(refreshAll());
        }
      },
    );
  }

  @override
  void dispose() {
    _initialClaimTimer?.cancel();
    _periodicClaimTimer?.cancel();
    _periodicQuotaTimer?.cancel();
    super.dispose();
  }

  /// Loads persisted pool accounts, encrypted cookies, and primary metadata.
  /// A failed read is tried again by the next call.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final String? rawIndex = await _vault.read(_indexKey);
      for (final Object? item in _decodeList(rawIndex)) {
        await _loadRecord(item);
      }
      final Object? deleted = _decode(await _vault.read(_deletedKey));
      if (deleted is Map) {
        deleted.forEach((Object? key, Object? value) {
          final int? memberId = int.tryParse('$key');
          if (memberId != null && value is int) {
            _deletedAt[memberId] = value;
          }
        });
      }
      _primaryState =
          _PrimaryRuntimeState.fromJson(
            _decode(await _vault.read(_primaryMetaKey)),
          ) ??
          _primaryState;
      _loaded = true;
    } on Object catch (e) {
      log.warning('[AccountPool] load failed: ${e.runtimeType}');
      _poolRecords.clear();
      _credentials.clear();
      _unreadableRecords.clear();
      _loading = null;
    }
    rebindRoutes();
  }

  Future<void> _loadRecord(Object? item) async {
    try {
      final _PoolAccountRecord? record = _PoolAccountRecord.fromJson(item);
      if (record == null) {
        return;
      }
      final String? rawCreds = await _vault.read(_cookieKey(record.id));
      if (rawCreds == null || rawCreds.isEmpty) {
        return;
      }
      final AccountPoolCredentials? creds = AccountPoolCredentials.fromJson(
        jsonDecode(rawCreds),
      );
      if (creds == null) {
        throw const FormatException('Invalid credentials');
      }
      _poolRecords[record.id] = record;
      _credentials[record.id] = creds;
    } on FormatException {
      _keepUnreadable(item);
    } on TypeError {
      _keepUnreadable(item);
    }
  }

  void _keepUnreadable(Object? item) {
    log.warning('[AccountPool] one account could not be read');
    _unreadableRecords.add(item);
  }

  static Object? _decode(String? raw) {
    try {
      return raw == null || raw.isEmpty ? null : jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  static List<Object?> _decodeList(String? raw) {
    final Object? decoded = _decode(raw);
    return decoded is List ? decoded : const <Object?>[];
  }

  // ---------------------------------------------------------------------------
  // Public Read-Only Views
  // ---------------------------------------------------------------------------

  /// All accounts sorted by permanent [AccountPoolSlot.slotNumber] (`#1..#8`).
  List<AccountPoolSlot> get slots {
    _clearExpiredCooldowns();
    final List<AccountPoolSlot> result = <AccountPoolSlot>[];
    if (isPrimaryLoggedIn) {
      result.add(_buildPrimarySlot());
    }
    final List<_PoolAccountRecord> sortedPool =
        _poolRecords.values.toList()
          ..sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
    for (final _PoolAccountRecord rec in sortedPool) {
      result.add(_buildPoolSlot(rec));
    }
    result.sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
    return List<AccountPoolSlot>.unmodifiable(result);
  }

  int get totalCount => slots.length;

  int get enabledCount => slots.where((AccountPoolSlot s) => s.enabled).length;

  int get activeCount =>
      slots.where((AccountPoolSlot s) => s.isUsableNow).length;

  /// Sum of known Credits across all enabled accounts in the pool.
  int get totalAvailableCredits {
    int sum = 0;
    for (final AccountPoolSlot slot in slots) {
      if (slot.enabled && slot.credits != null && slot.credits! > 0) {
        sum += slot.credits!;
      }
    }
    return sum;
  }

  /// Sum of known GP across all enabled accounts in the pool.
  int get totalAvailableGp {
    int sum = 0;
    for (final AccountPoolSlot slot in slots) {
      if (slot.enabled && slot.gp != null && slot.gp! > 0) {
        sum += slot.gp!;
      }
    }
    return sum;
  }

  /// Selects the best account slot for an Archive Download.
  ///
  /// Priority: ALWAYS prefers enabled, active non-primary worker pool accounts
  /// over the primary account (picking the worker with sufficient GP or the
  /// highest GP), falling back to the primary account only when no worker
  /// account is available/eligible.
  AccountPoolSlot? pickArchiveSlot({
    int requiredGp = 0,
    bool requireEx = false,
    Set<String> excludeAccountIds = const <String>{},
  }) {
    rebindRoutes();
    _clearExpiredCooldowns();
    final List<AccountPoolSlot> eligible = <AccountPoolSlot>[
      for (final AccountPoolSlot slot in slots)
        if (slot.isUsableNow &&
            !excludeAccountIds.contains(slot.id) &&
            (!requireEx || slot.hasIgneous))
          slot,
    ];
    if (eligible.isEmpty) {
      return null;
    }

    final List<AccountPoolSlot> workers =
        eligible.where((AccountPoolSlot s) => !s.isPrimary).toList();
    if (workers.isNotEmpty) {
      if (requiredGp > 0) {
        final List<AccountPoolSlot> enoughGp =
            workers
                .where((AccountPoolSlot s) => (s.gp ?? 0) >= requiredGp)
                .toList();
        if (enoughGp.isNotEmpty) {
          enoughGp.sort(_compareByHighestGpThenSlot);
          return enoughGp.first;
        }
      }
      workers.sort(_compareByHighestGpThenSlot);
      return workers.first;
    }

    return eligible.first;
  }

  int _compareByHighestGpThenSlot(AccountPoolSlot a, AccountPoolSlot b) {
    final int gpCmp = (b.gp ?? -1).compareTo(a.gp ?? -1);
    return gpCmp != 0 ? gpCmp : a.slotNumber.compareTo(b.slotNumber);
  }

  /// Acquires an [AccountLease] for an Archive Download following
  /// [pickArchiveSlot] priority (pool workers first, primary fallback).
  AccountLease? acquireArchiveSlot({
    int requiredGp = 0,
    bool requireEx = false,
    Set<String> excludeAccountIds = const <String>{},
  }) {
    final AccountPoolSlot? slot = pickArchiveSlot(
      requiredGp: requiredGp,
      requireEx: requireEx,
      excludeAccountIds: excludeAccountIds,
    );
    if (slot == null) {
      return null;
    }
    _inFlight[slot.id] = (_inFlight[slot.id] ?? 0) + 1;
    return AccountLease(
      accountId: slot.id,
      slotNumber: slot.slotNumber,
      isPrimary: slot.isPrimary,
      boundRoute: _parseNetworkRoute(slot.boundRouteId),
      cookieContext: slot.isPrimary ? null : _cookieContextFor(slot.id),
    );
  }

  /// Acquires an [AccountLease] pinned to a specific [accountId] if usable.
  AccountLease? acquireSlotById(String accountId) {
    final AccountPoolSlot? slot = slotById(accountId);
    if (slot == null || !slot.isUsableNow) {
      return null;
    }
    _inFlight[slot.id] = (_inFlight[slot.id] ?? 0) + 1;
    return AccountLease(
      accountId: slot.id,
      slotNumber: slot.slotNumber,
      isPrimary: slot.isPrimary,
      boundRoute: _parseNetworkRoute(slot.boundRouteId),
      cookieContext: slot.isPrimary ? null : _cookieContextFor(slot.id),
    );
  }

  /// Human-readable label of the account slot that will be used first for
  /// Archive Downloads (e.g. `"#2 Bob"` or `"#1 主账号"`).
  String? get preferredArchiveAccount => pickArchiveSlot()?.displayLabel;

  AccountPoolSlot? slotById(String id) {
    for (final AccountPoolSlot slot in slots) {
      if (slot.id == id) {
        return slot;
      }
    }
    return null;
  }

  AccountPoolSlot? assignedAccountForRouteId(String routeId) {
    for (final AccountPoolSlot slot in slots) {
      if (slot.enabled && slot.boundRouteId == routeId) {
        return slot;
      }
    }
    return null;
  }

  AccountPoolSlot? assignedAccountForNodeName(String nodeName) {
    for (final AccountPoolSlot slot in slots) {
      if (slot.enabled && slot.boundNodeName == nodeName) {
        return slot;
      }
    }
    return null;
  }

  String? assignedAccountLabelForRouteId(String routeId) =>
      assignedAccountForRouteId(routeId)?.displayLabel;

  String? assignedAccountLabelForNodeName(String nodeName) =>
      assignedAccountForNodeName(nodeName)?.displayLabel;

  /// Snapshot JSON payload for `account.getAccountPool`.
  Map<String, dynamic> toBridgeState() {
    final List<AccountPoolSlot> current = slots;
    return <String, dynamic>{
      'maxAccounts': maxTotalAccounts,
      'totalCount': current.length,
      'enabledCount': current.where((AccountPoolSlot s) => s.enabled).length,
      'activeCount': current.where((AccountPoolSlot s) => s.isUsableNow).length,
      'totalAvailableCredits': totalAvailableCredits,
      'totalAvailableGp': totalAvailableGp,
      'preferredArchiveAccount': preferredArchiveAccount,
      'accounts': current.map((AccountPoolSlot s) => s.toBridgeJson()).toList(),
    };
  }

  // ---------------------------------------------------------------------------
  // Slot Management (Max 8, Permanent Fixed Slot Numbers 1..8)
  // ---------------------------------------------------------------------------

  /// Adds a pool worker account by cookies (or updates cookies if the same
  /// `ipb_member_id` already exists in the pool).
  ///
  /// Throws [AccountPoolException] on invalid cookies, primary duplicate, or
  /// when the 8-account cap is reached.
  Future<AccountPoolSlot> addAccountByCookies(
    Object? rawCookies, {
    String? userName,
    bool fetchProfile = true,
  }) async {
    final List<Cookie> parsedCookies = AccountPoolParsers.parseCookiesInput(
      rawCookies,
    );
    final AccountPoolCredentials? creds = AccountPoolCredentials.fromCookies(
      parsedCookies,
    );
    if (creds == null) {
      throw const AccountPoolException(
        'invalidCookies',
        'Cookies must include valid ipb_member_id and ipb_pass_hash',
      );
    }
    await load();
    if (!_loaded) {
      throw const AccountPoolException(
        'storageFailed',
        'The saved accounts could not be read, try again later',
      );
    }

    if (isPrimaryLoggedIn && _primaryMemberId == creds.ipbMemberId) {
      throw const AccountPoolException(
        'duplicatePrimary',
        'This account is already signed in as the primary account (#1)',
      );
    }

    // If the same memberId is already in the pool, update its cookies in place
    // without changing its permanent slot number.
    for (final _PoolAccountRecord existing in _poolRecords.values) {
      if (existing.ipbMemberId == creds.ipbMemberId) {
        _credentials[existing.id] = creds;
        if (userName != null && userName.trim().isNotEmpty) {
          existing.userName = userName.trim();
        }
        existing.authExpired = false;
        existing.banned = false;
        existing.cooldownUntilMs = null;
        existing.updatedAt = _nowMs;
        await _persistCredentials(existing.id, creds);
        await _persistIndex();
        rebindRoutes();
        notifyListeners();
        if (fetchProfile && existing.boundRouteId != null) {
          unawaited(_refreshQuietly(existing.id));
        }
        return _buildPoolSlot(existing);
      }
    }

    final int? slotNumber = _allocateLowestFreeSlot();
    if (slotNumber == null) {
      throw const AccountPoolException(
        'poolFull',
        'Account pool is full (maximum $maxTotalAccounts accounts)',
      );
    }

    final String id = 'pool_${creds.ipbMemberId}';
    final _PoolAccountRecord record = _PoolAccountRecord(
      id: id,
      slotNumber: slotNumber,
      ipbMemberId: creds.ipbMemberId,
      userName:
          (userName != null && userName.trim().isNotEmpty)
              ? userName.trim()
              : null,
      enabled: true,
      updatedAt: _nowMs,
    );

    _poolRecords[id] = record;
    _credentials[id] = creds;
    await _forgetDeletion(creds.ipbMemberId);
    await _persistCredentials(id, creds);
    await _persistIndex();
    rebindRoutes();
    notifyListeners();

    log.info(
      '[AccountPool] added slot #${record.slotNumber} (memberId=${record.ipbMemberId}, hasIgneous=${creds.hasIgneous})',
    );

    if (fetchProfile && record.boundRouteId != null) {
      try {
        return await refreshAccount(id);
      } catch (_) {
        // Best-effort profile refresh; return the added slot even if offline.
      }
    }
    return _buildPoolSlot(record);
  }

  /// Removes a pool worker account. Never renumbers remaining accounts.
  Future<void> removeAccount(String id) async {
    if (id == primaryAccountId) {
      throw const AccountPoolException(
        'cannotModifyPrimary',
        'Primary account (#1) must be managed via primary logout',
      );
    }
    final _PoolAccountRecord? removed = _poolRecords.remove(id);
    if (removed == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    _deletedAt[removed.ipbMemberId] = _nowMs;
    _forgetRuntime(id);
    await _persistDeletions();
    await _persistIndex();
    await _vault.delete(_cookieKey(id));
    rebindRoutes();
    notifyListeners();
    log.info('[AccountPool] removed slot #${removed.slotNumber}');
  }

  /// Enables or disables a pool worker account. Disabling releases its bound
  /// route so another enabled account can claim it.
  Future<AccountPoolSlot> setAccountEnabled(String id, bool enabled) async {
    if (id == primaryAccountId) {
      throw const AccountPoolException(
        'cannotModifyPrimary',
        'Primary account (#1) cannot be disabled from the pool',
      );
    }
    final _PoolAccountRecord? record = _poolRecords[id];
    if (record == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    if (record.enabled != enabled) {
      record.enabled = enabled;
      record.updatedAt = _nowMs;
      if (!enabled) {
        record.boundRouteId = null;
        record.boundNodeName = null;
        record.boundExitIp = null;
      }
      await _persistIndex();
      rebindRoutes();
      notifyListeners();
    }
    return _buildPoolSlot(record);
  }

  int? _allocateLowestFreeSlot() {
    final Set<int> used = <int>{
      if (isPrimaryLoggedIn) 1,
      for (final _PoolAccountRecord rec in _poolRecords.values) rec.slotNumber,
    };
    for (int slot = 1; slot <= maxTotalAccounts; slot++) {
      if (!used.contains(slot)) {
        return slot;
      }
    }
    return null;
  }

  int get _nowMs => _now().millisecondsSinceEpoch;

  void _forgetRuntime(String id) {
    _credentials.remove(id);
    _inFlight.remove(id);
    _adaptive.remove(id);
  }

  /// Applies a changed primary login: its runtime state starts fresh, and an
  /// account is never both the primary and a worker.
  void _reconcilePrimary() {
    final int? memberId = isPrimaryLoggedIn ? _primaryMemberId : null;
    if (!_loaded || !isPrimaryLoggedIn) {
      return;
    }
    if (memberId != null && _primaryState.memberId != memberId) {
      if (_primaryState.memberId != null) {
        _primaryState = _PrimaryRuntimeState();
        _adaptive.remove(primaryAccountId);
      }
      _primaryState.memberId = memberId;
      unawaited(_quietly(_persistPrimaryMeta));
    }
    bool changed = false;
    for (final _PoolAccountRecord rec in _poolRecords.values.toList()) {
      if (rec.ipbMemberId == memberId) {
        _poolRecords.remove(rec.id);
        _forgetRuntime(rec.id);
        unawaited(_quietly(() => _vault.delete(_cookieKey(rec.id))));
        changed = true;
      }
    }
    // Slot #1 belongs to the primary. With eight workers the moved one takes
    // the extra number after the last.
    for (final _PoolAccountRecord rec in _poolRecords.values) {
      if (rec.slotNumber == 1) {
        final Set<int> used = <int>{
          for (final _PoolAccountRecord other in _poolRecords.values)
            other.slotNumber,
        };
        rec.slotNumber = List<int>.generate(
          maxTotalAccounts,
          (int i) => i + 2,
        ).firstWhere((int slot) => !used.contains(slot));
        changed = true;
      }
    }
    if (changed) {
      unawaited(_quietly(_persistIndex));
    }
  }

  Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (e) {
      log.warning('[AccountPool] background task failed: ${e.runtimeType}');
    }
  }

  Future<void> _refreshQuietly(String id) =>
      _quietly(() async => refreshAccount(id));

  // ---------------------------------------------------------------------------
  // 1-to-1 IP Binding (Stickiness + Exit IP Exclusivity)
  // ---------------------------------------------------------------------------

  /// Recomputes 1-to-1 bindings between enabled accounts and active routes.
  ///
  /// Guarantees:
  /// 1. Two accounts are NEVER bound to the same `routeId` or the same
  ///    normalized `exitKey(exitIp)`.
  /// 2. The primary goes first. While its own exit IP is unknown no worker is
  ///    bound, since any of them might share it.
  /// 3. Workers keep their route while it is active and free, and otherwise
  ///    get another one. Those left over stay unused (status `noRoute`).
  void rebindRoutes([List<AccountRouteCandidate>? candidatesOverride]) {
    _reconcilePrimary();
    final List<AccountRouteCandidate> candidates =
        candidatesOverride ??
        _routeCandidatesOverride?.call() ??
        _collectLiveRouteCandidates();
    final List<AccountRouteCandidate> known = <AccountRouteCandidate>[
      for (final AccountRouteCandidate c in candidates)
        if (c.exitIp?.isNotEmpty ?? false) c,
    ];
    final String beforeSnapshot = _bindingFingerprint();

    final Set<String> usedRouteIds = <String>{};
    final Set<String> usedExitKeys = <String>{};
    bool isFree(AccountRouteCandidate c) =>
        !usedRouteIds.contains(c.routeId) &&
        !usedExitKeys.contains(exitKey(c.exitIp!));
    void take(AccountRouteCandidate c) {
      usedRouteIds.add(c.routeId);
      usedExitKeys.add(exitKey(c.exitIp!));
    }

    final List<_PoolAccountRecord> enabledPool =
        _poolRecords.values
            .where((_PoolAccountRecord r) => r.enabled)
            .toList()
          ..sort((a, b) => a.slotNumber.compareTo(b.slotNumber));

    bool primaryIpUnknown = false;
    if (isPrimaryLoggedIn) {
      final Set<String?> heldByWorkers = <String?>{
        for (final _PoolAccountRecord rec in enabledPool) rec.boundRouteId,
      };
      final AccountRouteCandidate? chosen =
          known
              .where((c) => c.routeId == _primaryState.boundRouteId)
              .firstOrNull ??
          known.where((c) => !heldByWorkers.contains(c.routeId)).firstOrNull ??
          known.firstOrNull;
      if (chosen != null) {
        take(chosen);
      }
      primaryIpUnknown = chosen == null;
      final AccountRouteCandidate? bound = chosen ?? candidates.firstOrNull;
      _primaryState
        ..boundRouteId = bound?.routeId ?? NetworkRoute.configured.id
        ..boundNodeName = bound?.nodeName
        ..boundExitIp = bound?.exitIp;
    } else {
      _primaryState
        ..boundRouteId = null
        ..boundNodeName = null
        ..boundExitIp = null;
    }

    final Map<String, AccountRouteCandidate> assigned =
        <String, AccountRouteCandidate>{};
    if (!primaryIpUnknown) {
      for (final _PoolAccountRecord rec in enabledPool) {
        final AccountRouteCandidate? previous =
            known.where((c) => c.routeId == rec.boundRouteId).firstOrNull;
        if (previous != null && isFree(previous)) {
          take(previous);
          assigned[rec.id] = previous;
        }
      }
      for (final _PoolAccountRecord rec in enabledPool) {
        if (assigned.containsKey(rec.id)) {
          continue;
        }
        final AccountRouteCandidate? next = known.where(isFree).firstOrNull;
        if (next == null) {
          break;
        }
        take(next);
        assigned[rec.id] = next;
      }
    }
    for (final _PoolAccountRecord rec in _poolRecords.values) {
      final AccountRouteCandidate? route = assigned[rec.id];
      rec.boundRouteId = route?.routeId;
      rec.boundNodeName = route?.nodeName;
      rec.boundExitIp = route?.exitIp;
    }

    // What no worker holds is left for the primary to fall back to.
    _primarySiteRoutes =
        !isPrimaryLoggedIn || assigned.isEmpty
            ? null
            : <NetworkRoute>[
              _parseNetworkRoute(_primaryState.boundRouteId),
              for (final AccountRouteCandidate c in known)
                if (isFree(c)) c.route,
            ];

    if (_bindingFingerprint() != beforeSnapshot) {
      notifyListeners();
    }
  }

  /// The routes the primary's ordinary site requests may take, its own first.
  /// Null while no worker holds a route, so that nothing needs protecting.
  List<NetworkRoute>? get primarySiteRoutes => _primarySiteRoutes;

  /// Whether a worker could serve an image page or download right now.
  bool hasUsableWorker({required bool requireEx}) => slots.any(
    (AccountPoolSlot slot) =>
        !slot.isPrimary && slot.isUsableNow && (!requireEx || slot.hasIgneous),
  );

  /// The account's current route; it may have changed since the last request.
  NetworkRoute _routeOf(String id) {
    rebindRoutes();
    final String? routeId = slotById(id)?.boundRouteId;
    if (routeId == null) {
      throw const AccountPoolException(
        'noRoute',
        'Account has no bound route available',
      );
    }
    return _parseNetworkRoute(routeId);
  }

  List<AccountRouteCandidate> _collectLiveRouteCandidates() {
    final List<AccountRouteCandidate> list = <AccountRouteCandidate>[];
    final Set<String> seenIds = <String>{};

    // 1. Active local routes from ImageRouteService plan.
    for (final NetworkRoute route in imageRouteService.plan.local) {
      if (!seenIds.add(route.id)) {
        continue;
      }
      final ProxyNodeResult? res = imageRouteService.results[route];
      list.add(
        AccountRouteCandidate(
          route: route,
          nodeName: null,
          exitIp: res?.exitIp,
          isProxyLane: false,
        ),
      );
    }

    // 2. Active proxy lanes (`lane-0`..`lane-7`) from ProxySubscriptionService.
    for (final lane in proxySubscriptionService.activeLaneRoutes) {
      if (!seenIds.add(lane.route.id)) {
        continue;
      }
      list.add(
        AccountRouteCandidate(
          route: lane.route,
          nodeName: lane.nodeName,
          exitIp: lane.exitIp,
          isProxyLane: true,
        ),
      );
    }

    return list;
  }

  String _bindingFingerprint() {
    final StringBuffer buf = StringBuffer();
    buf.write(
      'p:${_primaryState.boundRouteId}:${_primaryState.boundNodeName}:${_primaryState.boundExitIp}|',
    );
    final List<_PoolAccountRecord> sorted =
        _poolRecords.values.toList()
          ..sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
    for (final _PoolAccountRecord r in sorted) {
      buf.write(
        '${r.slotNumber}:${r.boundRouteId}:${r.boundNodeName}:${r.boundExitIp}|',
      );
    }
    return buf.toString();
  }

  // ---------------------------------------------------------------------------
  // Slot Leasing & Per-Slot Failure Isolation
  // ---------------------------------------------------------------------------

  /// Acquires an eligible account slot pinned to its bound route for a `/s/...`
  /// or gallery download request.
  ///
  /// - Only selects enabled, active, bound slots (and with `hasIgneous == true`
  ///   when [requireEx] is true).
  /// - Balances load across eligible slots (least in-flight, tie-broken by
  ///   round-robin).
  /// - Gracefully falls back to primary if no pool slot is eligible.
  AccountLease? acquireSlot({
    required bool requireEx,
    Set<String> excludeAccountIds = const <String>{},
  }) {
    rebindRoutes();
    _clearExpiredCooldowns();
    final List<AccountPoolSlot> eligible = <AccountPoolSlot>[
      for (final AccountPoolSlot slot in slots)
        if (slot.isUsableNow &&
            !excludeAccountIds.contains(slot.id) &&
            (!requireEx || slot.hasIgneous))
          slot,
    ];

    if (eligible.isEmpty) {
      // Graceful fallback to primary if primary is logged in and not excluded
      // or hard-failed.
      if (isPrimaryLoggedIn && !excludeAccountIds.contains(primaryAccountId)) {
        final AccountPoolSlot primary = _buildPrimarySlot();
        if (primary.status == AccountPoolStatus.active &&
            (!requireEx || primary.hasIgneous)) {
          _inFlight[primary.id] = (_inFlight[primary.id] ?? 0) + 1;
          return AccountLease(
            accountId: primary.id,
            slotNumber: primary.slotNumber,
            isPrimary: true,
            boundRoute: _parseNetworkRoute(primary.boundRouteId),
            cookieContext: null,
          );
        }
      }
      return null;
    }

    // Filter out slots currently under per-slot transient adaptive backoff or
    // at their adaptive concurrency ceiling when other healthy slots exist.
    final int nowMs = _now().millisecondsSinceEpoch;
    final List<AccountPoolSlot> unthrottled = <AccountPoolSlot>[
      for (final AccountPoolSlot slot in eligible)
        if (_isSlotWithinAdaptiveBudget(slot.id, nowMs)) slot,
    ];
    final List<AccountPoolSlot> pool =
        unthrottled.isNotEmpty ? unthrottled : eligible;

    // Pick least in-flight (with adaptive latency tie-break), then round-robin.
    final int len = pool.length;
    final int start = _rrCursor % len;
    AccountPoolSlot best = pool[start];
    double bestScore = _slotLoadScore(best.id);
    for (int offset = 1; offset < len; offset++) {
      final AccountPoolSlot candidate = pool[(start + offset) % len];
      final double score = _slotLoadScore(candidate.id);
      if (score < bestScore) {
        best = candidate;
        bestScore = score;
      }
    }
    _rrCursor = (_rrCursor + 1) % 1000000;
    _inFlight[best.id] = (_inFlight[best.id] ?? 0) + 1;

    return AccountLease(
      accountId: best.id,
      slotNumber: best.slotNumber,
      isPrimary: best.isPrimary,
      boundRoute: _parseNetworkRoute(best.boundRouteId),
      cookieContext: best.isPrimary ? null : _cookieContextFor(best.id),
    );
  }

  bool _isSlotWithinAdaptiveBudget(String accountId, int nowMs) {
    final _SlotAdaptiveState? state = _adaptive[accountId];
    if (state == null) {
      return true;
    }
    if (state.backoffUntilMs != null && state.backoffUntilMs! > nowMs) {
      return false;
    }
    final int load = _inFlight[accountId] ?? 0;
    return load < state.concurrencyLimit;
  }

  double _slotLoadScore(String accountId) {
    final int load = _inFlight[accountId] ?? 0;
    final _SlotAdaptiveState? state = _adaptive[accountId];
    final double latencyPenalty =
        state?.ewmaLatencyMs != null ? (state!.ewmaLatencyMs! / 10000.0) : 0.0;
    return load.toDouble() + latencyPenalty;
  }

  /// Records a successful request on [accountId] to update its independent
  /// adaptive concurrency and latency EWMA.
  void reportSlotSuccess(String accountId, {Duration? elapsed}) {
    final _SlotAdaptiveState state = _adaptive.putIfAbsent(
      accountId,
      _SlotAdaptiveState.new,
    );
    state.consecutiveFailures = 0;
    state.backoffUntilMs = null;
    if (state.concurrencyLimit < _SlotAdaptiveState.defaultMaxConcurrency) {
      state.concurrencyLimit++;
    }
    if (elapsed != null && elapsed > Duration.zero) {
      final double ms = elapsed.inMilliseconds.toDouble();
      state.ewmaLatencyMs =
          state.ewmaLatencyMs == null
              ? ms
              : state.ewmaLatencyMs! * 0.7 + ms * 0.3;
    }
  }

  /// Records a transient network/timeout failure on [accountId], throttling
  /// ONLY this slot with exponential backoff (2s..32s) and reduced concurrency
  /// without affecting any other slot.
  void reportSlotTransientError(String accountId) {
    final _SlotAdaptiveState state = _adaptive.putIfAbsent(
      accountId,
      _SlotAdaptiveState.new,
    );
    state.consecutiveFailures++;
    state.concurrencyLimit =
        (state.concurrencyLimit ~/ 2).clamp(
          1,
          _SlotAdaptiveState.defaultMaxConcurrency,
        );
    final int shift = (state.consecutiveFailures - 1).clamp(0, 4);
    final Duration backoff = Duration(seconds: 2 << shift);
    state.backoffUntilMs = _now().add(backoff).millisecondsSinceEpoch;
  }

  /// Exposes a slot's current adaptive concurrency limit (for diagnostics/tests).
  int adaptiveConcurrencyLimitFor(String accountId) =>
      _adaptive[accountId]?.concurrencyLimit ??
      _SlotAdaptiveState.defaultMaxConcurrency;

  /// Releases an [AccountLease] acquired via [acquireSlot].
  void releaseSlot(AccountLease lease) {
    final int current = _inFlight[lease.accountId] ?? 0;
    if (current <= 1) {
      _inFlight.remove(lease.accountId);
    } else {
      _inFlight[lease.accountId] = current - 1;
    }
  }

  /// Isolates a 509 / 429 / ban / authExpired failure to ONLY [accountId].
  Future<void> reportSlotFailure(
    String accountId,
    AccountFailureKind kind, {
    Duration? cooldownOverride,
  }) async {
    final DateTime now = _now();
    if (accountId == primaryAccountId) {
      switch (kind) {
        case AccountFailureKind.limit509:
          _primaryState.cooldownUntilMs =
              now.add(cooldownOverride ?? _cooldown509).millisecondsSinceEpoch;
        case AccountFailureKind.rateLimit429:
          _primaryState.cooldownUntilMs =
              now.add(cooldownOverride ?? _cooldown429).millisecondsSinceEpoch;
        case AccountFailureKind.blankPage:
          _primaryState.cooldownUntilMs =
              now
                  .add(cooldownOverride ?? _cooldownBlankPage)
                  .millisecondsSinceEpoch;
        case AccountFailureKind.banned:
          _primaryState.banned = true;
          _primaryState.cooldownUntilMs =
              now
                  .add(cooldownOverride ?? _cooldownBanned)
                  .millisecondsSinceEpoch;
        case AccountFailureKind.authExpired:
          _primaryState.authExpired = true;
          _primaryState.cooldownUntilMs = null;
      }
      await _persistPrimaryMeta();
      notifyListeners();
      log.warning('[AccountPool] primary slot #1 isolated: ${kind.name}');
      return;
    }

    final _PoolAccountRecord? record = _poolRecords[accountId];
    if (record == null) {
      return;
    }
    switch (kind) {
      case AccountFailureKind.limit509:
        record.cooldownUntilMs =
            now.add(cooldownOverride ?? _cooldown509).millisecondsSinceEpoch;
      case AccountFailureKind.rateLimit429:
        record.cooldownUntilMs =
            now.add(cooldownOverride ?? _cooldown429).millisecondsSinceEpoch;
      case AccountFailureKind.blankPage:
        record.cooldownUntilMs =
            now
                .add(cooldownOverride ?? _cooldownBlankPage)
                .millisecondsSinceEpoch;
      case AccountFailureKind.banned:
        record.banned = true;
        record.cooldownUntilMs =
            now.add(cooldownOverride ?? _cooldownBanned).millisecondsSinceEpoch;
      case AccountFailureKind.authExpired:
        record.authExpired = true;
        record.cooldownUntilMs = null;
    }
    await _persistIndex();
    notifyListeners();
    log.warning(
      '[AccountPool] slot #${record.slotNumber} isolated: ${kind.name}',
    );
  }

  /// Clears cooldown/ban/authExpired state on [accountId].
  Future<void> clearSlotError(String accountId) async {
    if (accountId == primaryAccountId) {
      _primaryState.cooldownUntilMs = null;
      _primaryState.banned = false;
      _primaryState.authExpired = false;
      await _persistPrimaryMeta();
      notifyListeners();
      return;
    }
    final _PoolAccountRecord? record = _poolRecords[accountId];
    if (record == null) {
      return;
    }
    record.cooldownUntilMs = null;
    record.banned = false;
    record.authExpired = false;
    await _persistIndex();
    notifyListeners();
  }

  void _clearExpiredCooldowns() {
    final int nowMs = _now().millisecondsSinceEpoch;
    if (_primaryState.cooldownUntilMs != null &&
        _primaryState.cooldownUntilMs! <= nowMs) {
      _primaryState.cooldownUntilMs = null;
      _primaryState.banned = false;
    }
    for (final _PoolAccountRecord rec in _poolRecords.values) {
      if (rec.cooldownUntilMs != null && rec.cooldownUntilMs! <= nowMs) {
        rec.cooldownUntilMs = null;
        rec.banned = false;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Daily Bonus Claim (Dawn of a New Day) & Credits / GP Refresh
  // ---------------------------------------------------------------------------

  /// Toggles per-account automatic Credits -> GP exchange. Works for both the
  /// primary account (`#1`) and pool worker accounts (`#2..#8`).
  Future<AccountPoolSlot> setAutoExchangeCreditsToGp(
    String id,
    bool enabled,
  ) async {
    if (id == primaryAccountId) {
      if (!isPrimaryLoggedIn) {
        throw const AccountPoolException(
          'notFound',
          'Primary account is not logged in',
        );
      }
      _primaryState.autoExchangeCreditsToGp = enabled;
      await _persistPrimaryMeta();
      notifyListeners();
      return _buildPrimarySlot();
    }
    final _PoolAccountRecord? record = _poolRecords[id];
    if (record == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    record
      ..autoExchangeCreditsToGp = enabled
      ..updatedAt = _now().millisecondsSinceEpoch;
    await _persistIndex();
    notifyListeners();
    return _buildPoolSlot(record);
  }

  /// Exchanges an account's available Credits into GP on `exchange.php?t=gp`
  /// at the current lowest Ask price using ONLY that account's own bound route
  /// and isolated cookies.
  Future<GpExchangeResult> exchangeCreditsToGp(
    String id, {
    bool force = false,
  }) async {
    final AccountPoolSlot? slot = slotById(id);
    if (slot == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    if (slot.boundRouteId == null) {
      throw const AccountPoolException(
        'noRoute',
        'Account has no bound route available',
      );
    }

    final AccountCookieContext cookieCtx = _cookieContextFor(id);

    // 1. GET exchange.php?t=gp to read live balances, lowest Ask, and form fields.
    final ({int statusCode, String body, Headers headers}) getResp =
        await _sendSlotGet(
          url: EHConsts.EExchange,
          cookieContext: cookieCtx,
          route: _routeOf(id),
        );
    if (await _reportBadPage(id, getResp.body)) {
      return const GpExchangeResult(
        exchanged: false,
        boughtKgp: 0,
        message: 'Account unavailable or authentication expired',
      );
    }

    final GpExchangePageInfo info = AccountPoolParsers.parseGpExchangePage(
      getResp.body,
    );
    await _applyBalances(id, credits: info.credits, gp: info.gp);

    final int? credits = info.credits;
    final int? askPrice = info.lowestAskCreditsPerKgp;
    if (credits == null || askPrice == null || askPrice <= 0) {
      notifyListeners();
      return GpExchangeResult(
        exchanged: false,
        boughtKgp: 0,
        askPricePerKgp: askPrice,
        creditsAfter: credits,
        gpAfter: info.gp,
        message: 'Unable to determine Credits balance or Ask price',
      );
    }

    final int count = credits ~/ askPrice;
    if (count < 1) {
      notifyListeners();
      return GpExchangeResult(
        exchanged: false,
        boughtKgp: 0,
        askPricePerKgp: askPrice,
        creditsAfter: credits,
        gpAfter: info.gp,
        message: 'Insufficient Credits for 1 kGP (need $askPrice, have $credits)',
      );
    }

    // 2. POST #buyform with lowest Ask price and max affordable kGP count.
    final Map<String, dynamic> formData = <String, dynamic>{
      ...info.buyFormFields,
      'bid': askPrice.toString(),
      'count': count.toString(),
      'submit':
          (info.buyFormFields['submit']?.isNotEmpty == true)
              ? info.buyFormFields['submit']!
              : 'Buy GP',
    };

    final ({int statusCode, String body, Headers headers}) postResp =
        await _sendSlotPost(
          url: EHConsts.EExchange,
          data: formData,
          cookieContext: cookieCtx,
          route: _routeOf(id),
        );
    if (await _reportBadPage(id, postResp.body)) {
      return GpExchangeResult(
        exchanged: false,
        boughtKgp: 0,
        askPricePerKgp: askPrice,
        message: 'Account unavailable or authentication expired',
      );
    }

    // 3. Re-parse updated Credits & GP from POST response (fallback to GET).
    ({int? credits, int? gp}) updated = AccountPoolParsers.parseCreditsAndGp(
      postResp.body,
    );
    if (updated.credits == null && updated.gp == null) {
      try {
        final ({int statusCode, String body, Headers headers}) afterResp =
            await _sendSlotGet(
              url: EHConsts.EExchange,
              cookieContext: cookieCtx,
              route: _routeOf(id),
            );
        updated = AccountPoolParsers.parseCreditsAndGp(afterResp.body);
      } catch (_) {}
    }

    final int? creditsAfter = updated.credits ?? (credits - count * askPrice);
    final int? gpAfter =
        updated.gp ?? (info.gp != null ? info.gp! + count * 1000 : null);
    await _applyBalances(id, credits: creditsAfter, gp: gpAfter);
    notifyListeners();

    log.info(
      '[AccountPool] slot #${slot.slotNumber} exchanged ${count * askPrice} Credits -> ${count}k GP @ $askPrice Credits/kGP',
    );
    return GpExchangeResult(
      exchanged: true,
      boughtKgp: count,
      askPricePerKgp: askPrice,
      creditsAfter: creditsAfter,
      gpAfter: gpAfter,
    );
  }

  Future<void> _applyBalances(
    String id, {
    int? credits,
    int? gp,
  }) async {
    if (id == primaryAccountId) {
      if (credits != null) {
        _primaryState.credits = credits;
      }
      if (gp != null) {
        _primaryState.gp = gp;
      }
      await _persistPrimaryMeta();
    } else {
      final _PoolAccountRecord? rec = _poolRecords[id];
      if (rec != null) {
        if (credits != null) {
          rec.credits = credits;
        }
        if (gp != null) {
          rec.gp = gp;
        }
        await _persistIndex();
      }
    }
  }

  /// Refreshes username (if missing), Credits, and GP for [id] using ONLY that
  /// account's own bound route and isolated cookies.
  Future<AccountPoolSlot> refreshAccount(
    String id, {
    bool allowAutoExchange = true,
  }) async {
    final AccountPoolSlot? slot = slotById(id);
    if (slot == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    final AccountCookieContext cookieCtx = _cookieContextFor(id);

    // 1. Fetch exchange.php?t=gp to read Credits & GP.
    final ({int statusCode, String body, Headers headers}) exchangeResp =
        await _sendSlotGet(
          url: EHConsts.EExchange,
          cookieContext: cookieCtx,
          route: _routeOf(id),
        );
    if (await _reportBadPage(id, exchangeResp.body)) {
      return _slotOrThrow(id);
    }

    ({int? credits, int? gp}) assets = AccountPoolParsers.parseCreditsAndGp(
      exchangeResp.body,
    );
    ({int? used, int? max}) imageLimit = (used: null, max: null);

    // 2. Fetch home.php for Image Limit (used/max) and fallback Credits/GP.
    try {
      final ({int statusCode, String body, Headers headers}) homeResp =
          await _sendSlotGet(
            url: EHConsts.EHome,
            cookieContext: cookieCtx,
            route: _routeOf(id),
          );
      if (await _reportBadPage(id, homeResp.body)) {
        return _slotOrThrow(id);
      }
      imageLimit = AccountPoolParsers.parseImageLimit(homeResp.body);
      if (assets.credits == null && assets.gp == null) {
        assets = AccountPoolParsers.parseCreditsAndGp(homeResp.body);
      }
    } catch (_) {}
    // Only a page that shows the account proves that it is still signed in.
    final bool signedIn =
        assets.credits != null || assets.gp != null || imageLimit.used != null;

    // 3. Best-effort username lookup for pool accounts if still missing.
    String? resolvedUserName;
    if (!slot.isPrimary &&
        (slot.userName == null || slot.userName!.trim().isEmpty) &&
        slot.ipbMemberId != null) {
      try {
        final ({int statusCode, String body, Headers headers}) forumResp =
            await _sendSlotGet(
              url: '${EHConsts.EForums}?showuser=${slot.ipbMemberId}',
              cookieContext: cookieCtx,
              route: _routeOf(id),
            );
        final Map<String, String?>? profile =
            EHSpiderParser.profilePage2UserInfo(
              forumResp.headers,
              forumResp.body,
            );
        resolvedUserName = profile?['nickName'] ?? profile?['userName'];
      } catch (_) {}
    }

    // 4. ExHentai hands out its cookie on the first visit; without it this
    // account can never be used there.
    if (!slot.isPrimary && signedIn && _credentials[id]?.hasIgneous == false) {
      try {
        await _sendSlotGet(
          url: EHConsts.EXIndex,
          cookieContext: cookieCtx,
          route: _routeOf(id),
        );
      } catch (_) {}
    }

    if (slot.isPrimary) {
      if (assets.credits != null) {
        _primaryState.credits = assets.credits;
      }
      if (assets.gp != null) {
        _primaryState.gp = assets.gp;
      }
      if (imageLimit.used != null) {
        _primaryState.imageLimitUsed = imageLimit.used;
      }
      if (imageLimit.max != null) {
        _primaryState.imageLimitMax = imageLimit.max;
      }
      if (signedIn) {
        _primaryState.authExpired = false;
      }
      await _persistPrimaryMeta();
    } else {
      final _PoolAccountRecord rec = _recordOrThrow(id);
      if (assets.credits != null) {
        rec.credits = assets.credits;
      }
      if (assets.gp != null) {
        rec.gp = assets.gp;
      }
      if (imageLimit.used != null) {
        rec.imageLimitUsed = imageLimit.used;
      }
      if (imageLimit.max != null) {
        rec.imageLimitMax = imageLimit.max;
      }
      if (resolvedUserName != null && resolvedUserName.trim().isNotEmpty) {
        rec.userName = resolvedUserName.trim();
      }
      if (signedIn) {
        rec.authExpired = false;
      }
      await _persistIndex();
    }

    notifyListeners();
    final AccountPoolSlot refreshed = _slotOrThrow(id);
    if (allowAutoExchange &&
        refreshed.autoExchangeCreditsToGp &&
        (refreshed.credits ?? 0) > 0) {
      try {
        await exchangeCreditsToGp(id);
      } on Object catch (e) {
        log.warning(
          '[AccountPool] auto-exchange failed for slot #${refreshed.slotNumber}: ${e.runtimeType}',
        );
      }
    }
    return _slotOrThrow(id);
  }

  AccountPoolSlot _slotOrThrow(String id) =>
      slotById(id) ??
      (throw AccountPoolException('notFound', 'Account not found: $id'));

  /// The account may have been removed while a request was under way.
  _PoolAccountRecord _recordOrThrow(String id) =>
      _poolRecords[id] ??
      (throw AccountPoolException('notFound', 'Account not found: $id'));

  /// Whether [body] says nothing about the account, because the site refused
  /// the address or the login or did not answer properly.
  Future<bool> _reportBadPage(String id, String body) async {
    if (AccountPoolParsers.looksLikeBanned(body)) {
      await reportSlotFailure(id, AccountFailureKind.banned);
      return true;
    }
    if (AccountPoolParsers.looksLikeAuthExpired(body)) {
      await reportSlotFailure(id, AccountFailureKind.authExpired);
      return true;
    }
    return !AccountPoolParsers.looksLikeSitePage(body);
  }

  /// Claims the daily Dawn of a New Day bonus for a single account [id] via
  /// its OWN bound route and OWN cookies. Skips if already claimed today (UTC)
  /// unless [force] is true.
  Future<AccountPoolSlot> claimDailyBonus(
    String id, {
    bool force = false,
  }) async {
    final AccountPoolSlot? slot = slotById(id);
    if (slot == null) {
      throw AccountPoolException('notFound', 'Account not found: $id');
    }
    final String todayUtc = AccountPoolParsers.utcDayString(_now());
    if (!force && slot.lastClaimUtcDay == todayUtc) {
      return slot;
    }
    if (!slot.enabled || slot.boundRouteId == null) {
      return slot;
    }

    final AccountCookieContext cookieCtx = _cookieContextFor(id);

    final ({int statusCode, String body, Headers headers}) newsResp =
        await _sendSlotGet(
          url: EHConsts.ENews,
          cookieContext: cookieCtx,
          route: _routeOf(id),
        );

    // Not marked as claimed, so that the next round tries again.
    if (await _reportBadPage(id, newsResp.body)) {
      return _slotOrThrow(id);
    }

    final ({
      String? dawnInfo,
      String? hvUrl,
      int? gainedCredits,
      int? gainedGp,
    })
    event = AccountPoolParsers.parseNewsDawnEvent(newsResp.body);

    if (slot.isPrimary) {
      _primaryState.lastClaimUtcDay = todayUtc;
      if (event.dawnInfo != null && event.dawnInfo!.isNotEmpty) {
        _primaryState.lastClaimInfo = event.dawnInfo;
      }
      await _persistPrimaryMeta();
      // Keep PreferenceSetting's dawn claim key aligned for primary when live.
      if (_isPrimaryLoggedInOverride == null && _primaryMemberId != null) {
        final String dawnKey = '${_primaryMemberId!}:$todayUtc';
        if (preferenceSetting.lastDawnKey != dawnKey) {
          unawaited(preferenceSetting.saveDawnClaim(dawnKey, event.dawnInfo));
        }
      }
    } else {
      final _PoolAccountRecord rec = _recordOrThrow(id);
      rec.lastClaimUtcDay = todayUtc;
      if (event.dawnInfo != null && event.dawnInfo!.isNotEmpty) {
        rec.lastClaimInfo = event.dawnInfo;
      }
      await _persistIndex();
    }

    // Refresh Credits & GP after claiming so balances stay up to date
    // (also triggers autoExchangeCreditsToGp when enabled on this account).
    try {
      final AccountPoolSlot refreshed = await refreshAccount(
        id,
        allowAutoExchange: true,
      );
      if (refreshed.status == AccountPoolStatus.authExpired &&
          event.dawnInfo == null) {
        // The news can be read without a login, but then nothing was claimed.
        if (slot.isPrimary) {
          _primaryState.lastClaimUtcDay = slot.lastClaimUtcDay;
          await _persistPrimaryMeta();
        } else {
          _recordOrThrow(id).lastClaimUtcDay = slot.lastClaimUtcDay;
          await _persistIndex();
        }
      }
    } catch (_) {}

    notifyListeners();
    return _slotOrThrow(id);
  }

  /// Claims daily bonus for all enabled, bound accounts that have not yet
  /// claimed for the current UTC day (or all enabled bound accounts if [force]).
  bool get _autoClaimsPrimary =>
      _primaryAutoClaimOverride?.call() ?? preferenceSetting.showDawnInfo.value;

  Future<void> claimDailyBonusAll({bool force = false}) async {
    if (_claimingAll) {
      return;
    }
    _claimingAll = true;
    try {
      final String todayUtc = AccountPoolParsers.utcDayString(_now());
      for (final AccountPoolSlot slot in slots) {
        if (!slot.enabled || slot.boundRouteId == null) {
          continue;
        }
        // The primary has a setting for this; only a click overrides it.
        if (slot.isPrimary && !force && !_autoClaimsPrimary) {
          continue;
        }
        if (slot.status == AccountPoolStatus.banned ||
            slot.status == AccountPoolStatus.authExpired) {
          continue;
        }
        if (!force && slot.lastClaimUtcDay == todayUtc) {
          continue;
        }
        try {
          await claimDailyBonus(slot.id, force: force);
        } on Object catch (e) {
          log.warning(
            '[AccountPool] claimDailyBonus failed for slot #${slot.slotNumber}: ${e.runtimeType}',
          );
        }
      }
    } finally {
      _claimingAll = false;
    }
  }

  /// Refreshes all enabled, bound accounts.
  Future<void> refreshAll() async {
    for (final AccountPoolSlot slot in slots) {
      if (!slot.enabled || slot.boundRouteId == null) {
        continue;
      }
      try {
        await refreshAccount(slot.id);
      } on Object catch (e) {
        log.warning(
          '[AccountPool] refreshAccount failed for slot #${slot.slotNumber}: ${e.runtimeType}',
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Authenticated TLS 1.3 LAN Sync Hooks
  // ---------------------------------------------------------------------------

  /// Exports pool worker entries and their cookies ONLY for authenticated
  /// TLS 1.3 LAN peer transfer. Primary account credentials are handled
  /// separately by LAN login-state sync. Never log the returned list.
  Future<List<Map<String, dynamic>>> exportPoolForLan() async {
    await load();
    final List<_PoolAccountRecord> sorted =
        _poolRecords.values.toList()
          ..sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
    final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
    for (final _PoolAccountRecord rec in sorted) {
      final AccountPoolCredentials? creds = _credentials[rec.id];
      if (creds == null) {
        continue;
      }
      out.add(<String, dynamic>{
        'slotNumber': rec.slotNumber,
        'ipbMemberId': rec.ipbMemberId,
        'userName': rec.userName,
        'enabled': rec.enabled,
        'updatedAt': rec.updatedAt,
        'credits': rec.credits,
        'gp': rec.gp,
        'imageLimitUsed': rec.imageLimitUsed,
        'imageLimitMax': rec.imageLimitMax,
        'autoExchangeCreditsToGp': rec.autoExchangeCreditsToGp,
        'lastClaimUtcDay': rec.lastClaimUtcDay,
        'lastClaimInfo': rec.lastClaimInfo,
        'cookies': creds.toJson(),
      });
    }
    // Older versions skip these, since they carry no cookies.
    _deletedAt.forEach((int memberId, int at) {
      out.add(<String, dynamic>{'ipbMemberId': memberId, 'deletedAt': at});
    });
    return out;
  }

  /// Merges pool entries received over authenticated TLS 1.3 LAN transfer.
  ///
  /// - Preserves incoming fixed `slotNumber` whenever that slot is free (and
  ///   not `#1` while primary is logged in); otherwise allocates the lowest
  ///   free slot in `1..8`.
  /// - Never exceeds [maxTotalAccounts] (8) total accounts and never duplicates
  ///   `ipbMemberId` (skipping primary's memberId; updating existing pool
  ///   memberId in place).
  /// - Persists strictly to the encrypted `account-pool-secrets` vault (never
  ///   main SQLite).
  /// - The newer side wins: neither old cookies nor an old switch position
  ///   replace newer ones, and deleted accounts stay deleted.
  /// - Returns the number of accounts added, updated or removed.
  Future<int> importPoolFromLan(List<Map<String, dynamic>> entries) async {
    await load();
    if (!_loaded) {
      return 0;
    }
    int changed = 0;
    for (final Map<String, dynamic> entry in entries) {
      if (_asInt(entry['deletedAt']) case final int deletedAt) {
        final int? memberId = _asInt(entry['ipbMemberId']);
        if (memberId != null && await _importDeletion(memberId, deletedAt)) {
          changed++;
        }
        continue;
      }
      final AccountPoolCredentials? creds = AccountPoolCredentials.fromJson(
        entry['cookies'],
      );
      if (creds == null ||
          (isPrimaryLoggedIn && _primaryMemberId == creds.ipbMemberId)) {
        continue;
      }
      final int updatedAt = _asInt(entry['updatedAt']) ?? 0;
      final int? deletedAt = _deletedAt[creds.ipbMemberId];
      if (deletedAt != null && deletedAt >= updatedAt) {
        continue;
      }

      _PoolAccountRecord? record =
          _poolRecords.values
              .where((r) => r.ipbMemberId == creds.ipbMemberId)
              .firstOrNull;
      final String? claimDay = entry['lastClaimUtcDay']?.toString();
      final bool isNew = record == null;
      if (record == null) {
        final int? slotNumber = _allocatePreferredOrLowestFreeSlot(
          _asInt(entry['slotNumber']),
        );
        if (slotNumber == null) {
          // Pool is full (max 8 total accounts).
          continue;
        }
        record = _PoolAccountRecord(
          id: 'pool_${creds.ipbMemberId}',
          slotNumber: slotNumber,
          ipbMemberId: creds.ipbMemberId,
        );
        _poolRecords[record.id] = record;
      }
      final bool isNewer = isNew || updatedAt > record.updatedAt;
      final bool claimedLater =
          claimDay != null &&
          claimDay.compareTo(record.lastClaimUtcDay ?? '') > 0;
      if (isNewer) {
        final String name = entry['userName']?.toString().trim() ?? '';
        record
          ..userName = name.isEmpty ? record.userName : name
          ..enabled = entry['enabled'] != false
          ..autoExchangeCreditsToGp =
              entry['autoExchangeCreditsToGp'] is bool
                  ? entry['autoExchangeCreditsToGp'] as bool
                  : record.autoExchangeCreditsToGp
          ..authExpired = false
          ..updatedAt = updatedAt;
        _credentials[record.id] = creds;
        await _persistCredentials(record.id, creds);
        await _forgetDeletion(creds.ipbMemberId);
      }
      if (claimedLater) {
        record
          ..lastClaimUtcDay = claimDay
          ..lastClaimInfo = entry['lastClaimInfo']?.toString();
      }
      if (isNew || claimedLater) {
        record
          ..credits = _asInt(entry['credits']) ?? record.credits
          ..gp = _asInt(entry['gp']) ?? record.gp
          ..imageLimitUsed =
              _asInt(entry['imageLimitUsed']) ?? record.imageLimitUsed
          ..imageLimitMax =
              _asInt(entry['imageLimitMax']) ?? record.imageLimitMax;
      }
      if (isNewer || claimedLater) {
        changed++;
      }
    }

    if (changed > 0) {
      await _persistIndex();
      rebindRoutes();
      notifyListeners();
      log.info('[AccountPool] imported $changed account(s) via LAN');
    }
    return changed;
  }

  static int? _asInt(Object? value) => value is num ? value.toInt() : null;

  /// Returns whether an account was removed.
  Future<bool> _importDeletion(int memberId, int deletedAt) async {
    final _PoolAccountRecord? record =
        _poolRecords.values
            .where((r) => r.ipbMemberId == memberId)
            .firstOrNull;
    if ((record != null && record.updatedAt > deletedAt) ||
        (_deletedAt[memberId] ?? 0) >= deletedAt) {
      return false;
    }
    _deletedAt[memberId] = deletedAt;
    await _persistDeletions();
    if (record == null) {
      return false;
    }
    _poolRecords.remove(record.id);
    _forgetRuntime(record.id);
    await _vault.delete(_cookieKey(record.id));
    return true;
  }

  int? _allocatePreferredOrLowestFreeSlot(int? preferred) {
    final Set<int> used = <int>{
      if (isPrimaryLoggedIn) 1,
      for (final _PoolAccountRecord rec in _poolRecords.values) rec.slotNumber,
    };
    if (preferred != null &&
        preferred >= 1 &&
        preferred <= maxTotalAccounts &&
        !used.contains(preferred)) {
      return preferred;
    }
    return _allocateLowestFreeSlot();
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  AccountCookieContext _cookieContextFor(String id) {
    if (id == primaryAccountId) {
      return AccountCookieContext(
        accountId: primaryAccountId,
        slotNumber: 1,
        isPrimary: true,
        readCookies: () => ehRequest.cookies,
        onSetCookies: (List<Cookie> cookies) async {
          await ehRequest.storeEHCookies(cookies);
        },
      );
    }
    final _PoolAccountRecord rec = _recordOrThrow(id);
    return AccountCookieContext(
      accountId: id,
      slotNumber: rec.slotNumber,
      isPrimary: false,
      readCookies:
          () => _credentials[id]?.toRequestCookies() ?? const <Cookie>[],
      onSetCookies: (List<Cookie> incoming) async {
        final AccountPoolCredentials? current = _credentials[id];
        if (current == null) {
          return;
        }
        final AccountPoolCredentials updated = current.mergeSetCookies(
          incoming,
        );
        _credentials[id] = updated;
        if (updated.hasIgneous && !current.hasIgneous) {
          // Worth passing on to other devices.
          _poolRecords[id]?.updatedAt = _nowMs;
          await _persistIndex();
        }
        await _persistCredentials(id, updated);
        if (!_poolRecords.containsKey(id)) {
          // Removed while this was being written.
          await _vault.delete(_cookieKey(id));
        }
        notifyListeners();
      },
    );
  }

  Future<({int statusCode, String body, Headers headers})> _sendSlotGet({
    required String url,
    required AccountCookieContext cookieContext,
    required NetworkRoute route,
  }) async {
    if (_httpGetOverride != null) {
      return _httpGetOverride(
        url: url,
        cookieContext: cookieContext,
        route: route,
      );
    }
    final Response<dynamic> resp = await ehRequest.requestWithAccountSlot(
      url: url,
      cookieContext: cookieContext,
      route: route,
    );
    return (
      statusCode: resp.statusCode ?? 200,
      body: resp.data?.toString() ?? '',
      headers: resp.headers,
    );
  }

  Future<({int statusCode, String body, Headers headers})> _sendSlotPost({
    required String url,
    required Map<String, dynamic> data,
    required AccountCookieContext cookieContext,
    required NetworkRoute route,
  }) async {
    if (_httpPostOverride != null) {
      return _httpPostOverride(
        url: url,
        data: data,
        cookieContext: cookieContext,
        route: route,
      );
    }
    final Response<dynamic> resp = await ehRequest.requestPostWithAccountSlot(
      url: url,
      data: data,
      cookieContext: cookieContext,
      route: route,
    );
    return (
      statusCode: resp.statusCode ?? 200,
      body: resp.data?.toString() ?? '',
      headers: resp.headers,
    );
  }

  AccountPoolSlot _buildPrimarySlot() {
    final AccountPoolStatus status = _computeStatus(
      enabled: true,
      boundRouteId: _primaryState.boundRouteId ?? NetworkRoute.configured.id,
      cooldownUntilMs: _primaryState.cooldownUntilMs,
      banned: _primaryState.banned,
      authExpired: _primaryState.authExpired,
    );
    return AccountPoolSlot(
      slotNumber: 1,
      id: primaryAccountId,
      isPrimary: true,
      userName: _primaryUserName,
      ipbMemberId: _primaryMemberId,
      hasIgneous: _primaryHasIgneous,
      enabled: true,
      status: status,
      credits: _primaryState.credits,
      gp: _primaryState.gp,
      imageLimitUsed: _primaryState.imageLimitUsed,
      imageLimitMax: _primaryState.imageLimitMax,
      autoExchangeCreditsToGp: _primaryState.autoExchangeCreditsToGp,
      lastClaimUtcDay: _primaryState.lastClaimUtcDay,
      lastClaimInfo: _primaryState.lastClaimInfo,
      boundRouteId: _primaryState.boundRouteId ?? NetworkRoute.configured.id,
      boundNodeName: _primaryState.boundNodeName,
      boundExitIp: _primaryState.boundExitIp,
      cooldownUntilMs: _primaryState.cooldownUntilMs,
    );
  }

  AccountPoolSlot _buildPoolSlot(_PoolAccountRecord rec) {
    final AccountPoolCredentials? creds = _credentials[rec.id];
    final AccountPoolStatus status = _computeStatus(
      enabled: rec.enabled,
      boundRouteId: rec.boundRouteId,
      cooldownUntilMs: rec.cooldownUntilMs,
      banned: rec.banned,
      authExpired: rec.authExpired,
    );
    return AccountPoolSlot(
      slotNumber: rec.slotNumber,
      id: rec.id,
      isPrimary: false,
      userName: rec.userName,
      ipbMemberId: rec.ipbMemberId,
      hasIgneous: creds?.hasIgneous ?? false,
      enabled: rec.enabled,
      status: status,
      credits: rec.credits,
      gp: rec.gp,
      imageLimitUsed: rec.imageLimitUsed,
      imageLimitMax: rec.imageLimitMax,
      autoExchangeCreditsToGp: rec.autoExchangeCreditsToGp,
      lastClaimUtcDay: rec.lastClaimUtcDay,
      lastClaimInfo: rec.lastClaimInfo,
      boundRouteId: rec.boundRouteId,
      boundNodeName: rec.boundNodeName,
      boundExitIp: rec.boundExitIp,
      cooldownUntilMs: rec.cooldownUntilMs,
    );
  }

  AccountPoolStatus _computeStatus({
    required bool enabled,
    required String? boundRouteId,
    required int? cooldownUntilMs,
    required bool banned,
    required bool authExpired,
  }) {
    if (!enabled) {
      return AccountPoolStatus.disabled;
    }
    if (authExpired) {
      return AccountPoolStatus.authExpired;
    }
    if (banned) {
      return AccountPoolStatus.banned;
    }
    if (cooldownUntilMs != null &&
        cooldownUntilMs > _now().millisecondsSinceEpoch) {
      return AccountPoolStatus.cooldown;
    }
    if (boundRouteId == null) {
      return AccountPoolStatus.noRoute;
    }
    return AccountPoolStatus.active;
  }

  NetworkRoute _parseNetworkRoute(String? routeId) {
    if (routeId == null || routeId == NetworkRoute.configured.id) {
      return NetworkRoute.configured;
    }
    if (routeId == NetworkRoute.direct.id) {
      return NetworkRoute.direct;
    }
    if (routeId.startsWith('lane-')) {
      final int? idx = int.tryParse(routeId.substring(5));
      if (idx != null && idx >= 0) {
        return NetworkRoute.lane(idx);
      }
    }
    return NetworkRoute.configured;
  }

  Future<void> _forgetDeletion(int memberId) async {
    if (_deletedAt.remove(memberId) != null) {
      await _persistDeletions();
    }
  }

  Future<void> _persistDeletions() => _vault.write(
    _deletedKey,
    jsonEncode(<String, int>{
      for (final MapEntry<int, int> entry in _deletedAt.entries)
        '${entry.key}': entry.value,
    }),
  );

  Future<void> _persistIndex() async {
    if (!_loaded) {
      log.warning('[AccountPool] index not saved: it was never read');
      return;
    }
    final List<Object?> payload = <Object?>[
      for (final _PoolAccountRecord rec in _poolRecords.values) rec.toJson(),
      for (final Object? item in _unreadableRecords)
        if (item is! Map || !_poolRecords.containsKey(item['id'])) item,
    ];
    await _vault.write(_indexKey, jsonEncode(payload));
  }

  Future<void> _persistCredentials(
    String id,
    AccountPoolCredentials creds,
  ) async {
    await _vault.write(_cookieKey(id), jsonEncode(creds.toJson()));
  }

  Future<void> _persistPrimaryMeta() async {
    if (!_loaded) {
      return;
    }
    await _vault.write(_primaryMetaKey, jsonEncode(_primaryState.toJson()));
  }
}

class _PoolAccountRecord {
  _PoolAccountRecord({
    required this.id,
    required this.slotNumber,
    required this.ipbMemberId,
    this.userName,
    this.enabled = true,
    this.credits,
    this.gp,
    this.imageLimitUsed,
    this.imageLimitMax,
    this.autoExchangeCreditsToGp = false,
    this.lastClaimUtcDay,
    this.lastClaimInfo,
    this.cooldownUntilMs,
    this.banned = false,
    this.authExpired = false,
    this.updatedAt = 0,
  });

  final String id;
  int slotNumber;
  final int ipbMemberId;
  String? userName;
  bool enabled;
  int? credits;
  int? gp;
  int? imageLimitUsed;
  int? imageLimitMax;
  bool autoExchangeCreditsToGp;
  String? lastClaimUtcDay;
  String? lastClaimInfo;
  int? cooldownUntilMs;
  bool banned;
  bool authExpired;

  /// Last change of the login or the switch, decides which device is right.
  int updatedAt;

  // Ephemeral runtime route bindings (recomputed from active routes).
  String? boundRouteId;
  String? boundNodeName;
  String? boundExitIp;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'slotNumber': slotNumber,
    'ipbMemberId': ipbMemberId,
    'userName': userName,
    'enabled': enabled,
    'updatedAt': updatedAt,
    'credits': credits,
    'gp': gp,
    'imageLimitUsed': imageLimitUsed,
    'imageLimitMax': imageLimitMax,
    'autoExchangeCreditsToGp': autoExchangeCreditsToGp,
    'lastClaimUtcDay': lastClaimUtcDay,
    'lastClaimInfo': lastClaimInfo,
    'cooldownUntilMs': cooldownUntilMs,
    'banned': banned,
    'authExpired': authExpired,
  };

  static _PoolAccountRecord? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final String? id = json['id']?.toString();
    final int? slotNumber = (json['slotNumber'] as num?)?.toInt();
    final int? ipbMemberId = (json['ipbMemberId'] as num?)?.toInt();
    if (id == null ||
        id.isEmpty ||
        slotNumber == null ||
        slotNumber < 1 ||
        slotNumber > AccountPoolService.maxTotalAccounts + 1 ||
        ipbMemberId == null ||
        ipbMemberId <= 0) {
      return null;
    }
    return _PoolAccountRecord(
      id: id,
      slotNumber: slotNumber,
      ipbMemberId: ipbMemberId,
      userName: json['userName']?.toString(),
      enabled: json['enabled'] != false,
      credits: (json['credits'] as num?)?.toInt(),
      gp: (json['gp'] as num?)?.toInt(),
      imageLimitUsed: (json['imageLimitUsed'] as num?)?.toInt(),
      imageLimitMax: (json['imageLimitMax'] as num?)?.toInt(),
      autoExchangeCreditsToGp: json['autoExchangeCreditsToGp'] == true,
      lastClaimUtcDay: json['lastClaimUtcDay']?.toString(),
      lastClaimInfo: json['lastClaimInfo']?.toString(),
      cooldownUntilMs: (json['cooldownUntilMs'] as num?)?.toInt(),
      banned: json['banned'] == true,
      authExpired: json['authExpired'] == true,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class _PrimaryRuntimeState {
  /// The account all of this is about.
  int? memberId;
  int? credits;
  int? gp;
  int? imageLimitUsed;
  int? imageLimitMax;
  bool autoExchangeCreditsToGp = false;
  String? lastClaimUtcDay;
  String? lastClaimInfo;
  int? cooldownUntilMs;
  bool banned = false;
  bool authExpired = false;

  // Ephemeral runtime route bindings.
  String? boundRouteId;
  String? boundNodeName;
  String? boundExitIp;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'memberId': memberId,
    'credits': credits,
    'gp': gp,
    'imageLimitUsed': imageLimitUsed,
    'imageLimitMax': imageLimitMax,
    'autoExchangeCreditsToGp': autoExchangeCreditsToGp,
    'lastClaimUtcDay': lastClaimUtcDay,
    'lastClaimInfo': lastClaimInfo,
    'cooldownUntilMs': cooldownUntilMs,
    'banned': banned,
    'authExpired': authExpired,
  };

  static _PrimaryRuntimeState? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    return _PrimaryRuntimeState()
      ..memberId = (json['memberId'] as num?)?.toInt()
      ..credits = (json['credits'] as num?)?.toInt()
      ..gp = (json['gp'] as num?)?.toInt()
      ..imageLimitUsed = (json['imageLimitUsed'] as num?)?.toInt()
      ..imageLimitMax = (json['imageLimitMax'] as num?)?.toInt()
      ..autoExchangeCreditsToGp = json['autoExchangeCreditsToGp'] == true
      ..lastClaimUtcDay = json['lastClaimUtcDay']?.toString()
      ..lastClaimInfo = json['lastClaimInfo']?.toString()
      ..cooldownUntilMs = (json['cooldownUntilMs'] as num?)?.toInt()
      ..banned = json['banned'] == true
      ..authExpired = json['authExpired'] == true;
  }
}

class _SlotAdaptiveState {
  static const int defaultMaxConcurrency = 4;

  int concurrencyLimit = defaultMaxConcurrency;
  int consecutiveFailures = 0;
  int? backoffUntilMs;
  double? ewmaLatencyMs;
}

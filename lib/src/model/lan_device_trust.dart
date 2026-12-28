import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'gallery_thumbnail.dart';

enum LanSharePermission {
  downloads,
  imageCache,
  translationResults,
  translationCompute,
  ocrCompute,
  loginState,
  applicationHistory,
  applicationSettings,

  /// Running super-resolution on this device for the peer.
  superResolutionCompute,

  /// Downloading, deleting and selecting this device's AI models.
  modelManagement,

  /// Syncing the multi-account pool over the encrypted LAN channel.
  syncAccountPool;

  /// Whether this capability requires bundled AI runtimes (unavailable when
  /// either the local device or the peer is running Lite Edition).
  bool get isAiFeature => switch (this) {
    LanSharePermission.translationResults ||
    LanSharePermission.translationCompute ||
    LanSharePermission.ocrCompute ||
    LanSharePermission.superResolutionCompute ||
    LanSharePermission.modelManagement => true,
    _ => false,
  };
}

enum LanPeerConnectionState {
  offline,
  discovered,
  connecting,
  connected,
  failed,
  identityMismatch,
}

class TrustedLanDevice {
  /// 2 added [LanSharePermission.superResolutionCompute] and
  /// [LanSharePermission.modelManagement].
  static const int _permissionSchema = 2;

  static final RegExp deviceIdPattern = RegExp(r'^[a-zA-Z0-9_-]{16,128}$');
  static final RegExp fingerprintPattern = RegExp(r'^[a-f0-9]{64}$');

  final String deviceId;
  final String displayName;
  final String identityPublicKey;
  final String identityFingerprint;
  final Set<LanSharePermission> permissions;
  final bool autoConnect;

  /// Explicit native sync review makes the grant apply to both imports and
  /// exports. Older saved devices keep their existing behavior until reviewed.
  final bool syncSelectionReviewed;
  final DateTime pairedAt;
  final DateTime lastSeenAt;
  final DateTime? lastConnectedAt;
  final int protocolVersion;

  /// The peer has advertised `securePairingV1`; plaintext pairing with it is
  /// refused from then on.
  final bool securePairing;

  /// The token this device presents to the peer never crossed the network in
  /// plaintext (secure pairing or a completed rotation).
  final bool tokenProtected;

  /// Whether the peer is running Lite Edition (no bundled AI runtimes).
  final bool isLiteEdition;

  const TrustedLanDevice({
    required this.deviceId,
    required this.displayName,
    required this.identityPublicKey,
    required this.identityFingerprint,
    required this.permissions,
    required this.autoConnect,
    this.syncSelectionReviewed = false,
    required this.pairedAt,
    required this.lastSeenAt,
    this.lastConnectedAt,
    this.protocolVersion = 1,
    this.securePairing = false,
    this.tokenProtected = false,
    this.isLiteEdition = false,
  });

  TrustedLanDevice copyWith({
    String? displayName,
    String? identityPublicKey,
    String? identityFingerprint,
    Set<LanSharePermission>? permissions,
    bool? autoConnect,
    bool? syncSelectionReviewed,
    DateTime? lastSeenAt,
    DateTime? lastConnectedAt,
    int? protocolVersion,
    bool? securePairing,
    bool? tokenProtected,
    bool? isLiteEdition,
  }) {
    return TrustedLanDevice(
      deviceId: deviceId,
      displayName: displayName ?? this.displayName,
      identityPublicKey: identityPublicKey ?? this.identityPublicKey,
      identityFingerprint: identityFingerprint ?? this.identityFingerprint,
      permissions: permissions ?? this.permissions,
      autoConnect: autoConnect ?? this.autoConnect,
      syncSelectionReviewed:
          syncSelectionReviewed ?? this.syncSelectionReviewed,
      pairedAt: pairedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
      protocolVersion: protocolVersion ?? this.protocolVersion,
      securePairing: securePairing ?? this.securePairing,
      tokenProtected: tokenProtected ?? this.tokenProtected,
      isLiteEdition: isLiteEdition ?? this.isLiteEdition,
    );
  }

  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'displayName': displayName,
    'identityPublicKey': identityPublicKey,
    'identityFingerprint': identityFingerprint,
    'permissions':
        permissions.map((permission) => permission.name).toList()..sort(),
    'permissionSchema': _permissionSchema,
    'autoConnect': autoConnect,
    'syncSelectionReviewed': syncSelectionReviewed,
    'pairedAt': pairedAt.toUtc().toIso8601String(),
    'lastSeenAt': lastSeenAt.toUtc().toIso8601String(),
    if (lastConnectedAt != null)
      'lastConnectedAt': lastConnectedAt!.toUtc().toIso8601String(),
    'protocolVersion': protocolVersion,
    if (securePairing) 'securePairing': true,
    if (tokenProtected) 'tokenProtected': true,
    if (isLiteEdition) 'isLiteEdition': true,
  };

  factory TrustedLanDevice.fromJson(Map<String, dynamic> json) {
    final String deviceId = json['deviceId'] as String? ?? '';
    final String publicKey = json['identityPublicKey'] as String? ?? '';
    final String fingerprint =
        (json['identityFingerprint'] as String? ?? '').toLowerCase();
    if (!deviceIdPattern.hasMatch(deviceId)) {
      throw const FormatException('Invalid LAN device id');
    }
    if (!_isValidPublicKey(publicKey) ||
        !fingerprintPattern.hasMatch(fingerprint) ||
        fingerprintForPublicKey(publicKey) != fingerprint) {
      throw const FormatException('Invalid LAN identity key');
    }

    final Set<LanSharePermission> permissions =
        (json['permissions'] as List? ?? const [])
            .whereType<String>()
            .map(
              (name) =>
                  LanSharePermission.values
                      .where((permission) => permission.name == name)
                      .firstOrNull,
            )
            .whereType<LanSharePermission>()
            .toSet();
    // Devices that were allowed to compute here keep super-resolution. Model
    // management was never something the user agreed to, so it has to be ticked.
    if (((json['permissionSchema'] as num?)?.toInt() ?? 1) < 2 &&
        (permissions.contains(LanSharePermission.ocrCompute) ||
            permissions.contains(LanSharePermission.translationCompute))) {
      permissions.add(LanSharePermission.superResolutionCompute);
    }

    return TrustedLanDevice(
      deviceId: deviceId,
      displayName: (json['displayName'] as String? ?? deviceId).trim(),
      identityPublicKey: publicKey,
      identityFingerprint: fingerprint,
      permissions: permissions,
      autoConnect: json['autoConnect'] as bool? ?? true,
      syncSelectionReviewed: json['syncSelectionReviewed'] == true,
      pairedAt: DateTime.parse(json['pairedAt'] as String).toUtc(),
      lastSeenAt: DateTime.parse(json['lastSeenAt'] as String).toUtc(),
      lastConnectedAt:
          json['lastConnectedAt'] == null
              ? null
              : DateTime.parse(json['lastConnectedAt'] as String).toUtc(),
      protocolVersion: json['protocolVersion'] as int? ?? 1,
      securePairing: json['securePairing'] == true,
      tokenProtected: json['tokenProtected'] == true,
      isLiteEdition: json['isLiteEdition'] == true,
    );
  }

  static String fingerprintForPublicKey(String publicKey) =>
      sha256
          .convert(base64Url.decode(base64Url.normalize(publicKey)))
          .toString();

  static bool _isValidPublicKey(String publicKey) {
    try {
      return base64Url.decode(base64Url.normalize(publicKey)).length == 32;
    } on FormatException {
      return false;
    }
  }
}

class LanDiscoveredPeer {
  final String deviceId;
  final String displayName;
  final String host;
  final List<String> candidateHosts;
  final int port;
  final String identityPublicKey;
  final String identityFingerprint;
  final int protocolVersion;

  /// Capabilities the peer advertises over mDNS. Unauthenticated: it may only
  /// make this device stricter.
  final Set<String> capabilities;

  /// Whether the peer advertises Lite Edition over mDNS.
  final bool isLiteEdition;

  const LanDiscoveredPeer({
    required this.deviceId,
    required this.displayName,
    required this.host,
    this.candidateHosts = const <String>[],
    required this.port,
    required this.identityPublicKey,
    required this.identityFingerprint,
    this.protocolVersion = 2,
    this.capabilities = const <String>{},
    this.isLiteEdition = false,
  });
}

/// Why a trusted device is not connected, in terms a user can act on. The name
/// is part of the native bridge contract.
enum LanConnectionIssue {
  /// Nothing answers: the host is off, asleep or on another network.
  hostUnreachable,

  /// A working connection dropped; it is being re-established.
  connectionLost,

  /// The device behind this address is not the one that was paired.
  identityChanged,

  /// The host no longer accepts this pairing.
  pairingRejected,

  /// The two apps speak different protocol versions.
  upgradeRequired,

  unknown,
}

class LanConnectionSnapshot {
  static const String sessionClosedError = 'LAN_SESSION_CLOSED';
  static const String identityMismatchError = 'LAN_IDENTITY_MISMATCH';
  static const String authFailedError = 'LAN_AUTH_FAILED';
  static const String upgradeRequiredError = 'LAN_PROTOCOL_UPGRADE_REQUIRED';
  static const String hostNotFoundError = 'LAN_HOST_NOT_FOUND';

  final LanPeerConnectionState state;

  /// Raw diagnostic text. Show [issue] to users instead.
  final String? errorMessage;

  const LanConnectionSnapshot(this.state, {this.errorMessage});

  LanConnectionIssue? get issue {
    if (state == LanPeerConnectionState.identityMismatch) {
      return LanConnectionIssue.identityChanged;
    }
    if (state != LanPeerConnectionState.failed) {
      return null;
    }
    final String message = errorMessage ?? '';
    if (message.contains(sessionClosedError)) {
      return LanConnectionIssue.connectionLost;
    }
    if (message.contains(authFailedError) ||
        message.contains('LAN credentials are unavailable')) {
      return LanConnectionIssue.pairingRejected;
    }
    if (message.contains(upgradeRequiredError)) {
      return LanConnectionIssue.upgradeRequired;
    }
    if (message.contains('server identity or version mismatch') ||
        message.contains('server hello signature invalid')) {
      return LanConnectionIssue.identityChanged;
    }
    if (message.contains(hostNotFoundError) ||
        message.contains('SocketException') ||
        message.contains('TimeoutException') ||
        message.contains('WebSocketException') ||
        message.contains('HttpException')) {
      return LanConnectionIssue.hostUnreachable;
    }
    return LanConnectionIssue.unknown;
  }
}

class LanGalleryManifestPage {
  final int pageIndex;
  final GalleryThumbnail thumbnail;

  const LanGalleryManifestPage({
    required this.pageIndex,
    required this.thumbnail,
  });

  Map<String, dynamic> toJson() => {
    'pageIndex': pageIndex,
    'thumbnail': thumbnail.toMap(),
  };

  factory LanGalleryManifestPage.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> thumbnail = Map<String, dynamic>.from(
      json['thumbnail'] as Map? ?? const <String, dynamic>{},
    );
    return LanGalleryManifestPage(
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      thumbnail: GalleryThumbnail(
        href: thumbnail['href'] as String? ?? '',
        isLarge: thumbnail['isLarge'] as bool? ?? false,
        thumbUrl: thumbnail['thumbUrl'] as String? ?? '',
        thumbHeight: (thumbnail['thumbHeight'] as num?)?.toDouble(),
        thumbWidth: (thumbnail['thumbWidth'] as num?)?.toDouble(),
        offSet: (thumbnail['offSet'] as num?)?.toDouble(),
        originImageHash: thumbnail['originImageHash'] as String?,
      ),
    );
  }
}

class LanGalleryManifest {
  final String galleryUrl;
  final int pageCount;
  final int thumbnailsCountPerPage;
  final List<LanGalleryManifestPage> pages;

  const LanGalleryManifest({
    required this.galleryUrl,
    required this.pageCount,
    required this.thumbnailsCountPerPage,
    required this.pages,
  });

  Map<String, dynamic> toJson() => {
    'galleryUrl': galleryUrl,
    'pageCount': pageCount,
    'thumbnailsCountPerPage': thumbnailsCountPerPage,
    'pages': pages.map((LanGalleryManifestPage page) => page.toJson()).toList(),
  };

  factory LanGalleryManifest.fromJson(
    Map<String, dynamic> json,
  ) => LanGalleryManifest(
    galleryUrl: json['galleryUrl'] as String? ?? '',
    pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
    thumbnailsCountPerPage:
        (json['thumbnailsCountPerPage'] as num?)?.toInt() ?? 0,
    pages: (json['pages'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (Map page) =>
              LanGalleryManifestPage.fromJson(Map<String, dynamic>.from(page)),
        )
        .toList(growable: false),
  );
}

class LanPairingAcceptance {
  final String localDeviceId;
  final String localIdentityPublicKey;
  final String localIdentityFingerprint;
  final String accessTokenForRemote;

  const LanPairingAcceptance({
    required this.localDeviceId,
    required this.localIdentityPublicKey,
    required this.localIdentityFingerprint,
    required this.accessTokenForRemote,
  });
}

/// A single downloaded-gallery or cached-gallery summary a trusted host serves
/// to a peer, so the peer can browse the host's library without fetching
/// gallery metadata itself.
class LanSharedGallerySummary {
  final String deviceId;
  final String deviceName;
  final int gid;
  final String token;
  final String title;
  final String galleryUrl;
  final int pageCount;
  final String category;
  final String publishTime;
  final String? coverUrl;
  final List<int>? coverBytes;
  final String? coverCachePath;

  /// Number of cached pages available on the host (set for cached-only entries).
  final int? cachedCount;

  /// True when this entry represents a gallery that only exists in the host's
  /// image cache rather than its completed downloads directory.
  final bool isCachedOnly;

  const LanSharedGallerySummary({
    required this.deviceId,
    required this.deviceName,
    required this.gid,
    required this.token,
    required this.title,
    required this.galleryUrl,
    required this.pageCount,
    required this.category,
    required this.publishTime,
    this.coverUrl,
    this.coverBytes,
    this.coverCachePath,
    this.cachedCount,
    this.isCachedOnly = false,
  });

  LanSharedGallerySummary copyWith({
    String? deviceId,
    String? deviceName,
    String? coverUrl,
    List<int>? coverBytes,
    String? coverCachePath,
    int? cachedCount,
    bool? isCachedOnly,
  }) => LanSharedGallerySummary(
    deviceId: deviceId ?? this.deviceId,
    deviceName: deviceName ?? this.deviceName,
    gid: gid,
    token: token,
    title: title,
    galleryUrl: galleryUrl,
    pageCount: pageCount,
    category: category,
    publishTime: publishTime,
    coverUrl: coverUrl ?? this.coverUrl,
    coverBytes: coverBytes ?? this.coverBytes,
    coverCachePath: coverCachePath ?? this.coverCachePath,
    cachedCount: cachedCount ?? this.cachedCount,
    isCachedOnly: isCachedOnly ?? this.isCachedOnly,
  );

  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'deviceName': deviceName,
    'gid': gid,
    'token': token,
    'title': title,
    'galleryUrl': galleryUrl,
    'pageCount': pageCount,
    'category': category,
    'publishTime': publishTime,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (coverBytes != null) 'coverBytes': base64UrlEncode(coverBytes!),
    if (cachedCount != null) 'cachedCount': cachedCount,
    if (isCachedOnly) 'isCachedOnly': true,
  };

  factory LanSharedGallerySummary.fromJson(Map<String, dynamic> json) {
    List<int>? coverBytes;
    final String? encodedCover = json['coverBytes'] as String?;
    if (encodedCover != null && encodedCover.isNotEmpty) {
      try {
        coverBytes = base64Url.decode(base64Url.normalize(encodedCover));
      } on FormatException {
        coverBytes = null;
      }
    }
    return LanSharedGallerySummary(
      deviceId: json['deviceId'] as String? ?? '',
      deviceName: json['deviceName'] as String? ?? '',
      gid: (json['gid'] as num?)?.toInt() ?? 0,
      token: json['token'] as String? ?? '',
      title: json['title'] as String? ?? '',
      galleryUrl: json['galleryUrl'] as String? ?? '',
      pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
      category: json['category'] as String? ?? '',
      publishTime: json['publishTime'] as String? ?? '',
      coverUrl: json['coverUrl'] as String?,
      coverBytes: coverBytes,
      cachedCount: (json['cachedCount'] as num?)?.toInt(),
      isCachedOnly: json['isCachedOnly'] as bool? ?? false,
    );
  }
}

/// Metadata for a single cached image page advertised by a LAN peer.
class LanCachedGalleryPageInfo {
  final int serialNo;
  final String href;
  final Map<String, dynamic> image;

  const LanCachedGalleryPageInfo({
    required this.serialNo,
    required this.href,
    required this.image,
  });

  Map<String, dynamic> toJson() => {
    'serialNo': serialNo,
    'href': href,
    'image': image,
  };

  factory LanCachedGalleryPageInfo.fromJson(Map<String, dynamic> json) =>
      LanCachedGalleryPageInfo(
        serialNo: (json['serialNo'] as num?)?.toInt() ?? 0,
        href: json['href'] as String? ?? '',
        image: Map<String, dynamic>.from(json['image'] as Map? ?? const {}),
      );
}

/// A gallery a trusted peer asks this device to download on its behalf (LAN
/// remote download). Carries the metadata needed to seed the download task;
/// the host fills in its own group/settings and fetches details over its own
/// network connection.
class LanRemoteDownloadRequest {
  final int gid;
  final String galleryUrl;
  final String token;
  final String title;
  final String category;
  final int pageCount;
  final String? uploader;
  final String publishTime;
  final List<String> tags;
  final bool downloadOriginalImage;

  const LanRemoteDownloadRequest({
    required this.gid,
    required this.galleryUrl,
    required this.token,
    required this.title,
    required this.category,
    required this.pageCount,
    this.uploader,
    this.publishTime = '',
    this.tags = const <String>[],
    this.downloadOriginalImage = false,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'gid': gid,
    'galleryUrl': galleryUrl,
    'token': token,
    'title': title,
    'category': category,
    'pageCount': pageCount,
    if (uploader != null) 'uploader': uploader,
    'publishTime': publishTime,
    'tags': tags,
    'downloadOriginalImage': downloadOriginalImage,
  };
}

class LanSharedGalleryPage {
  final String revision;
  final String? nextCursor;
  final List<LanSharedGallerySummary> galleries;
  final bool incremental;

  const LanSharedGalleryPage({
    required this.revision,
    required this.nextCursor,
    required this.galleries,
    this.incremental = false,
  });

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'nextCursor': nextCursor,
    'incremental': incremental,
    'galleries': galleries.map((gallery) => gallery.toJson()).toList(),
  };

  factory LanSharedGalleryPage.fromJson(Map<String, dynamic> json) =>
      LanSharedGalleryPage(
        revision: json['revision'] as String? ?? '',
        nextCursor: json['nextCursor'] as String?,
        incremental: json['incremental'] as bool? ?? false,
        galleries:
            (json['galleries'] as List? ?? const [])
                .whereType<Map>()
                .map(
                  (gallery) => LanSharedGallerySummary.fromJson(
                    Map<String, dynamic>.from(gallery),
                  ),
                )
                .toList(),
      );
}

extension _IterableFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final Iterator<T> iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

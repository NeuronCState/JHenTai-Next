import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Public LAN v2 wire contract.  The construction deliberately delegates all
/// cryptographic operations to package:cryptography; this file only composes
/// the documented X25519, HKDF-SHA-256 and XChaCha20-Poly1305 APIs.
class LanProtocolV2 {
  static const int version = 2;
  static const int legacyVersion = 1;
  static const int maxRecordPlaintextBytes = 64 * 1024;
  static const int maxBinaryChunkBytes = 256 * 1024;
  static const int maxImageChunkBytes = 32 * 1024;
  static const String binaryFramesCapability = 'binaryFramesV1';
  static const String bidirectionalCapability = 'bidirectionalV1';
  /// `cache_image` answers travel as bounded binary chunks instead of base64
  /// inside JSON records.
  static const String binaryImageCapability = 'binaryImageV1';

  /// The receiver acknowledges received records so the sender can bound the
  /// amount of bulk data in flight.
  static const String flowAckCapability = 'flowAckV1';

  /// `cache_image` / `fetch_url_image` are acknowledged at once and kept alive
  /// with `progress` messages, accept a priority, and can be cancelled.
  static const String requestProgressCapability = 'requestProgressV1';

  /// Payload size of one `binaryImageV1` chunk.
  static const int binaryImageChunkBytes = 256 * 1024;

  /// Largest image accepted by either image transfer path.
  static const int maxImageBytes = 96 * 1024 * 1024;

  /// Bulk bytes allowed to be unacknowledged under [flowAckCapability].
  static const int flowWindowBytes = 1024 * 1024;

  /// The receiver sends a `flow_ack` after receiving this many bytes.
  static const int flowAckEveryBytes = 256 * 1024;

  static const String cipherSuite = 'X25519-HKDF-SHA256-XChaCha20-Poly1305';

  static const List<String> capabilities = <String>[
    'secureSessionV2',
    'galleryManifestV1',
    'galleryPaginationV1',
    'imageChunkingV1',
    'coverCacheV1',
    'serverStatusV1',
    'loginStateV1',
    'applicationHistoryV1',
    'applicationSettingsV1',
    'indexedCacheUploadV1',
    'translationResultsV1',
    binaryFramesCapability,
    bidirectionalCapability,
    binaryImageCapability,
    flowAckCapability,
    requestProgressCapability,
  ];

  static String encodeBytes(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static List<int> decodeBytes(String value) =>
      base64Url.decode(base64Url.normalize(value));

  static List<String> negotiateCapabilities(
    Iterable<String> offered,
    Iterable<String> supported,
  ) {
    final Set<String> supportedSet = supported.toSet();
    return offered.where(supportedSet.contains).toSet().toList()..sort();
  }

  static int? negotiateVersion(Iterable<int> offered) {
    final List<int> versions =
        offered
            .where(
              (int version) =>
                  version == LanProtocolV2.version || version == legacyVersion,
            )
            .toSet()
            .toList()
          ..sort((int a, int b) => b.compareTo(a));
    return versions.isEmpty ? null : versions.first;
  }

  /// Canonical JSON is used for signatures and AEAD associated data.  Sorting
  /// keys prevents map insertion order from becoming a protocol dependency.
  static String canonicalJson(Object? value) =>
      jsonEncode(_canonicalize(value));

  static Object? _canonicalize(Object? value) {
    if (value is Map) {
      final List<String> keys = value.keys.map((Object? key) => '$key').toList()
        ..sort();
      return <String, Object?>{
        for (final String key in keys) key: _canonicalize(value[key]),
      };
    }
    if (value is Iterable) {
      return value.map(_canonicalize).toList(growable: false);
    }
    return value;
  }
}

class LanProtocolException implements Exception {
  final String message;

  const LanProtocolException(this.message);

  @override
  String toString() => 'LanProtocolException: $message';
}

/// Priority of an image request in the host queue (`params.priority`). An
/// omitted value means [normal].
enum LanImageRequestPriority { prefetch, normal, current }

/// Lets a caller abandon image requests it no longer needs.
class LanRequestCancellation {
  final Set<void Function()> _listeners = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    for (final void Function() listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  /// Runs [listener] on cancellation and returns a function that removes it.
  void Function() addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }
}

class LanRequestOptions {
  static const Symbol _zoneKey = #jhentaiLanRequestOptions;

  final LanImageRequestPriority priority;
  final LanRequestCancellation? cancellation;

  const LanRequestOptions({
    this.priority = LanImageRequestPriority.normal,
    this.cancellation,
  });

  static LanRequestOptions get current =>
      Zone.current[_zoneKey] as LanRequestOptions? ?? const LanRequestOptions();

  /// Applies these options to every LAN image request made inside [body],
  /// without widening the signatures of the request chain in between.
  T run<T>(T Function() body) =>
      runZoned(body, zoneValues: <Object?, Object?>{_zoneKey: this});
}

/// One wire record that has not been encrypted yet. [seal] assigns the send
/// sequence, so records must be sealed one at a time in the order they are
/// written to the socket.
class LanPendingRecord {
  final int plainBytes;
  final Future<Object> Function() _seal;

  const LanPendingRecord._(this.plainBytes, this._seal);

  /// Returns the JSON text ([String]) or binary ([Uint8List]) wire frame.
  Future<Object> seal() => _seal();
}

class LanProtocolNegotiation {
  final int version;
  final Set<String> capabilities;

  const LanProtocolNegotiation({
    required this.version,
    required this.capabilities,
  });

  static LanProtocolNegotiation? negotiate({
    required Iterable<int> offered,
    required Iterable<int> supported,
  }) {
    if (!offered.contains(LanProtocolV2.version) ||
        !supported.contains(LanProtocolV2.version)) {
      return null;
    }
    return const LanProtocolNegotiation(
      version: LanProtocolV2.version,
      capabilities: <String>{},
    );
  }
}

class LanBinaryEnvelope {
  final Map<String, dynamic> meta;
  final Uint8List payload;

  const LanBinaryEnvelope({required this.meta, required this.payload});
}

/// A bidirectional v2 record layer. Each direction has an independent key,
/// nonce prefix and strictly increasing 64-bit sequence. A record with any
/// sequence other than the next expected value is rejected before decryption,
/// which rejects duplicates and reordering on the ordered WebSocket stream.
class LanSecureSession {
  static const int maxFragmentCount = 2048;
  static const int maxReassembledBytes = 96 * 1024 * 1024;
  static const int _binaryHeaderLength = 16;
  static const int _binaryMagic0 = 0x4A; // 'J'
  static const int _binaryMagic1 = 0x48; // 'H'
  static const int _binaryFlagSingle = 0x01;
  static const int _binaryFlagChunked = 0x02;
  static final Xchacha20 _aead = Xchacha20.poly1305Aead();

  final SecretKey _sendKey;
  final SecretKey _receiveKey;
  final List<int> _sendNoncePrefix;
  final List<int> _receiveNoncePrefix;
  int _nextSendSequence = 0;
  int _nextReceiveSequence = 0;
  bool _closed = false;

  // Receive-side fragment assembly for records split across the 64KiB record
  // cap. Fragments arrive sequentially and are buffered until the final one.
  final List<int> _fragmentBuffer = <int>[];
  int _expectedFragmentTotal = 0;
  int _expectedFragmentIndex = 0;

  // Receive-side fragment assembly for encrypted binary frames.
  final BytesBuilder _binaryFragmentBuffer = BytesBuilder(copy: false);
  int _expectedBinaryFragmentTotal = 0;
  int _expectedBinaryFragmentIndex = 0;

  LanSecureSession._({
    required SecretKey sendKey,
    required SecretKey receiveKey,
    required List<int> sendNoncePrefix,
    required List<int> receiveNoncePrefix,
  }) : _sendKey = sendKey,
       _receiveKey = receiveKey,
       _sendNoncePrefix = List<int>.unmodifiable(sendNoncePrefix),
       _receiveNoncePrefix = List<int>.unmodifiable(receiveNoncePrefix);

  static Future<LanSecureSession> derive({
    required SimpleKeyPair localEphemeralKeyPair,
    required SimplePublicKey remoteEphemeralPublicKey,
    required List<int> clientNonce,
    required List<int> serverNonce,
    required List<int> transcript,
    required bool isClient,
  }) async {
    if (clientNonce.length != 32 || serverNonce.length != 32) {
      throw const LanProtocolException('LAN v2 nonces must be 32 bytes');
    }
    final SecretKey sharedSecret = await X25519().sharedSecretKey(
      keyPair: localEphemeralKeyPair,
      remotePublicKey: remoteEphemeralPublicKey,
    );
    final SecretKey derived = await Hkdf(hmac: Hmac.sha256(), outputLength: 96)
        .deriveKey(
          secretKey: sharedSecret,
          nonce: <int>[...clientNonce, ...serverNonce],
          info: <int>[
            ...utf8.encode('JHenTai LAN v2 secure session'),
            ...transcript,
          ],
        );
    final List<int> material = List<int>.from(await derived.extractBytes());
    sharedSecret.destroy();
    final SecretKey clientWriteKey = SecretKeyData(
      material.sublist(0, 32),
      overwriteWhenDestroyed: true,
      debugLabel: 'jhentai-lan-v2-client-write',
    );
    final SecretKey serverWriteKey = SecretKeyData(
      material.sublist(32, 64),
      overwriteWhenDestroyed: true,
      debugLabel: 'jhentai-lan-v2-server-write',
    );
    final List<int> clientNoncePrefix = material.sublist(64, 80);
    final List<int> serverNoncePrefix = material.sublist(80, 96);
    for (int index = 0; index < material.length; index++) {
      material[index] = 0;
    }
    derived.destroy();
    return LanSecureSession._(
      sendKey: isClient ? clientWriteKey : serverWriteKey,
      receiveKey: isClient ? serverWriteKey : clientWriteKey,
      sendNoncePrefix: isClient ? clientNoncePrefix : serverNoncePrefix,
      receiveNoncePrefix: isClient ? serverNoncePrefix : clientNoncePrefix,
    );
  }

  Future<Map<String, dynamic>> encrypt(Map<String, dynamic> payload) async {
    final List<int> clearText = utf8.encode(
      LanProtocolV2.canonicalJson(payload),
    );
    if (clearText.length > LanProtocolV2.maxRecordPlaintextBytes) {
      throw const LanProtocolException('LAN v2 record payload is too large');
    }
    return _encryptFragment(clearText, fragmentIndex: null, fragmentTotal: null);
  }

  /// Encrypts [payload] into one or more records. Payloads that exceed the
  /// single-record cap are split into a sequence of fragment records, each
  /// carrying its `fragIndex`/`fragTotal` in the authenticated record header.
  /// The receiver reassembles them before handing the payload to the caller.
  Future<List<Map<String, dynamic>>> encryptChunked(
    Map<String, dynamic> payload,
  ) async {
    final List<Map<String, dynamic>> records = <Map<String, dynamic>>[];
    for (final ({
      List<int> clearText,
      int? index,
      int? total,
    }) fragment in _textFragments(payload)) {
      records.add(
        await _encryptFragment(
          fragment.clearText,
          fragmentIndex: fragment.index,
          fragmentTotal: fragment.total,
        ),
      );
    }
    return records;
  }

  /// Splits [payload] like [encryptChunked] but leaves encryption to the
  /// caller, one record at a time.
  List<LanPendingRecord> prepareRecords(Map<String, dynamic> payload) =>
      <LanPendingRecord>[
        for (final ({
          List<int> clearText,
          int? index,
          int? total,
        }) fragment in _textFragments(payload))
          LanPendingRecord._(
            fragment.clearText.length,
            () async => jsonEncode(
              await _encryptFragment(
                fragment.clearText,
                fragmentIndex: fragment.index,
                fragmentTotal: fragment.total,
              ),
            ),
          ),
      ];

  List<({List<int> clearText, int? index, int? total})> _textFragments(
    Map<String, dynamic> payload,
  ) {
    final List<int> clearText = utf8.encode(
      LanProtocolV2.canonicalJson(payload),
    );
    const int cap = LanProtocolV2.maxRecordPlaintextBytes;
    if (clearText.length <= cap) {
      return [(clearText: clearText, index: null, total: null)];
    }
    final int total = (clearText.length + cap - 1) ~/ cap;
    return [
      for (int index = 0; index < total; index++)
        (
          clearText: clearText.sublist(
            index * cap,
            min((index + 1) * cap, clearText.length),
          ),
          index: index,
          total: total,
        ),
    ];
  }

  Future<Map<String, dynamic>> _encryptFragment(
    List<int> clearText, {
    required int? fragmentIndex,
    required int? fragmentTotal,
  }) async {
    _ensureOpen();
    final int sequence = _nextSendSequence;
    _checkSequenceRange(sequence);
    final Map<String, dynamic> header = <String, dynamic>{
      'v': LanProtocolV2.version,
      'seq': sequence,
      if (fragmentIndex != null) 'fragIndex': fragmentIndex,
      if (fragmentTotal != null) 'fragTotal': fragmentTotal,
    };
    final SecretBox box = await _aead.encrypt(
      clearText,
      secretKey: _sendKey,
      nonce: _nonce(_sendNoncePrefix, sequence),
      aad: utf8.encode(LanProtocolV2.canonicalJson(header)),
    );
    _nextSendSequence++;
    return <String, dynamic>{
      ...header,
      'cipherSuite': LanProtocolV2.cipherSuite,
      'ciphertext': base64UrlEncode(<int>[
        ...box.cipherText,
        ...box.mac.bytes,
      ]).replaceAll('=', ''),
    };
  }

  /// Decrypts one record and returns the assembled application payload.
  ///
  /// Returns `null` for an intermediate fragment of a larger message — the
  /// receiver must keep reading until a non-null payload comes back. Fragments
  /// are validated for ordering and reassembled transparently.
  Future<Map<String, dynamic>?> decrypt(Map<String, dynamic> record) async {
    _ensureOpen();
    if (record['v'] != LanProtocolV2.version ||
        record['cipherSuite'] != LanProtocolV2.cipherSuite) {
      throw const LanProtocolException(
        'LAN v2 record version or cipher suite mismatch',
      );
    }
    final int? sequence = (record['seq'] as num?)?.toInt();
    if (sequence == null || sequence != _nextReceiveSequence) {
      throw LanProtocolException(
        'LAN v2 replay or out-of-order record: expected $_nextReceiveSequence, got $sequence',
      );
    }
    final int? fragIndex = (record['fragIndex'] as num?)?.toInt();
    final int? fragTotal = (record['fragTotal'] as num?)?.toInt();
    if ((fragIndex == null) != (fragTotal == null)) {
      throw const LanProtocolException('LAN v2 fragment markers are invalid');
    }
    final String encoded = record['ciphertext'] as String? ?? '';
    final List<int> concatenated;
    try {
      concatenated = base64Url.decode(base64Url.normalize(encoded));
    } on FormatException {
      throw const LanProtocolException('LAN v2 ciphertext is not base64');
    }
    if (concatenated.length < 16) {
      throw const LanProtocolException('LAN v2 ciphertext is truncated');
    }
    final int split = concatenated.length - 16;
    final SecretBox box = SecretBox(
      concatenated.sublist(0, split),
      nonce: _nonce(_receiveNoncePrefix, sequence),
      mac: Mac(concatenated.sublist(split)),
    );
    final List<int> clearText;
    try {
      clearText = await _aead.decrypt(
        box,
        secretKey: _receiveKey,
        aad: utf8.encode(
          LanProtocolV2.canonicalJson(<String, dynamic>{
            'v': LanProtocolV2.version,
            'seq': sequence,
            if (fragIndex != null) 'fragIndex': fragIndex,
            if (fragTotal != null) 'fragTotal': fragTotal,
          }),
        ),
      );
    } on SecretBoxAuthenticationError {
      throw const LanProtocolException('LAN v2 record authentication failed');
    }
    _nextReceiveSequence++;

    if (fragIndex == null) {
      final dynamic decoded = jsonDecode(utf8.decode(clearText));
      if (decoded is! Map) {
        throw const LanProtocolException('LAN v2 payload must be an object');
      }
      return Map<String, dynamic>.from(decoded);
    }
    if (fragTotal == null ||
        fragTotal <= 0 ||
        fragTotal > maxFragmentCount ||
        fragIndex < 0 ||
        fragIndex >= fragTotal ||
        (_expectedFragmentTotal != 0 && fragIndex != _expectedFragmentIndex)) {
      _expectedFragmentTotal = 0;
      _fragmentBuffer.clear();
      throw LanProtocolException(
        'LAN v2 fragment out of order: got $fragIndex/$fragTotal expected '
        '$_expectedFragmentIndex/$_expectedFragmentTotal',
      );
    }
    if (_expectedFragmentTotal == 0 || fragIndex == 0) {
      _fragmentBuffer.clear();
      _expectedFragmentTotal = fragTotal;
      _expectedFragmentIndex = 0;
    }
    if (fragTotal != _expectedFragmentTotal ||
        fragIndex != _expectedFragmentIndex) {
      _expectedFragmentTotal = 0;
      _fragmentBuffer.clear();
      throw LanProtocolException(
        'LAN v2 fragment out of order: got $fragIndex/$fragTotal expected '
        '$_expectedFragmentIndex/$_expectedFragmentTotal',
      );
    }
    if (_fragmentBuffer.length + clearText.length > maxReassembledBytes) {
      _expectedFragmentTotal = 0;
      _fragmentBuffer.clear();
      throw const LanProtocolException(
        'LAN v2 fragmented payload exceeds maximum size',
      );
    }
    _fragmentBuffer.addAll(clearText);
    _expectedFragmentIndex++;
    if (fragIndex < fragTotal - 1) {
      return null;
    }
    _expectedFragmentTotal = 0;
    final dynamic decoded = jsonDecode(utf8.decode(_fragmentBuffer));
    _fragmentBuffer.clear();
    if (decoded is! Map) {
      throw const LanProtocolException('LAN v2 payload must be an object');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Encrypts a JSON metadata header paired with raw binary [payload] into
  /// one or more WebSocket binary wire frames (each at most
  /// [LanProtocolV2.maxBinaryChunkBytes] of plaintext), sharing the unified
  /// sequence counter with text records for replay and order protection.
  Future<List<Uint8List>> encryptBinaryChunked(
    Map<String, dynamic> meta,
    List<int> payload,
  ) async {
    final List<Uint8List> wireFrames = <Uint8List>[];
    for (final LanPendingRecord record in prepareBinaryRecords(meta, payload)) {
      wireFrames.add(await record.seal() as Uint8List);
    }
    return wireFrames;
  }

  /// Splits one binary message like [encryptBinaryChunked] but leaves
  /// encryption to the caller. [maxFramePlaintextBytes] may be raised so a
  /// full-size payload chunk plus its metadata still fits one frame.
  List<LanPendingRecord> prepareBinaryRecords(
    Map<String, dynamic> meta,
    List<int> payload, {
    int maxFramePlaintextBytes = LanProtocolV2.maxBinaryChunkBytes,
  }) {
    _ensureOpen();
    final List<int> metaBytes = utf8.encode(LanProtocolV2.canonicalJson(meta));
    final int maxPlain = maxFramePlaintextBytes;
    if (4 + metaBytes.length > maxPlain) {
      throw const LanProtocolException(
        'LAN v2 binary frame metadata exceeds chunk limit',
      );
    }
    if (4 + metaBytes.length + payload.length > maxReassembledBytes) {
      throw const LanProtocolException(
        'LAN v2 binary payload exceeds maximum size',
      );
    }
    final Uint8List bytes =
        payload is Uint8List ? payload : Uint8List.fromList(payload);
    final int firstPayloadLength = min(
      bytes.length,
      maxPlain - (4 + metaBytes.length),
    );
    final int total =
        1 + (bytes.length - firstPayloadLength + maxPlain - 1) ~/ maxPlain;
    if (total > maxFragmentCount) {
      throw const LanProtocolException(
        'LAN v2 binary payload exceeds maximum fragment count',
      );
    }
    final int flags = total == 1 ? _binaryFlagSingle : _binaryFlagChunked;
    Uint8List firstPlaintext() {
      final BytesBuilder first = BytesBuilder(copy: false);
      final ByteData lenBuf = ByteData(4)..setUint32(0, metaBytes.length);
      first.add(lenBuf.buffer.asUint8List());
      first.add(metaBytes);
      first.add(Uint8List.sublistView(bytes, 0, firstPayloadLength));
      return first.takeBytes();
    }

    final List<LanPendingRecord> records = <LanPendingRecord>[
      LanPendingRecord._(
        4 + metaBytes.length + firstPayloadLength,
        () => _encryptBinaryFrame(firstPlaintext(), flags, 0, total),
      ),
    ];
    int offset = firstPayloadLength;
    for (int index = 1; index < total; index++) {
      final int start = offset;
      final int end = min(start + maxPlain, bytes.length);
      records.add(
        LanPendingRecord._(
          end - start,
          () => _encryptBinaryFrame(
            Uint8List.sublistView(bytes, start, end),
            flags,
            index,
            total,
          ),
        ),
      );
      offset = end;
    }
    return records;
  }

  Future<Uint8List> _encryptBinaryFrame(
    Uint8List clearText,
    int flags,
    int index,
    int total,
  ) async {
    _ensureOpen();
    final int sequence = _nextSendSequence;
    _checkSequenceRange(sequence);
    final Uint8List header = Uint8List(_binaryHeaderLength);
    final ByteData hd = ByteData.sublistView(header);
    header[0] = _binaryMagic0;
    header[1] = _binaryMagic1;
    header[2] = LanProtocolV2.version;
    header[3] = flags;
    hd.setUint64(4, sequence);
    hd.setUint16(12, index);
    hd.setUint16(14, total);
    final SecretBox box = await _aead.encrypt(
      clearText,
      secretKey: _sendKey,
      nonce: _nonce(_sendNoncePrefix, sequence),
      aad: header,
    );
    _nextSendSequence++;
    final Uint8List frame = Uint8List(
      _binaryHeaderLength + box.cipherText.length + box.mac.bytes.length,
    );
    frame.setRange(0, _binaryHeaderLength, header);
    frame.setRange(
      _binaryHeaderLength,
      _binaryHeaderLength + box.cipherText.length,
      box.cipherText,
    );
    frame.setRange(
      _binaryHeaderLength + box.cipherText.length,
      frame.length,
      box.mac.bytes,
    );
    return frame;
  }

  /// Decrypts one WebSocket binary wire frame. Returns `null` for intermediate
  /// chunks and returns the complete [LanBinaryEnvelope] on the final frame.
  Future<LanBinaryEnvelope?> decryptBinaryFrame(Uint8List wireFrame) async {
    _ensureOpen();
    if (wireFrame.length < _binaryHeaderLength + 16) {
      throw const LanProtocolException('LAN v2 binary frame is truncated');
    }
    final Uint8List header = Uint8List.sublistView(
      wireFrame,
      0,
      _binaryHeaderLength,
    );
    if (header[0] != _binaryMagic0 || header[1] != _binaryMagic1) {
      throw const LanProtocolException('LAN v2 binary frame magic mismatch');
    }
    if (header[2] != LanProtocolV2.version) {
      throw const LanProtocolException('LAN v2 binary frame version mismatch');
    }
    final int flags = header[3];
    if (flags != _binaryFlagSingle && flags != _binaryFlagChunked) {
      throw const LanProtocolException('LAN v2 binary frame flags invalid');
    }
    final ByteData hd = ByteData.sublistView(header);
    final int sequence = hd.getUint64(4);
    if (sequence != _nextReceiveSequence) {
      throw LanProtocolException(
        'LAN v2 replay or out-of-order binary frame: '
        'expected $_nextReceiveSequence, got $sequence',
      );
    }
    final int fragIndex = hd.getUint16(12);
    final int fragTotal = hd.getUint16(14);
    if (flags == _binaryFlagSingle && (fragIndex != 0 || fragTotal != 1)) {
      throw const LanProtocolException(
        'LAN v2 single binary frame has invalid fragment indices',
      );
    }
    final int cipherEnd = wireFrame.length - 16;
    final SecretBox box = SecretBox(
      Uint8List.sublistView(wireFrame, _binaryHeaderLength, cipherEnd),
      nonce: _nonce(_receiveNoncePrefix, sequence),
      mac: Mac(Uint8List.sublistView(wireFrame, cipherEnd)),
    );
    final List<int> clearText;
    try {
      clearText = await _aead.decrypt(
        box,
        secretKey: _receiveKey,
        aad: header,
      );
    } on SecretBoxAuthenticationError {
      throw const LanProtocolException(
        'LAN v2 binary frame authentication failed',
      );
    }
    _nextReceiveSequence++;

    if (flags == _binaryFlagSingle) {
      return _decodeBinaryEnvelope(Uint8List.fromList(clearText));
    }
    if (fragTotal == 0 ||
        fragTotal > maxFragmentCount ||
        fragIndex >= fragTotal ||
        (_expectedBinaryFragmentTotal != 0 &&
            fragIndex != _expectedBinaryFragmentIndex)) {
      _resetBinaryAssembly();
      throw LanProtocolException(
        'LAN v2 binary fragment out of order: got $fragIndex/$fragTotal '
        'expected $_expectedBinaryFragmentIndex/$_expectedBinaryFragmentTotal',
      );
    }
    if (_expectedBinaryFragmentTotal == 0 || fragIndex == 0) {
      _resetBinaryAssembly();
      _expectedBinaryFragmentTotal = fragTotal;
      _expectedBinaryFragmentIndex = 0;
    }
    if (fragTotal != _expectedBinaryFragmentTotal ||
        fragIndex != _expectedBinaryFragmentIndex) {
      _resetBinaryAssembly();
      throw LanProtocolException(
        'LAN v2 binary fragment out of order: got $fragIndex/$fragTotal '
        'expected $_expectedBinaryFragmentIndex/$_expectedBinaryFragmentTotal',
      );
    }
    if (_binaryFragmentBuffer.length + clearText.length > maxReassembledBytes) {
      _resetBinaryAssembly();
      throw const LanProtocolException(
        'LAN v2 fragmented binary payload exceeds maximum size',
      );
    }
    _binaryFragmentBuffer.add(clearText);
    _expectedBinaryFragmentIndex++;
    if (fragIndex < fragTotal - 1) {
      return null;
    }
    final Uint8List assembled = _binaryFragmentBuffer.takeBytes();
    _expectedBinaryFragmentTotal = 0;
    _expectedBinaryFragmentIndex = 0;
    return _decodeBinaryEnvelope(assembled);
  }

  void _resetBinaryAssembly() {
    _expectedBinaryFragmentTotal = 0;
    _expectedBinaryFragmentIndex = 0;
    _binaryFragmentBuffer.clear();
  }

  static LanBinaryEnvelope _decodeBinaryEnvelope(Uint8List assembled) {
    if (assembled.length < 4) {
      throw const LanProtocolException('LAN v2 binary envelope is truncated');
    }
    final int metaLen = ByteData.sublistView(assembled, 0, 4).getUint32(0);
    if (4 + metaLen > assembled.length) {
      throw const LanProtocolException(
        'LAN v2 binary envelope metadata is truncated',
      );
    }
    final dynamic decoded = jsonDecode(
      utf8.decode(Uint8List.sublistView(assembled, 4, 4 + metaLen)),
    );
    if (decoded is! Map) {
      throw const LanProtocolException(
        'LAN v2 binary envelope metadata must be an object',
      );
    }
    return LanBinaryEnvelope(
      meta: Map<String, dynamic>.from(decoded),
      payload: Uint8List.fromList(
        Uint8List.sublistView(assembled, 4 + metaLen),
      ),
    );
  }

  int get nextSendSequence => _nextSendSequence;
  int get nextReceiveSequence => _nextReceiveSequence;

  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _sendKey.destroy();
    _receiveKey.destroy();
  }

  void _ensureOpen() {
    if (_closed) {
      throw const LanProtocolException('LAN v2 secure session is closed');
    }
  }

  void _checkSequenceRange(int sequence) {
    if (sequence < 0 || sequence > 0x7fffffffffffffff) {
      throw const LanProtocolException(
        'LAN v2 sequence exhausted; rekey required',
      );
    }
  }

  List<int> _nonce(List<int> prefix, int sequence) {
    final ByteData bytes = ByteData(8)..setInt64(0, sequence, Endian.big);
    return <int>[...prefix, ...bytes.buffer.asUint8List()];
  }
}

/// Bounded work queue for server-side image reads/downloads. Higher priority
/// runs first; equal priorities run in arrival order.
class LanTaskQueue {
  final int maxConcurrent;
  final List<({int priority, Future<void> Function() task})> _pending =
      <({int priority, Future<void> Function() task})>[];
  int _active = 0;

  LanTaskQueue({this.maxConcurrent = 2}) : assert(maxConcurrent > 0);

  /// Concurrency for this device: 2-3 on mobile, 2-6 on desktop.
  static int concurrencyFor({required int processors, required bool mobile}) =>
      mobile ? (processors ~/ 3).clamp(2, 3) : (processors ~/ 2).clamp(2, 6);

  int get activeCount => _active;
  int get pendingCount => _pending.length;

  Future<T> run<T>(Future<T> Function() task, {int priority = 0}) {
    final Completer<T> completer = Completer<T>();
    int index = _pending.length;
    while (index > 0 && _pending[index - 1].priority < priority) {
      index--;
    }
    _pending.insert(index, (
      priority: priority,
      task: () async {
        try {
          completer.complete(await task());
        } on Object catch (error, stack) {
          completer.completeError(error, stack);
        }
      },
    ));
    _pump();
    return completer.future;
  }

  void _pump() {
    while (_active < maxConcurrent && _pending.isNotEmpty) {
      final Future<void> Function() task = _pending.removeAt(0).task;
      _active++;
      task().whenComplete(() {
        _active--;
        _pump();
      });
    }
  }
}

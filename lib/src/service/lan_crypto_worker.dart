import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Runs XChaCha20-Poly1305 for large LAN records away from the UI isolate.
///
/// The cipher is pure Dart, so a 256 KiB image chunk occupies the calling
/// isolate for several milliseconds: longer than a frame on a phone, and a
/// stall for every other peer on a host. Workers are stateless; the caller
/// keeps the sequence counters and awaits each record, so order is preserved
/// whichever worker serves it.
class LanCryptoWorker {
  LanCryptoWorker({this.workerCount = 2});

  static final LanCryptoWorker instance = LanCryptoWorker();

  /// Smaller records cost less to process than to hand over.
  static const int minOffloadBytes = 16 * 1024;

  static final Xchacha20 _aead = Xchacha20.poly1305Aead();

  final int workerCount;
  Future<List<_Worker>>? _workers;

  /// Encrypts [clearText] and returns the ciphertext followed by the MAC.
  Future<Uint8List> seal({
    required Uint8List key,
    required List<int> nonce,
    required List<int> aad,
    required List<int> clearText,
  }) async {
    final _Worker? worker = await _workerFor(clearText.length);
    if (worker != null) {
      final Uint8List? sealed = await worker.run(
        true,
        key,
        nonce,
        aad,
        clearText,
      );
      if (sealed != null) {
        return sealed;
      }
    }
    return _seal(key, nonce, aad, clearText);
  }

  /// Decrypts [sealed] (ciphertext followed by the MAC). Throws
  /// [SecretBoxAuthenticationError] when it was not made with this key.
  Future<Uint8List> open({
    required Uint8List key,
    required List<int> nonce,
    required List<int> aad,
    required Uint8List sealed,
  }) async {
    final _Worker? worker = await _workerFor(sealed.length);
    if (worker != null) {
      final ({Uint8List? bytes, bool authFailed}) result = await worker.runOpen(
        key,
        nonce,
        aad,
        sealed,
      );
      if (result.bytes != null) {
        return result.bytes!;
      }
      if (result.authFailed) {
        throw SecretBoxAuthenticationError();
      }
    }
    return _open(key, nonce, aad, sealed);
  }

  Future<_Worker?> _workerFor(int bytes) async {
    if (bytes < minOffloadBytes) {
      return null;
    }
    final List<_Worker> workers = await (_workers ??= _start());
    _Worker? best;
    for (final _Worker worker in workers) {
      if (!worker.closed && (best == null || worker.pending < best.pending)) {
        best = worker;
      }
    }
    return best;
  }

  Future<List<_Worker>> _start() async {
    final List<_Worker> workers = <_Worker>[];
    for (int index = 0; index < workerCount; index++) {
      try {
        workers.add(await _Worker.spawn());
      } on Object {
        // No isolate available: records are processed inline.
        break;
      }
    }
    return workers;
  }

  static Future<Uint8List> _seal(
    Uint8List key,
    List<int> nonce,
    List<int> aad,
    List<int> clearText,
  ) async {
    final SecretBox box = await _aead.encrypt(
      clearText,
      secretKey: SecretKeyData(key),
      nonce: nonce,
      aad: aad,
    );
    final int length = box.cipherText.length;
    return Uint8List(length + box.mac.bytes.length)
      ..setRange(0, length, box.cipherText)
      ..setAll(length, box.mac.bytes);
  }

  static Future<Uint8List> _open(
    Uint8List key,
    List<int> nonce,
    List<int> aad,
    Uint8List sealed,
  ) async {
    final int split = sealed.length - 16;
    final List<int> clearText = await _aead.decrypt(
      SecretBox(
        Uint8List.sublistView(sealed, 0, split),
        nonce: nonce,
        mac: Mac(Uint8List.sublistView(sealed, split)),
      ),
      secretKey: SecretKeyData(key),
      aad: aad,
    );
    return clearText is Uint8List ? clearText : Uint8List.fromList(clearText);
  }
}

typedef _Request =
    ({
      int id,
      bool seal,
      Uint8List key,
      List<int> nonce,
      List<int> aad,
      TransferableTypedData data,
    });

class _Worker {
  _Worker._(this._requests, this._replies);

  final SendPort _requests;
  final RawReceivePort _replies;
  final Map<int, Completer<({Uint8List? bytes, bool authFailed})>> _pending =
      <int, Completer<({Uint8List? bytes, bool authFailed})>>{};
  int _nextId = 0;
  bool closed = false;

  int get pending => _pending.length;

  static Future<_Worker> spawn() async {
    final Completer<SendPort> ready = Completer<SendPort>();
    _Worker? worker;
    final RawReceivePort replies = RawReceivePort();
    // An idle worker must not keep the process alive.
    replies.keepIsolateAlive = false;
    replies.handler = (Object? message) {
      if (message is SendPort) {
        ready.complete(message);
      } else if (message is (int, TransferableTypedData?, bool)) {
        worker?._pending.remove(message.$1)?.complete((
          bytes: message.$2?.materialize().asUint8List(),
          authFailed: message.$3,
        ));
      } else {
        // The exit notification.
        worker?._close();
        if (!ready.isCompleted) {
          ready.completeError(StateError('LAN crypto worker exited'));
        }
      }
    };
    try {
      await Isolate.spawn(
        _main,
        replies.sendPort,
        onExit: replies.sendPort,
        debugName: 'lan-crypto',
      );
      return worker = _Worker._(await ready.future, replies);
    } on Object {
      replies.close();
      rethrow;
    }
  }

  /// Returns null when the record was rejected or the worker is gone.
  Future<Uint8List?> run(
    bool seal,
    Uint8List key,
    List<int> nonce,
    List<int> aad,
    List<int> data,
  ) async {
    final res = await _enqueue(seal, key, nonce, aad, data);
    return res.bytes;
  }

  Future<({Uint8List? bytes, bool authFailed})> runOpen(
    Uint8List key,
    List<int> nonce,
    List<int> aad,
    List<int> data,
  ) => _enqueue(false, key, nonce, aad, data);

  Future<({Uint8List? bytes, bool authFailed})> _enqueue(
    bool seal,
    Uint8List key,
    List<int> nonce,
    List<int> aad,
    List<int> data,
  ) {
    final int id = _nextId++;
    final Completer<({Uint8List? bytes, bool authFailed})> completer =
        Completer<({Uint8List? bytes, bool authFailed})>();
    _pending[id] = completer;
    _requests.send((
      id: id,
      seal: seal,
      key: key,
      nonce: nonce,
      aad: aad,
      data: TransferableTypedData.fromList(<TypedData>[
        data is Uint8List ? data : Uint8List.fromList(data),
      ]),
    ));
    return completer.future;
  }

  void _close() {
    closed = true;
    _replies.close();
    for (final Completer<({Uint8List? bytes, bool authFailed})> completer
        in _pending.values) {
      completer.complete((bytes: null, authFailed: false));
    }
    _pending.clear();
  }

  static void _main(SendPort replies) {
    final ReceivePort requests = ReceivePort();
    replies.send(requests.sendPort);
    requests.listen((Object? message) async {
      final _Request request = message! as _Request;
      Uint8List? result;
      bool authFailed = false;
      try {
        final Uint8List data = request.data.materialize().asUint8List();
        result =
            request.seal
                ? await LanCryptoWorker._seal(
                  request.key,
                  request.nonce,
                  request.aad,
                  data,
                )
                : await LanCryptoWorker._open(
                  request.key,
                  request.nonce,
                  request.aad,
                  data,
                );
      } on SecretBoxAuthenticationError {
        result = null;
        authFailed = true;
      } on Object {
        result = null;
      }
      replies.send((
        request.id,
        result == null
            ? null
            : TransferableTypedData.fromList(<TypedData>[result]),
        authFailed,
      ));
    });
  }
}

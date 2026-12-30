import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Dart side of BVM's own bindings to vodozemac (native/bvm_olm, Apache-2.0
/// core, no AGPL code).
///
/// The native library has one function that takes a JSON request and
/// returns a JSON response. Accounts and sessions are passed as vodozemac's
/// encrypted pickles, so no native object outlives a call. Calls are
/// synchronous; each one takes well under a millisecond.
abstract final class BvmOlm {
  static _Native? _native;

  /// Loads the library. On Android it ships inside the APK; tests pass the
  /// path of a desktop build.
  static void init({String? libraryPath}) {
    if (_native != null) return;
    final lib = DynamicLibrary.open(
      libraryPath ?? (Platform.isAndroid || Platform.isLinux ? 'libbvm_olm.so' : 'bvm_olm.dll'),
    );
    _native = _Native(lib);
  }

  static Map<String, Object?> call(Map<String, Object?> request) {
    final native = _native;
    if (native == null) throw StateError('BvmOlm.init() was not called');
    final req = jsonEncode(request).toNativeUtf8();
    Pointer<Utf8> res = nullptr;
    try {
      res = native.call(req);
      final decoded = jsonDecode(res.toDartString()) as Map<String, Object?>;
      final ok = decoded['ok'];
      if (ok is Map<String, Object?>) return ok;
      throw OlmException('${decoded['err'] ?? 'unknown error'}');
    } finally {
      // Overwrite the request (it holds the pickle key) before freeing it.
      final bytes = req.cast<Uint8>();
      var i = 0;
      while (bytes[i] != 0) {
        bytes[i++] = 0;
      }
      malloc.free(req);
      if (res != nullptr) native.free(res);
    }
  }

  /// Throws [OlmException] when [signature] is not [publicKey]'s signature
  /// of [message].
  static void verifyEd25519({required String publicKey, required String message, required String signature}) {
    call({'op': 'ed25519_verify', 'public_key': publicKey, 'message': message, 'signature': signature});
  }
}

class OlmException implements Exception {
  const OlmException(this.message);

  final String message;

  @override
  String toString() => 'OlmException: $message';
}

final class _Native {
  _Native(DynamicLibrary lib)
      : call = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Utf8>)>(
          'bvm_olm_call',
        ),
        free = lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('bvm_olm_free');

  final Pointer<Utf8> Function(Pointer<Utf8>) call;
  final void Function(Pointer<Utf8>) free;
}

/// An Olm account (identity keys, one-time keys, fallback key). Holds the
/// encrypted pickle; every change produces a new one, saved by the caller
/// with [toPickleEncrypted].
class OlmAccount {
  OlmAccount._(this._pickle, this._key);

  /// A new account with fresh identity keys.
  factory OlmAccount.create(Uint8List pickleKey) {
    final key = base64Encode(pickleKey);
    return OlmAccount._(BvmOlm.call({'op': 'account_new', 'key': key})['account']! as String, key);
  }

  factory OlmAccount.fromPickleEncrypted({required String pickle, required Uint8List pickleKey}) {
    final account = OlmAccount._(pickle, base64Encode(pickleKey));
    account._loadInfo(); // fails here for a wrong key or a damaged pickle
    return account;
  }

  String _pickle;
  final String _key;
  Map<String, Object?>? _info;

  Map<String, Object?> _loadInfo() =>
      _info ??= BvmOlm.call({'op': 'account_info', 'key': _key, 'account': _pickle});

  void _update(Map<String, Object?> result) {
    _pickle = result['account']! as String;
    _info = null;
  }

  String toPickleEncrypted() => _pickle;

  String get curve25519Key => _loadInfo()['curve25519']! as String;
  String get ed25519Key => _loadInfo()['ed25519']! as String;
  int get maxNumberOfOneTimeKeys => (_loadInfo()['max_one_time_keys']! as num).toInt();

  /// Unpublished one-time keys: key id -> Curve25519 public key (base64).
  Map<String, String> get oneTimeKeys => (_loadInfo()['one_time_keys']! as Map).cast<String, String>();

  /// The unpublished fallback key, if any.
  Map<String, String> get fallbackKey => (_loadInfo()['fallback_key']! as Map).cast<String, String>();

  void generateOneTimeKeys(int count) =>
      _update(BvmOlm.call({'op': 'account_generate_one_time_keys', 'key': _key, 'account': _pickle, 'count': count}));

  void generateFallbackKey() =>
      _update(BvmOlm.call({'op': 'account_generate_fallback_key', 'key': _key, 'account': _pickle}));

  void markKeysAsPublished() =>
      _update(BvmOlm.call({'op': 'account_mark_published', 'key': _key, 'account': _pickle}));

  String sign(String message) =>
      BvmOlm.call({'op': 'account_sign', 'key': _key, 'account': _pickle, 'message': message})['signature']! as String;

  OlmSession createOutboundSession({required String identityKey, required String oneTimeKey}) {
    final r = BvmOlm.call({
      'op': 'session_outbound',
      'key': _key,
      'account': _pickle,
      'identity_key': identityKey,
      'one_time_key': oneTimeKey,
    });
    return OlmSession._(r['session']! as String, _key, r['session_id']! as String);
  }

  /// Opens the session a peer started with [preKeyMessage]. vodozemac checks
  /// that the message comes from [theirIdentityKey] and removes the one-time
  /// key it used, so the account changes (save it afterwards).
  ({OlmSession session, String plaintext}) createInboundSession({
    required String theirIdentityKey,
    required String preKeyMessage,
  }) {
    final r = BvmOlm.call({
      'op': 'session_inbound',
      'key': _key,
      'account': _pickle,
      'identity_key': theirIdentityKey,
      'message': preKeyMessage,
    });
    _update(r);
    return (
      session: OlmSession._(r['session']! as String, _key, r['session_id']! as String),
      plaintext: r['plaintext']! as String,
    );
  }
}

/// An Olm session (Double Ratchet) with one peer.
class OlmSession {
  OlmSession._(this._pickle, this._key, this.sessionId);

  factory OlmSession.fromPickleEncrypted({required String pickle, required Uint8List pickleKey}) {
    final key = base64Encode(pickleKey);
    final id = BvmOlm.call({'op': 'session_id', 'key': key, 'session': pickle})['session_id']! as String;
    return OlmSession._(pickle, key, id);
  }

  String _pickle;
  final String _key;
  final String sessionId;

  String toPickleEncrypted() => _pickle;

  /// Returns the Olm message type (0 = pre-key, 1 = normal) and the body.
  ({int messageType, String ciphertext}) encrypt(String plaintext) {
    final r = BvmOlm.call({'op': 'session_encrypt', 'key': _key, 'session': _pickle, 'plaintext': plaintext});
    _pickle = r['session']! as String;
    return (messageType: (r['type']! as num).toInt(), ciphertext: r['body']! as String);
  }

  /// Throws [OlmException] when this session cannot decrypt the message; the
  /// session is then unchanged.
  String decrypt({required int messageType, required String ciphertext}) {
    final r = BvmOlm.call({
      'op': 'session_decrypt',
      'key': _key,
      'session': _pickle,
      'type': messageType,
      'body': ciphertext,
    });
    _pickle = r['session']! as String;
    return r['plaintext']! as String;
  }
}

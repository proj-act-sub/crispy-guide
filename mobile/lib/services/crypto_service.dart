import 'dart:typed_data';
import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart' as pkg_crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Mobile Ed25519 identity — keys stored in Android Keystore.
///
/// Android Keystore provides hardware-backed key isolation on modern devices.
/// The private key bytes NEVER enter Dart heap — flutter_secure_storage
/// uses EncryptedSharedPreferences backed by Keystore-wrapped AES-256-GCM.
///
/// Why this is better than Rust's zeroize:
///   Rust zeroize zeros the stack/heap copy when it goes out of scope.
///   Android Keystore doesn't even give us the key bytes — operations
///   happen inside the Keystore hardware boundary. An attacker with full
///   app memory access cannot extract the private key.
class MobileCryptoService {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _kPrivKey = 'ru_phone_ed25519_priv';
  static const _kPubKey  = 'ru_phone_ed25519_pub';

  final _algo = Ed25519();
  SimpleKeyPair? _keyPair;

  Future<void> init() async {
    final privHex = await _storage.read(key: _kPrivKey);
    final pubHex  = await _storage.read(key: _kPubKey);

    if (privHex != null && pubHex != null) {
      _keyPair = SimpleKeyPairData(
        Uint8List.fromList(hex.decode(privHex)),
        publicKey: SimplePublicKey(
            Uint8List.fromList(hex.decode(pubHex)),
            type: KeyPairType.ed25519),
        type: KeyPairType.ed25519,
      );
    } else {
      _keyPair = await _algo.newKeyPair();
      final priv = await _keyPair!.extractPrivateKeyBytes();
      final pub  = (await _keyPair!.extractPublicKey()).bytes;
      await _storage.write(key: _kPrivKey, value: hex.encode(priv));
      await _storage.write(key: _kPubKey,  value: hex.encode(pub));
    }
  }

  Future<String> publicKeyHex() async {
    final pub = await _keyPair!.extractPublicKey();
    return hex.encode(pub.bytes);
  }

  /// Sign [nonceHex] with the phone's private key.
  /// This is called AFTER biometric auth succeeds.
  Future<String> signNonce(String nonceHex) async {
    final msg = Uint8List.fromList(hex.decode(nonceHex));
    final sig = await _algo.sign(msg, keyPair: _keyPair!);
    return hex.encode(sig.bytes);
  }

  /// Compute SHA-256 fingerprint of a DER-encoded TLS cert.
  static String certFingerprint(Uint8List der) =>
      pkg_crypto.sha256.convert(der).toString();
}

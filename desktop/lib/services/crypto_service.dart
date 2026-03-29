import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart' as pkg_crypto;
import 'package:cryptography/cryptography.dart';

import 'secure_storage.dart';

/// Desktop Ed25519 identity + TLS certificate management.
///
/// Storage: DesktopSecureStorage (AES-256-GCM, file 0600).
/// Replaces flutter_secure_storage — avoids json.hpp -Werror on Clang 16+.
class DesktopCryptoService {
  static const _kSigningKey   = 'ru_desktop_ed25519_priv';
  static const _kVerifyingKey = 'ru_desktop_ed25519_pub';
  static const _kCertPem      = 'ru_desktop_tls_cert_pem';
  static const _kCertKeyPem   = 'ru_desktop_tls_key_pem';
  static const _kPairToken    = 'ru_desktop_pair_token';

  final _algo = Ed25519();
  SimpleKeyPair? _keyPair;
  String? _certPem;
  String? _certKeyPem;
  String? _certFp;

  Future<void> init() async {
    await desktopStorage.init();
    await _loadOrGenerateKeyPair();
    await _loadOrGenerateCert();
    _certFp = _computeFingerprint(_certPem!);
  }

  Future<void> _loadOrGenerateKeyPair() async {
    final privHex = await desktopStorage.read(key: _kSigningKey);
    final pubHex  = await desktopStorage.read(key: _kVerifyingKey);
    if (privHex != null && pubHex != null) {
      _keyPair = SimpleKeyPairData(
        Uint8List.fromList(hex.decode(privHex)),
        publicKey: SimplePublicKey(
            Uint8List.fromList(hex.decode(pubHex)),
            type: KeyPairType.ed25519),
        type: KeyPairType.ed25519,
      );
      return;
    }
    _keyPair = await _algo.newKeyPair();
    final priv = await _keyPair!.extractPrivateKeyBytes();
    final pub  = (await _keyPair!.extractPublicKey()).bytes;
    await desktopStorage.write(key: _kSigningKey,   value: hex.encode(priv));
    await desktopStorage.write(key: _kVerifyingKey, value: hex.encode(pub));
  }

  Future<void> _loadOrGenerateCert() async {
    _certPem    = await desktopStorage.read(key: _kCertPem);
    _certKeyPem = await desktopStorage.read(key: _kCertKeyPem);
    if (_certPem != null && _certKeyPem != null) return;
    final tmp      = Directory.systemTemp.createTempSync('ru_cert_');
    final keyFile  = File('${tmp.path}/key.pem');
    final certFile = File('${tmp.path}/cert.pem');
    try {
      final r = await Process.run('openssl', [
        'req', '-x509', '-newkey', 'ec',
        '-pkeyopt', 'ec_paramgen_curve:P-256',
        '-keyout', keyFile.path, '-out', certFile.path,
        '-days', '3650', '-nodes', '-subj', '/CN=remoteunlock',
      ]);
      if (r.exitCode != 0) throw Exception('openssl: ${r.stderr}');
      _certPem    = await certFile.readAsString();
      _certKeyPem = await keyFile.readAsString();
      await desktopStorage.write(key: _kCertPem,    value: _certPem!);
      await desktopStorage.write(key: _kCertKeyPem, value: _certKeyPem!);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }

  String get certPem         => _certPem!;
  String get certKeyPem      => _certKeyPem!;
  String get certFingerprint => _certFp!;

  Future<String> verifyingKeyHex() async {
    final pub = await _keyPair!.extractPublicKey();
    return hex.encode(pub.bytes);
  }

  Future<bool> verifySignature({
    required String pubKeyHex,
    required String messageHex,
    required String signatureHex,
  }) async {
    try {
      final vk  = SimplePublicKey(
          Uint8List.fromList(hex.decode(pubKeyHex)),
          type: KeyPairType.ed25519);
      final sig = Signature(
          Uint8List.fromList(hex.decode(signatureHex)),
          publicKey: vk);
      return await _algo.verify(
          Uint8List.fromList(hex.decode(messageHex)),
          signature: sig);
    } catch (_) { return false; }
  }

  Future<String> getOrCreatePairToken() async {
    var t = await desktopStorage.read(key: _kPairToken);
    if (t == null) {
      t = _randomHex(16);
      await desktopStorage.write(key: _kPairToken, value: t);
    }
    return t;
  }

  Future<bool> consumePairToken(String presented) async {
    final stored = await desktopStorage.read(key: _kPairToken);
    if (stored == null || stored != presented) return false;
    await desktopStorage.write(key: _kPairToken, value: _randomHex(16));
    return true;
  }

  static String _randomHex(int n) {
    final rng = Random.secure();
    final b   = Uint8List(n);
    for (var i = 0; i < n; i++) b[i] = rng.nextInt(256);
    return hex.encode(b);
  }

  static String randomNonce()       => _randomHex(32);
  static String randomChallengeId() => _randomHex(16);
  static String randomUnlockToken() => _randomHex(32);

  static String _computeFingerprint(String pem) {
    final b64 = pem
        .replaceAll('-----BEGIN CERTIFICATE-----', '')
        .replaceAll('-----END CERTIFICATE-----', '')
        .replaceAll(RegExp(r'\s'), '').trim();
    return pkg_crypto.sha256.convert(base64.decode(b64)).toString();
  }
}

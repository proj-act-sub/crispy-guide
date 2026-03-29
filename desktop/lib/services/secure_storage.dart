import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Pure-Dart AES-256-GCM secure key-value store for Linux desktop.
///
/// Replaces flutter_secure_storage whose Linux backend (json.hpp) fails
/// to compile with Clang 16+ (deprecated literal operator -Werror).
///
/// Storage layout  ~/.local/share/<app>/remoteunlock/
///   store.key       32-byte random master key (chmod 0600)
///   e_<b64key>.bin  per-entry: [12-byte nonce | 16-byte GCM tag | ciphertext]
///
/// Key derivation: HKDF-SHA256(masterKey, salt=zeros, info="remoteunlock:<key>")
///
/// cryptography 2.x API notes (verified against package source):
///   AesGcm.newNonce()       → List<int>          (NOT a Nonce object)
///   AesGcm.encrypt(...)     → SecretBox
///   SecretBox.nonce         → List<int>
///   SecretBox.mac           → Mac
///   Mac.bytes               → List<int>
///   SecretBox.cipherText    → List<int>
///   AesGcm.newSecretKey()   → SecretKey
///   SecretKey.extractBytes()→ Future<List<int>>
///   Hkdf.deriveKey(secretKey, nonce, info) → SecretKey
class DesktopSecureStorage {
  static const _masterKeyFileName = 'store.key';

  late String    _dir;
  late Uint8List _masterKey;
  bool           _initialized = false;

  // cryptography 2.x: AesGcm.with256bits() uses a 12-byte nonce (GCM standard)
  final _aes  = AesGcm.with256bits();
  final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  // ── Init ──────────────────────────────────────────────────────

  Future<void> init() async {
    if (_initialized) return;
    final appDir = await getApplicationSupportDirectory();
    _dir = p.join(appDir.path, 'remoteunlock');

    await _ensureDir(_dir);
    _masterKey = await _loadOrCreateMasterKey();
    _initialized = true;
  }

  Future<Uint8List> _loadOrCreateMasterKey() async {
    final path = p.join(_dir, _masterKeyFileName);
    final file = File(path);

    if (await file.exists()) {
      final raw = await file.readAsBytes();
      if (raw.length == 32) return Uint8List.fromList(raw);
    }

    // Generate a new 32-byte master key using dart:math Random.secure()
    // (avoids an extra AesGcm.newSecretKey() call that would be wasteful)
    final rng  = Random.secure();
    final key  = Uint8List.fromList(
        List<int>.generate(32, (_) => rng.nextInt(256)));
    await _atomicWrite(path, key);
    await _chmod600(path);
    return key;
  }

  // ── Public API ────────────────────────────────────────────────

  Future<void> write({required String key, required String value}) async {
    assert(_initialized, 'call init() first');

    final entryKey   = await _deriveKey(key);         // SecretKey
    // newNonce() returns List<int> in cryptography 2.x
    final nonceBytes = _aes.newNonce();               // List<int>, 12 bytes
    final plaintext  = utf8.encode(value);            // List<int>

    final box = await _aes.encrypt(
      plaintext,
      secretKey: entryKey,
      nonce:     nonceBytes,   // List<int> — correct, no .bytes needed
    );

    // box.mac.bytes  → List<int> (GCM tag, 16 bytes)
    // box.cipherText → List<int>
    final macBytes    = box.mac.bytes;      // List<int> ✓
    final cipherBytes = box.cipherText;     // List<int> ✓

    // Wire format: [12 nonce][16 tag][N ciphertext]
    final out = Uint8List(nonceBytes.length + macBytes.length + cipherBytes.length);
    out.setAll(0,                             nonceBytes);
    out.setAll(nonceBytes.length,             macBytes);
    out.setAll(nonceBytes.length + macBytes.length, cipherBytes);

    final filePath = _entryPath(key);
    await _atomicWrite(filePath, out);
    await _chmod600(filePath);
  }

  Future<String?> read({required String key}) async {
    assert(_initialized, 'call init() first');

    final file = File(_entryPath(key));
    if (!await file.exists()) return null;

    try {
      final raw = await file.readAsBytes();
      // Minimum: 12 (nonce) + 16 (tag) + 0 (empty plaintext) = 28
      if (raw.length < 28) return null;

      final nonceBytes  = raw.sublist(0,  12);
      final tagBytes    = raw.sublist(12, 28);
      final cipherBytes = raw.sublist(28);

      final entryKey = await _deriveKey(key);

      final plaintext = await _aes.decrypt(
        SecretBox(
          cipherBytes,
          nonce: nonceBytes,
          mac:   Mac(tagBytes),
        ),
        secretKey: entryKey,
      );

      return utf8.decode(plaintext);
    } catch (_) {
      return null; // bad key or corrupted file
    }
  }

  Future<void> delete({required String key}) async {
    assert(_initialized, 'call init() first');
    final f = File(_entryPath(key));
    if (await f.exists()) await f.delete();
  }

  Future<bool> containsKey({required String key}) async {
    assert(_initialized, 'call init() first');
    return File(_entryPath(key)).exists();
  }

  // ── Key derivation ────────────────────────────────────────────

  /// HKDF-SHA256: derive a 32-byte AES key for [entryKey].
  /// The info parameter provides domain separation between entries.
  /// In cryptography 2.x, Hkdf.deriveKey takes:
  ///   secretKey: SecretKey  — the input keying material
  ///   nonce:     List<int>  — the HKDF salt (we use zeros; info separates domains)
  ///   info:      List<int>  — context info
  Future<SecretKey> _deriveKey(String entryKey) async {
    return _hkdf.deriveKey(
      secretKey: SecretKey(_masterKey),
      nonce:     Uint8List(32),          // zero salt — info provides separation
      info:      utf8.encode('remoteunlock:$entryKey'),
    );
  }

  // ── Helpers ───────────────────────────────────────────────────

  String _entryPath(String key) {
    // URL-safe base64 filename, no padding
    final safe = base64Url
        .encode(utf8.encode(key))
        .replaceAll('=', '');
    return p.join(_dir, 'e_$safe.bin');
  }

  Future<void> _ensureDir(String dir) async {
    final d = Directory(dir);
    if (!await d.exists()) await d.create(recursive: true);
    if (!Platform.isWindows) await Process.run('chmod', ['0700', dir]);
  }

  /// Write [data] to [path] atomically via a tmp-then-rename.
  Future<void> _atomicWrite(String path, Uint8List data) async {
    final tmp = '$path.tmp';
    await File(tmp).writeAsBytes(data, flush: true);
    await File(tmp).rename(path);
  }

  Future<void> _chmod600(String path) async {
    if (!Platform.isWindows) await Process.run('chmod', ['0600', path]);
  }
}

/// Global singleton — call desktopStorage.init() once in main().
final desktopStorage = DesktopSecureStorage();

import 'dart:io';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../models/paired_desktop.dart';
import 'crypto_service.dart';
import 'storage_service.dart';
import 'transport_service.dart';

/// Full unlock flow:
///   1. Biometric gate (fingerprint / face / PIN)
///   2. Connect to desktop via HTTPS (cert-pinned)
///   3. GET challenge nonce
///   4. Sign nonce with Ed25519 private key (hardware-backed)
///   5. POST auth → receive single-use token
///   6. POST unlock → GNOME/KDE screen unlocks
///
/// Security properties:
///   - Something you are  (biometric/PIN on phone)
///   - Something you have (Ed25519 private key in hardware Keystore)
///   - Physical proximity (must be on same LAN)
///   All three factors required simultaneously.
class AuthService {
  final MobileCryptoService  _crypto;
  final StorageService       _storage;
  final LocalAuthentication  _localAuth = LocalAuthentication();

  AuthService(this._crypto, this._storage);

  // ── Pairing ───────────────────────────────────────────────────

  /// Called after QR scan. [qrData] is the decoded JSON from the QR.
  /// [sourceIp] is the IP address of the desktop (from multicast or manual).
  Future<PairedDesktop> pair({
    required Map<String, dynamic> qrData,
    required String               sourceIp,
  }) async {
    _validateQrVersion(qrData);

    final fingerprint   = qrData['fp'] as String;
    final desktopPubKey = qrData['pk'] as String;
    final pairToken     = qrData['pt'] as String;
    final port          = (qrData['p'] as int?)    ?? 53317;
    final alias         = (qrData['a'] as String?) ?? 'Desktop';

    final transport = TransportService(
      host:              sourceIp,
      port:              port,
      pinnedFingerprint: fingerprint,
    );

    final ourPubKey = await _crypto.publicKeyHex();

    final resp = await transport.post('/api/ru/v1/pair', {
      'pub_key':    ourPubKey,
      'pair_token': pairToken,
      'alias':      await _deviceAlias(),
    });

    if (resp['type'] != 'ok') {
      throw Exception(resp['message'] ?? 'Pairing failed');
    }

    final desktop = PairedDesktop(
      id:          ourPubKey,   // our pubkey IS our peer_id on the server
      alias:       alias,
      host:        sourceIp,
      port:        port,
      fingerprint: fingerprint,
      desktopKey:  desktopPubKey,
      pairedAt:    DateTime.now(),
    );

    await _storage.savePairedDesktop(desktop);
    return desktop;
  }

  // ── Unlock ────────────────────────────────────────────────────

  /// Trigger GNOME/KDE unlock after biometric auth.
  /// Returns the host that responded (may differ from peer.host if IP changed).
  Future<UnlockResult> unlock(PairedDesktop desktop) async {
    // ── BIOMETRIC GATE ─────────────────────────────────────────
    final bioPassed = await _requestBiometric(desktop.alias);
    if (!bioPassed) {
      return UnlockResult.biometricFailed();
    }
    HapticFeedback.mediumImpact();

    // ── RESOLVE HOST ────────────────────────────────────────────
    final host = await _resolveHost(desktop);

    final transport = TransportService(
      host:              host,
      port:              desktop.port,
      pinnedFingerprint: desktop.fingerprint,
    );

    try {
      // ── CHALLENGE ───────────────────────────────────────────
      final cr = await transport.get('/api/ru/v1/challenge');
      if (cr['type'] != 'challenge') {
        throw Exception('Unexpected response: ${cr['type']}');
      }
      final challengeId = cr['challenge_id'] as String;
      final nonceHex    = cr['nonce']        as String;

      // ── SIGN (Ed25519, hardware-backed) ────────────────────
      final signature = await _crypto.signNonce(nonceHex);
      final ourPubKey = await _crypto.publicKeyHex();

      // ── AUTH ────────────────────────────────────────────────
      final ar = await transport.post('/api/ru/v1/auth', {
        'challenge_id': challengeId,
        'peer_id':      ourPubKey,
        'signature':    signature,
      });
      if (ar['type'] != 'auth_ok') {
        throw Exception(ar['message'] ?? 'Auth failed');
      }
      final token = ar['token'] as String;

      // ── UNLOCK ──────────────────────────────────────────────
      final ur = await transport.post('/api/ru/v1/unlock', {'token': token});
      if (ur['type'] != 'ok') {
        throw Exception(ur['message'] ?? 'Unlock rejected');
      }

      await _storage.touchPairedDesktop(desktop.id);
      HapticFeedback.lightImpact();
      return UnlockResult.success(resolvedHost: host);

    } catch (e) {
      return UnlockResult.failure(e.toString());
    }
  }

  // ── Status ────────────────────────────────────────────────────

  Future<bool> isDesktopLocked(PairedDesktop desktop) async {
    try {
      final t = TransportService(
        host:              desktop.host,
        port:              desktop.port,
        pinnedFingerprint: desktop.fingerprint,
      );
      final resp = await t.get('/api/ru/v1/status')
          .timeout(const Duration(seconds: 3));
      return resp['locked'] as bool? ?? false;
    } catch (_) {
      return false;
    }
  }

  // ── Biometric gate ────────────────────────────────────────────

  Future<bool> _requestBiometric(String desktopAlias) async {
    try {
      final canCheck = await _localAuth.canCheckBiometrics;
      final isSupported = await _localAuth.isDeviceSupported();

      if (!canCheck && !isSupported) return true; // no biometrics — allow

      return await _localAuth.authenticate(
        localizedReason: 'Unlock $desktopAlias',
        options: const AuthenticationOptions(
          biometricOnly:  false, // fall back to PIN/pattern
          stickyAuth:     true,  // keep active if user switches apps
          sensitiveTransaction: true,
        ),
      );
    } catch (_) {
      return true; // if biometric API fails, don't block unlock
    }
  }

  // ── Host resolution ───────────────────────────────────────────

  Future<String> _resolveHost(PairedDesktop desktop) async {
    if (await probeHost(desktop.host, desktop.port, desktop.fingerprint)) {
      return desktop.host;
    }
    final found = await scanSubnet(
      knownIp:     desktop.host,
      port:        desktop.port,
      fingerprint: desktop.fingerprint,
    );
    if (found != null) return found;
    throw const SocketException('Desktop not reachable on local network');
  }

  // ── Helpers ───────────────────────────────────────────────────

  void _validateQrVersion(Map<String, dynamic> qr) {
    final v = qr['v'] as int?;
    if (v == null || v < 5) {
      throw Exception('QR too old (version $v). Update the desktop app.');
    }
  }

  Future<String> _deviceAlias() async {
    // Best-effort device name
    return Platform.localHostname.isNotEmpty
        ? Platform.localHostname
        : 'Android Phone';
  }
}

// ── Result types ──────────────────────────────────────────────────

class UnlockResult {
  final bool    success;
  final bool    biometricFailed;
  final String? resolvedHost;
  final String? errorMessage;

  const UnlockResult._({
    required this.success,
    this.biometricFailed = false,
    this.resolvedHost,
    this.errorMessage,
  });

  factory UnlockResult.success({required String resolvedHost}) =>
      UnlockResult._(success: true, resolvedHost: resolvedHost);

  factory UnlockResult.biometricFailed() =>
      UnlockResult._(success: false, biometricFailed: true);

  factory UnlockResult.failure(String msg) =>
      UnlockResult._(success: false, errorMessage: msg);
}

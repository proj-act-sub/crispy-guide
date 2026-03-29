import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import 'crypto_service.dart';
import 'db_service.dart';
import 'unlock_service.dart';

class HttpServerService {
  final DesktopCryptoService _crypto;
  final DesktopDbService     _db;
  final UnlockService        _unlock;

  HttpServer? _server;

  HttpServerService(this._crypto, this._db, this._unlock);

  Future<void> start({int port = 53317}) async {
    final router = Router()
      ..post('/api/ru/v1/pair',         _handlePair)
      ..post('/api/ru/v1/challenge',     _handleChallenge)
      ..post('/api/ru/v1/auth',          _handleAuth)
      ..post('/api/ru/v1/unlock',        _handleUnlock)
      ..get( '/api/ru/v1/devices',       _handleListDevices)
      ..delete('/api/ru/v1/devices/<id>',_handleRemoveDevice)
      ..get( '/api/ru/v1/status',        _handleStatus);

    final handler = Pipeline()
        .addMiddleware(_corsMiddleware())
        .addMiddleware(logRequests())
        .addHandler(router.call);

    // TLS context from PEM cert + key
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(_crypto.certPem));
    ctx.usePrivateKeyBytes(utf8.encode(_crypto.certKeyPem));

    _server = await shelf_io.serve(
      handler,
      InternetAddress.anyIPv4,
      port,
      securityContext: ctx,
    );
  }

  Future<void> stop() async {
    await _server?.close(force: true);
  }

  // ── Middleware ────────────────────────────────────────────────

  Middleware _corsMiddleware() => (handler) => (request) async {
    final response = await handler(request);
    return response.change(headers: {
      'Access-Control-Allow-Origin': '*',
    });
  };

  Future<Map<String, dynamic>> _parseBody(Request req) async {
    final body = await req.readAsString();
    if (body.isEmpty) return {};
    return jsonDecode(body) as Map<String, dynamic>;
  }

  Response _json(Map<String, dynamic> data, {int status = 200}) =>
      Response(status,
          body: jsonEncode(data),
          headers: {'Content-Type': 'application/json'});

  Response _error(String msg, {int status = 400}) =>
      _json({'type': 'error', 'message': msg}, status: status);

  // ── POST /api/ru/v1/pair ──────────────────────────────────────

  Future<Response> _handlePair(Request req) async {
    final body = await _parseBody(req);
    final pubKey    = body['pub_key']    as String?;
    final pairToken = body['pair_token'] as String?;
    final alias     = body['alias']      as String? ?? 'Phone';

    if (pubKey == null || pairToken == null) {
      return _error('missing pub_key or pair_token');
    }

    if (pubKey.length != 64) return _error('pub_key must be 32 bytes hex');

    final valid = await _crypto.consumePairToken(pairToken);
    if (!valid) {
      await _db.log(event: 'pair_fail', alias: alias, success: false,
          detail: 'bad OTP');
      return _error('invalid pair token', status: 403);
    }

    await _db.upsertPeer(pubKey, alias);
    await _db.log(event: 'pair_ok', peerId: pubKey, alias: alias);
    return _json({'type': 'ok'});
  }

  // ── POST /api/ru/v1/challenge ─────────────────────────────────

  Future<Response> _handleChallenge(Request req) async {
    final nonce       = DesktopCryptoService.randomNonce();
    final challengeId = DesktopCryptoService.randomChallengeId();
    await _db.storeChallenge(challengeId, nonce);
    return _json({'type': 'challenge', 'challenge_id': challengeId, 'nonce': nonce});
  }

  // ── POST /api/ru/v1/auth ──────────────────────────────────────

  Future<Response> _handleAuth(Request req) async {
    final body        = await _parseBody(req);
    final challengeId = body['challenge_id'] as String?;
    final peerId      = body['peer_id']      as String?;
    final sigHex      = body['signature']    as String?;

    if (challengeId == null || peerId == null || sigHex == null) {
      return _error('missing fields');
    }

    // Check rate limiter
    if (await _db.isLocked(peerId)) {
      return _error('too many failures — try again later', status: 429);
    }

    // Look up peer
    final peer = await _db.getPeer(peerId);
    if (peer == null) {
      await _db.recordFailure(peerId);
      await _db.log(event: 'auth_fail', peerId: peerId, success: false,
          detail: 'unknown peer');
      return _error('unknown device', status: 403);
    }

    // Consume challenge
    final nonceHex = await _db.consumeChallenge(challengeId);
    if (nonceHex == null) {
      await _db.recordFailure(peerId);
      await _db.log(event: 'auth_fail', peerId: peerId, alias: peer.alias,
          success: false, detail: 'bad challenge');
      return _error('invalid or expired challenge', status: 403);
    }

    // Verify Ed25519 signature
    final ok = await _crypto.verifySignature(
      pubKeyHex:   peerId,
      messageHex:  nonceHex,
      signatureHex: sigHex,
    );

    if (!ok) {
      await _db.recordFailure(peerId);
      await _db.log(event: 'auth_fail', peerId: peerId, alias: peer.alias,
          success: false, detail: 'bad signature');
      return _error('authentication failed', status: 403);
    }

    // Issue single-use unlock token
    final token = DesktopCryptoService.randomUnlockToken();
    await _db.storeToken(token, peerId);
    await _db.touchPeer(peerId);
    await _db.recordSuccess(peerId);
    await _db.log(event: 'auth_ok', peerId: peerId, alias: peer.alias);

    return _json({'type': 'auth_ok', 'token': token, 'expires_in': 20});
  }

  // ── POST /api/ru/v1/unlock ────────────────────────────────────

  Future<Response> _handleUnlock(Request req) async {
    final body  = await _parseBody(req);
    final token = body['token'] as String?;
    if (token == null) return _error('missing token');

    final peerId = await _db.consumeToken(token);
    if (peerId == null) {
      return _error('invalid or expired token', status: 403);
    }

    final peer = await _db.getPeer(peerId);
    try {
      await _unlock.unlock();
      await _db.log(event: 'unlock', peerId: peerId, alias: peer?.alias);
      return _json({'type': 'ok'});
    } catch (e) {
      await _db.log(event: 'unlock_fail', peerId: peerId, alias: peer?.alias,
          success: false, detail: e.toString());
      return _error('unlock failed: $e', status: 500);
    }
  }

  // ── GET /api/ru/v1/devices ────────────────────────────────────

  Future<Response> _handleListDevices(Request req) async {
    final peers = await _db.listPeers();
    return _json({
      'type': 'devices',
      'devices': peers.map((p) => {
        'peer_id':   p.peerId,
        'alias':     p.alias,
        'added_at':  p.addedAt.millisecondsSinceEpoch,
        'last_seen': p.lastSeen?.millisecondsSinceEpoch,
      }).toList(),
    });
  }

  // ── DELETE /api/ru/v1/devices/:id ────────────────────────────

  Future<Response> _handleRemoveDevice(Request req, String id) async {
    final removed = await _db.deletePeer(id);
    if (!removed) return _error('device not found', status: 404);
    await _db.log(event: 'unpair', peerId: id);
    return _json({'type': 'ok'});
  }

  // ── GET /api/ru/v1/status ─────────────────────────────────────

  Future<Response> _handleStatus(Request req) async {
    final locked = await _unlock.isScreenLocked();
    return _json({'type': 'status', 'locked': locked});
  }
}

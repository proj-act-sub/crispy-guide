import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class Peer {
  final String   peerId;    // hex Ed25519 verifying key of the phone
  final String   alias;
  final DateTime addedAt;
  DateTime?      lastSeen;

  Peer({required this.peerId, required this.alias,
        required this.addedAt, this.lastSeen});

  Map<String, dynamic> toMap() => {
    'peer_id':   peerId,
    'alias':     alias,
    'added_at':  addedAt.millisecondsSinceEpoch,
    'last_seen': lastSeen?.millisecondsSinceEpoch,
  };

  factory Peer.fromMap(Map<String, dynamic> m) => Peer(
    peerId:   m['peer_id'] as String,
    alias:    m['alias']   as String,
    addedAt:  DateTime.fromMillisecondsSinceEpoch(m['added_at'] as int),
    lastSeen: m['last_seen'] != null
        ? DateTime.fromMillisecondsSinceEpoch(m['last_seen'] as int)
        : null,
  );
}

class DesktopDbService {
  Database? _db;

  Future<void> init() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    final dbPath = p.join(dir.path, 'remoteunlock.db');

    _db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE peers (
              peer_id   TEXT PRIMARY KEY,
              alias     TEXT NOT NULL,
              added_at  INTEGER NOT NULL,
              last_seen INTEGER
            )
          ''');
          await db.execute('''
            CREATE TABLE challenges (
              id         TEXT PRIMARY KEY,
              nonce_hex  TEXT NOT NULL,
              expires_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE tokens (
              token      TEXT PRIMARY KEY,
              peer_id    TEXT NOT NULL,
              expires_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE audit_log (
              id         INTEGER PRIMARY KEY AUTOINCREMENT,
              event      TEXT NOT NULL,
              peer_id    TEXT,
              alias      TEXT,
              success    INTEGER NOT NULL DEFAULT 1,
              detail     TEXT,
              created_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE rate_limiter (
              peer_id    TEXT PRIMARY KEY,
              fail_count INTEGER NOT NULL DEFAULT 0,
              locked_until INTEGER
            )
          ''');
        },
      ),
    );
  }

  // ── Peers ─────────────────────────────────────────────────────

  Future<void> upsertPeer(String peerId, String alias) async {
    await _db!.insert('peers', {
      'peer_id':  peerId,
      'alias':    alias,
      'added_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Peer?> getPeer(String peerId) async {
    final rows = await _db!.query('peers',
        where: 'peer_id = ?', whereArgs: [peerId]);
    return rows.isEmpty ? null : Peer.fromMap(rows.first);
  }

  Future<List<Peer>> listPeers() async {
    final rows = await _db!.query('peers', orderBy: 'added_at DESC');
    return rows.map(Peer.fromMap).toList();
  }

  Future<bool> deletePeer(String peerId) async {
    final n = await _db!.delete('peers',
        where: 'peer_id = ?', whereArgs: [peerId]);
    return n > 0;
  }

  Future<void> touchPeer(String peerId) async {
    await _db!.update('peers',
        {'last_seen': DateTime.now().millisecondsSinceEpoch},
        where: 'peer_id = ?', whereArgs: [peerId]);
  }

  // ── Challenges (nonces, TTL 90s) ──────────────────────────────

  Future<void> storeChallenge(String id, String nonceHex) async {
    final exp = DateTime.now().millisecondsSinceEpoch + 90000;
    await _db!.insert('challenges', {
      'id':         id,
      'nonce_hex':  nonceHex,
      'expires_at': exp,
    });
  }

  /// Atomic read-delete. Returns nonce hex if found and not expired.
  Future<String?> consumeChallenge(String id) async {
    return await _db!.transaction((txn) async {
      final now  = DateTime.now().millisecondsSinceEpoch;
      final rows = await txn.query('challenges',
          where: 'id = ? AND expires_at > ?',
          whereArgs: [id, now]);
      if (rows.isEmpty) return null;
      final nonce = rows.first['nonce_hex'] as String;
      await txn.delete('challenges', where: 'id = ?', whereArgs: [id]);
      return nonce;
    });
  }

  // ── Tokens (single-use, TTL 20s) ─────────────────────────────

  Future<void> storeToken(String token, String peerId) async {
    final exp = DateTime.now().millisecondsSinceEpoch + 20000;
    await _db!.insert('tokens', {
      'token':      token,
      'peer_id':    peerId,
      'expires_at': exp,
    });
  }

  /// Atomic read-delete. Returns peerId if token valid.
  Future<String?> consumeToken(String token) async {
    return await _db!.transaction((txn) async {
      final now  = DateTime.now().millisecondsSinceEpoch;
      final rows = await txn.query('tokens',
          where: 'token = ? AND expires_at > ?',
          whereArgs: [token, now]);
      if (rows.isEmpty) return null;
      final peerId = rows.first['peer_id'] as String;
      await txn.delete('tokens', where: 'token = ?', whereArgs: [token]);
      return peerId;
    });
  }

  // ── Rate limiter ──────────────────────────────────────────────

  Future<int> getFailCount(String peerId) async {
    final rows = await _db!.query('rate_limiter',
        where: 'peer_id = ?', whereArgs: [peerId]);
    if (rows.isEmpty) return 0;
    final lockedUntil = rows.first['locked_until'] as int?;
    if (lockedUntil != null &&
        DateTime.now().millisecondsSinceEpoch > lockedUntil) {
      // Lock expired — reset
      await _db!.delete('rate_limiter',
          where: 'peer_id = ?', whereArgs: [peerId]);
      return 0;
    }
    return rows.first['fail_count'] as int;
  }

  Future<bool> isLocked(String peerId) async {
    final rows = await _db!.query('rate_limiter',
        where: 'peer_id = ?', whereArgs: [peerId]);
    if (rows.isEmpty) return false;
    final lockedUntil = rows.first['locked_until'] as int?;
    if (lockedUntil == null) return false;
    return DateTime.now().millisecondsSinceEpoch < lockedUntil;
  }

  Future<void> recordFailure(String peerId) async {
    await _db!.transaction((txn) async {
      final rows = await txn.query('rate_limiter',
          where: 'peer_id = ?', whereArgs: [peerId]);
      final count = rows.isEmpty
          ? 1
          : (rows.first['fail_count'] as int) + 1;
      final lockedUntil = count >= 5
          ? DateTime.now().millisecondsSinceEpoch + 300000 // 5 min
          : null;
      await txn.insert('rate_limiter', {
        'peer_id':      peerId,
        'fail_count':   count,
        'locked_until': lockedUntil,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> recordSuccess(String peerId) async {
    await _db!.delete('rate_limiter',
        where: 'peer_id = ?', whereArgs: [peerId]);
  }

  // ── Audit log ─────────────────────────────────────────────────

  Future<void> log({
    required String event,
    String? peerId,
    String? alias,
    bool    success = true,
    String? detail,
  }) async {
    await _db!.insert('audit_log', {
      'event':      event,
      'peer_id':    peerId,
      'alias':      alias,
      'success':    success ? 1 : 0,
      'detail':     detail,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  // ── Cleanup ───────────────────────────────────────────────────

  Future<void> purgeExpired() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db!.delete('challenges', where: 'expires_at <= ?', whereArgs: [now]);
    await _db!.delete('tokens',     where: 'expires_at <= ?', whereArgs: [now]);
  }
}

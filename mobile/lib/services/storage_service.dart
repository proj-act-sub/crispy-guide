import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/paired_desktop.dart';

/// Stores paired desktop records in flutter_secure_storage.
///
/// Why secure storage instead of SQLite for peer data?
/// Peer records contain the cert fingerprint and desktop pubkey.
/// Leaking these doesn't compromise auth (they're public), but storing
/// them encrypted is defense-in-depth — an attacker reading storage
/// cannot learn which desktops you have paired or their network layout.
class StorageService {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _kPeersIndex = 'ru_peers_index';   // comma-sep list of IDs
  static String _kPeer(String id) => 'ru_peer_$id';

  Future<void> savePairedDesktop(PairedDesktop desktop) async {
    // Save the record
    await _storage.write(
      key:   _kPeer(desktop.id),
      value: jsonEncode(desktop.toJson()),
    );
    // Update index
    final ids  = await _peerIds();
    if (!ids.contains(desktop.id)) {
      ids.add(desktop.id);
      await _storage.write(key: _kPeersIndex, value: ids.join(','));
    }
  }

  Future<List<PairedDesktop>> listPairedDesktops() async {
    final ids = await _peerIds();
    final desktops = <PairedDesktop>[];
    for (final id in ids) {
      final raw = await _storage.read(key: _kPeer(id));
      if (raw != null) {
        try {
          desktops.add(PairedDesktop.fromJson(
              jsonDecode(raw) as Map<String, dynamic>));
        } catch (_) {} // ignore corrupt entries
      }
    }
    return desktops;
  }

  Future<void> deletePairedDesktop(String id) async {
    await _storage.delete(key: _kPeer(id));
    final ids = await _peerIds();
    ids.remove(id);
    await _storage.write(key: _kPeersIndex, value: ids.join(','));
  }

  Future<void> touchPairedDesktop(String id) async {
    final raw = await _storage.read(key: _kPeer(id));
    if (raw == null) return;
    final m = jsonDecode(raw) as Map<String, dynamic>;
    m['lastUnlock'] = DateTime.now().millisecondsSinceEpoch;
    await _storage.write(key: _kPeer(id), value: jsonEncode(m));
  }

  Future<List<String>> _peerIds() async {
    final raw = await _storage.read(key: _kPeersIndex);
    if (raw == null || raw.isEmpty) return [];
    return raw.split(',').where((s) => s.isNotEmpty).toList();
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'dart:convert';

import '../services/crypto_service.dart';
import '../services/db_service.dart';
import 'package:window_manager/window_manager.dart';

class MainWindow extends StatefulWidget {
  const MainWindow({super.key});
  @override
  State<MainWindow> createState() => _MainWindowState();
}

class _MainWindowState extends State<MainWindow>
    with SingleTickerProviderStateMixin {
  late TabController _tab;
  String?      _qrPayload;
  String?      _fingerprint;
  List<Peer>   _peers = [];
  bool         _loading = true;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _load();
  }

  Future<void> _load() async {
    final crypto = context.read<DesktopCryptoService>();
    final db     = context.read<DesktopDbService>();

    final pairToken = await crypto.getOrCreatePairToken();
    final pubKey    = await crypto.verifyingKeyHex();
    final fp        = crypto.certFingerprint;
    final peers     = await db.listPeers();

    final qr = jsonEncode({
      'v':  6,
      'fp': fp,
      'pk': pubKey,
      'pt': pairToken,
      'p':  53317,
      'a':  'Linux Desktop',
    });

    setState(() {
      _qrPayload   = qr;
      _fingerprint = fp;
      _peers       = peers;
      _loading     = false;
    });
  }

  Future<void> _rotateToken() async {
    final crypto = context.read<DesktopCryptoService>();
    await crypto.getOrCreatePairToken(); // creates new token
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Pair token rotated — old QR is now invalid'),
          backgroundColor: Color(0xFF2A4A3A),
        ),
      );
    }
  }

  Future<void> _deletePeer(String peerId, String alias) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF16162A),
        title: const Text('Remove device',
            style: TextStyle(color: Colors.white)),
        content: Text('Remove "$alias"? They will no longer be able to unlock this desktop.',
            style: const TextStyle(color: Color(0xFF9090B0))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF8A2A2A)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await context.read<DesktopDbService>().deletePeer(peerId);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0F),
      body: Column(
        children: [
          // ── Title bar (custom, no native frame) ───────────────
          _TitleBar(onMinimize: () => windowManager.minimize(),
                    onHide:     () => windowManager.hide()),
          const SizedBox(height: 8),

          // ── Tab bar ───────────────────────────────────────────
          TabBar(
            controller: _tab,
            indicatorColor: const Color(0xFF7B68EE),
            labelColor:     const Color(0xFFE8E8F0),
            unselectedLabelColor: const Color(0xFF5A5A7A),
            labelStyle: const TextStyle(fontFamily: 'monospace', letterSpacing: 1),
            tabs: const [
              Tab(icon: Icon(Icons.qr_code_2, size: 18), text: 'PAIR'),
              Tab(icon: Icon(Icons.devices,   size: 18), text: 'DEVICES'),
            ],
          ),

          // ── Content ───────────────────────────────────────────
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(
                    color: Color(0xFF7B68EE)))
                : TabBarView(
                    controller: _tab,
                    children: [
                      _PairTab(
                        qrPayload:   _qrPayload ?? '',
                        fingerprint: _fingerprint ?? '',
                        onRotate:    _rotateToken,
                      ),
                      _DevicesTab(
                        peers:    _peers,
                        onDelete: _deletePeer,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

// ── Title bar ─────────────────────────────────────────────────────

class _TitleBar extends StatelessWidget {
  final VoidCallback onMinimize;
  final VoidCallback onHide;
  const _TitleBar({required this.onMinimize, required this.onHide});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart: (_) => windowManager.startDragging(),
      child: Container(
        height: 44,
        color: const Color(0xFF0A0A0F),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            const Icon(Icons.lock_open, color: Color(0xFF7B68EE), size: 18),
            const SizedBox(width: 10),
            const Text('RemoteUnlock',
                style: TextStyle(
                  color: Color(0xFFE8E8F0),
                  fontFamily: 'monospace',
                  fontSize: 14,
                  letterSpacing: 1.5,
                )),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.minimize, size: 16,
                  color: Color(0xFF6C6C8A)),
              onPressed: onMinimize,
              tooltip: 'Minimize',
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 16,
                  color: Color(0xFF6C6C8A)),
              onPressed: onHide,
              tooltip: 'Hide to tray',
            ),
          ],
        ),
      ),
    );
  }
}

// ── Pair tab ──────────────────────────────────────────────────────

class _PairTab extends StatelessWidget {
  final String       qrPayload;
  final String       fingerprint;
  final VoidCallback onRotate;

  const _PairTab({
    required this.qrPayload,
    required this.fingerprint,
    required this.onRotate,
  });

  @override
  Widget build(BuildContext context) {
    final fpShort = fingerprint.length >= 16
        ? '${fingerprint.substring(0, 16)}…'
        : fingerprint;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        children: [
          const Text(
            'Scan with RemoteUnlock Android app',
            style: TextStyle(
              color:      Color(0xFF9090B0),
              fontSize:   13,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 24),

          // QR code
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF7B68EE).withOpacity(0.2),
                  blurRadius: 40,
                  spreadRadius: 4,
                ),
              ],
            ),
            child: QrImageView(
              data: qrPayload,
              version: QrVersions.auto,
              size: 280,
              backgroundColor: Colors.white,
              errorCorrectionLevel: QrErrorCorrectLevel.M,
            ),
          ),

          const SizedBox(height: 20),

          // Fingerprint
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF16162A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF2A2A4A)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.fingerprint,
                    size: 16, color: Color(0xFF5AE89A)),
                const SizedBox(width: 8),
                Text(
                  fpShort,
                  style: const TextStyle(
                    color:      Color(0xFF8080A0),
                    fontFamily: 'monospace',
                    fontSize:   12,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => Clipboard.setData(
                      ClipboardData(text: fingerprint)),
                  child: const Icon(Icons.copy,
                      size: 14, color: Color(0xFF5050A0)),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'This QR contains a one-time pairing token.\n'
              'After scanning, the token is invalidated.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color:    Color(0xFF4A4A6A),
                fontSize: 12,
                height:   1.6,
              ),
            ),
          ),

          const SizedBox(height: 20),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFF6C6C8A),
              side: const BorderSide(color: Color(0xFF2A2A4A)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            ),
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Rotate token',
                style: TextStyle(fontSize: 12, letterSpacing: 0.5)),
            onPressed: onRotate,
          ),
        ],
      ),
    );
  }
}

// ── Devices tab ───────────────────────────────────────────────────

class _DevicesTab extends StatelessWidget {
  final List<Peer> peers;
  final void Function(String peerId, String alias) onDelete;

  const _DevicesTab({required this.peers, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    if (peers.isEmpty) {
      return const Center(
        child: Text(
          'No paired devices yet.\nScan the QR code on your phone.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFF5050A0), height: 1.6),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: peers.length,
      separatorBuilder: (_, __) => const Divider(
          color: Color(0xFF1A1A2E), height: 1),
      itemBuilder: (_, i) {
        final p = peers[i];
        final lastSeen = p.lastSeen != null
            ? _formatRelative(p.lastSeen!)
            : 'never';
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
              horizontal: 12, vertical: 4),
          leading: Container(
            width: 44, height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFF1E1E38),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.phone_android,
                color: Color(0xFF7B68EE), size: 22),
          ),
          title: Text(p.alias,
              style: const TextStyle(
                  color: Color(0xFFE8E8F0), fontWeight: FontWeight.w600)),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Last unlock: $lastSeen',
                  style: const TextStyle(
                      color: Color(0xFF5050A0), fontSize: 11)),
              Text(
                p.peerId.substring(0, 16) + '…',
                style: const TextStyle(
                    color: Color(0xFF3030A0),
                    fontSize: 10,
                    fontFamily: 'monospace'),
              ),
            ],
          ),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline,
                color: Color(0xFF6A3030), size: 20),
            tooltip: 'Remove device',
            onPressed: () => onDelete(p.peerId, p.alias),
          ),
        );
      },
    );
  }

  String _formatRelative(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes  < 1)  return 'just now';
    if (diff.inHours    < 1)  return '${diff.inMinutes}m ago';
    if (diff.inDays     < 1)  return '${diff.inHours}h ago';
    if (diff.inDays     < 30) return '${diff.inDays}d ago';
    return '${dt.year}-${dt.month.toString().padLeft(2,'0')}-${dt.day.toString().padLeft(2,'0')}';
  }
}

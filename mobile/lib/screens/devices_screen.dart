import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/paired_desktop.dart';
import '../services/storage_service.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});
  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  List<PairedDesktop> _desktops = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await context.read<StorageService>().listPairedDesktops();
    if (mounted) setState(() { _desktops = d; _loading = false; });
  }

  Future<void> _delete(PairedDesktop desktop) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF13132A),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Text('Remove desktop',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          'Remove "${desktop.alias}"?\nYou will no longer be able to unlock it from this phone.',
          style: const TextStyle(color: Color(0xFF8080A0),
              fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel',
                  style: TextStyle(color: Color(0xFF6060A0)))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF8A2222)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (ok == true && mounted) {
      final storage = context.read<StorageService>();
      await storage.deletePairedDesktop(desktop.id);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF070710),
      body: SafeArea(
        child: Column(children: [
          // ── Header ─────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 16, 0),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back_rounded,
                    color: Color(0xFF8080A0)),
                onPressed: () => context.pop(),
              ),
              const Text('Paired Desktops',
                  style: TextStyle(color: Color(0xFFE8E8F2),
                      fontSize: 17, fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton.icon(
                icon: const Icon(Icons.qr_code_scanner_rounded,
                    size: 18, color: Color(0xFF7B68EE)),
                label: const Text('Add',
                    style: TextStyle(color: Color(0xFF7B68EE))),
                onPressed: () =>
                    context.push('/pair').then((_) => _load()),
              ),
            ]),
          ),

          const SizedBox(height: 8),

          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator(
                color: Color(0xFF7B68EE), strokeWidth: 2)))
          else if (_desktops.isEmpty)
            Expanded(child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.computer_rounded,
                    size: 56, color: Color(0xFF2A2A4A)),
                const SizedBox(height: 16),
                const Text('No desktops paired',
                    style: TextStyle(color: Color(0xFF5050A0))),
              ]),
            ))
          else
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: _desktops.length,
                itemBuilder: (_, i) => _DesktopCard(
                  desktop:  _desktops[i],
                  onDelete: () => _delete(_desktops[i]),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _DesktopCard extends StatelessWidget {
  final PairedDesktop desktop;
  final VoidCallback  onDelete;
  const _DesktopCard({required this.desktop, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final lu = desktop.lastUnlock;
    final luStr = lu == null ? 'Never' : _rel(lu);
    final fpShort = desktop.fingerprint.length >= 16
        ? desktop.fingerprint.substring(0, 16) : desktop.fingerprint;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0E22),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1A1A38)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          // Icon
          Container(
            width: 48, height: 48,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF4A3AB0), Color(0xFF1E1660)],
                begin: Alignment.topLeft, end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.computer_rounded,
                color: Color(0xFF9E90FF), size: 26),
          ),

          const SizedBox(width: 14),

          // Info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(desktop.alias,
                    style: const TextStyle(
                        color: Color(0xFFE0E0F8),
                        fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Row(children: [
                  const Icon(Icons.access_time_rounded,
                      size: 11, color: Color(0xFF4040A0)),
                  const SizedBox(width: 4),
                  Text('Last unlock: $luStr',
                      style: const TextStyle(
                          color: Color(0xFF4040A0), fontSize: 11)),
                ]),
                const SizedBox(height: 2),
                Row(children: [
                  const Icon(Icons.fingerprint_rounded,
                      size: 11, color: Color(0xFF3030A0)),
                  const SizedBox(width: 4),
                  Text('$fpShort…',
                      style: const TextStyle(
                        color: Color(0xFF3030A0),
                        fontSize: 10,
                        fontFamily: 'monospace',
                      )),
                ]),
              ],
            ),
          ),

          // Delete button
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded,
                color: Color(0xFF5A2222), size: 22),
            onPressed: onDelete,
            tooltip: 'Remove',
          ),
        ]),
      ),
    );
  }

  String _rel(DateTime dt) {
    final d = DateTime.now().difference(dt);
    if (d.inMinutes < 1)  return 'just now';
    if (d.inHours   < 1)  return '${d.inMinutes}m ago';
    if (d.inDays    < 1)  return '${d.inHours}h ago';
    if (d.inDays    < 30) return '${d.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }
}

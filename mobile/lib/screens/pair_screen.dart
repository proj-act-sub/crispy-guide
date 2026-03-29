import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../services/auth_service.dart';
import '../services/discovery_service.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({super.key});
  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen>
    with SingleTickerProviderStateMixin {

  final _scanCtrl = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing:         CameraFacing.back,
    torchEnabled:   false,
  );

  bool   _hasPermission = false;
  bool   _pairing       = false;
  bool   _scanned       = false;
  String _statusMsg     = '';
  bool   _statusOk      = true;

  // ── Auto-discovered desktop from UDP multicast
  DiscoveredDesktop? _discovered;

  @override
  void initState() {
    super.initState();
    _checkPermission();
    _listenForDiscovery();
  }

  void _listenForDiscovery() {
    context.read<DiscoveryService>().stream.listen((d) {
      if (mounted && _discovered == null) {
        setState(() => _discovered = d);
      }
    });
  }

  Future<void> _checkPermission() async {
    final status = await Permission.camera.request();
    if (mounted) setState(() => _hasPermission = status.isGranted);
  }

  @override
  void dispose() {
    _scanCtrl.dispose();
    super.dispose();
  }

  // ── QR detected ───────────────────────────────────────────────

  Future<void> _onQrDetected(BarcodeCapture capture) async {
    if (_scanned || _pairing) return;
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;

    Map<String, dynamic> qrData;
    try {
      qrData = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return; // not our QR
    }

    if (!qrData.containsKey('fp') || !qrData.containsKey('pt')) return;

    setState(() { _scanned = true; });
    await _scanCtrl.stop();

    String? sourceIp = _discovered?.sourceIp;
    if (sourceIp == null) {
      sourceIp = await _promptForIp();
      if (sourceIp == null) {
        if (mounted) setState(() { _scanned = false; });
        await _scanCtrl.start();
        return;
      }
    }

    await _doPairing(qrData, sourceIp);
  }

  Future<void> _doPairing(Map<String, dynamic> qrData, String sourceIp) async {
    if (!mounted) return;
    setState(() { _pairing = true; _statusMsg = 'Connecting…'; _statusOk = true; });
    final auth = context.read<AuthService>();
    try {
      final desktop = await auth.pair(
        qrData:   qrData,
        sourceIp: sourceIp,
      );
      if (!mounted) return;
      setState(() {
        _statusMsg = '✓  Paired with ${desktop.alias}';
        _statusOk  = true;
      });
      await Future.delayed(const Duration(milliseconds: 1500));
      if (mounted) context.pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMsg = e.toString().replaceAll('Exception: ', '');
        _statusOk  = false;
        _scanned   = false;
        _pairing   = false;
      });
      await _scanCtrl.start();
    }
  }

  Future<String?> _promptForIp() async {
    String ip = '';
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF16162A),
        title: const Text('Desktop IP address',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Multicast discovery not available.\nEnter your desktop\'s local IP (e.g. 192.168.1.10):',
              style: TextStyle(color: Color(0xFF8080A0), fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              autofocus: true,
              style: const TextStyle(
                  color: Colors.white, fontFamily: 'monospace'),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                hintText: '192.168.x.x',
                hintStyle: const TextStyle(color: Color(0xFF4040A0)),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF2A2A4A)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF7B68EE)),
                ),
              ),
              onChanged: (v) => ip = v.trim(),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Cancel',
                style: TextStyle(color: Color(0xFF6060A0))),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF7B68EE)),
            onPressed: () => Navigator.pop(context, ip.isEmpty ? null : ip),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF070710),
      body: SafeArea(
        child: Column(children: [
          // ── App bar ─────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 16, 0),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back_rounded,
                    color: Color(0xFF8080A0)),
                onPressed: () => context.pop(),
              ),
              const Text('Pair Desktop',
                  style: TextStyle(
                    color:      Color(0xFFE8E8F2),
                    fontSize:   17,
                    fontWeight: FontWeight.w600,
                  )),
            ]),
          ),

          // ── Instruction ─────────────────────────────────────────
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 12, 24, 0),
            child: Text(
              'Point camera at the QR code shown by\nremoteunlockd on your Linux desktop.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF6060A0), fontSize: 13, height: 1.5),
            ),
          ),

          const SizedBox(height: 16),

          // ── Discovery badge ─────────────────────────────────────
          if (_discovered != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D2A1A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF1A5A35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.wifi_rounded,
                        size: 15, color: Color(0xFF4CE89A)),
                    const SizedBox(width: 7),
                    Text('Found: ${_discovered!.alias} '
                        '(${_discovered!.sourceIp})',
                      style: const TextStyle(
                        color: Color(0xFF4CE89A),
                        fontSize: 12,
                        fontFamily: 'monospace',
                      )),
                  ],
                ),
              ),
            ),

          // ── Scanner viewport ─────────────────────────────────────
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: _hasPermission
                    ? Stack(children: [
                        MobileScanner(
                          controller:  _scanCtrl,
                          onDetect:    _onQrDetected,
                        ),
                        // Corner frame overlay
                        const _ScannerOverlay(),

                        // Pairing overlay
                        if (_pairing)
                          Container(
                            color: Colors.black.withOpacity(0.7),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: const [
                                  CircularProgressIndicator(
                                      color: Color(0xFF7B68EE)),
                                  SizedBox(height: 16),
                                  Text('Pairing…',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 16)),
                                ],
                              ),
                            ),
                          ),
                      ])
                    : Container(
                        color: const Color(0xFF111124),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.camera_alt_outlined,
                                size: 56, color: Color(0xFF3A3A5C)),
                            const SizedBox(height: 16),
                            const Text('Camera permission required',
                                style: TextStyle(color: Color(0xFF8080A0))),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _checkPermission,
                              child: const Text('Grant permission'),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),

          // ── Status bar ───────────────────────────────────────────
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.fromLTRB(24, 12, 24, 8),
            padding: _statusMsg.isEmpty
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: _statusOk
                  ? const Color(0xFF0D2A1A) : const Color(0xFF2A0D0D),
              borderRadius: BorderRadius.circular(10),
              border: _statusMsg.isEmpty ? null : Border.all(
                color: _statusOk
                    ? const Color(0xFF1A5A35) : const Color(0xFF5A1A1A)),
            ),
            child: _statusMsg.isEmpty
                ? const SizedBox.shrink()
                : Text(_statusMsg,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _statusOk
                          ? const Color(0xFF4CE89A)
                          : const Color(0xFFE87070),
                      fontSize: 13,
                      fontFamily: 'monospace',
                    )),
          ),

          const SizedBox(height: 8),
        ]),
      ),
    );
  }
}

// ── QR frame overlay ─────────────────────────────────────────────

class _ScannerOverlay extends StatelessWidget {
  const _ScannerOverlay();
  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _CornerPainter(),
      child: const SizedBox.expand(),
    );
  }
}

class _CornerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color  = const Color(0xFF7B68EE)
      ..strokeWidth = 3
      ..style  = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const margin = 40.0;
    const len    = 28.0;
    final left   = margin;
    final top    = margin;
    final right  = size.width  - margin;
    final bottom = size.height - margin;

    // Top-left
    canvas.drawPath(Path()
      ..moveTo(left, top + len) ..lineTo(left, top) ..lineTo(left + len, top),
      paint);
    // Top-right
    canvas.drawPath(Path()
      ..moveTo(right - len, top) ..lineTo(right, top) ..lineTo(right, top + len),
      paint);
    // Bottom-left
    canvas.drawPath(Path()
      ..moveTo(left, bottom - len) ..lineTo(left, bottom) ..lineTo(left + len, bottom),
      paint);
    // Bottom-right
    canvas.drawPath(Path()
      ..moveTo(right - len, bottom) ..lineTo(right, bottom) ..lineTo(right, bottom - len),
      paint);
  }

  @override
  bool shouldRepaint(_) => false;
}

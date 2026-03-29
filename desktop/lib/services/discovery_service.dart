import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// UDP multicast discovery — LocalSend v2 protocol compatible.
///
/// Desktop announces itself every 15s on 224.0.0.167:53317.
/// Phones hear the announcement and connect inbound via HTTPS.
/// If multicast is blocked (AP isolation), phones fall back to /24 scan.
class DesktopDiscoveryService {
  static const _multicastGroup = '224.0.0.167';
  static const _multicastPort  = 53317;
  static const _announceIntervalSec = 15;

  final String alias;
  final String fingerprint;
  final String pubKey;
  final int    port;

  RawDatagramSocket? _socket;
  Timer?             _announceTimer;
  StreamSubscription? _sub;

  DesktopDiscoveryService({
    required this.alias,
    required this.fingerprint,
    required this.pubKey,
    required this.port,
  });

  Future<void> start() async {
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _multicastPort,
        reuseAddress: true,
      );
      _socket!.joinMulticast(InternetAddress(_multicastGroup));
      _socket!.multicastLoopback = false;

      // Listen for phone announcements (we log them; phones connect inbound)
      _sub = _socket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _socket!.receive();
        if (dg == null) return;
        try {
          final j = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (j['deviceType'] == 'mobile') {
            stdout.writeln('[discovery] Phone seen: ${j['alias']} @ ${dg.address.address}');
          }
        } catch (_) {}
      });

      // Announce immediately, then every 15s
      _sendAnnounce();
      _announceTimer = Timer.periodic(
        const Duration(seconds: _announceIntervalSec),
        (_) => _sendAnnounce(),
      );

      stdout.writeln('[discovery] Multicast announce started on $_multicastGroup:$_multicastPort');
    } catch (e) {
      stderr.writeln('[discovery] Multicast init failed: $e — discovery disabled');
    }
  }

  void _sendAnnounce() {
    if (_socket == null) return;
    final payload = jsonEncode({
      'version':     '2.0',
      'alias':       alias,
      'deviceType':  'desktop',
      'fingerprint': fingerprint,
      'pubKey':      pubKey,
      'port':        port,
      'protocol':    'https',
      'announce':    true,
    });
    try {
      _socket!.send(
        utf8.encode(payload),
        InternetAddress(_multicastGroup),
        _multicastPort,
      );
    } catch (e) {
      stderr.writeln('[discovery] Announce send failed: $e');
    }
  }

  Future<void> stop() async {
    _announceTimer?.cancel();
    await _sub?.cancel();
    _socket?.close();
    _socket = null;
  }
}

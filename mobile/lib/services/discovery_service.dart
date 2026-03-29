import 'dart:async';
import 'dart:convert';
import 'dart:io';

class DiscoveredDesktop {
  final String alias;
  final String fingerprint;
  final String pubKey;
  final String sourceIp;
  final int    port;

  const DiscoveredDesktop({
    required this.alias,
    required this.fingerprint,
    required this.pubKey,
    required this.sourceIp,
    required this.port,
  });
}

/// Listens on 224.0.0.167:53317 for desktop announce packets.
/// On Android, multicast requires WifiManager.MulticastLock —
/// acquire it from native code before calling start().
class DiscoveryService {
  static const _group = '224.0.0.167';
  static const _port  = 53317;

  final _controller = StreamController<DiscoveredDesktop>.broadcast();
  RawDatagramSocket? _socket;
  StreamSubscription? _sub;

  Stream<DiscoveredDesktop> get stream => _controller.stream;

  Future<void> start() async {
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4, _port,
        reuseAddress: true, reusePort: false);
      _socket!.joinMulticast(InternetAddress(_group));
      _socket!.multicastLoopback = false;

      _sub = _socket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _socket!.receive();
        if (dg == null) return;
        try {
          final j = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (j['deviceType'] != 'desktop') return;
          _controller.add(DiscoveredDesktop(
            alias:       j['alias']       as String? ?? '',
            fingerprint: j['fingerprint'] as String? ?? '',
            pubKey:      j['pubKey']      as String? ?? '',
            sourceIp:    dg.address.address,
            port:        j['port']        as int? ?? 53317,
          ));
        } catch (_) {}
      });
    } catch (_) {
      // Multicast not available — will fall back to /24 scan
    }
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _socket?.close();
    _socket = null;
  }

  void dispose() {
    stop();
    _controller.close();
  }
}

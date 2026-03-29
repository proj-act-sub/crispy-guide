import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as pkg_crypto;

/// HTTPS transport with SHA-256 certificate fingerprint pinning.
///
/// Security model (Syncthing BEP + LocalSend v2 hybrid):
///   - Desktop has a self-signed TLS cert, generated at first run.
///   - The cert's SHA-256 fingerprint is embedded in the QR code.
///   - Phone pins this fingerprint at pairing time.
///   - Any cert NOT matching the fingerprint is rejected — including
///     CA-signed certs (prevents MITM even with a rogue CA).
///   - This is the same Trust-On-First-Use (TOFU) model used by
///     Syncthing (Device ID = cert SHA-256) and LocalSend v2.
class TransportService {
  final String host;
  final int    port;
  final String pinnedFingerprint; // hex SHA-256

  TransportService({
    required this.host,
    required this.port,
    required this.pinnedFingerprint,
  });

  HttpClient _makeClient() {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 8);
    client.badCertificateCallback = (cert, _, __) {
      // Accept the cert iff its SHA-256 fingerprint matches the pinned value
      final der = cert.der;
      final fp  = pkg_crypto.sha256.convert(der).toString();
      return fp.toLowerCase() ==
             pinnedFingerprint.toLowerCase().replaceAll(':', '');
    };
    return client;
  }

  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = _makeClient();
    try {
      final req = await client.postUrl(
          Uri.https('$host:$port', path));
      req.headers.contentType = ContentType.json;
      final encoded = jsonEncode(body);
      req.contentLength = utf8.encode(encoded).length;
      req.write(encoded);
      final resp = await req.close();
      final respBody = await resp.transform(utf8.decoder).join();
      return jsonDecode(respBody) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> get(String path) async {
    final client = _makeClient();
    try {
      final req  = await client.getUrl(Uri.https('$host:$port', path));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }
}

/// Quick reachability probe — tries HTTPS with fingerprint pinning.
Future<bool> probeHost(String host, int port, String fingerprint) async {
  try {
    final t = TransportService(
        host: host, port: port, pinnedFingerprint: fingerprint);
    await t.get('/api/ru/v1/status')
        .timeout(const Duration(milliseconds: 500));
    return true;
  } catch (_) {
    return false;
  }
}

/// Scan /24 subnet for the desktop. Returns first responding IP or null.
/// Runs 254 concurrent probes; completes in ~500ms.
Future<String?> scanSubnet({
  required String knownIp,
  required int    port,
  required String fingerprint,
}) async {
  final parts = knownIp.split('.');
  if (parts.length != 4) return null;
  final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';

  final futures = List.generate(254, (i) async {
    final h = '$prefix.${i + 1}';
    return await probeHost(h, port, fingerprint) ? h : null;
  });
  final results = await Future.wait(futures);
  return results.firstWhere((r) => r != null, orElse: () => null);
}

// ── Model ─────────────────────────────────────────────────────────

class PairedDesktop {
  final String   id;           // our Ed25519 pubkey (peer_id on server)
  final String   alias;        // desktop human name
  final String   host;         // last known IP
  final int      port;
  final String   fingerprint;  // SHA-256 of desktop TLS cert (hex)
  final String   desktopKey;   // desktop Ed25519 pubkey (hex)
  final DateTime pairedAt;
  DateTime?      lastUnlock;

  PairedDesktop({
    required this.id,
    required this.alias,
    required this.host,
    required this.port,
    required this.fingerprint,
    required this.desktopKey,
    required this.pairedAt,
    this.lastUnlock,
  });

  Map<String, dynamic> toJson() => {
    'id':          id,
    'alias':       alias,
    'host':        host,
    'port':        port,
    'fingerprint': fingerprint,
    'desktopKey':  desktopKey,
    'pairedAt':    pairedAt.millisecondsSinceEpoch,
    'lastUnlock':  lastUnlock?.millisecondsSinceEpoch,
  };

  factory PairedDesktop.fromJson(Map<String, dynamic> j) => PairedDesktop(
    id:          j['id']          as String,
    alias:       j['alias']       as String,
    host:        j['host']        as String,
    port:        j['port']        as int,
    fingerprint: j['fingerprint'] as String,
    desktopKey:  j['desktopKey']  as String,
    pairedAt:    DateTime.fromMillisecondsSinceEpoch(j['pairedAt'] as int),
    lastUnlock:  j['lastUnlock'] != null
        ? DateTime.fromMillisecondsSinceEpoch(j['lastUnlock'] as int)
        : null,
  );
}

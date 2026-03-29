# RemoteUnlock v6 — Architecture & Protocol Analysis

## What Changed From v5 (Rust) to v6 (Flutter-only)

### Can Flutter/Dart Replace the Rust Codebase?

**Yes, for this specific use case.** Here's the honest analysis:

| Concern | Rust v5 | Flutter/Dart v6 | Verdict |
|---|---|---|---|
| Memory-safe crypto | `zeroize` zeros secrets on drop | `flutter_secure_storage` uses Android Keystore / OS-level key isolation; secrets never in Dart heap | ✅ Dart wins on mobile |
| Ed25519 sign/verify | `ed25519-dalek` (audited) | `cryptography` package (pure Dart, Ed25519) | ✅ Acceptable |
| TLS + cert pinning | `rustls` + `quinn` | `dart:io SecureSocket` with `onBadCertificate` callback | ✅ Same model |
| QUIC transport | `quinn` | Not needed — see below | ✅ Removed intentionally |
| Encrypted DB | `rusqlite` + SQLCipher + Argon2id | `flutter_secure_storage` (Android Keystore AES-256) + `sqflite` for non-secret metadata | ✅ Better on mobile |
| Throughput | Tokio async, zero-copy | Dart isolates | ✅ More than enough (auth traffic is tiny) |
| Desktop daemon | Compiled binary | Flutter Linux GTK app, system tray | ✅ Better UX |
| Cross-platform | Linux only | Linux + macOS + Windows + Android + iOS | ✅ Dart wins |

**What Rust genuinely does better** that we're trading away:
- `zeroize` trait: deterministic secret wiping. Dart's GC may keep key bytes in memory longer. Mitigation: secrets live in Android Keystore (hardware-backed), never enter Dart Uint8List for private keys.
- No-GC guarantee: irrelevant for auth flows where latency target is <1s.
- `ed25519-dalek` has a formal security audit. `cryptography` package has not. Mitigation: acceptable for non-military use; can swap in `flutter_rust_bridge` to call audited Rust if needed.

**Why QUIC was removed:**
- Android disables multicast by default (requires `WifiManager.MulticastLock`) — so QUIC's UDP advantage disappears
- TCP+TLS has identical security properties for our use case
- LocalSend v1.16+ proved Flutter + TCP+TLS is production-grade at scale
- Simpler code = fewer bugs

---

## What We Learned From Each Protocol

### LocalSend v2 (2025)
- LocalSend evolved from UDP-only to a hybrid UDP multicast + TCP response model to improve reliability. We adopt this exactly.
- LocalSend added a Rust-based HTTP client in v1.16 for improved transfer speeds and multithreading support to overcome sender-side bottlenecks. We don't need this — our payloads are <1 KB auth tokens, not files. Pure Dart is fine.
- The fingerprint is used to avoid self-discovery and to remember devices. When encryption is on (HTTPS), the fingerprint is the SHA-256 hash of the certificate. We adopt this cert-pinning model identically.
- Discovery multicast group: `224.0.0.167:53317`. We use the same group for LAN compatibility with LocalSend's existing firewall rules.

### KDE Connect (Protocol v7, KDE Connect 2.0 in progress)
- KDE Connect pair packets negotiate pairing: a device sends `pair: true` to request, expects a response with `pair: true` to accept or `false` to reject. We improve on this: our pairing is QR-initiated (OOB channel), so no in-band accept/reject UI is needed.
- KDE Connect identity packets are broadcast over UDP with a `tcpPort` field. We adopt the same pattern: UDP announce contains TCP connection details.
- KDE Connect uses RSA certs for identity. We use Ed25519 — smaller, faster, no padding oracle attacks.

### Magic Wormhole / SPAKE2
- Magic Wormhole uses SPAKE2 PAKE which allows human-sized codes while maintaining high security. Each code is one-time use only, so attackers get only a single guess when attempting to subvert a connection.
- **We don't use SPAKE2** because QR codes are a better OOB channel for device pairing (no typing, instant, higher entropy). But the insight of "one-time use codes, single guess for attacker" directly informs our OTP pair token design.
- The `portals` Dart package implements SPAKE2-based P2P connections, no native dependencies, works on mobile/desktop/web. If we ever need cross-subnet pairing without QR, this is the fallback.

### Syncthing BEP
- Syncthing uses preshared certificate fingerprints (SHA-256) as Device IDs. TLS 1.3 with the exact nature of authentication based on the TLS certificate presented at connection establishment. This is exactly our model — the "device identity IS the cert fingerprint."
- All device-to-device traffic is TLS-protected. The certificate fingerprint is computed as the SHA-256 hash of the certificate and displayed in a human-friendly encoding, called Device ID. We display this in the UI as a 16-char hex prefix for user verification.

---

## v6 Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                     DESKTOP (Flutter Linux GTK)                      │
│                                                                      │
│  ┌──────────────┐   ┌────────────────┐   ┌────────────────────────┐ │
│  │ System Tray  │   │   QR Window    │   │   Devices Window       │ │
│  │ (tray_manager│   │ (shows pair QR │   │ (list/revoke pairs)    │ │
│  │  + hot key)  │   │  + fingerprint)│   │                        │ │
│  └──────┬───────┘   └────────────────┘   └────────────────────────┘ │
│         │                                                            │
│  ┌──────▼────────────────────────────────────────────────────────┐  │
│  │                    DesktopDaemon (Isolate)                     │  │
│  │  ┌─────────────┐  ┌──────────────┐  ┌──────────────────────┐  │  │
│  │  │ HTTPS Server │  │  UDP Mcast   │  │  Unlock Strategy     │  │  │
│  │  │ shelf + TLS  │  │  Discovery   │  │  Chain (loginctl /   │  │  │
│  │  │ port 53317   │  │  224.0.0.167 │  │  gdbus / qdbus)      │  │  │
│  │  └──────────────┘  └──────────────┘  └──────────────────────┘  │  │
│  │  ┌─────────────┐  ┌──────────────┐  ┌──────────────────────┐  │  │
│  │  │ Ed25519 Keys │  │  SQLite DB   │  │  Rate Limiter        │  │  │
│  │  │ (generated   │  │  (peers,     │  │  5 fails → 5min      │  │  │
│  │  │  at first run│  │   tokens,    │  │  lockout             │  │  │
│  │  │  stored in   │  │   audit_log) │  │                      │  │  │
│  │  │  secure_stor)│  └──────────────┘  └──────────────────────┘  │  │
│  │  └─────────────┘                                                │  │
│  └───────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────┘
                              │ TLS 1.3
                     TCP 53317│ cert-pinned
                              │ Ed25519 challenge-response
┌─────────────────────────────▼───────────────────────────────────────┐
│                    MOBILE (Flutter Android)                          │
│                                                                      │
│  ┌─────────────┐   ┌─────────────────┐   ┌───────────────────────┐  │
│  │ Home Screen  │   │  QR Scanner     │   │  Devices Manager      │  │
│  │ (big unlock  │   │  (mobile_scanner│   │  (list/delete pairs)  │  │
│  │  button)     │   │  → parse QR →   │   │                       │  │
│  └──────┬───────┘   │  pair_complete) │   └───────────────────────┘  │
│         │           └─────────────────┘                              │
│  ┌──────▼──────────────────────────────────────────────────────────┐ │
│  │  Biometric Gate (local_auth)                                    │ │
│  │  fingerprint / face / PIN → only then proceeds to challenge     │ │
│  └──────┬──────────────────────────────────────────────────────────┘ │
│         │                                                            │
│  ┌──────▼──────────────────────────────────────────────────────────┐ │
│  │  AuthService: challenge → sign(Ed25519) → auth → unlock         │ │
│  └─────────────────────────────────────────────────────────────────┘ │
│                                                                      │
│  Ed25519 private key: Android Keystore (hardware-backed)            │
│  Peer data: flutter_secure_storage (AES-256-GCM, Keystore-backed)   │
└─────────────────────────────────────────────────────────────────────┘
```

---

## Unlock Flow (The Core UX)

```
User picks up phone, opens RemoteUnlock
         │
         ▼
App shows paired desktop(s), user taps one
         │
         ▼
[BIOMETRIC GATE]  ← THIS IS THE 2FA
  System fingerprint / face / PIN prompt
  "Confirm unlock of Living Room PC"
         │
    ┌────┴────┐
  PASS      FAIL → stop, do nothing
    │
    ▼
App → POST /api/ru/v1/challenge
Desktop returns {challenge_id, nonce: 32 random bytes}
         │
         ▼
App signs nonce with Ed25519 private key (hardware-backed on Android)
         │
         ▼
App → POST /api/ru/v1/auth {challenge_id, peer_id, signature}
Desktop verifies Ed25519 signature, returns {token, expires_in: 20}
         │
         ▼
App → POST /api/ru/v1/unlock {token}
Desktop runs loginctl/gdbus unlock chain
         │
         ▼
GNOME screen unlocked ✓
```

**Security factors required:**
1. Phone must be on the same LAN as the desktop
2. Phone must have the paired Ed25519 private key (hardware-backed)
3. User must pass biometric/PIN on the phone
4. All 3 must be true simultaneously

---

## REST API (HTTPS, self-signed cert, cert-pinned)

All endpoints at `https://<desktop-ip>:53317/api/ru/v1/`

| Method | Path | Request Body | Response |
|---|---|---|---|
| POST | `/pair` | `{pub_key, pair_token, alias}` | `{ok}` or error |
| POST | `/challenge` | `{}` | `{challenge_id, nonce}` |
| POST | `/auth` | `{challenge_id, peer_id, signature}` | `{token, expires_in}` |
| POST | `/unlock` | `{token}` | `{ok}` |
| GET | `/devices` | — | `{devices: [...]}` |
| DELETE | `/devices/:id` | — | `{ok}` |
| GET | `/status` | — | `{locked, fail_count}` |

---

## Discovery Protocol (LocalSend v2 compatible)

```
UDP multicast → 224.0.0.167:53317
{
  "version":    "2.0",
  "alias":      "Living Room PC",
  "deviceType": "desktop",
  "fingerprint": "<sha256-hex>",   ← TLS cert SHA-256, used for pinning
  "pubKey":     "<ed25519-hex>",   ← identity key
  "port":       53317,
  "protocol":   "https",
  "announce":   true
}

Fallback: if AP isolation blocks multicast, scan /24 via HTTPS probe
with 400ms timeout per host, concurrent, completes in ~5s
```

---

## Pairing Protocol (QR-initiated, out-of-band)

```
Desktop generates:
  - Ed25519 keypair (once, permanent identity)
  - Self-signed TLS cert (once, transport security)
  - pair_token (OTP, 16 random hex bytes, rotated after use)

QR code payload:
  {
    "v": 6,
    "fp": "<cert-sha256-hex>",    ← for TLS pinning
    "pk": "<ed25519-verifying-key-hex>",  ← desktop identity
    "pt": "<pair-token-hex>",     ← one-time password
    "p":  53317,
    "a":  "Living Room PC"
  }

Phone scans QR → connects via TLS (pinning fp) →
  POST /pair {pub_key: <phone-ed25519-hex>, pair_token: <pt>, alias: "Pixel 9"}
Desktop:
  1. Validates pair_token (burns it — single use)
  2. Stores phone's pub_key
  3. Rotates pair_token for next pairing session
  4. Returns {ok}
```

---

## Key Storage

### Desktop (Linux)
- Ed25519 signing key + TLS cert → `~/.config/remoteunlock/identity.json`
  - File permissions: 0600
  - No system keyring dependency (Linux keyring support is fragmented)
  - Key is AES-256-GCM encrypted with a machine-derived key (SHA-256 of machine-id)
- Peer database → `~/.local/share/remoteunlock/peers.db` (SQLite, unencrypted — only public keys stored, no secrets)

### Mobile (Android)
- Ed25519 private key → Android Keystore (hardware-backed, never enters Dart heap)
- Peer data (pub keys, host, fingerprint) → `flutter_secure_storage` (AES-256-GCM, Keystore-backed)

---

## Threat Model

| Threat | Mitigation |
|---|---|
| Network MITM | TLS 1.3 + SHA-256 cert fingerprint pinned at QR scan time |
| Replay attack | Challenge nonces: 32-byte CSPRNG, single-use, 90s TTL |
| Token reuse | Unlock tokens: single-use, 20s TTL, deleted on consume |
| Stolen phone | Attacker also needs LAN access AND biometric |
| Compromised desktop DB | Only phone's *public key* stored — cannot impersonate |
| Brute force | 5 failures → 5-minute lockout |
| Pair token intercept | QR is OOB; token is 128-bit entropy, single-use, expires on daemon restart |
| Private key theft (mobile) | Android Keystore hardware isolation; key never extractable |
| LAN snooping | TLS 1.3 with PFS; even pcap of session yields nothing |

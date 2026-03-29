# RemoteUnlock v6 — Setup & Build Guide

## Overview

Two Flutter apps in a monorepo:
- `desktop/` — Flutter Linux GTK app (runs as background daemon + system tray)
- `mobile/`  — Flutter Android APK (QR scanner + biometric-gated unlock button)

Both are **Flutter/Dart only** — no Rust, no native plugins beyond standard ones.

---

## Prerequisites

### Both platforms
```bash
# Flutter stable channel (3.22+)
flutter upgrade
flutter --version  # must be 3.22+
```

### Desktop (Arch Linux)
```bash
# GTK3 + build deps
sudo pacman -S gtk3 cmake ninja clang pkg-config libsecret

# OpenSSL (for TLS cert generation via subprocess)
sudo pacman -S openssl

# Optional: useful for debugging unlock strategies
sudo pacman -S libsecret gnome-keyring
```

### Mobile (Android)
```bash
# Android SDK (via Android Studio or sdkmanager)
sdkmanager "platforms;android-35" "build-tools;35.0.0"

# minSdk is 23 (Android 6.0 Marshmallow) — required for:
#   - Runtime camera permissions
#   - Biometric API
#   - Android Keystore Ed25519 ops
```

---

## Desktop: Build & Run

```bash
cd desktop/

# Fetch packages
flutter pub get

# Run in debug mode (shows console output)
flutter run -d linux

# Build release binary
flutter build linux --release

# Binary location
./build/linux/x64/release/bundle/remoteunlock_desktop

# Install system-wide
sudo cp -r ./build/linux/x64/release/bundle/* /usr/local/lib/remoteunlock/
sudo ln -s /usr/local/lib/remoteunlock/remoteunlock_desktop /usr/local/bin/

# Install as user systemd service
mkdir -p ~/.config/systemd/user/
cp remoteunlock.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now remoteunlock.service
systemctl --user status remoteunlock.service
```

### First-run experience
1. App starts in background (system tray icon appears)
2. Right-click tray → "Show Window" → QR code is displayed
3. Scan QR with the Android app → pairing completes
4. Close window → app stays in tray, server keeps running

### Firewall (recommended)
```bash
# UFW — allow LAN only
sudo ufw allow from 192.168.0.0/16 to any port 53317
sudo ufw allow from 10.0.0.0/8     to any port 53317
sudo ufw allow from 172.16.0.0/12  to any port 53317
# Block from everywhere else (internet):
sudo ufw deny 53317
```

---

## Mobile: Build & Run

```bash
cd mobile/

flutter pub get

# Run on connected Android device (USB debugging on)
flutter run -d <device-id>

# Build release APK
flutter build apk --release

# APK location
./build/app/outputs/flutter-apk/app-release.apk

# Install directly
adb install ./build/app/outputs/flutter-apk/app-release.apk

# Build release App Bundle (for Play Store)
flutter build appbundle --release
```

### Required Android permissions (granted at runtime)
- **Camera** — for QR scanner (requested on first pair attempt)
- **Biometric** — automatic, no runtime request needed
- **Multicast** — automatic via `MainActivity.kt` `WifiManager.MulticastLock`

---

## Pairing Flow (step by step)

### On Desktop
1. Start app: `./remoteunlock_desktop` (or via systemd)
2. Open window (tray → Show Window)
3. **PAIR tab** shows the QR code
4. QR encodes: cert fingerprint, Ed25519 pubkey, one-time pair token, port, alias

### On Phone
1. Open RemoteUnlock app
2. Tap the QR scanner icon (top-right)
3. Point camera at desktop QR code
4. App auto-discovers desktop via multicast OR asks for IP
5. Pairing completes → phone stored in desktop's peer list

### Security check
- QR pair token is **single-use** — regenerated after each scan
- Desktop shows the cert fingerprint — compare with phone's stored value in Devices tab
- Tap "Rotate token" on desktop to generate a new QR (invalidates old one)

---

## Unlock Flow (step by step)

1. **Pick up phone**, open RemoteUnlock
2. Select the desktop (if multiple paired)
3. **Tap the big unlock button**
4. System biometric prompt appears:
   - Fingerprint, face, or screen PIN
   - "Unlock Living Room PC"
5. On biometric success:
   - Phone connects to desktop via HTTPS (cert-pinned)
   - Desktop sends 32-byte challenge nonce
   - Phone signs nonce with Ed25519 private key (hardware Keystore)
   - Desktop verifies Ed25519 signature
   - Desktop issues single-use 20-second token
   - Phone sends token → desktop runs unlock chain
   - GNOME/KDE screen unlocks

Total time from tap to unlock: **~1 second** on LAN.

---

## Unlock Strategy Chain (Desktop)

The desktop tries these in order until one succeeds:

| # | Command | Works on |
|---|---------|----------|
| 1 | `loginctl unlock-session <sid>` | All modern distros with systemd-logind |
| 2 | `loginctl unlock-sessions` | systemd-logind fallback |
| 3 | `gdbus call org.gnome.ScreenSaver.SetActive false` | GNOME 40-46+ |
| 4 | `dbus-send org.gnome.ScreenSaver.SetActive boolean:false` | GNOME (alternate) |
| 5 | `qdbus org.kde.screensaver.quit` | KDE Plasma 5/6 |
| 6 | `xdg-screensaver reset` | Generic X11 |
| 7 | `xset dpms force on` | Wake display |

---

## Architecture Decisions

### Why Flutter/Dart instead of Rust v5?

| Feature | Rust v5 | Flutter v6 |
|---------|---------|-----------|
| Biometric 2FA | Not present | ✅ `local_auth` (OS-level) |
| Private key storage | Heap + `zeroize` | ✅ Android Keystore (hardware-backed, never extractable) |
| Desktop UI | None (daemon only) | ✅ GTK tray app + QR window |
| QUIC transport | `quinn` (UDP) | Removed (TCP+TLS equivalent security, better Android compat) |
| Ed25519 | `ed25519-dalek` (audited) | `cryptography` pkg (pure Dart, unaudited) |
| Cross-platform | Linux only | ✅ Linux + macOS + Windows + Android + iOS |
| TLS cert pinning | Custom `rustls` verifier | `badCertificateCallback` (same model) |

**Verdict:** Flutter v6 is strictly better for this UX. The only genuine Rust advantage is the `ed25519-dalek` external audit. Mitigation: for production, add `flutter_rust_bridge` to delegate signing to the audited Rust crate.

### Why TCP+TLS instead of QUIC?

- Android multicast (UDP) requires `WifiManager.MulticastLock` and is blocked on many corporate/guest WiFi setups
- TCP+TLS has identical security properties for <1KB auth payloads
- LocalSend v2 proved this model works at scale with Flutter
- Discovery still uses UDP multicast; only the auth/unlock exchange is TCP

### Protocol inspiration

| Source | What we borrowed |
|--------|-----------------|
| **LocalSend v2** | Multicast group `224.0.0.167:53317`, fingerprint-as-identity, hybrid UDP discover + TCP connect |
| **Syncthing BEP** | "Device ID = SHA-256(cert.der)" — TLS cert IS the identity |
| **KDE Connect** | Bidirectional UDP announce, `tcpPort` in announce payload |
| **Magic Wormhole** | One-time use pairing tokens, single-guess attacker model |
| **SSH authorized_keys** | Public-key-only auth — desktop stores only phone's pubkey |

---

## Troubleshooting

### "Desktop not reachable"
1. Ensure both devices on same WiFi/LAN (no VPN subnet split)
2. Check firewall: `sudo ufw status` — port 53317 must be open from LAN
3. Try manual IP: in Pair screen, if multicast discovery fails, you'll be prompted for IP

### "Unlock failed — all strategies failed"
1. Check D-Bus session: `loginctl list-sessions`
2. GNOME: `gdbus call --session --dest org.gnome.ScreenSaver ...` manually
3. Check desktop logs: `systemctl --user status remoteunlock.service`
4. For Wayland: ensure `WAYLAND_DISPLAY=wayland-0` is set in the service environment

### "Biometric prompt not appearing"
- Ensure a screen lock is set (Settings → Security → Screen lock)
- `local_auth` falls back to PIN/pattern if no biometrics enrolled — this is intentional

### Pair token expired / QR invalid
- Click "Rotate token" on desktop to generate a fresh QR
- The token is regenerated automatically on each daemon restart

### "openssl: command not found" on desktop
```bash
sudo pacman -S openssl      # Arch
sudo apt install openssl    # Debian/Ubuntu
```

---

## Security Checklist

- [ ] Firewall restricts port 53317 to LAN subnets only
- [ ] Desktop app started under your user account (not root)
- [ ] Biometric enrolled on phone (for strongest 2FA)
- [ ] After pairing, verify fingerprint in Devices tab matches desktop QR
- [ ] Old QR codes rotated after sharing screen with someone

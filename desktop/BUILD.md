# Desktop Build — Correct Instructions

## Three errors this release fixes

| Error | Cause | Fix |
|---|---|---|
| `unable to find directory entry: assets/icons/` | `pubspec.yaml` declared an assets dir that doesn't exist | Removed `assets:` block from pubspec |
| `app_indicator_new' is deprecated [-Werror]` | `tray_manager` uses libappindicator's deprecated API, broken on Clang 16+ | Removed `tray_manager`; app runs as a plain window |
| `identifier '_json' [...] is deprecated [-Werror]` | `flutter_secure_storage_linux` bundles json.hpp with deprecated literal operators | Removed `flutter_secure_storage`; replaced with `DesktopSecureStorage` (pure Dart AES-256-GCM, files 0600) |

## Prerequisites (Arch Linux)

```bash
sudo pacman -S flutter cmake ninja pkg-config gtk3 openssl clang
flutter config --enable-linux-desktop
```

## First-time setup (run once)

```bash
cd desktop/
chmod +x setup.sh
./setup.sh
```

`setup.sh` runs `flutter create --platforms=linux .` which generates
the `linux/flutter/` build scaffold (the directory that cannot be
hand-written), then patches `linux/runner/` and does a test build.

## Everyday commands

```bash
flutter run -d linux                       # develop with hot reload
flutter build linux --release              # release binary
./remoteunlock_desktop                     # show QR window
./remoteunlock_desktop --headless          # daemon only, no window
./remoteunlock_desktop --show              # open window (e.g. from service)
```

## Systemd user service

```bash
mkdir -p ~/.config/systemd/user/
cp remoteunlock.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now remoteunlock.service

# Show QR window to pair a phone:
DISPLAY=:0 remoteunlock_desktop --show
```

## Firewall

```bash
# UFW — LAN only (adjust subnet to match your network)
sudo ufw allow from 192.168.0.0/16 to any port 53317
sudo ufw allow from 10.0.0.0/8     to any port 53317
sudo ufw deny  53317
```

import 'dart:io';

/// Tries each unlock strategy in order until one succeeds.
///
/// Strategy chain (same order as Rust v5):
///   1. loginctl unlock-session <sid>  — systemd-logind (most reliable)
///   2. loginctl unlock-sessions       — fallback
///   3. gdbus → org.gnome.ScreenSaver  — GNOME 40-46+
///   4. dbus-send → org.gnome.ScreenSaver
///   5. qdbus → org.kde.screensaver    — KDE Plasma 5/6
///   6. xdg-screensaver reset          — generic X11
///   7. xset dpms force on             — wake display
class UnlockService {
  late final String _display;
  late final String _waylandDisplay;
  late final String _dbusAddr;
  late final String _uid;

  Future<void> init() async {
    _uid            = Platform.environment['UID'] ??
                      (await Process.run('id', ['-u'])).stdout.toString().trim();
    _display        = Platform.environment['DISPLAY']               ?? ':0';
    _waylandDisplay = Platform.environment['WAYLAND_DISPLAY']       ?? 'wayland-0';
    _dbusAddr       = Platform.environment['DBUS_SESSION_BUS_ADDRESS'] ??
                      'unix:path=/run/user/$_uid/bus';
  }

  Future<void> unlock() async {
    final strategies = [
      ('loginctl unlock-session', _loginctlSession),
      ('loginctl unlock-sessions', _loginctlSessions),
      ('gdbus GNOME ScreenSaver', _gdbusGnome),
      ('dbus-send GNOME ScreenSaver', _dbusSendGnome),
      ('qdbus KDE screensaver', _qdbusKde),
      ('xdg-screensaver reset', _xdgScreensaver),
      ('xset dpms force on', _xsetDpms),
    ];

    for (final (name, fn) in strategies) {
      try {
        await fn();
        stdout.writeln('[remoteunlock] Screen unlocked via: $name');
        // Always try to wake display after successful unlock
        try { await _xsetDpms(); } catch (_) {}
        return;
      } catch (e) {
        stderr.writeln('[remoteunlock] $name failed: $e');
      }
    }
    throw Exception('All unlock strategies failed');
  }

  Future<bool> isScreenLocked() async {
    try {
      final r = await _run([
        'loginctl', 'show-session',
        '--property=LockedHint', '--value',
      ]);
      return r.trim() == 'yes';
    } catch (_) {
      return false; // best-effort
    }
  }

  // ── Env ───────────────────────────────────────────────────────

  Map<String, String> get _env => {
    'DISPLAY':                   _display,
    'WAYLAND_DISPLAY':            _waylandDisplay,
    'DBUS_SESSION_BUS_ADDRESS':  _dbusAddr,
  };

  Future<String> _run(List<String> cmd) async {
    final res = await Process.run(
      cmd.first, cmd.sublist(1),
      environment: _env,
      includeParentEnvironment: true,
    );
    if (res.exitCode != 0) {
      throw Exception('${cmd.first} exited ${res.exitCode}: ${res.stderr}');
    }
    return res.stdout.toString();
  }

  // ── Strategy 1: loginctl unlock-session <sid> ─────────────────

  Future<void> _loginctlSession() async {
    final out = await _run(['loginctl', 'list-sessions', '--no-legend']);
    for (final line in out.split('\n')) {
      final cols = line.trim().split(RegExp(r'\s+'));
      if (cols.length >= 2 && cols[1] == _uid) {
        await _run(['loginctl', 'unlock-session', cols[0]]);
        return;
      }
    }
    throw Exception('no session found for uid $_uid');
  }

  // ── Strategy 2: loginctl unlock-sessions ─────────────────────

  Future<void> _loginctlSessions() =>
      _run(['loginctl', 'unlock-sessions']).then((_) {});

  // ── Strategy 3: gdbus GNOME ScreenSaver ──────────────────────

  Future<void> _gdbusGnome() => _run([
    'gdbus', 'call', '--session',
    '--dest',        'org.gnome.ScreenSaver',
    '--object-path', '/org/gnome/ScreenSaver',
    '--method',      'org.gnome.ScreenSaver.SetActive',
    'false',
  ]).then((_) {});

  // ── Strategy 4: dbus-send GNOME ──────────────────────────────

  Future<void> _dbusSendGnome() => _run([
    'dbus-send', '--session',
    '--dest=org.gnome.ScreenSaver',
    '--type=method_call',
    '/org/gnome/ScreenSaver',
    'org.gnome.ScreenSaver.SetActive',
    'boolean:false',
  ]).then((_) {});

  // ── Strategy 5: qdbus KDE ─────────────────────────────────────

  Future<void> _qdbusKde() => _run([
    'qdbus',
    'org.kde.screensaver',
    '/ScreenSaver',
    'org.kde.screensaver.quit',
  ]).then((_) {});

  // ── Strategy 6: xdg-screensaver ──────────────────────────────

  Future<void> _xdgScreensaver() =>
      _run(['xdg-screensaver', 'reset']).then((_) {});

  // ── Strategy 7: xset ─────────────────────────────────────────

  Future<void> _xsetDpms() =>
      _run(['xset', 'dpms', 'force', 'on']).then((_) {});
}

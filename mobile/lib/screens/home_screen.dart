import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../models/paired_desktop.dart';
import '../services/auth_service.dart';
import '../services/storage_service.dart';

enum _UnlockState { idle, authenticating, connecting, success, failure, bioDenied }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with TickerProviderStateMixin {

  List<PairedDesktop> _desktops  = [];
  PairedDesktop?      _selected;
  bool                _loading   = true;
  _UnlockState        _state     = _UnlockState.idle;
  String?             _errorMsg;

  // Animations
  late AnimationController _ringCtrl;
  late AnimationController _pulseCtrl;
  late Animation<double>   _ringScale;
  late Animation<double>   _pulseOpacity;

  @override
  void initState() {
    super.initState();

    _ringCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1800));
    _pulseCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900));

    _ringScale = Tween<double>(begin: 1.0, end: 1.12).animate(
        CurvedAnimation(parent: _ringCtrl, curve: Curves.easeInOut));
    _pulseOpacity = Tween<double>(begin: 0.0, end: 0.35).animate(
        CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeOut));

    _loadDesktops();
  }

  @override
  void dispose() {
    _ringCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDesktops() async {
    final storage  = context.read<StorageService>();
    final desktops = await storage.listPairedDesktops();
    if (mounted) setState(() {
      _desktops = desktops;
      _selected = desktops.isNotEmpty ? desktops.first : null;
      _loading  = false;
    });
  }

  Future<void> _triggerUnlock() async {
    if (_selected == null) return;
    if (_state != _UnlockState.idle &&
        _state != _UnlockState.success &&
        _state != _UnlockState.failure &&
        _state != _UnlockState.bioDenied) return;

    setState(() { _state = _UnlockState.authenticating; _errorMsg = null; });
    _ringCtrl.repeat(reverse: true);
    _pulseCtrl.repeat(reverse: false);

    final auth   = context.read<AuthService>();
    final result = await auth.unlock(_selected!);

    _ringCtrl.stop();
    _ringCtrl.reset();
    _pulseCtrl.stop();
    _pulseCtrl.reset();

    if (!mounted) return;

    if (result.biometricFailed) {
      setState(() => _state = _UnlockState.bioDenied);
      HapticFeedback.vibrate();
      _autoReset(2500);
      return;
    }

    if (result.success) {
      setState(() => _state = _UnlockState.success);
      HapticFeedback.lightImpact();
      _autoReset(3000);
    } else {
      setState(() {
        _state    = _UnlockState.failure;
        _errorMsg = result.errorMessage;
      });
      HapticFeedback.vibrate();
      _autoReset(4000);
    }
  }

  void _autoReset(int ms) {
    Future.delayed(Duration(milliseconds: ms), () {
      if (mounted) setState(() => _state = _UnlockState.idle);
    });
  }

  // ── Build ─────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF070710),
      body: SafeArea(
        child: Column(children: [
          _buildHeader(),
          if (_loading) const Expanded(
            child: Center(child: CircularProgressIndicator(
                color: Color(0xFF7B68EE), strokeWidth: 2))),
          if (!_loading && _desktops.isEmpty) _buildEmptyState(),
          if (!_loading && _desktops.isNotEmpty) Expanded(
            child: _buildUnlockView()),
        ]),
      ),
    );
  }

  // ── Header ────────────────────────────────────────────────────

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
      child: Row(children: [
        Container(
          width: 32, height: 32,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF7B68EE), Color(0xFF4A3AB0)],
              begin: Alignment.topLeft, end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Icon(Icons.lock_open_rounded,
              color: Colors.white, size: 18),
        ),
        const SizedBox(width: 10),
        const Text('RemoteUnlock',
            style: TextStyle(
              color:      Color(0xFFE8E8F2),
              fontSize:   17,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            )),
        const Spacer(),
        IconButton(
          icon: const Icon(Icons.devices_other_rounded,
              color: Color(0xFF5A5A80), size: 22),
          tooltip: 'Manage desktops',
          onPressed: () => context.push('/devices').then((_) => _loadDesktops()),
        ),
        IconButton(
          icon: const Icon(Icons.qr_code_scanner_rounded,
              color: Color(0xFF5A5A80), size: 22),
          tooltip: 'Pair new desktop',
          onPressed: () => context.push('/pair').then((_) => _loadDesktops()),
        ),
      ]),
    );
  }

  // ── Empty state ───────────────────────────────────────────────

  Widget _buildEmptyState() {
    return Expanded(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 80, height: 80,
              decoration: BoxDecoration(
                color: const Color(0xFF111124),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: const Color(0xFF1E1E3A)),
              ),
              child: const Icon(Icons.computer_rounded,
                  size: 40, color: Color(0xFF3A3A5C)),
            ),
            const SizedBox(height: 24),
            const Text('No desktops paired',
                style: TextStyle(color: Color(0xFFB0B0CC),
                    fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 10),
            const Text(
              'Run remoteunlockd on your Linux desktop,\nthen scan the QR code.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF4A4A6A),
                  fontSize: 14, height: 1.6),
            ),
            const SizedBox(height: 32),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF7B68EE),
                padding: const EdgeInsets.symmetric(
                    horizontal: 28, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
              label: const Text('Scan QR to pair',
                  style: TextStyle(fontSize: 15,
                      fontWeight: FontWeight.w600, letterSpacing: 0.2)),
              onPressed: () =>
                  context.push('/pair').then((_) => _loadDesktops()),
            ),
          ]),
        ),
      ),
    );
  }

  // ── Main unlock view ──────────────────────────────────────────

  Widget _buildUnlockView() {
    return Column(children: [
      // Desktop selector (multiple desktops)
      if (_desktops.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          child: _buildDesktopSelector(),
        ),

      // Central unlock button area
      Expanded(child: Center(child: _buildUnlockButton())),

      // Status chip
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: _buildStatusChip(),
      ),

      const SizedBox(height: 12),

      // Security footer
      Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: const [
            Icon(Icons.shield_outlined, size: 12, color: Color(0xFF2A2A4A)),
            SizedBox(width: 5),
            Text('TLS · Ed25519 · LAN-only · No cloud',
                style: TextStyle(color: Color(0xFF2A2A4A),
                    fontSize: 11, letterSpacing: 0.3)),
          ],
        ),
      ),
    ]);
  }

  Widget _buildDesktopSelector() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF111124),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF1E1E38)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<PairedDesktop>(
          value: _selected,
          dropdownColor: const Color(0xFF16162A),
          isExpanded: true,
          style: const TextStyle(color: Color(0xFFE0E0F0), fontSize: 15),
          icon: const Icon(Icons.keyboard_arrow_down_rounded,
              color: Color(0xFF5A5A80)),
          items: _desktops.map((d) => DropdownMenuItem(
            value: d,
            child: Row(children: [
              const Icon(Icons.computer_rounded,
                  size: 18, color: Color(0xFF7B68EE)),
              const SizedBox(width: 10),
              Text(d.alias),
            ]),
          )).toList(),
          onChanged: (d) => setState(() => _selected = d),
        ),
      ),
    );
  }

  Widget _buildUnlockButton() {
    final isWorking = _state == _UnlockState.authenticating ||
                      _state == _UnlockState.connecting;

    final ringColor = switch (_state) {
      _UnlockState.success  => const Color(0xFF2ECC71),
      _UnlockState.failure  => const Color(0xFFE74C3C),
      _UnlockState.bioDenied => const Color(0xFFF39C12),
      _                     => const Color(0xFF7B68EE),
    };

    return Column(mainAxisSize: MainAxisSize.min, children: [
      // Outer glow ring
      Stack(alignment: Alignment.center, children: [
        // Animated glow
        AnimatedBuilder(
          animation: _pulseOpacity,
          builder: (_, __) => Container(
            width: 220, height: 220,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(
                color: ringColor.withOpacity(_pulseOpacity.value),
                blurRadius: 60,
                spreadRadius: 20,
              )],
            ),
          ),
        ),

        // Main button
        AnimatedBuilder(
          animation: _ringScale,
          builder: (_, child) => Transform.scale(
            scale: isWorking ? _ringScale.value : 1.0,
            child: child,
          ),
          child: GestureDetector(
            onTap: _triggerUnlock,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 172,
              height: 172,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: switch (_state) {
                  _UnlockState.success   =>
                    [const Color(0xFF2ECC71), const Color(0xFF1A6B40)],
                  _UnlockState.failure   =>
                    [const Color(0xFFE74C3C), const Color(0xFF6B1A1A)],
                  _UnlockState.bioDenied =>
                    [const Color(0xFFF39C12), const Color(0xFF6B4A1A)],
                  _                      =>
                    [const Color(0xFF7B68EE), const Color(0xFF2A1A6A)],
                }),
                boxShadow: [BoxShadow(
                  color: ringColor.withOpacity(0.45),
                  blurRadius: isWorking ? 50 : 24,
                  spreadRadius: isWorking ? 6 : 0,
                )],
              ),
              child: _buildButtonContent(),
            ),
          ),
        ),
      ]),

      const SizedBox(height: 28),

      // Desktop name
      Text(
        _selected?.alias ?? '',
        style: const TextStyle(
          color: Color(0xFFD8D8F0),
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        _stateLabel(),
        style: const TextStyle(
          color: Color(0xFF5A5A80), fontSize: 13, letterSpacing: 0.6),
      ),
    ]);
  }

  Widget _buildButtonContent() {
    return switch (_state) {
      _UnlockState.authenticating => const _SpinningIcon(
          icon: Icons.fingerprint_rounded),
      _UnlockState.connecting     => const _SpinningIcon(
          icon: Icons.wifi_rounded),
      _UnlockState.success        => const Icon(Icons.lock_open_rounded,
          color: Colors.white, size: 64),
      _UnlockState.failure        => const Icon(Icons.error_outline_rounded,
          color: Colors.white, size: 64),
      _UnlockState.bioDenied      => const Icon(Icons.no_encryption_rounded,
          color: Colors.white, size: 64),
      _UnlockState.idle           => const Icon(Icons.lock_open_rounded,
          color: Colors.white, size: 64),
    };
  }

  String _stateLabel() => switch (_state) {
    _UnlockState.idle           => 'Tap to unlock',
    _UnlockState.authenticating => 'Verifying biometric…',
    _UnlockState.connecting     => 'Connecting…',
    _UnlockState.success        => 'Desktop unlocked ✓',
    _UnlockState.failure        => 'Failed',
    _UnlockState.bioDenied      => 'Biometric cancelled',
  };

  Widget _buildStatusChip() {
    if (_state == _UnlockState.idle ||
        _state == _UnlockState.authenticating ||
        _state == _UnlockState.connecting) {
      return const SizedBox.shrink(key: ValueKey('empty'));
    }

    final (bg, border, fg, text) = switch (_state) {
      _UnlockState.success  => (
        const Color(0xFF0D2A1A),
        const Color(0xFF1A5A35),
        const Color(0xFF4CE89A),
        'Screen unlocked successfully',
      ),
      _UnlockState.bioDenied => (
        const Color(0xFF2A1F0A),
        const Color(0xFF5A3E10),
        const Color(0xFFF0B040),
        'Biometric not confirmed',
      ),
      _ => (
        const Color(0xFF2A0D0D),
        const Color(0xFF5A1A1A),
        const Color(0xFFE87070),
        _errorMsg ?? 'Unlock failed',
      ),
    };

    return Container(
      key: ValueKey(_state),
      margin: const EdgeInsets.fromLTRB(24, 0, 24, 4),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Text(text,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: fg, fontSize: 13,
            fontFamily: 'monospace', letterSpacing: 0.4,
          )),
    );
  }
}

// ── Spinning icon (loading states) ───────────────────────────────

class _SpinningIcon extends StatefulWidget {
  final IconData icon;
  const _SpinningIcon({required this.icon});
  @override
  State<_SpinningIcon> createState() => _SpinningIconState();
}

class _SpinningIconState extends State<_SpinningIcon>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(seconds: 2))
      ..repeat();
  }
  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _ctrl,
    child: Icon(widget.icon, color: Colors.white, size: 64),
  );
}

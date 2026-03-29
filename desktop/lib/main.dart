import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import 'services/crypto_service.dart';
import 'services/db_service.dart';
import 'services/discovery_service.dart';
import 'services/http_server_service.dart';
import 'services/secure_storage.dart';
import 'services/unlock_service.dart';
import 'screens/main_window.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final showWindow = args.contains('--show') || args.isEmpty;

  await windowManager.ensureInitialized();
  await windowManager.waitUntilReadyToShow(const WindowOptions(
    size:            Size(520, 700),
    minimumSize:     Size(520, 700),
    maximumSize:     Size(520, 700),
    center:          true,
    backgroundColor: Color(0xFF0A0A0F),
    skipTaskbar:     false,
    titleBarStyle:   TitleBarStyle.hidden,
    title:           'RemoteUnlock',
  ));

  await desktopStorage.init();

  final crypto = DesktopCryptoService();
  final db     = DesktopDbService();
  final unlock = UnlockService();

  await crypto.init();
  await db.init();
  await unlock.init();

  final pubKey = await crypto.verifyingKeyHex();
  final fp     = crypto.certFingerprint;

  final httpServer = HttpServerService(crypto, db, unlock);
  await httpServer.start();

  final discovery = DesktopDiscoveryService(
    alias:       Platform.localHostname,
    fingerprint: fp,
    pubKey:      pubKey,
    port:        53317,
  );
  await discovery.start();

  Timer.periodic(const Duration(minutes: 1), (_) => db.purgeExpired());

  runApp(MultiProvider(
    providers: [
      Provider.value(value: crypto),
      Provider.value(value: db),
      Provider.value(value: unlock),
      Provider.value(value: httpServer),
      Provider.value(value: discovery),
    ],
    child: RemoteUnlockDesktopApp(showWindow: showWindow),
  ));
}

class RemoteUnlockDesktopApp extends StatefulWidget {
  final bool showWindow;
  const RemoteUnlockDesktopApp({super.key, required this.showWindow});
  @override
  State<RemoteUnlockDesktopApp> createState() => _AppState();
}

class _AppState extends State<RemoteUnlockDesktopApp> with WindowListener {
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _configureWindow();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  Future<void> _configureWindow() async {
    await windowManager.setPreventClose(false);
    if (widget.showWindow) {
      await windowManager.show();
      await windowManager.focus();
    }
  }

  // Hide instead of quit — daemon keeps running for unlock requests
  @override
  void onWindowClose() async => windowManager.hide();

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark().copyWith(
      scaffoldBackgroundColor: const Color(0xFF0A0A0F),
      colorScheme: const ColorScheme.dark(
        primary:   Color(0xFF7B68EE),
        secondary: Color(0xFF5AE89A),
        surface:   Color(0xFF16162A),
      ),
    ),
    home: const MainWindow(),
  );
}

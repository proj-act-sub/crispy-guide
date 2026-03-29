import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'services/auth_service.dart';
import 'services/crypto_service.dart';
import 'services/discovery_service.dart';
import 'services/storage_service.dart';
import 'screens/devices_screen.dart';
import 'screens/home_screen.dart';
import 'screens/pair_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Force portrait
  await SystemChrome.setPreferredOrientations(
      [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);

  // Transparent status bar
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor:      Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));

  // ── Services ──────────────────────────────────────────────────
  final crypto    = MobileCryptoService();
  final storage   = StorageService();
  final discovery = DiscoveryService();

  await crypto.init();
  await discovery.start();

  final auth = AuthService(crypto, storage);

  runApp(
    MultiProvider(
      providers: [
        Provider.value(value: crypto),
        Provider.value(value: storage),
        Provider.value(value: discovery),
        Provider.value(value: auth),
      ],
      child: const RemoteUnlockApp(),
    ),
  );
}

final _router = GoRouter(routes: [
  GoRoute(path: '/',        builder: (_, __) => const HomeScreen()),
  GoRoute(path: '/pair',    builder: (_, __) => const PairScreen()),
  GoRoute(path: '/devices', builder: (_, __) => const DevicesScreen()),
]);

class RemoteUnlockApp extends StatelessWidget {
  const RemoteUnlockApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title:               'RemoteUnlock',
      debugShowCheckedModeBanner: false,
      routerConfig:        _router,
      theme:               _buildTheme(),
    );
  }

  ThemeData _buildTheme() => ThemeData(
    useMaterial3:        true,
    brightness:          Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF070710),
    colorScheme: ColorScheme.fromSeed(
      seedColor:   const Color(0xFF7B68EE),
      brightness:  Brightness.dark,
      surface:     const Color(0xFF0E0E22),
    ),
    fontFamily: 'sans-serif',
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFF7B68EE),
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF1A1A3A),
      contentTextStyle: const TextStyle(color: Color(0xFFD0D0F0)),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12)),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

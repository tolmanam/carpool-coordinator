import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'services/database_service.dart';
import 'services/matrix_service.dart';
import 'services/background_streaming_service.dart';
import 'screens/login_screen.dart';
import 'screens/main_tab_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final dbService = DatabaseService();
  await dbService.initDatabase();

  final matrixService = MatrixService(dbService: dbService);
  await matrixService.loadSession();

  final backgroundStreamingService = BackgroundStreamingService(matrixService: matrixService);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<DatabaseService>.value(value: dbService),
        ChangeNotifierProvider<MatrixService>.value(value: matrixService),
        ChangeNotifierProvider<BackgroundStreamingService>.value(value: backgroundStreamingService),
      ],
      child: const CarpoolApp(),
    ),
  );
}

class CarpoolApp extends StatelessWidget {
  const CarpoolApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<MatrixService>(
      builder: (context, matrix, _) {
        final themeMode = matrix.themeMode == 'dark' ? ThemeMode.dark : ThemeMode.light;
        return MaterialApp(
          title: 'Carpool Coordinator',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF1D4ED8),
              brightness: Brightness.light,
            ),
            cardTheme: CardThemeData(
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF1D4ED8),
              brightness: Brightness.dark,
            ),
            cardTheme: CardThemeData(
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          themeMode: themeMode,
          home: matrix.isLoggedIn ? const MainTabScreen() : const LoginScreen(),
        );
      },
    );
  }
}

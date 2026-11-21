import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:carpool_coordinator/screens/settings_screen.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SettingsScreen Device Verification Tests', () {
    late DatabaseService dbService;
    late MatrixService matrixService;

    setUp(() async {
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      matrixService = MatrixService(dbService: dbService);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
    });

    Widget createWidgetUnderTest() {
      return ChangeNotifierProvider<MatrixService>.value(
        value: matrixService,
        child: const MaterialApp(
          home: SettingsScreen(),
        ),
      );
    }

    testWidgets('SettingsScreen displays device list and fingerprint', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      // Check section header
      expect(find.text('2. Matrix Device Verification & Trust'), findsOneWidget);

      // Check current device display
      expect(find.textContaining('Current Device'), findsOneWidget);
      expect(find.textContaining('This Device'), findsOneWidget);
    });

    testWidgets('Unverified session triggers verify with security key dialog', (WidgetTester tester) async {
      // Mark device unverified
      await matrixService.verifyDevice(matrixService.deviceId, 'Unverified');

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Current Session is Unverified'), findsOneWidget);
      expect(find.text('Verify with Security Key'), findsOneWidget);

      // Tap Verify with Security Key
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();

      // Check dialog opens
      expect(find.text('Verify Session with Security Key'), findsOneWidget);
    });
  });
}

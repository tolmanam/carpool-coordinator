import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/settings_screen.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'package:carpool_coordinator/services/matrix_ssss.dart';
import 'package:carpool_coordinator/services/database_service.dart';

class _WrongKeyMatrixService extends MatrixService {
  _WrongKeyMatrixService({required super.dbService});
  @override
  Future<bool> verifyCurrentDeviceWithSecurityKey(String input) async {
    throw Exception('Wrong security key or passphrase');
  }
}

class _NoSsssMatrixService extends MatrixService {
  _NoSsssMatrixService({required super.dbService});
  @override
  Future<bool> verifyCurrentDeviceWithSecurityKey(String input) async {
    throw const MatrixSsssNotConfiguredException('No default key');
  }
}

class _CustomDevicesMatrixService extends MatrixService {
  final List<MatrixDevice> customDevices;
  _CustomDevicesMatrixService({required super.dbService, required this.customDevices});
  @override
  List<MatrixDevice> get devices => customDevices;
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  group('SettingsScreen Device Verification Tests', () {
    late DatabaseService dbService;
    late MatrixService matrixService;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      matrixService = MatrixService(dbService: dbService);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
    });

    tearDown(() async {
      await dbService.db.close();
    });

    Widget createWidgetUnderTest() {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<DatabaseService>.value(value: dbService),
          ChangeNotifierProvider<MatrixService>.value(value: matrixService),
        ],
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
      expect(find.text('Current Device (Offline Mock)'), findsOneWidget);
      expect(find.textContaining('This Device'), findsOneWidget);
      expect(find.textContaining('Fingerprint:'), findsOneWidget);
    });

    testWidgets('Unverified session triggers verify with security key dialog', (WidgetTester tester) async {
      // Mark device unverified
      await matrixService.verifyDevice(matrixService.deviceId, 'Unverified');

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Current Session is Unverified'), findsOneWidget);
      expect(find.text('Verify with Security Key'), findsOneWidget);

      // Tap Verify with Security Key
      await tester.ensureVisible(find.text('Verify with Security Key'));
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();

      // Check dialog opens with Element-style verification
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Security Key'), findsOneWidget);
      expect(find.widgetWithText(ElevatedButton, 'Verify Session'), findsOneWidget);
    });

    testWidgets('verified session hides the banner and shows a green shield', (tester) async {
      await matrixService.verifyDevice(matrixService.deviceId, 'Verified');
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      expect(find.text('Current Session is Unverified'), findsNothing);
      expect(find.byIcon(Icons.verified_user), findsOneWidget);
    });

    testWidgets('wrong security key shows an inline error and keeps the banner', (tester) async {
      matrixService = _WrongKeyMatrixService(dbService: dbService);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice(matrixService.deviceId, 'Unverified');
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Verify with Security Key'));
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'wrong',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Verify Session'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Wrong security key'), findsOneWidget);
      expect(find.text('Current Session is Unverified'), findsOneWidget);
    });

    testWidgets('blocking a device persists the red blocked state', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      await matrixService.blockDevice(matrixService.deviceId, true);
      await tester.pumpAndSettle();
      expect(find.textContaining('Status: Blocked'), findsOneWidget);
      expect(find.byIcon(Icons.block), findsOneWidget);
    });

    testWidgets('no SSSS configured shows friendly inline error and keeps banner', (tester) async {
      matrixService = _NoSsssMatrixService(dbService: dbService);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice(matrixService.deviceId, 'Unverified');
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Verify with Security Key'));
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
        'some-key',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Verify Session'));
      await tester.pumpAndSettle();
      expect(
        find.text('No recovery key is set up for this account. Set one up in Element or Cinny first.'),
        findsOneWidget,
      );
      expect(find.text('Current Session is Unverified'), findsOneWidget);
    });

    testWidgets('signing out a device shows confirmation dialog before deleting', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byIcon(Icons.more_vert).first);
      await tester.tap(find.byIcon(Icons.more_vert).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out This Device'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.widgetWithText(ElevatedButton, 'Confirm'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    });

    testWidgets('device with empty fingerprint displays Not published', (tester) async {
      final customService = _CustomDevicesMatrixService(
        dbService: dbService,
        customDevices: [
          MatrixDevice(
            deviceId: 'EMPTY_DEVICE_123',
            displayName: 'Empty Key Device',
            verificationStatus: 'Unverified',
            fingerprint: '',
            isCurrent: false,
            lastSeenIp: '10.0.0.1',
            lastSeenTs: 1600000000000,
          ),
        ],
      );
      customService.toggleOfflineMode(true);
      await customService.login('alice', 'password123');
      matrixService = customService;

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Fingerprint: Not published'), findsOneWidget);
      expect(find.textContaining('Last seen: 10.0.0.1'), findsOneWidget);
    });

    testWidgets('switching Light/Dark theme persists via MatrixService (US-404)', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(matrixService.themeMode, equals('light'));
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();

      expect(matrixService.themeMode, equals('dark'));
      expect(await dbService.getSetting('theme_mode'), equals('dark'));

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();

      expect(matrixService.themeMode, equals('light'));
      expect(await dbService.getSetting('theme_mode'), equals('light'));
    });

    testWidgets('Logout confirmation purges local SQLite cache and logs out (US-406)', (tester) async {
      await dbService.insertFamily(Family(
        matrixId: '@alice:matrix.org',
        familyName: 'Alice Family',
        latitude: 34.0,
        longitude: -118.0,
        addressText: '1 Main St',
        lastUpdated: 0,
      ));

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      final logoutBtn = find.text('Logout Session');
      await tester.ensureVisible(logoutBtn);
      await tester.tap(logoutBtn);
      await tester.pumpAndSettle();

      expect(find.text('Logout & Clear Local Cache'), findsOneWidget);
      await tester.tap(find.text('Logout & Clear'));
      await tester.pumpAndSettle();

      expect(matrixService.isLoggedIn, isFalse);
      expect(await dbService.getFamily('@alice:matrix.org'), isNull);
    });
  });
}

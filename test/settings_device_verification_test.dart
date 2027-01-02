import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/settings_screen.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/matrix_verification_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  group('SettingsScreen Device Verification Tests', () {
    late DatabaseService dbService;
    late FakeMatrixGateway gateway;
    late MatrixSessionService sessionService;
    late MatrixVerificationService verificationService;
    late CarpoolMatrixService carpoolService;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      gateway = FakeMatrixGateway();
      sessionService = MatrixSessionService(
        gateway: gateway,
        dbService: dbService,
        ssoRedirectHelper: UriSsoRedirectHelper(
          Uri.parse('https://carpool.app/sso/callback'),
        ),
      );
      verificationService = MatrixVerificationService(
        gateway: gateway,
        onCurrentDeviceDeleted: sessionService.logout,
      );
      carpoolService = CarpoolMatrixService(
        gateway: gateway,
        dbService: dbService,
      );

      await sessionService.login(
        'alice',
        'password123',
        homeserverUrl: 'https://matrix.org',
        initialDeviceDisplayName: 'Alice Pixel',
      );
      await verificationService.refreshDevices();
    });

    tearDown(() async {
      carpoolService.dispose();
      verificationService.dispose();
      sessionService.dispose();
      gateway.dispose();
      await dbService.db.close();
    });

    Widget createWidgetUnderTest() {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<DatabaseService>.value(value: dbService),
          ChangeNotifierProvider<MatrixSessionService>.value(
            value: sessionService,
          ),
          ChangeNotifierProvider<MatrixVerificationService>.value(
            value: verificationService,
          ),
          ChangeNotifierProvider<CarpoolMatrixService>.value(
            value: carpoolService,
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SettingsScreen()),
        ),
      );
    }

    testWidgets('SettingsScreen displays device list, fingerprint, and Key Backup status', (WidgetTester tester) async {
      gateway.keyBackupEnabled = true;
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('2. Matrix Device Verification & Trust'), findsOneWidget);
      expect(find.text('Key Backup: Enabled'), findsOneWidget);
      expect(find.text('Alice Pixel'), findsOneWidget);
      expect(find.textContaining('This Device'), findsOneWidget);
      expect(find.textContaining('Fingerprint:'), findsOneWidget);
    });

    testWidgets('Unverified session triggers recovery key dialog and verifies session + backup', (WidgetTester tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Key Backup: Not Enabled'), findsOneWidget);
      expect(find.text('Current Session is Unverified'), findsOneWidget);

      await tester.ensureVisible(find.text('Verify with Security Key'));
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Security Key'),
        'TEST-RECOVERY-KEY',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Verify Session'));
      await tester.pumpAndSettle();

      expect(verificationService.isCurrentDeviceVerified, isTrue);
      expect(verificationService.isKeyBackupEnabled, isTrue);
      expect(find.text('Current Session is Unverified'), findsNothing);
      expect(find.text('Key Backup: Enabled'), findsOneWidget);
      expect(find.byIcon(Icons.verified_user), findsOneWidget);
    });

    testWidgets('wrong recovery key shows inline error and keeps unverified banner', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Verify with Security Key'));
      await tester.tap(find.text('Verify with Security Key'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'wrong-key',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Verify Session'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Invalid recovery key'), findsOneWidget);
      expect(find.text('Current Session is Unverified'), findsOneWidget);
    });

    testWidgets('interactive SAS emoji verification dialog handles outgoing flow and match confirmation', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Verify with Emoji (SAS)'));
      await tester.tap(find.text('Verify with Emoji (SAS)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Emoji Verification (SAS)'), findsOneWidget);
      final active = verificationService.activeVerification!;
      gateway.advanceVerification(
        active.sessionId,
        SasVerificationState.askSas,
        emojis: const [
          SasEmoji(emoji: '🚀', name: 'Rocket'),
          SasEmoji(emoji: '🔔', name: 'Bell'),
        ],
      );
      await tester.pumpAndSettle();

      expect(find.text('Rocket'), findsOneWidget);
      expect(find.text('Bell'), findsOneWidget);
      expect(find.text('They Match'), findsOneWidget);

      await tester.tap(find.text('They Match'));
      await tester.pumpAndSettle();

      expect(find.text('Device verified successfully!'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(verificationService.isCurrentDeviceVerified, isTrue);
      expect(find.text('Current Session is Unverified'), findsNothing);
    });

    testWidgets('incoming SAS verification opens dialog with Accept / Decline controls', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      gateway.emitIncomingVerification(
        const SasVerificationSession(
          sessionId: 'sas_in_1',
          userId: '@alice:matrix.org',
          deviceId: 'OTHER_DEV',
          state: SasVerificationState.askAccept,
          isIncoming: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Emoji Verification (SAS)'), findsOneWidget);
      expect(find.textContaining('OTHER_DEV'), findsOneWidget);
      expect(find.text('Accept'), findsOneWidget);
      expect(find.text('Decline'), findsOneWidget);

      await tester.tap(find.text('Decline'));
      await tester.pumpAndSettle();
      expect(find.text('Emoji Verification (SAS)'), findsNothing);
    });

    testWidgets('blocking a device persists the red blocked state', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      await verificationService.blockDevice(sessionService.deviceId, true);
      await tester.pumpAndSettle();
      expect(find.textContaining('Status: Blocked'), findsOneWidget);
      expect(find.byIcon(Icons.block), findsOneWidget);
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
      gateway.addUserDevice(
        sessionService.userId,
        'EMPTY_DEVICE_123',
        displayName: 'Empty Key Device',
        verified: false,
        fingerprint: '',
      );
      await verificationService.refreshDevices();

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(find.text('Fingerprint: Not published'), findsOneWidget);
    });

    testWidgets('switching Light/Dark theme persists via MatrixSessionService (US-404)', (tester) async {
      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      expect(sessionService.themeMode, equals('light'));
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();

      expect(sessionService.themeMode, equals('dark'));
      expect(await dbService.getSetting('theme_mode'), equals('dark'));

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();

      expect(sessionService.themeMode, equals('light'));
      expect(await dbService.getSetting('theme_mode'), equals('light'));
    });

    testWidgets('Logout confirmation purges local SQLite cache and logs out (US-406)', (tester) async {
      await dbService.insertFamily(
        Family(
          familyRoomId: '!fam:matrix.org',
          familyName: 'Alice Family',
          latitude: 34.0,
          longitude: -118.0,
          addressText: '1 Main St',
          lastUpdated: 0,
        ),
      );

      await tester.pumpWidget(createWidgetUnderTest());
      await tester.pumpAndSettle();

      final logoutBtn = find.text('Logout Session');
      await tester.ensureVisible(logoutBtn);
      await tester.tap(logoutBtn);
      await tester.pumpAndSettle();

      expect(find.text('Logout & Clear Local Cache'), findsOneWidget);
      await tester.tap(find.text('Logout & Clear'));
      await tester.pumpAndSettle();

      expect(sessionService.isLoggedIn, isFalse);
      expect(gateway.logoutCallCount, equals(1));
      expect(await dbService.getFamily('!fam:matrix.org'), isNull);
    });
  });
}

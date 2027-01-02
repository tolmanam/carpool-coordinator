import 'dart:convert';
import 'dart:typed_data';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/circles_screen.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/pii_consent_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

final class _FakePlatformFile extends PlatformFile {
  final String _name;
  final Uint8List _bytes;

  _FakePlatformFile(this._name, this._bytes);

  @override
  String get name => _name;

  @override
  Uri get uri => Uri.parse('memory:///$_name');

  @override
  int? lengthSync() => _bytes.length;

  @override
  Future<int?> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream<Uint8List>.value(_bytes);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFilePickerPlatform extends FilePickerPlatform {
  PlatformFile? nextFile;
  int pickFileCallCount = 0;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickFileCallCount++;
    return nextFile;
  }
}

class _CirclesEnv {
  final DatabaseService db;
  final FakeMatrixGateway gateway;
  final MatrixSessionService session;
  final CarpoolMatrixService carpool;
  final PiiConsentService piiConsent;
  final String familyRoomId;
  final String orgSpaceId;
  final String circleRoomId;

  _CirclesEnv({
    required this.db,
    required this.gateway,
    required this.session,
    required this.carpool,
    required this.piiConsent,
    required this.familyRoomId,
    required this.orgSpaceId,
    required this.circleRoomId,
  });

  Widget wrap() {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<DatabaseService>.value(value: db),
        ChangeNotifierProvider<MatrixSessionService>.value(value: session),
        ChangeNotifierProvider<CarpoolMatrixService>.value(value: carpool),
        ChangeNotifierProvider<PiiConsentService>.value(value: piiConsent),
      ],
      child: const MaterialApp(home: Scaffold(body: CirclesScreen())),
    );
  }
}

Future<_CirclesEnv> _seedEnv({http.Client? httpClient}) async {
  final db = DatabaseService();
  await db.initDatabase(inMemoryPath: inMemoryDatabasePath);
  final gateway = FakeMatrixGateway();
  final session = MatrixSessionService(
    gateway: gateway,
    dbService: db,
    ssoRedirectHelper: UriSsoRedirectHelper(
      Uri.parse('https://carpool.app/sso/callback'),
    ),
  );
  await session.login(
    '@alice:matrix.org',
    'pw',
    homeserverUrl: 'https://matrix.org',
  );
  gateway.setUserDeviceVerified('@alice:matrix.org', session.deviceId, true);

  final carpool = CarpoolMatrixService(
    gateway: gateway,
    dbService: db,
    httpClient: httpClient,
  );
  final piiConsent = PiiConsentService(gateway: gateway, dbService: db);

  final family = await carpool.createOrGetFamilySpace('Alice Family');
  await carpool.saveFamilyProfile(
    Family(
      familyRoomId: family.familyRoomId,
      familyName: 'Alice Family',
      latitude: 34.02,
      longitude: -118.48,
      addressText: '123 Maple St',
      lastUpdated: 100,
    ),
    [
      FamilyMember(
        memberId: 'child_1',
        familyRoomId: family.familyRoomId,
        name: 'Emma',
        role: 'child',
        isAdult: false,
      ),
    ],
  );

  final org = await carpool.createOrganization(
    'Westside Soccer',
    'https://blocked-cors.example/u10.ics',
  );
  final circle = await carpool.createCircleForOrg(
    org.orgId,
    'Northside Carpool',
    'Clover Park',
  );

  addTearDown(() async {
    piiConsent.dispose();
    carpool.dispose();
    session.dispose();
    gateway.dispose();
    await db.db.close();
  });

  return _CirclesEnv(
    db: db,
    gateway: gateway,
    session: session,
    carpool: carpool,
    piiConsent: piiConsent,
    familyRoomId: family.familyRoomId,
    orgSpaceId: org.orgId,
    circleRoomId: circle.matrixRoomId,
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() {
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  group('CirclesScreen Widget Tests', () {
    testWidgets('displays Org Space knock request queue and supports approve/reject', (tester) async {
      final env = await _seedEnv();
      env.gateway.seedPendingKnock(
        env.orgSpaceId,
        '@bob:matrix.org',
        displayName: 'Bob Parent',
        reason: 'Soccer family',
      );
      env.gateway.seedPendingKnock(
        env.orgSpaceId,
        '@mallory:matrix.org',
        displayName: 'Unknown User',
        reason: 'Random',
      );

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      expect(find.text('Pending Join Requests (2)'), findsOneWidget);
      expect(find.text('Bob Parent'), findsOneWidget);
      expect(find.text('Unknown User'), findsOneWidget);
      expect(find.text('Enforce Location Address Privacy'), findsNothing);

      // Approve Bob
      await tester.ensureVisible(find.text('Approve').first);
      await tester.tap(find.text('Approve').first);
      await tester.pumpAndSettle();

      expect(
        await env.gateway.getInvitedMembers(env.orgSpaceId),
        contains('@bob:matrix.org'),
      );
      expect(find.text('Pending Join Requests (1)'), findsOneWidget);

      // Reject Mallory
      await tester.ensureVisible(find.text('Reject').first);
      await tester.tap(find.text('Reject').first);
      await tester.pumpAndSettle();

      expect(find.text('Pending Join Requests (0)'), findsOneWidget);
      expect(find.text('No pending knock requests.'), findsOneWidget);
    });

    testWidgets('CORS fallback prompt offers .ics upload and imports selected file', (tester) async {
      final previousPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeFilePickerPlatform();
      FilePickerPlatform.instance = fakePicker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      const sampleIcs = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:cors_ev_1
SUMMARY:Saturday Match
DTSTART:20261121T160000Z
DTEND:20261121T170000Z
END:VEVENT
END:VCALENDAR
''';
      fakePicker.nextFile = _FakePlatformFile(
        'u10.ics',
        Uint8List.fromList(utf8.encode(sampleIcs)),
      );

      final env = await _seedEnv(
        httpClient: MockClient((_) async {
          throw http.ClientException('CORS blocked');
        }),
      );

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Sync iCal URL'));
      await tester.tap(find.text('Sync iCal URL'));
      await tester.pumpAndSettle();

      expect(find.text('Direct Calendar Fetch Blocked'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Upload .ics File'),
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Upload .ics File'),
        ),
      );
      await tester.pumpAndSettle();

      expect(fakePicker.pickFileCallCount, equals(1));
      final imported = await env.db.getIcalEvents(env.orgSpaceId);
      expect(imported.length, equals(1));
      expect(imported.first.title, equals('Saturday Match'));
    });

    testWidgets('filters out hidden pii_grant and route_gps_room rooms from Circles dropdown', (tester) async {
      final env = await _seedEnv();

      final grantRoomId = await env.gateway.createRoom(
        name: 'Carpool PII Grant',
        roomType: carpoolPiiGrantRoomType,
        joinRule: 'invite',
        enableEncryption: true,
      );
      final routeRoomId = await env.gateway.createRoom(
        name: 'Carpool Route GPS',
        roomType: carpoolRouteGpsRoomType,
        joinRule: 'invite',
        enableEncryption: true,
      );
      await env.db.insertCarpoolCircle(
        CarpoolCircle(
          circleId: grantRoomId,
          orgId: env.orgSpaceId,
          name: 'Secret Grant Room',
          matrixRoomId: grantRoomId,
        ),
      );
      await env.db.insertCarpoolCircle(
        CarpoolCircle(
          circleId: routeRoomId,
          orgId: env.orgSpaceId,
          name: 'Secret Route GPS Room',
          matrixRoomId: routeRoomId,
        ),
      );

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      expect(find.text('Northside Carpool'), findsOneWidget);
      expect(find.text('Secret Grant Room'), findsNothing);
      expect(find.text('Secret Route GPS Room'), findsNothing);
    });

    testWidgets('Per-Child PII Consent sheet shows disclosure, grants field, displays status badge, and revokes', (tester) async {
      final env = await _seedEnv();
      await env.carpool.registerPotentialDriver(
        env.circleRoomId,
        '@driver:matrix.org',
      );

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Manage PII Consent'));
      await tester.tap(find.text('Manage PII Consent'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Per-Child PII Consent'), findsOneWidget);
      expect(find.textContaining('E2EE Disclosure:'), findsOneWidget);
      expect(find.text('@driver:matrix.org'), findsOneWidget);
      expect(find.text('No grant'), findsOneWidget);

      await tester.tap(find.text('Address & Coordinates (address_coords)'));
      await tester.pumpAndSettle();

      expect(find.text('awaitingDriverJoin'), findsOneWidget);
      expect(find.text('Revoke All'), findsOneWidget);

      await tester.tap(find.text('Revoke All'));
      await tester.pumpAndSettle();

      expect(find.text('No grant'), findsOneWidget);
    });
  });
}

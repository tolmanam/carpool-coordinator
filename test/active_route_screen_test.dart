import 'dart:convert';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/active_route_screen.dart';
import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/active_route_room_service.dart';
import 'package:carpool_coordinator/services/background_streaming_service.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

/// Avoids real network tile requests in widget tests.
class _TransparentTileProvider extends TileProvider {
  static final _pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
    '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      MemoryImage(_pixel);
}

class _RouteEnv {
  final DatabaseService db;
  final FakeMatrixGateway gateway;
  final MatrixSessionService session;
  final CarpoolMatrixService carpool;
  final ActiveDriveOutbox outbox;
  final ActiveRouteRoomService routeService;
  final BackgroundStreamingService streaming;
  final String circleRoomId;

  _RouteEnv({
    required this.db,
    required this.gateway,
    required this.session,
    required this.carpool,
    required this.outbox,
    required this.routeService,
    required this.streaming,
    required this.circleRoomId,
  });

  Widget wrap() {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<DatabaseService>.value(value: db),
        ChangeNotifierProvider<MatrixSessionService>.value(value: session),
        ChangeNotifierProvider<CarpoolMatrixService>.value(value: carpool),
        ChangeNotifierProvider<ActiveDriveOutbox>.value(value: outbox),
        ChangeNotifierProvider<ActiveRouteRoomService>.value(
          value: routeService,
        ),
        ChangeNotifierProvider<BackgroundStreamingService>.value(
          value: streaming,
        ),
      ],
      child: MaterialApp(
        home: ActiveRouteScreen(
          scheduleId: 'sched_test',
          circleRoomId: circleRoomId,
          eventTimestamp: 1700000000000,
          tileProvider: _TransparentTileProvider(),
        ),
      ),
    );
  }
}

Future<_RouteEnv> _buildEnv({
  bool includeRiders = true,
  bool includeConsentForRider1 = true,
  bool driverCoordsZero = false,
  bool riderPinRequired = false,
  String riderPin = '',
}) async {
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
    '@driver:matrix.org',
    'pw',
    homeserverUrl: 'https://matrix.org',
  );
  gateway.setUserDeviceVerified('@driver:matrix.org', session.deviceId, true);

  final circleRoomId = await gateway.createRoom(
    name: 'Test Circle',
    roomType: carpoolCircleRoomType,
    joinRule: 'restricted',
    enableEncryption: true,
  );

  final carpool = CarpoolMatrixService(gateway: gateway, dbService: db);
  final outbox = ActiveDriveOutbox(gateway: gateway, dbService: db);
  final routeService = ActiveRouteRoomService(
    gateway: gateway,
    dbService: db,
    outbox: outbox,
  );
  final streaming = BackgroundStreamingService(
    activeRouteRoomService: routeService,
  );

  final schedule = Schedule(
    scheduleId: 'sched_test',
    title: 'Test Soccer',
    icalFeedUrl: '',
    latitude: 34.0415,
    longitude: -118.4520,
    addressText: 'Clover Park Field 2',
  );
  await db.insertSchedule(schedule);

  await db.insertFamily(
    Family(
      familyRoomId: '!driver_fam:matrix.org',
      familyName: 'Driver Family',
      latitude: driverCoordsZero ? 0.0 : 34.0522,
      longitude: driverCoordsZero ? 0.0 : -118.2437,
      addressText: '123 Driver St',
      lastUpdated: 0,
    ),
  );
  await db.insertFamilyMember(
    FamilyMember(
      memberId: 'driver_mem',
      familyRoomId: '!driver_fam:matrix.org',
      name: 'Test Driver',
      role: 'parent',
      isAdult: true,
      canDrive: true,
    ),
  );
  await db.insertSignup(
    Signup(
      id: 'signup_driver',
      scheduleId: 'sched_test',
      circleRoomId: circleRoomId,
      eventTimestamp: 1700000000000,
      memberId: 'driver_mem',
      role: 'driver',
      status: 'scheduled',
    ),
  );

  if (includeRiders) {
    await db.insertFamily(
      Family(
        familyRoomId: '!rider1_fam:matrix.org',
        familyName: 'Rider1 Family',
        latitude: 34.0600,
        longitude: -118.2500,
        addressText: '456 Rider Ave',
        lastUpdated: 0,
      ),
    );
    await db.insertFamilyMember(
      FamilyMember(
        memberId: 'rider1_mem',
        familyRoomId: '!rider1_fam:matrix.org',
        name: 'Alice Rider',
        role: 'child',
        isAdult: false,
      ),
    );
    await db.insertSignup(
      Signup(
        id: 'signup_rider1',
        scheduleId: 'sched_test',
        circleRoomId: circleRoomId,
        eventTimestamp: 1700000000000,
        memberId: 'rider1_mem',
        role: 'rider',
        status: 'scheduled',
        handoffPinRequired: riderPinRequired,
        handoffPin: riderPin,
      ),
    );

    if (includeConsentForRider1) {
      await db.upsertConsentedPii(
        ConsentedPiiRecord(
          familyRoomId: '!rider1_fam:matrix.org',
          circleRoomId: circleRoomId,
          memberId: 'rider1_mem',
          driverUserId: '@driver:matrix.org',
          grantedFields: const {PiiField.addressCoords},
          addressText: '456 Rider Ave',
          latitude: 34.0600,
          longitude: -118.2500,
          updatedAt: 100,
        ),
      );
    }
  }

  addTearDown(() async {
    streaming.dispose();
    routeService.dispose();
    outbox.dispose();
    carpool.dispose();
    session.dispose();
    gateway.dispose();
    await db.db.close();
  });

  return _RouteEnv(
    db: db,
    gateway: gateway,
    session: session,
    carpool: carpool,
    outbox: outbox,
    routeService: routeService,
    streaming: streaming,
    circleRoomId: circleRoomId,
  );
}

Future<void> _pumpScreen(WidgetTester tester) async {
  await tester.pump();
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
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

  group('ActiveRouteScreen — data resolution & consent isolation', () {
    testWidgets('shows empty state when no riders found', (tester) async {
      final env = await _buildEnv(includeRiders: false);
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      expect(find.text('No riders for this carpool'), findsOneWidget);
    });

    testWidgets('shows missing coords banner when driver family unset', (tester) async {
      final env = await _buildEnv(driverCoordsZero: true);
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      expect(find.textContaining('home address is not set'), findsOneWidget);
    });

    testWidgets('does not borrow another family row when driver family is unresolved', (tester) async {
      final env = await _buildEnv(includeRiders: true);
      await env.db.deleteFamilyMember('driver_mem');

      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      expect(find.textContaining('home address is not set'), findsOneWidget);
    });

    testWidgets('Start Drive invites external rider ownerUserId when memberId is non-MXID', (tester) async {
      final env = await _buildEnv(includeRiders: false);
      env.gateway.addUserDevice(
        '@otherparent:matrix.org',
        'OP_DEV',
        verified: true,
      );
      await env.db.insertSignup(
        Signup(
          id: 'signup_ext_rider',
          scheduleId: 'sched_test',
          circleRoomId: env.circleRoomId,
          eventTimestamp: 1700000000000,
          memberId: 'member_456',
          ownerUserId: '@otherparent:matrix.org',
          role: 'rider',
          status: 'claimed',
          claimedByDriverId: 'driver_mem',
        ),
      );
      await env.db.upsertConsentedPii(
        ConsentedPiiRecord(
          familyRoomId: '!ext_fam:matrix.org',
          circleRoomId: env.circleRoomId,
          memberId: 'member_456',
          driverUserId: '@driver:matrix.org',
          grantedFields: const {PiiField.addressCoords},
          addressText: '999 Oak Ave',
          latitude: 34.0600,
          longitude: -118.2500,
          updatedAt: 100,
        ),
      );

      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.ensureVisible(find.text('Start Drive'));
      await tester.tap(find.text('Start Drive'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final routeRoomId = env.streaming.activeRouteRoomId;
      expect(routeRoomId, isNotNull);
      expect(
        await env.gateway.getInvitedMembers(routeRoomId!),
        contains('@otherparent:matrix.org'),
      );

      await env.streaming.stopBackgroundLocationStreaming();
    });

    testWidgets('Start Drive excludes unclaimed requested riders and riders lacking addressCoords consent', (tester) async {
      final env = await _buildEnv(includeRiders: false);
      env.gateway.addUserDevice('@confirmed:matrix.org', 'DEV1', verified: true);
      env.gateway.addUserDevice('@requested:matrix.org', 'DEV2', verified: true);
      env.gateway.addUserDevice('@noconsent:matrix.org', 'DEV3', verified: true);

      // Confirmed + addressCoords consented rider -> MUST be invited.
      await env.db.insertSignup(Signup(
        id: 's_confirmed',
        scheduleId: 'sched_test',
        circleRoomId: env.circleRoomId,
        eventTimestamp: 1700000000000,
        memberId: 'kid_confirmed',
        ownerUserId: '@confirmed:matrix.org',
        role: 'rider',
        status: 'claimed',
        claimedByDriverId: 'driver_mem',
      ));
      await env.db.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: '!fam_confirmed:matrix.org',
        circleRoomId: env.circleRoomId,
        memberId: 'kid_confirmed',
        driverUserId: '@driver:matrix.org',
        grantedFields: const {PiiField.addressCoords},
        addressText: '1 Confirmed Way',
        latitude: 34.0600,
        longitude: -118.2500,
        updatedAt: 100,
      ));

      // Unclaimed 'requested' rider WITH addressCoords consent -> MUST NOT be invited.
      await env.db.insertSignup(Signup(
        id: 's_requested',
        scheduleId: 'sched_test',
        circleRoomId: env.circleRoomId,
        eventTimestamp: 1700000000000,
        memberId: 'kid_requested',
        ownerUserId: '@requested:matrix.org',
        role: 'rider',
        status: 'requested',
        claimedByDriverId: '',
      ));
      await env.db.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: '!fam_requested:matrix.org',
        circleRoomId: env.circleRoomId,
        memberId: 'kid_requested',
        driverUserId: '@driver:matrix.org',
        grantedFields: const {PiiField.addressCoords},
        addressText: '2 Requested Way',
        latitude: 34.0610,
        longitude: -118.2510,
        updatedAt: 100,
      ));

      // Claimed rider lacking addressCoords (only medicalNotes) -> MUST NOT be invited.
      await env.db.insertSignup(Signup(
        id: 's_noconsent',
        scheduleId: 'sched_test',
        circleRoomId: env.circleRoomId,
        eventTimestamp: 1700000000000,
        memberId: 'kid_noconsent',
        ownerUserId: '@noconsent:matrix.org',
        role: 'rider',
        status: 'claimed',
        claimedByDriverId: 'driver_mem',
      ));
      await env.db.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: '!fam_noconsent:matrix.org',
        circleRoomId: env.circleRoomId,
        memberId: 'kid_noconsent',
        driverUserId: '@driver:matrix.org',
        grantedFields: const {PiiField.medicalNotes},
        medicalNotes: 'Asthma',
        updatedAt: 100,
      ));

      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.ensureVisible(find.text('Start Drive'));
      await tester.tap(find.text('Start Drive'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final routeRoomId = env.streaming.activeRouteRoomId;
      expect(routeRoomId, isNotNull);
      final invited = await env.gateway.getInvitedMembers(routeRoomId!);
      expect(invited, equals(['@confirmed:matrix.org']));

      await env.streaming.stopBackgroundLocationStreaming();
    });

    testWidgets('Start Drive cleans up route room when streaming fails to start', (tester) async {
      final env = await _buildEnv(includeRiders: true);
      env.gateway.failNextSend = true;
      env.gateway.nextSendError = StateError(
        'Cannot send org.carpool.location: room is not encrypted.',
      );

      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.ensureVisible(find.text('Start Drive'));
      await tester.tap(find.text('Start Drive'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(env.streaming.isBackgroundStreamingActive, isFalse);
      expect(env.routeService.activeRouteRoomIds, isEmpty);
      final joinedRooms =
          await env.gateway.listRooms(memberships: const ['join']);
      expect(
        joinedRooms.where((r) => r.roomType == carpoolRouteGpsRoomType),
        isEmpty,
      );
    });

    testWidgets('shows pending parental consent when external rider lacks consented_pii_cache entry', (tester) async {
      final env = await _buildEnv(includeConsentForRider1: false);
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      expect(find.text('Address pending parental consent'), findsOneWidget);
      expect(find.text('456 Rider Ave'), findsNothing);
    });

    testWidgets('renders waypoints for 2 consented rider signups', (tester) async {
      final env = await _buildEnv();

      await env.db.insertFamily(
        Family(
          familyRoomId: '!rider2_fam:matrix.org',
          familyName: 'Rider2 Family',
          latitude: 34.0700,
          longitude: -118.2600,
          addressText: '789 Rider Blvd',
          lastUpdated: 0,
        ),
      );
      await env.db.insertFamilyMember(
        FamilyMember(
          memberId: 'rider2_mem',
          familyRoomId: '!rider2_fam:matrix.org',
          name: 'Bob Rider',
          role: 'child',
          isAdult: false,
        ),
      );
      await env.db.insertSignup(
        Signup(
          id: 'signup_rider2',
          scheduleId: 'sched_test',
          circleRoomId: env.circleRoomId,
          eventTimestamp: 1700000000000,
          memberId: 'rider2_mem',
          role: 'rider',
          status: 'scheduled',
        ),
      );
      await env.db.upsertConsentedPii(
        ConsentedPiiRecord(
          familyRoomId: '!rider2_fam:matrix.org',
          circleRoomId: env.circleRoomId,
          memberId: 'rider2_mem',
          driverUserId: '@driver:matrix.org',
          grantedFields: const {PiiField.addressCoords},
          addressText: '789 Rider Blvd',
          latitude: 34.0700,
          longitude: -118.2600,
          updatedAt: 100,
        ),
      );

      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      expect(find.textContaining('Alice Rider'), findsWidgets);
      expect(find.textContaining('Bob Rider'), findsWidgets);
      expect(find.textContaining('Destination'), findsWidgets);
    });
  });

  group('ActiveRouteScreen — PIN verification & check-in dispatch', () {
    testWidgets('wrong PIN shows error snackbar and does not record check-in', (tester) async {
      final env = await _buildEnv(riderPinRequired: true, riderPin: '5678');
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.tap(find.text('Child Boarded').first);
      await _pumpScreen(tester);

      await tester.enterText(find.byType(TextField).last, '0000');
      await tester.tap(find.text('Verify PIN'));
      await _pumpScreen(tester);

      expect(find.textContaining('Invalid PIN'), findsOneWidget);
      expect(
        await env.db.getAttendanceRecords('sched_test', 1700000000000),
        isEmpty,
      );
    });

    testWidgets('correct PIN records check-in and updates button', (tester) async {
      final env = await _buildEnv(riderPinRequired: true, riderPin: '5678');
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.tap(find.text('Child Boarded').first);
      await _pumpScreen(tester);

      await tester.enterText(find.byType(TextField).last, '5678');
      await tester.tap(find.text('Verify PIN'));
      await _pumpScreen(tester);

      final records =
          await env.db.getAttendanceRecords('sched_test', 1700000000000);
      expect(records, isNotEmpty);
      expect(records.first.checkInType, 'pickup_pin_verified');
      expect(find.text('Pickup Recorded'), findsOneWidget);
    });

    testWidgets('no PIN required records check-in without showing dialog', (tester) async {
      final env = await _buildEnv(riderPinRequired: false);
      await tester.pumpWidget(env.wrap());
      await _pumpScreen(tester);

      await tester.tap(find.text('Child Boarded').first);
      await _pumpScreen(tester);

      expect(find.text('Verify PIN'), findsNothing);
      final records =
          await env.db.getAttendanceRecords('sched_test', 1700000000000);
      expect(records, isNotEmpty);
      expect(find.text('Pickup Recorded'), findsOneWidget);
    });
  });
}

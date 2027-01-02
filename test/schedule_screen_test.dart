import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/schedule_screen.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/pii_consent_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

class _TestEnv {
  final DatabaseService db;
  final FakeMatrixGateway gateway;
  final MatrixSessionService session;
  final CarpoolMatrixService carpool;
  final PiiConsentService piiConsent;
  final String familyRoomId;
  final String orgSpaceId;
  final String circleRoomId;
  final int eventTs;

  _TestEnv({
    required this.db,
    required this.gateway,
    required this.session,
    required this.carpool,
    required this.piiConsent,
    required this.familyRoomId,
    required this.orgSpaceId,
    required this.circleRoomId,
    required this.eventTs,
  });

  Widget wrap() {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<DatabaseService>.value(value: db),
        ChangeNotifierProvider<MatrixSessionService>.value(value: session),
        ChangeNotifierProvider<CarpoolMatrixService>.value(value: carpool),
        ChangeNotifierProvider<PiiConsentService>.value(value: piiConsent),
      ],
      child: const MaterialApp(home: Scaffold(body: ScheduleScreen())),
    );
  }
}

Future<_TestEnv> _seedEnv({
  bool withFullDriver = false,
  bool withUrgentAlert = false,
  bool withExternalDriver = false,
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
    '@parent:matrix.org',
    'pw',
    homeserverUrl: 'https://matrix.org',
  );
  gateway.setUserDeviceVerified('@parent:matrix.org', session.deviceId, true);

  final carpool = CarpoolMatrixService(gateway: gateway, dbService: db);
  final piiConsent = PiiConsentService(gateway: gateway, dbService: db);

  final family = await carpool.createOrGetFamilySpace('Parent Family');
  final updatedFamily = Family(
    familyRoomId: family.familyRoomId,
    familyName: 'Parent Family',
    latitude: 34.0200,
    longitude: -118.4800,
    addressText: '100 Home St',
    lastUpdated: 100,
  );
  final parentMember = FamilyMember(
    memberId: 'parent_1',
    familyRoomId: family.familyRoomId,
    name: 'Pat Parent',
    role: 'parent',
    isAdult: true,
    canDrive: true,
  );
  final childMember = FamilyMember(
    memberId: 'child_1',
    familyRoomId: family.familyRoomId,
    name: 'Sam Child',
    role: 'child',
    isAdult: false,
  );
  await carpool.saveFamilyProfile(updatedFamily, [parentMember, childMember]);

  final org = await carpool.createOrganization('U10 Soccer', '');
  final circle = await carpool.createCircleForOrg(
    org.orgId,
    'Northside Carpool',
    'Clover Park',
  );

  await db.insertSchedule(
    Schedule(
      scheduleId: org.orgId,
      title: 'U10 Soccer',
      icalFeedUrl: '',
      latitude: 34.0415,
      longitude: -118.4520,
      addressText: 'Clover Park',
    ),
  );

  final eventTs = DateTime.utc(2026, 11, 20, 17, 0).millisecondsSinceEpoch;
  await db.insertIcalEvents([
    LocalIcalEvent(
      id: 'ev_1',
      scheduleId: org.orgId,
      title: 'Friday Soccer Practice',
      startTime: eventTs,
      endTime: eventTs + 3600000,
    ),
  ]);

  if (withFullDriver) {
    await db.insertSignup(
      Signup(
        id: 'drv_full',
        scheduleId: org.orgId,
        circleRoomId: circle.matrixRoomId,
        eventTimestamp: eventTs,
        memberId: '@other_driver:matrix.org',
        role: 'driver',
        status: 'scheduled',
        seatCapacity: 1,
      ),
    );
    await db.insertSignup(
      Signup(
        id: 'rider_existing',
        scheduleId: org.orgId,
        circleRoomId: circle.matrixRoomId,
        eventTimestamp: eventTs,
        memberId: 'other_child',
        role: 'rider',
        status: 'claimed',
        claimedByDriverId: '@other_driver:matrix.org',
      ),
    );
  }

  if (withExternalDriver) {
    await carpool.registerPotentialDriver(
      circle.matrixRoomId,
      '@driver:matrix.org',
    );
    gateway.addUserDevice('@driver:matrix.org', 'DRV_DEV', verified: true);
    await db.insertSignup(
      Signup(
        id: 'drv_ext',
        scheduleId: org.orgId,
        circleRoomId: circle.matrixRoomId,
        eventTimestamp: eventTs,
        memberId: 'member_123',
        ownerUserId: '@driver:matrix.org',
        role: 'driver',
        status: 'scheduled',
        seatCapacity: 4,
      ),
    );
  }

  if (withUrgentAlert) {
    await db.insertAnnouncement(
      Announcement(
        id: 'ann_urgent',
        scheduleId: org.orgId,
        circleRoomId: circle.matrixRoomId,
        title: 'Weather Cancellation',
        message: 'Practice cancelled due to lightning.',
        isUrgent: true,
        timestamp: eventTs,
      ),
    );
  }

  addTearDown(() async {
    piiConsent.dispose();
    carpool.dispose();
    session.dispose();
    gateway.dispose();
    await db.db.close();
  });

  return _TestEnv(
    db: db,
    gateway: gateway,
    session: session,
    carpool: carpool,
    piiConsent: piiConsent,
    familyRoomId: family.familyRoomId,
    orgSpaceId: org.orgId,
    circleRoomId: circle.matrixRoomId,
    eventTs: eventTs,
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

  group('ScheduleScreen Widget Tests', () {
    testWidgets('blocks rider signup when vehicle seat capacity is full (US-206)', (tester) async {
      final env = await _seedEnv(withFullDriver: true);

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Vehicle is full (1/1 seats taken)'),
        findsOneWidget,
      );
    });

    testWidgets('consent gate blocks rider join until addressCoords is granted', (tester) async {
      final env = await _seedEnv(withExternalDriver: true);

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      // Attempt joining external driver's route without consent
      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();

      expect(
        find.text("Parental consent required before joining this driver's route"),
        findsOneWidget,
      );
      expect(find.text('Manage Consent'), findsOneWidget);

      // Shortcut opens the Per-Child PII Consent sheet targeting the real MXID
      await tester.tap(find.text('Manage Consent'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Per-Child PII Consent'), findsOneWidget);
      expect(find.textContaining('E2EE Disclosure:'), findsOneWidget);
      expect(find.text('@driver:matrix.org'), findsOneWidget);
      expect(find.text('member_123'), findsNothing);
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      // Grant addressCoords and let driver join the grant room
      final status = await env.piiConsent.grantOrUpdateChildConsent(
        familyRoomId: env.familyRoomId,
        circleRoomId: env.circleRoomId,
        memberId: 'child_1',
        driverUserId: '@driver:matrix.org',
        fields: const {PiiField.addressCoords},
      );
      await env.gateway.joinRoomAs('@driver:matrix.org', status.grantRoomId);
      await env.piiConsent.grantOrUpdateChildConsent(
        familyRoomId: env.familyRoomId,
        circleRoomId: env.circleRoomId,
        memberId: 'child_1',
        driverUserId: '@driver:matrix.org',
        fields: const {PiiField.addressCoords},
      );

      // Retry joining: consent gate passes and Ride Details dialog opens
      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();
      expect(find.text('Ride Details & Logistics'), findsOneWidget);
    });

    testWidgets('requires custom numeric handoff PIN instead of hardcoded 1234 (US-212)', (tester) async {
      final env = await _seedEnv();

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Request PIN Verification for Handoff'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a 4–6 digit numeric PIN'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Handoff PIN (4–6 digits)'),
        '7391',
      );
      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();

      final signups = await env.db.getSignupsByEvent(env.orgSpaceId, env.eventTs);
      expect(signups.length, equals(1));
      expect(signups.first.circleRoomId, equals(env.circleRoomId));
      expect(signups.first.handoffPinRequired, isTrue);
      expect(signups.first.handoffPin, equals('7391'));
    });

    testWidgets('volunteering as driver dispatches via CarpoolMatrixService.sendSignup (US-201)', (tester) async {
      final env = await _seedEnv();

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Drive'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      final signups = await env.db.getSignupsByEvent(env.orgSpaceId, env.eventTs);
      expect(signups.length, equals(1));
      expect(signups.first.role, equals('driver'));
      expect(signups.first.memberId, equals('parent_1'));
      expect(signups.first.circleRoomId, equals(env.circleRoomId));
      expect(signups.first.seatCapacity, equals(4));
    });

    testWidgets('renders urgent announcement banner (US-311)', (tester) async {
      final env = await _seedEnv(withUrgentAlert: true);

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      expect(find.text('Weather Cancellation'), findsOneWidget);
      expect(find.text('Practice cancelled due to lightning.'), findsOneWidget);
    });

    testWidgets('filter window pane toggles activities and participants including committed drivers (US-107, US-113, C-3)', (tester) async {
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
      await session.login('@parent:matrix.org', 'pw', homeserverUrl: 'https://matrix.org');
      final carpool = CarpoolMatrixService(gateway: gateway, dbService: db);
      final piiConsent = PiiConsentService(gateway: gateway, dbService: db);
      addTearDown(() async {
        piiConsent.dispose();
        carpool.dispose();
        session.dispose();
        gateway.dispose();
        await db.db.close();
      });

      final eventTs = DateTime.utc(2026, 11, 20, 17, 0).millisecondsSinceEpoch;
      await db.insertFamily(
        Family(
          familyRoomId: '!fam:matrix.org',
          familyName: 'Smith Family',
          latitude: 34.02,
          longitude: -118.48,
          addressText: '100 Home St',
          lastUpdated: 0,
        ),
      );
      await db.insertFamilyMember(
        FamilyMember(
          memberId: 'child_maya',
          familyRoomId: '!fam:matrix.org',
          name: 'Maya',
          role: 'child',
          isAdult: false,
        ),
      );
      await db.insertFamilyMember(
        FamilyMember(
          memberId: 'child_leo',
          familyRoomId: '!fam:matrix.org',
          name: 'Leo',
          role: 'child',
          isAdult: false,
        ),
      );
      await db.insertFamilyMember(
        FamilyMember(
          memberId: 'driver_pat',
          familyRoomId: '!fam:matrix.org',
          name: 'Pat',
          role: 'parent',
          isAdult: true,
          canDrive: true,
        ),
      );

      await db.insertSchedule(
        Schedule(
          scheduleId: 'sched_soccer',
          title: 'Soccer',
          icalFeedUrl: '',
          latitude: 34.04,
          longitude: -118.45,
          addressText: 'Field 1',
        ),
      );
      await db.insertSchedule(
        Schedule(
          scheduleId: 'sched_piano',
          title: 'Piano',
          icalFeedUrl: '',
          latitude: 34.05,
          longitude: -118.46,
          addressText: 'Studio A',
        ),
      );

      await db.insertIcalEvents([
        LocalIcalEvent(
          id: 'ev_soccer',
          scheduleId: 'sched_soccer',
          title: 'Soccer Practice',
          startTime: eventTs,
          endTime: eventTs + 3600000,
        ),
        LocalIcalEvent(
          id: 'ev_piano',
          scheduleId: 'sched_piano',
          title: 'Piano Lesson',
          startTime: eventTs + 1800000,
          endTime: eventTs + 5400000,
        ),
      ]);

      await db.insertOrgParticipant(
        OrganizationParticipant(
          id: 'op1',
          orgId: 'sched_soccer',
          memberId: 'child_maya',
        ),
      );
      await db.insertOrgParticipant(
        OrganizationParticipant(
          id: 'op2',
          orgId: 'sched_piano',
          memberId: 'child_leo',
        ),
      );
      await db.insertSignup(
        Signup(
          id: 'drv_pat_soccer',
          scheduleId: 'sched_soccer',
          eventTimestamp: eventTs,
          memberId: 'driver_pat',
          role: 'driver',
          status: 'scheduled',
          seatCapacity: 4,
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<DatabaseService>.value(value: db),
            ChangeNotifierProvider<MatrixSessionService>.value(value: session),
            ChangeNotifierProvider<CarpoolMatrixService>.value(value: carpool),
            ChangeNotifierProvider<PiiConsentService>.value(value: piiConsent),
          ],
          child: const MaterialApp(home: Scaffold(body: ScheduleScreen())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Soccer Practice'), findsOneWidget);
      expect(find.text('Piano Lesson'), findsOneWidget);
      expect(find.text('Schedule Conflict Detected!'), findsOneWidget);

      await tester.tap(find.text('Filters'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('filter_member_child_leo')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsOneWidget);
      expect(find.text('Piano Lesson'), findsNothing);
      expect(find.text('Schedule Conflict Detected!'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('filter_member_child_maya')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('filter_schedule_sched_soccer')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsNothing);
      expect(find.text('No events match the selected filters.'), findsOneWidget);
    });

    testWidgets('shows child picker when multiple children exist for per-participant Ride signup (US-105)', (tester) async {
      final env = await _seedEnv();
      await env.db.insertFamilyMember(
        FamilyMember(
          memberId: 'child_leo',
          familyRoomId: env.familyRoomId,
          name: 'Leo',
          role: 'child',
          isAdult: false,
        ),
      );

      await tester.pumpWidget(env.wrap());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();
      expect(find.text('Select Child for Ride'), findsOneWidget);

      await tester.tap(find.text('Leo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();

      final signups = await env.db.getSignupsByEvent(env.orgSpaceId, env.eventTs);
      expect(signups.length, equals(1));
      expect(signups.first.memberId, equals('child_leo'));
    });
  });
}

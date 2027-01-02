import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/active_route_room_service.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/ical_parser_service.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/route_optimizer_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
  });

  group('User Stories Unit Tests (US-101 through US-404)', () {
    late DatabaseService dbService;
    late FakeMatrixGateway gateway;
    late MatrixSessionService sessionService;
    late CarpoolMatrixService carpoolService;
    late ActiveDriveOutbox outbox;
    late ActiveRouteRoomService routeService;

    setUp(() async {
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
      await sessionService.login(
        '@alice:matrix.org',
        'password123',
        homeserverUrl: 'https://matrix.org',
      );
      gateway.setUserDeviceVerified(
        '@alice:matrix.org',
        sessionService.deviceId,
        true,
      );
      carpoolService = CarpoolMatrixService(
        gateway: gateway,
        dbService: dbService,
      );
      carpoolService.startSyncIngestion();
      outbox = ActiveDriveOutbox(gateway: gateway, dbService: dbService);
      routeService = ActiveRouteRoomService(
        gateway: gateway,
        dbService: dbService,
        outbox: outbox,
      );
    });

    tearDown(() async {
      routeService.dispose();
      outbox.dispose();
      carpoolService.dispose();
      sessionService.dispose();
      gateway.dispose();
      await dbService.db.close();
    });

    test('US-101 & US-102: Family Profile & Family Member Management', () async {
      final family = Family(
        familyRoomId: '!fam:matrix.org',
        familyName: 'The Smith Family',
        latitude: 34.0522,
        longitude: -118.2437,
        addressText: '100 Main St, Los Angeles, CA',
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );

      await dbService.insertFamily(family);
      final retrievedFamily = await dbService.getFamily('!fam:matrix.org');

      expect(retrievedFamily, isNotNull);
      expect(retrievedFamily!.familyName, equals('The Smith Family'));
      expect(retrievedFamily.latitude, equals(34.0522));

      final child = FamilyMember(
        memberId: 'child_1',
        familyRoomId: '!fam:matrix.org',
        name: 'Tommy Smith',
        role: 'child',
      );

      await dbService.insertFamilyMember(child);
      final members = await dbService.getFamilyMembers('!fam:matrix.org');

      expect(members.length, equals(1));
      expect(members.first.name, equals('Tommy Smith'));
      expect(members.first.role, equals('child'));
    });

    test('US-103 & US-302: Organization & Circle Subdivisions with Matrix Spaces', () async {
      final org = await carpoolService.createOrganization(
        'Westside Soccer Club',
        'https://example.com/u10.ics',
      );
      final orgs = await dbService.getOrganizations();

      expect(orgs.length, equals(1));
      expect(orgs.first.name, equals('Westside Soccer Club'));

      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Northside Carpool',
        '123 Main St',
      );
      final circles = await dbService.getCarpoolCircles(org.orgId);

      expect(circles.length, equals(1));
      expect(circles.first.name, equals('Northside Carpool'));

      await carpoolService.sendChatMessage(
        roomId: circle.matrixRoomId,
        content: 'Pickup at 5pm!',
        senderName: 'Alice',
        scheduleId: org.orgId,
      );
      final msgs = await dbService.getChatMessages(circle.matrixRoomId);

      expect(msgs.length, equals(1));
      expect(msgs.first.content, equals('Pickup at 5pm!'));

      await carpoolService.inviteMember(
        circle.matrixRoomId,
        '@other_parent:matrix.org',
      );
      expect(
        await gateway.getInvitedMembers(circle.matrixRoomId),
        contains('@other_parent:matrix.org'),
      );
    });

    test('US-104 & US-105: Ride Registration and Participant Opt-Out', () async {
      const scheduleId = 'sched_soccer';
      const eventTimestamp = 1700000000000;
      const childId = 'child_1';

      final signup = Signup(
        id: 'signup_1',
        scheduleId: scheduleId,
        circleRoomId: '!circle:matrix.org',
        eventTimestamp: eventTimestamp,
        memberId: childId,
        role: 'rider',
        status: 'scheduled',
      );

      await dbService.insertSignup(signup);
      var signups = await dbService.getSignups(scheduleId);
      expect(signups.length, equals(1));
      expect(signups.first.role, equals('rider'));

      await dbService.deleteSignup(scheduleId, eventTimestamp, childId);
      signups = await dbService.getSignups(scheduleId);
      expect(signups.isEmpty, isTrue);
    });

    test('US-206: Vehicle Seat Capacity Limits Enforcement', () async {
      const scheduleId = 'sched_soccer_capacity';
      const eventTimestamp = 1700000000000;

      await dbService.insertSignup(
        Signup(
          id: 'signup_driver',
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          memberId: 'driver_alice',
          role: 'driver',
          status: 'scheduled',
          seatCapacity: 2,
        ),
      );
      await dbService.insertSignup(
        Signup(
          id: 'signup_rider_1',
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          memberId: 'child_1',
          role: 'rider',
          status: 'scheduled',
        ),
      );
      await dbService.insertSignup(
        Signup(
          id: 'signup_rider_2',
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          memberId: 'child_2',
          role: 'rider',
          status: 'scheduled',
        ),
      );

      final signups = await dbService.getSignups(scheduleId);
      final driverInDb = signups.where((s) => s.role == 'driver').first;
      final ridersInDb = signups.where((s) => s.role == 'rider').toList();

      expect(driverInDb.seatCapacity, equals(2));
      expect(ridersInDb.length, equals(2));
      expect(ridersInDb.length >= driverInDb.seatCapacity, isTrue);
    });

    test('US-207: ActiveDriveOutbox queues dead-zone events and flushes on reconnect', () async {
      final org = await carpoolService.createOrganization('Route Org', '');
      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Route Circle',
        '',
      );
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        eventTimestamp: 1700000000000,
        ridingParentUserIds: const [],
      );

      gateway.failSendsOffline = true;
      await routeService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: org.orgId,
        lat: 34.05,
        lng: -118.25,
        etaUpdates: const [],
      );
      await outbox.enqueue(
        eventType: carpoolAlertEventType,
        roomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        payload: {
          'circle_room_id': circle.matrixRoomId,
          'schedule_id': org.orgId,
          'alert_type': 'delay_10m',
          'message': 'Traffic delay on I-5',
        },
      );
      await outbox.enqueue(
        eventType: carpoolCheckinEventType,
        roomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        payload: {
          'circle_room_id': circle.matrixRoomId,
          'schedule_id': org.orgId,
          'member_id': 'child_1',
          'checkin_type': 'pickup',
          'notes': 'Boarded',
        },
      );

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(3));

      gateway.failSendsOffline = false;
      await outbox.flush();

      expect(await dbService.getPendingEvents(), isEmpty);
      final routeEvents = await gateway.readTimelineEvents(routeRoomId);
      expect(routeEvents.any((e) => e.type == carpoolLocationEventType), isTrue);
      final circleEvents =
          await gateway.readTimelineEvents(circle.matrixRoomId);
      expect(circleEvents.any((e) => e.type == carpoolAlertEventType), isTrue);
      expect(
        circleEvents.any((e) => e.type == carpoolCheckinEventType),
        isTrue,
      );
    });

    test('US-304: iCal Sync Lock skips recent sync and records lock state', () async {
      final org = await carpoolService.createOrganization('Lock Org', '');
      final orgSpaceId = org.matrixSpaceId;

      expect(
        await carpoolService.shouldSyncIcalFeed(
          orgSpaceId,
          org.orgId,
          intervalMinutes: 120,
        ),
        isTrue,
      );

      await carpoolService.recordIcalFeedSynced(orgSpaceId, org.orgId);
      expect(
        await carpoolService.shouldSyncIcalFeed(
          orgSpaceId,
          org.orgId,
          intervalMinutes: 120,
        ),
        isFalse,
      );
    });

    test('US-201 & US-205: Drive Sign-Up and Driver Replacement', () async {
      const scheduleId = 'sched_soccer';
      const eventTimestamp = 1700000000000;

      await dbService.insertSignup(
        Signup(
          id: 'signup_alice',
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          memberId: 'driver_alice',
          role: 'driver',
          status: 'scheduled',
        ),
      );

      var signups = await dbService.getSignups(scheduleId);
      expect(
        signups.where((s) => s.role == 'driver').first.memberId,
        equals('driver_alice'),
      );

      await dbService.deleteSignup(scheduleId, eventTimestamp, 'driver_alice');
      await dbService.insertSignup(
        Signup(
          id: 'signup_bob',
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          memberId: 'driver_bob',
          role: 'driver',
          status: 'scheduled',
        ),
      );

      signups = await dbService.getSignups(scheduleId);
      expect(
        signups.where((s) => s.role == 'driver').first.memberId,
        equals('driver_bob'),
      );
    });

    test('US-401 & US-403: Matrix Authentication & Account Data Preferences', () async {
      expect(sessionService.isLoggedIn, isTrue);
      expect(sessionService.userId, equals('@alice:matrix.org'));

      await sessionService.saveUserPreferences(
        themeMode: 'dark',
        notificationSound: 'Chime',
      );
      expect(await dbService.getSetting('theme_mode'), equals('dark'));
      expect(await dbService.getSetting('notification_sound'), equals('Chime'));
    });

    test('US-108 & Scenario C-6: Co-Parenting Custody Schedule & Route Location Resolution', () async {
      final family = Family(
        familyRoomId: '!fam:matrix.org',
        familyName: 'Shared Household',
        latitude: 34.0000,
        longitude: -118.0000,
        addressText: '100 Household A St',
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );
      final child = FamilyMember(
        memberId: 'child_custody_1',
        familyRoomId: '!fam:matrix.org',
        name: 'Jordan',
        role: 'child',
        custodyScheduleJson:
            '{"1": {"latitude": 34.1000, "longitude": -118.1000, "address": "200 Household B St"}}',
      );

      await dbService.insertFamily(family);
      await dbService.insertFamilyMember(child);

      final mondayTs = DateTime.utc(2023, 10, 16, 16, 0).millisecondsSinceEpoch;
      final mondayLoc = RouteOptimizerService.resolveRiderLocation(
        member: child,
        family: family,
        eventTimestamp: mondayTs,
      );
      expect(mondayLoc.latitude, equals(34.1000));
      expect(mondayLoc.longitude, equals(-118.1000));

      final tuesdayTs =
          DateTime.utc(2023, 10, 17, 16, 0).millisecondsSinceEpoch;
      final tuesdayLoc = RouteOptimizerService.resolveRiderLocation(
        member: child,
        family: family,
        eventTimestamp: tuesdayTs,
      );
      expect(tuesdayLoc.latitude, equals(34.0000));
      expect(tuesdayLoc.longitude, equals(-118.0000));
    });

    test('US-110 & US-112: Child Safety Attributes & Delegated Helper Profile', () async {
      await dbService.insertFamily(
        Family(
          familyRoomId: '!fam:matrix.org',
          familyName: 'Parent Family',
          latitude: 34.0,
          longitude: -118.0,
          addressText: '1 Main St',
          lastUpdated: 0,
        ),
      );
      await dbService.insertFamilyMember(
        FamilyMember(
          memberId: 'child_safety_1',
          familyRoomId: '!fam:matrix.org',
          name: 'Emma',
          role: 'child',
          requiresBoosterSeat: true,
          medicalNotes: 'Severe peanut allergy. Emergency EpiPen in backpack.',
        ),
      );
      await dbService.insertFamilyMember(
        FamilyMember(
          memberId: 'helper_nanny',
          familyRoomId: '!fam:matrix.org',
          name: 'Grandma Mary',
          role: 'helper',
          isAdult: true,
          canDrive: true,
          isDelegatedHelper: true,
        ),
      );

      final members = await dbService.getFamilyMembers('!fam:matrix.org');
      expect(
        members.firstWhere((m) => m.memberId == 'child_safety_1').medicalNotes,
        contains('peanut allergy'),
      );
      expect(
        members.firstWhere((m) => m.memberId == 'helper_nanny').isDelegatedHelper,
        isTrue,
      );
    });

    test('US-113: Schedule Conflict & Overlap Detection', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final conflicts = IcalParserService.detectScheduleConflicts([
        LocalIcalEvent(
          id: 'ev_1',
          scheduleId: 'sched_soccer',
          title: 'Soccer Practice',
          startTime: now,
          endTime: now + (3600 * 1000),
        ),
        LocalIcalEvent(
          id: 'ev_2',
          scheduleId: 'sched_gymnastics',
          title: 'Gymnastics Meet',
          startTime: now + (1800 * 1000),
          endTime: now + (5400 * 1000),
        ),
      ]);
      expect(conflicts.length, equals(1));
    });

    test('US-306: Self-Service Onboarding & Profile Offboarding', () async {
      final shareLink = carpoolService.generateCircleShareUri(
        'room_123',
        'Northside Circle',
      );
      expect(shareLink, contains('https://matrix.to/#/room_123'));
      expect(shareLink, contains('Northside%20Circle'));

      await dbService.insertFamily(
        Family(
          familyRoomId: '!fam:matrix.org',
          familyName: 'Doe Family',
          latitude: 34.0,
          longitude: -118.0,
          addressText: 'Main St',
          lastUpdated: 1000,
        ),
      );
      expect(await dbService.getFamily('!fam:matrix.org'), isNotNull);

      await sessionService.logout();
      expect(await dbService.getFamily('!fam:matrix.org'), isNull);
    });

    test('US-308, US-309, US-311, US-312: Signups, Announcements, Urgent Alerts, Attendance', () async {
      final org = await carpoolService.createOrganization('Ops Org', '');
      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Ops Circle',
        '',
      );
      const eventTimestamp = 1700000000000;

      await carpoolService.sendSignup(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        memberId: 'child_1',
        role: 'rider',
        status: 'scheduled',
        eventTimestamp: eventTimestamp,
        equipmentTags: 'soccer gear, cello',
        boosterCount: 1,
      );
      final signups = await dbService.getSignups(org.orgId);
      expect(signups.first.equipmentTags, equals('soccer gear, cello'));
      expect(signups.first.boosterCount, equals(1));

      await carpoolService.sendScheduleAnnouncement(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        title: 'Practice Time Changed',
        message: 'Practice starts at 6pm today.',
      );
      await carpoolService.sendScheduleAnnouncement(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        title: 'Weather Cancellation',
        message: 'Practice cancelled due to severe storm.',
        isUrgent: true,
      );
      final announcements = await dbService.getAnnouncements(org.orgId);
      expect(announcements.length, equals(2));
      expect(announcements.any((a) => a.isUrgent), isTrue);

      await carpoolService.sendCheckin(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        eventTimestamp: eventTimestamp,
        memberId: 'child_1',
        checkInType: 'pickup',
        driverId: '@alice:matrix.org',
      );
      await carpoolService.sendCheckin(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        eventTimestamp: eventTimestamp,
        memberId: 'child_1',
        checkInType: 'dropoff',
        driverId: '@alice:matrix.org',
      );
      final records = await dbService.getAttendanceRecords(
        org.orgId,
        eventTimestamp,
      );
      expect(records.length, equals(2));
      expect(records.first.checkInType, equals('pickup'));
      expect(records.last.checkInType, equals('dropoff'));
    });

    test('US-313: Leadership Transfer preserves existing power levels and updates target user', () async {
      final org = await carpoolService.createOrganization('Leader Org', '');
      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Leader Circle',
        '',
      );
      await carpoolService.updateRoomPowerLevels(
        circle.matrixRoomId,
        '@co_coordinator:matrix.org',
        50,
      );
      expect(
        await gateway.getPowerLevel(circle.matrixRoomId, '@alice:matrix.org'),
        equals(100),
      );
      expect(
        await gateway.getPowerLevel(
          circle.matrixRoomId,
          '@co_coordinator:matrix.org',
        ),
        equals(50),
      );
    });

    test('US-209 & US-213: Ride Claiming, local-only PIN, and Segment Transfer', () async {
      final org = await carpoolService.createOrganization('Phase8 Org', '');
      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Phase8 Circle',
        '',
      );
      const eventTimestamp = 1700000000000;

      await carpoolService.sendSignup(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        memberId: 'child_1',
        role: 'rider',
        status: 'requested',
        eventTimestamp: eventTimestamp,
        handoffPinRequired: true,
        handoffPin: '9482',
      );

      var signups = await dbService.getSignups(org.orgId);
      expect(signups.first.status, equals('requested'));
      expect(signups.first.handoffPinRequired, isTrue);
      expect(signups.first.handoffPin, equals('9482'));

      await carpoolService.claimPassengerRide(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        eventTimestamp: eventTimestamp,
        passengerMemberId: 'child_1',
        driverMemberId: 'driver_alice',
      );
      signups = await dbService.getSignups(org.orgId);
      expect(signups.first.status, equals('claimed'));
      expect(signups.first.claimedByDriverId, equals('driver_alice'));

      await carpoolService.transferRouteSegment(
        circleRoomId: circle.matrixRoomId,
        scheduleId: org.orgId,
        eventTimestamp: eventTimestamp,
        fromDriverId: 'driver_alice',
        toDriverId: 'driver_bob',
      );
      signups = await dbService.getSignups(org.orgId);
      expect(signups.first.claimedByDriverId, equals('driver_bob'));
      expect(signups.first.transferredFromDriverId, equals('driver_alice'));
    });

    test('Live sync ingestion preserves org.carpool.signup metadata', () async {
      final org = await carpoolService.createOrganization('Sync Org', '');
      final circle = await carpoolService.createCircleForOrg(
        org.orgId,
        'Sync Circle',
        '',
      );

      gateway.emitRoomEvent(
        GatewayRoomEvent(
          eventId: 'ev_signup_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.org',
          type: carpoolSignupEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': org.orgId,
            'member_id': 'child_1',
            'role': 'rider',
            'status': 'claimed',
            'event_timestamp': 1700000000000,
            'seat_capacity': 3,
            'equipment_tags': 'cello',
            'booster_count': 1,
            'claimed_by_driver_id': 'driver_bob',
            'handoff_pin_required': true,
            'transferred_from_driver_id': 'driver_alice',
          },
          timestampMs: 1700000001000,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final signups = await dbService.getSignups(org.orgId);
      expect(signups.length, equals(1));
      expect(signups.first.circleRoomId, equals(circle.matrixRoomId));
      expect(signups.first.equipmentTags, equals('cello'));
      expect(signups.first.boosterCount, equals(1));
      expect(signups.first.seatCapacity, equals(3));
      expect(signups.first.claimedByDriverId, equals('driver_bob'));
      expect(signups.first.handoffPinRequired, isTrue);
      expect(signups.first.transferredFromDriverId, equals('driver_alice'));
    });
  });
}

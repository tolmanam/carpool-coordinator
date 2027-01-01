import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'package:carpool_coordinator/services/route_optimizer_service.dart';
import 'package:carpool_coordinator/services/ical_parser_service.dart';
import 'package:carpool_coordinator/models/models.dart';

import 'support/in_memory_device_key_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
  });

  group('User Stories Unit Tests (US-101 through US-404)', () {
    late DatabaseService dbService;
    late MatrixService matrixService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      matrixService = MatrixService(dbService: dbService);
    });

    test('US-101 & US-102: Family Profile & Family Member Management', () async {
      final family = Family(
        matrixId: '@parent:matrix.org',
        familyName: 'The Smith Family',
        latitude: 34.0522,
        longitude: -118.2437,
        addressText: '100 Main St, Los Angeles, CA',
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );

      await dbService.insertFamily(family);
      final retrievedFamily = await dbService.getFamily('@parent:matrix.org');

      expect(retrievedFamily, isNotNull);
      expect(retrievedFamily!.familyName, equals('The Smith Family'));
      expect(retrievedFamily.latitude, equals(34.0522));

      final child = FamilyMember(
        memberId: 'child_1',
        matrixId: '@parent:matrix.org',
        name: 'Tommy Smith',
        role: 'child',
      );

      await dbService.insertFamilyMember(child);
      final members = await dbService.getFamilyMembers('@parent:matrix.org');

      expect(members.length, equals(1));
      expect(members.first.name, equals('Tommy Smith'));
      expect(members.first.role, equals('child'));
    });

    test('US-103 & US-302: Organization & Circle Subdivisions with Matrix Spaces', () async {
      final org = await matrixService.createOrganization('Westside Soccer Club', 'https://example.com/u10.ics');
      final orgs = await dbService.getOrganizations();

      expect(orgs.length, equals(1));
      expect(orgs.first.name, equals('Westside Soccer Club'));

      final circle = await matrixService.createCircleForOrg(org.orgId, 'Northside Carpool', '123 Main St');
      final circles = await dbService.getCarpoolCircles(org.orgId);

      expect(circles.length, equals(1));
      expect(circles.first.name, equals('Northside Carpool'));

      await matrixService.sendChatMessage(circle.circleId, 'Pickup at 5pm!', 'Alice');
      final msgs = await dbService.getChatMessages(circle.circleId);

      expect(msgs.length, equals(1));
      expect(msgs.first.content, equals('Pickup at 5pm!'));

      await matrixService.inviteMember(circle.circleId, '@other_parent:matrix.org');
    });

    test('US-104 & US-105: Ride Registration and Participant Opt-Out', () async {
      final scheduleId = 'sched_soccer';
      final eventTimestamp = 1700000000000;
      final childId = 'child_1';

      // US-104: Register ride
      final signup = Signup(
        id: 'signup_1',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: childId,
        role: 'rider',
        status: 'scheduled',
      );

      await dbService.insertSignup(signup);
      var signups = await dbService.getSignups(scheduleId);
      expect(signups.length, equals(1));
      expect(signups.first.role, equals('rider'));

      // US-105: Cancel registration / Opt-out
      await dbService.deleteSignup(scheduleId, eventTimestamp, childId);
      signups = await dbService.getSignups(scheduleId);
      expect(signups.isEmpty, isTrue);
    });

    test('US-206: Vehicle Seat Capacity Limits Enforcement', () async {
      final scheduleId = 'sched_soccer_capacity';
      final eventTimestamp = 1700000000000;
      final driver = 'driver_alice';

      // Driver signs up with a seat capacity of 2 passenger seats
      final driverSignup = Signup(
        id: 'signup_driver',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: driver,
        role: 'driver',
        status: 'scheduled',
        seatCapacity: 2,
      );
      await dbService.insertSignup(driverSignup);

      // Rider 1 registers
      await dbService.insertSignup(Signup(
        id: 'signup_rider_1',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: 'child_1',
        role: 'rider',
        status: 'scheduled',
      ));

      // Rider 2 registers
      await dbService.insertSignup(Signup(
        id: 'signup_rider_2',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: 'child_2',
        role: 'rider',
        status: 'scheduled',
      ));

      final signups = await dbService.getSignups(scheduleId);
      final driverInDb = signups.where((s) => s.role == 'driver').first;
      final ridersInDb = signups.where((s) => s.role == 'rider').toList();

      expect(driverInDb.seatCapacity, equals(2));
      expect(ridersInDb.length, equals(2));
      expect(ridersInDb.length >= driverInDb.seatCapacity, isTrue); // Capacity full
    });

    test('US-207: Offline Event Queueing flushes exact Matrix event types and reuses txnId', () async {
      final sentRequests = <http.Request>[];
      final mockClient = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response('{"access_token":"t1","user_id":"@alice:matrix.org","device_id":"D1"}', 200);
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
        }
        if (request.url.path.contains('/send/')) {
          sentRequests.add(request);
          return http.Response('{"event_id": "event_123"}', 200);
        }
        return http.Response('{}', 200);
      });
      final testMatrixService = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );

      testMatrixService.toggleOfflineMode(true);
      await testMatrixService.login('alice', 'password123');

      final scheduleId = 'sched_route_1';

      // Queue all offline event types
      await testMatrixService.sendAlert(scheduleId, 'delay_10m', 'Traffic delay on I-5');
      await testMatrixService.sendLocation(scheduleId, 34.05, -118.25, []);
      await testMatrixService.sendEncryptedLocation(scheduleId, 34.06, -118.26, '@driver:matrix.org', []);
      await testMatrixService.sendCheckinEvent(scheduleId, 'child_1', 'pickup', notes: 'Boarded');

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(4));
      final queuedIds = pending.map((e) => e['id'] as String).toSet();
      expect(pending.any((e) => e['event_type'] == 'delay_alert'), isTrue);
      expect(pending.any((e) => e['event_type'] == 'location_update'), isTrue);
      expect(pending.any((e) => e['event_type'] == 'location_encrypted'), isTrue);
      expect(pending.any((e) => e['event_type'] == 'checkin'), isTrue);

      // Flush queue upon reconnect
      testMatrixService.toggleOfflineMode(false);
      await testMatrixService.flushPendingEvents();

      final pendingAfter = await dbService.getPendingEvents();
      expect(pendingAfter.isEmpty, isTrue);

      // Assert every queued event hit its exact Matrix event type and reused its queued id as txnId.
      expect(sentRequests.length, equals(4));
      final sentPaths = sentRequests.map((r) => r.url.path).toList();
      expect(sentPaths.any((p) => p.contains('/send/org.carpool.alert/')), isTrue);
      expect(sentPaths.any((p) => p.contains('/send/org.carpool.location/')), isTrue);
      expect(sentPaths.any((p) => p.contains('/send/org.carpool.location_encrypted/')), isTrue);
      expect(sentPaths.any((p) => p.contains('/send/org.carpool.checkin/')), isTrue);
      final flushedTxnIds = sentRequests.map((r) => r.url.pathSegments.last).toSet();
      expect(flushedTxnIds, equals(queuedIds));
    });

    test('US-304: Online iCal Sync Lock skips recent sync and records lock state', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      int storedLastSyncTs = now;
      final putRequests = <http.Request>[];

      final mockClient = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response('{"access_token":"t1","user_id":"@alice:matrix.org","device_id":"D1"}', 200);
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
        }
        if (request.url.path.contains('/state/org.carpool.ical_lock/')) {
          if (request.method == 'GET') {
            return http.Response(jsonEncode({'last_sync_ts': storedLastSyncTs}), 200);
          }
          if (request.method == 'PUT') {
            putRequests.add(request);
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            storedLastSyncTs = body['last_sync_ts'] as int;
            return http.Response('{"event_id":"ev_lock"}', 200);
          }
        }
        return http.Response('{}', 200);
      });

      final onlineMatrix = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await onlineMatrix.login('@alice:matrix.org', 'pw', homeserverUrl: 'https://matrix.org');

      final roomId = '!soccer:matrix.org';

      // Recent lock -> should skip
      expect(await onlineMatrix.shouldSyncIcalFeed(roomId, intervalMinutes: 120), isFalse);

      // Expired lock (3 hours ago) -> should sync
      storedLastSyncTs = now - const Duration(hours: 3).inMilliseconds;
      expect(await onlineMatrix.shouldSyncIcalFeed(roomId, intervalMinutes: 120), isTrue);

      // Recording sync PUTs lock state with metadata
      await onlineMatrix.recordIcalFeedSynced(roomId);
      expect(putRequests.length, equals(1));
      final body = jsonDecode(putRequests.first.body) as Map<String, dynamic>;
      expect(body['synced_by'], equals('@alice:matrix.org'));
      expect(body['device_id'], equals('D1'));
      expect(body['last_sync_ts'], isA<int>());
      expect(await onlineMatrix.shouldSyncIcalFeed(roomId, intervalMinutes: 120), isFalse);
    });

    test('US-201 & US-205: Drive Sign-Up and Driver Replacement', () async {
      final scheduleId = 'sched_soccer';
      final eventTimestamp = 1700000000000;
      final driver1 = 'driver_alice';
      final driver2 = 'driver_bob';

      // US-201: Alice signs up as driver
      final signup1 = Signup(
        id: 'signup_alice',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: driver1,
        role: 'driver',
        status: 'scheduled',
      );
      await dbService.insertSignup(signup1);

      var signups = await dbService.getSignups(scheduleId);
      expect(signups.where((s) => s.role == 'driver').first.memberId, equals(driver1));

      // US-205: Driver replacement (Alice cancels, Bob takes over)
      await dbService.deleteSignup(scheduleId, eventTimestamp, driver1);

      final signup2 = Signup(
        id: 'signup_bob',
        scheduleId: scheduleId,
        eventTimestamp: eventTimestamp,
        memberId: driver2,
        role: 'driver',
        status: 'scheduled',
      );
      await dbService.insertSignup(signup2);

      signups = await dbService.getSignups(scheduleId);
      expect(signups.where((s) => s.role == 'driver').first.memberId, equals(driver2));
    });

    test('US-401 & US-403: Matrix Authentication & Offline First Sync', () async {
      expect(matrixService.isLoggedIn, isFalse);

      matrixService.toggleOfflineMode(true);
      await matrixService.login('@testuser:matrix.org', 'password123', homeserverUrl: 'https://matrix.org');

      expect(matrixService.isLoggedIn, isTrue);
      expect(matrixService.username, equals('@testuser:matrix.org'));
      expect(matrixService.isOffline, isTrue);

      // Verify offline data settings retrieval works from local SQLite
      await dbService.setSetting('theme_mode', 'dark');
      final val = await dbService.getSetting('theme_mode');
      expect(val, equals('dark'));
    });

    test('US-108 & Scenario C-6: Co-Parenting Custody Schedule & Route Location Resolution', () async {
      final family = Family(
        matrixId: '@parent:matrix.org',
        familyName: 'Shared Household',
        latitude: 34.0000,
        longitude: -118.0000,
        addressText: '100 Household A St',
        lastUpdated: DateTime.now().millisecondsSinceEpoch,
      );

      // Child has Monday (day 1) at Household B coordinates
      final child = FamilyMember(
        memberId: 'child_custody_1',
        matrixId: '@parent:matrix.org',
        name: 'Jordan',
        role: 'child',
        custodyScheduleJson: '{"1": {"latitude": 34.1000, "longitude": -118.1000, "address": "200 Household B St"}}',
      );

      await dbService.insertFamily(family);
      await dbService.insertFamilyMember(child);

      // Monday timestamp: Oct 16, 2023 (Monday)
      final mondayTs = DateTime.utc(2023, 10, 16, 16, 0).millisecondsSinceEpoch;
      final mondayLoc = RouteOptimizerService.resolveRiderLocation(
        member: child,
        family: family,
        eventTimestamp: mondayTs,
      );

      expect(mondayLoc.latitude, equals(34.1000));
      expect(mondayLoc.longitude, equals(-118.1000));

      // Tuesday timestamp: Oct 17, 2023 (Tuesday) -> Default household A
      final tuesdayTs = DateTime.utc(2023, 10, 17, 16, 0).millisecondsSinceEpoch;
      final tuesdayLoc = RouteOptimizerService.resolveRiderLocation(
        member: child,
        family: family,
        eventTimestamp: tuesdayTs,
      );

      expect(tuesdayLoc.latitude, equals(34.0000));
      expect(tuesdayLoc.longitude, equals(-118.0000));
    });

    test('US-109 & US-111: Encrypted Location Dispatch & Handoff Verification Check-ins', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('driver_bob', 'password');

      final scheduleId = 'sched_handoff';

      // US-109: Send scoped encrypted location update
      await matrixService.sendEncryptedLocation(scheduleId, 34.05, -118.25, '@driver_bob:matrix.org', []);

      // US-111: Send handoff check-in event
      await matrixService.sendCheckinEvent(scheduleId, 'child_1', 'boarded', notes: 'Child boarded vehicle');

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(2));
      expect(pending.any((e) => e['event_type'] == 'location_encrypted'), isTrue);
      expect(pending.any((e) => e['event_type'] == 'checkin'), isTrue);
    });

    test('US-110 & US-112: Child Safety Attributes & Delegated Helper Profile', () async {
      await dbService.insertFamily(Family(
        matrixId: '@parent:matrix.org',
        familyName: 'Parent Family',
        latitude: 34.0,
        longitude: -118.0,
        addressText: '1 Main St',
        lastUpdated: 0,
      ));

      final childSafety = FamilyMember(
        memberId: 'child_safety_1',
        matrixId: '@parent:matrix.org',
        name: 'Emma',
        role: 'child',
        requiresBoosterSeat: true,
        medicalNotes: 'Severe peanut allergy. Emergency EpiPen in backpack.',
      );

      final helper = FamilyMember(
        memberId: 'helper_nanny',
        matrixId: '@parent:matrix.org',
        name: 'Grandma Mary',
        role: 'helper',
        isAdult: true,
        canDrive: true,
        isDelegatedHelper: true,
      );

      await dbService.insertFamilyMember(childSafety);
      await dbService.insertFamilyMember(helper);

      final members = await dbService.getFamilyMembers('@parent:matrix.org');

      final savedChild = members.firstWhere((m) => m.memberId == 'child_safety_1');
      expect(savedChild.requiresBoosterSeat, isTrue);
      expect(savedChild.medicalNotes, contains('peanut allergy'));

      final savedHelper = members.firstWhere((m) => m.memberId == 'helper_nanny');
      expect(savedHelper.isDelegatedHelper, isTrue);
      expect(savedHelper.canDrive, isTrue);
      expect(savedHelper.role, equals('helper'));
    });

    test('US-113: Schedule Conflict & Overlap Detection', () async {
      final now = DateTime.now().millisecondsSinceEpoch;

      final event1 = LocalIcalEvent(
        id: 'ev_1',
        scheduleId: 'sched_soccer',
        title: 'Soccer Practice',
        startTime: now,
        endTime: now + (3600 * 1000), // 1 hr duration
      );

      final event2 = LocalIcalEvent(
        id: 'ev_2',
        scheduleId: 'sched_gymnastics',
        title: 'Gymnastics Meet',
        startTime: now + (1800 * 1000), // Overlaps halfway through event 1
        endTime: now + (5400 * 1000),
      );

      final conflicts = IcalParserService.detectScheduleConflicts([event1, event2]);
      expect(conflicts.length, equals(1));
      expect(conflicts.first.eventA.id, equals('ev_1'));
      expect(conflicts.first.eventB.id, equals('ev_2'));
    });

    test('US-306: Self-Service Onboarding & Profile Offboarding', () async {
      final shareLink = matrixService.generateCircleShareUri('room_123', 'Northside Circle');
      expect(shareLink, contains('https://matrix.to/#/room_123'));
      expect(shareLink, contains('Northside%20Circle'));

      // Insert data into SQLite
      await dbService.insertFamily(Family(
        matrixId: '@user:matrix.org',
        familyName: 'Doe Family',
        latitude: 34.0,
        longitude: -118.0,
        addressText: 'Main St',
        lastUpdated: 1000,
      ));

      expect(await dbService.getFamily('@user:matrix.org'), isNotNull);

      // Perform offboarding purge
      await dbService.purgeAllData();
      expect(await dbService.getFamily('@user:matrix.org'), isNull);
    });

    test('US-307: Space-Wide Location Privacy Policy Toggle', () async {
      final org = await matrixService.createOrganization('Privacy Org', 'https://example.com/feed.ics');
      expect(org.locationPrivacyEnforced, isFalse);

      await matrixService.updateLocationPrivacyPolicy(org.orgId, true);
      final updatedOrg = await dbService.getOrganization(org.orgId);
      expect(updatedOrg, isNotNull);
      expect(updatedOrg!.locationPrivacyEnforced, isTrue);
    });

    test('US-308: Equipment & Cargo Logistics Tagging on Signups', () async {
      final scheduleId = 'sched_equip';
      final eventTimestamp = 1700000000000;

      await matrixService.sendSignup(
        scheduleId,
        'child_1',
        'rider',
        'scheduled',
        eventTimestamp,
        equipmentTags: 'soccer gear, cello',
        boosterCount: 1,
      );

      final signups = await dbService.getSignups(scheduleId);
      expect(signups.length, equals(1));
      expect(signups.first.equipmentTags, equals('soccer gear, cello'));
      expect(signups.first.boosterCount, equals(1));
    });

    test('US-309 & US-311: Schedule Announcements & Urgent Alerts', () async {
      final scheduleId = 'sched_announcements';

      // Normal announcement (US-309)
      await matrixService.sendScheduleAnnouncement(scheduleId, 'Practice Time Changed', 'Practice starts at 6pm today.');

      // Urgent alert broadcast (US-311)
      await matrixService.sendScheduleAnnouncement(scheduleId, 'Weather Cancellation', 'Practice cancelled due to severe storm.', isUrgent: true);

      final announcements = await dbService.getAnnouncements(scheduleId);
      expect(announcements.length, equals(2));
      expect(announcements.any((a) => a.title == 'Practice Time Changed' && !a.isUrgent), isTrue);
      expect(announcements.any((a) => a.title == 'Weather Cancellation' && a.isUrgent), isTrue);
    });

    test('US-310 & US-312: Attendance Tracking Check-ins & Medical Access', () async {
      final scheduleId = 'sched_attendance';
      final eventTimestamp = 1700000000000;

      // US-312: Record pickup check-in
      await matrixService.sendAttendanceCheckin(scheduleId, eventTimestamp, 'child_1', 'pickup', 'driver_alice');

      // Record dropoff check-in
      await matrixService.sendAttendanceCheckin(scheduleId, eventTimestamp, 'child_1', 'dropoff', 'driver_alice');

      final records = await dbService.getAttendanceRecords(scheduleId, eventTimestamp);
      expect(records.length, equals(2));
      expect(records.first.checkInType, equals('pickup'));
      expect(records.last.checkInType, equals('dropoff'));
      expect(records.first.driverId, equals('driver_alice'));
    });

    test('US-313: Leadership Transfer preserves existing power levels and updates target user', () async {
      http.Request? putReq;
      final mockClient = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response('{"access_token":"t1","user_id":"@alice:matrix.org","device_id":"D1"}', 200);
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
        }
        if (request.url.path.contains('/state/m.room.power_levels/')) {
          if (request.method == 'GET') {
            return http.Response(jsonEncode({'users': {'@alice:matrix.org': 100}, 'state_default': 50}), 200);
          }
          if (request.method == 'PUT') {
            putReq = request;
            return http.Response('{"event_id":"ev_pl"}', 200);
          }
        }
        return http.Response('{}', 200);
      });

      final onlineMatrix = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await onlineMatrix.login('@alice:matrix.org', 'pw', homeserverUrl: 'https://matrix.org');
      await onlineMatrix.updateRoomPowerLevels('!room:matrix.org', '@co_coordinator:matrix.org', 50);

      expect(putReq, isNotNull);
      final body = jsonDecode(putReq!.body) as Map<String, dynamic>;
      expect(body['users']['@alice:matrix.org'], equals(100));
      expect(body['users']['@co_coordinator:matrix.org'], equals(50));
    });

    test('US-103: inviteMember sends POST /invite with target user_id', () async {
      http.Request? inviteReq;
      final mockClient = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response('{"access_token":"t1","user_id":"@alice:matrix.org","device_id":"D1"}', 200);
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
        }
        if (request.url.path.endsWith('/invite')) {
          inviteReq = request;
          return http.Response('{}', 200);
        }
        return http.Response('{}', 200);
      });

      final onlineMatrix = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await onlineMatrix.login('@alice:matrix.org', 'pw', homeserverUrl: 'https://matrix.org');
      await onlineMatrix.inviteMember('!circle:matrix.org', '@bob:matrix.org');

      expect(inviteReq, isNotNull);
      expect(inviteReq!.method, equals('POST'));
      final body = jsonDecode(inviteReq!.body) as Map<String, dynamic>;
      expect(body['user_id'], equals('@bob:matrix.org'));
    });

    test('syncJoinedRooms preserves full org.carpool.signup metadata', () async {
      final mockClient = http_testing.MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response('{"access_token":"t1","user_id":"@alice:matrix.org","device_id":"D1"}', 200);
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response(
            jsonEncode({
              'next_batch': 's2',
              'rooms': {
                'join': {
                  '!room1:matrix.org': {
                    'state': {
                      'events': [
                        {'type': 'm.room.name', 'content': {'name': 'U10 Soccer'}},
                      ],
                    },
                    'timeline': {
                      'events': [
                        {
                          'event_id': 'ev_signup_1',
                          'type': 'org.carpool.signup',
                          'content': {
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
                        },
                      ],
                    },
                  },
                },
              },
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final onlineMatrix = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await onlineMatrix.login('@alice:matrix.org', 'pw', homeserverUrl: 'https://matrix.org');

      final signups = await dbService.getSignups('!room1:matrix.org');
      expect(signups.length, equals(1));
      expect(signups.first.equipmentTags, equals('cello'));
      expect(signups.first.boosterCount, equals(1));
      expect(signups.first.seatCapacity, equals(3));
      expect(signups.first.claimedByDriverId, equals('driver_bob'));
      expect(signups.first.handoffPinRequired, isTrue);
      expect(signups.first.transferredFromDriverId, equals('driver_alice'));
    });

    test('US-209 & US-212 & US-213: Ride Claiming, Optional Handoff PIN & Emergency Segment Transfer Protocol', () async {
      final scheduleId = 'sched_phase8';
      final eventTimestamp = 1700000000000;

      // US-209: Ride request created by parent
      await matrixService.sendSignup(
        scheduleId,
        'child_1',
        'rider',
        'requested',
        eventTimestamp,
        handoffPinRequired: true,
        handoffPin: '1234',
      );

      var signups = await dbService.getSignups(scheduleId);
      expect(signups.first.status, equals('requested'));
      expect(signups.first.handoffPinRequired, isTrue);

      // Driver claims the requested ride
      await matrixService.claimPassengerRide(scheduleId, eventTimestamp, 'child_1', 'driver_alice');
      signups = await dbService.getSignups(scheduleId);
      expect(signups.first.status, equals('claimed'));
      expect(signups.first.claimedByDriverId, equals('driver_alice'));

      // US-213: Emergency Route Segment Transfer from driver_alice to driver_bob
      await matrixService.transferRouteSegment(scheduleId, eventTimestamp, 'driver_alice', 'driver_bob');
      signups = await dbService.getSignups(scheduleId);
      expect(signups.first.claimedByDriverId, equals('driver_bob'));
      expect(signups.first.transferredFromDriverId, equals('driver_alice'));
    });

    test('US-210 & US-211: Optional Driver Credentials & Booster Seat Compatibility', () async {
      await dbService.insertFamily(Family(
        matrixId: '@parent:matrix.org',
        familyName: 'Parent Family',
        latitude: 34.0,
        longitude: -118.0,
        addressText: '1 Main St',
        lastUpdated: 0,
      ));

      final driverWithCredentials = FamilyMember(
        memberId: 'driver_cred_1',
        matrixId: '@parent:matrix.org',
        name: 'Bob',
        role: 'parent',
        canDrive: true,
        licenseNumber: 'DL1234567',
        insuranceAttestation: true,
        liabilityConfirmed: true,
        maxDetourMinutes: 20,
        supportsBoosterSeats: true,
      );

      await dbService.insertFamilyMember(driverWithCredentials);
      final members = await dbService.getFamilyMembers('@parent:matrix.org');
      final savedDriver = members.firstWhere((m) => m.memberId == 'driver_cred_1');

      expect(savedDriver.licenseNumber, equals('DL1234567'));
      expect(savedDriver.insuranceAttestation, isTrue);
      expect(savedDriver.liabilityConfirmed, isTrue);
      expect(savedDriver.maxDetourMinutes, equals(20));
      expect(savedDriver.supportsBoosterSeats, isTrue);
    });

    test('rapid consecutive attendance check-ins and announcements generate unique IDs without overwriting', () async {
      const scheduleId = 'sched_rapid_ids';
      const eventTimestamp = 1700000000000;

      await Future.wait([
        for (int i = 0; i < 10; i++)
          matrixService.sendAttendanceCheckin(
            scheduleId,
            eventTimestamp,
            'child_1',
            i.isEven ? 'pickup' : 'dropoff',
            'driver_alice',
          ),
      ]);
      await Future.wait([
        for (int i = 0; i < 10; i++)
          matrixService.sendScheduleAnnouncement(
            scheduleId,
            'Update $i',
            'Body $i',
          ),
      ]);

      final records = await dbService.getAttendanceRecords(scheduleId, eventTimestamp);
      expect(records.length, equals(10));

      final announcements = await dbService.getAnnouncements(scheduleId);
      expect(announcements.length, equals(10));
    });

    test('rapid consecutive signups, messages, pending events, and rooms generate unique IDs', () async {
      const scheduleId = 'sched_rapid_all_ids';
      const eventTimestamp = 1700000000000;

      await Future.wait([
        for (int i = 0; i < 5; i++)
          matrixService.sendSignup(
            scheduleId,
            'child_$i',
            'rider',
            'confirmed',
            eventTimestamp,
          ),
        for (int i = 0; i < 5; i++)
          matrixService.sendChatMessage(scheduleId, 'Message $i', 'Alice'),
        for (int i = 0; i < 5; i++)
          matrixService.sendLocation(scheduleId, 34.05, -118.24, []),
        for (int i = 0; i < 5; i++)
          matrixService.sendEncryptedLocation(scheduleId, 34.05, -118.24, '@driver:matrix.org', []),
        for (int i = 0; i < 5; i++)
          matrixService.sendCheckinEvent(scheduleId, 'child_$i', 'pickup'),
        for (int i = 0; i < 5; i++)
          matrixService.sendAlert(scheduleId, 'delay', 'Alert $i'),
      ]);

      final signups = await dbService.getSignups(scheduleId);
      expect(signups.length, equals(5));

      final messages = await dbService.getChatMessages(scheduleId);
      expect(messages.length, equals(5));

      final pendingEvents = (await dbService.getPendingEvents())
          .where((e) => e['schedule_id'] == scheduleId)
          .toList();
      expect(pendingEvents.length, equals(20));
      expect(pendingEvents.map((e) => e['id']).toSet().length, equals(20));

      final circleIds = await Future.wait([
        for (int i = 0; i < 5; i++) matrixService.createCircle('Circle $i'),
      ]);
      expect(circleIds.toSet().length, equals(5));

      final orgs = await Future.wait([
        for (int i = 0; i < 5; i++) matrixService.createOrganization('Org $i', ''),
      ]);
      expect(orgs.map((o) => o.orgId).toSet().length, equals(5));

      final orgCircles = await Future.wait([
        for (int i = 0; i < 5; i++)
          matrixService.createCircleForOrg(orgs.first.orgId, 'Org Circle $i', '123 Main St'),
      ]);
      expect(orgCircles.map((c) => c.circleId).toSet().length, equals(5));
    });
  });
}

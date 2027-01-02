import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

const String _sampleIcs = '''
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Carpool Coordinator//Test//EN
BEGIN:VEVENT
UID:evt-1
SUMMARY:Soccer Practice
DTSTART:20270201T170000Z
DTEND:20270201T183000Z
END:VEVENT
BEGIN:VEVENT
UID:evt-2
SUMMARY:Away Match
DTSTART:20270203T180000Z
DTEND:20270203T193000Z
END:VEVENT
END:VCALENDAR
''';

Future<void> _pumpEventLoop() async {
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late FakeMatrixGateway gateway;
  late DatabaseService dbService;
  late CarpoolMatrixService service;

  setUp(() async {
    gateway = FakeMatrixGateway();
    await gateway.loginPassword(
      username: 'parent1',
      password: 'secret',
      homeserverUrl: 'https://matrix.example.org',
    );
    dbService = DatabaseService();
    await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
    service = CarpoolMatrixService(
      gateway: gateway,
      dbService: dbService,
      httpClient: MockClient((_) async => http.Response(_sampleIcs, 200)),
    );
  });

  tearDown(() async {
    service.dispose();
    gateway.dispose();
    await dbService.db.close();
  });

  group('Family Space & Room', () {
    test(
      'createOrGetFamilySpace creates invite-only Space + E2EE Family Room child and reuses them',
      () async {
        final family = await service.createOrGetFamilySpace('Smith Family');

        final rooms = await gateway.listRooms();
        final familySpace = rooms.firstWhere(
          (r) => r.isSpace && r.roomType == carpoolFamilySpaceType,
        );
        final familyRoom = rooms.firstWhere(
          (r) => !r.isSpace && r.roomType == carpoolFamilyRoomType,
        );

        expect(family.familyRoomId, familyRoom.roomId);
        expect(family.familyName, 'Smith Family');
        expect(familyRoom.isEncrypted, isTrue);
        expect(gateway.spaceChildrenOf(familySpace.roomId), contains(familyRoom.roomId));

        final spaceJoinRules = await gateway.getRoomState(
          familySpace.roomId,
          'm.room.join_rules',
        );
        final roomJoinRules = await gateway.getRoomState(
          familyRoom.roomId,
          'm.room.join_rules',
        );
        expect(spaceJoinRules?['join_rule'], 'invite');
        expect(roomJoinRules?['join_rule'], 'invite');
        expect(await gateway.getPowerLevel(familySpace.roomId, gateway.userId), 100);
        expect(await gateway.getPowerLevel(familyRoom.roomId, gateway.userId), 100);

        final cached = await dbService.getFamily(familyRoom.roomId);
        expect(cached?.familyName, 'Smith Family');

        // Re-running returns the existing Space & Room without duplicates.
        final second = await service.createOrGetFamilySpace('Smith Family');
        expect(second.familyRoomId, family.familyRoomId);
        final roomsAfter = await gateway.listRooms();
        expect(
          roomsAfter.where((r) => r.roomType == carpoolFamilySpaceType).length,
          1,
        );
        expect(
          roomsAfter.where((r) => r.roomType == carpoolFamilyRoomType).length,
          1,
        );
      },
    );

    test(
      'inviteFamilyMember invites parents with PL 100 and kids with PL 0 only to Family Space/Room (never family_grants_space)',
      () async {
        final family = await service.createOrGetFamilySpace('Smith Family');
        final familySpaceId = service.activeFamilySpaceId!;
        final familyRoomId = family.familyRoomId;

        // Create a separate parent-only Grants subspace and observe invites.
        final grantsSpaceId = await gateway.createRoom(
          name: 'Smith Grants',
          isSpace: true,
          roomType: carpoolFamilyGrantsSpaceType,
          joinRule: 'invite',
        );
        final invitedEvents = <GatewayMemberEvent>[];
        final sub = gateway.memberEvents.listen((event) {
          if (event.membership == 'invite') invitedEvents.add(event);
        });
        addTearDown(sub.cancel);

        await service.inviteFamilyMember(
          familySpaceId: familySpaceId,
          familyRoomId: familyRoomId,
          userId: '@parent2:matrix.example.org',
          isParent: true,
        );
        await service.inviteFamilyMember(
          familySpaceId: familySpaceId,
          familyRoomId: familyRoomId,
          userId: '@kid1:matrix.example.org',
          isParent: false,
        );
        await _pumpEventLoop();

        expect(
          await gateway.getPowerLevel(familySpaceId, '@parent2:matrix.example.org'),
          100,
        );
        expect(
          await gateway.getPowerLevel(familyRoomId, '@parent2:matrix.example.org'),
          100,
        );
        expect(
          await gateway.getPowerLevel(familySpaceId, '@kid1:matrix.example.org'),
          0,
        );
        expect(
          await gateway.getPowerLevel(familyRoomId, '@kid1:matrix.example.org'),
          0,
        );

        final kidInvites = invitedEvents
            .where((e) => e.userId == '@kid1:matrix.example.org')
            .map((e) => e.roomId)
            .toSet();
        expect(kidInvites, {familySpaceId, familyRoomId});
        expect(kidInvites, isNot(contains(grantsSpaceId)));

        await expectLater(
          service.inviteFamilyMember(
            familySpaceId: grantsSpaceId,
            familyRoomId: familyRoomId,
            userId: '@kid1:matrix.example.org',
            isParent: false,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test(
      'saveFamilyProfile emits encrypted non-state timeline event and fires callback hook',
      () async {
        final family = await service.createOrGetFamilySpace('Smith Family');
        final updatedFamily = Family(
          familyRoomId: family.familyRoomId,
          familyName: 'Smith Family',
          latitude: 34.05,
          longitude: -118.45,
          addressText: '123 Maple St',
          lastUpdated: 1700000000000,
        );
        final members = [
          FamilyMember(
            memberId: 'child_1',
            familyRoomId: family.familyRoomId,
            name: 'Alex Smith',
            role: 'child',
            isAdult: false,
            medicalNotes: 'Peanut allergy',
            emergencyContact: '555-0100',
          ),
        ];

        Family? hookedFamily;
        List<FamilyMember>? hookedMembers;
        service.onFamilyProfileSaved = (f, m) async {
          hookedFamily = f;
          hookedMembers = m;
        };

        await service.saveFamilyProfile(updatedFamily, members);

        final timeline = await gateway.readTimelineEvents(
          family.familyRoomId,
          eventTypes: [carpoolFamilyProfileEventType],
        );
        expect(timeline, hasLength(1));
        expect(timeline.single.stateKey, isNull);
        expect(timeline.single.type, carpoolFamilyProfileEventType);
        expect(
          timeline.single.content['home_location']['address_text'],
          '123 Maple St',
        );
        expect(
          (timeline.single.content['members'] as List).first['medical_notes'],
          'Peanut allergy',
        );

        // Must NEVER be written as a room state event.
        final stateEvent = await gateway.getRoomState(
          family.familyRoomId,
          carpoolFamilyProfileEventType,
        );
        expect(stateEvent, isNull);

        expect(hookedFamily?.familyRoomId, family.familyRoomId);
        expect(hookedMembers?.single.memberId, 'child_1');
        expect(
          (await dbService.getFamily(family.familyRoomId))?.addressText,
          '123 Maple St',
        );
        expect(
          (await dbService.getFamilyMembers(family.familyRoomId)).single.name,
          'Alex Smith',
        );
      },
    );

    test(
      'saveFamilyProfile and sendFamilyLocation refuse unencrypted rooms',
      () async {
        final plainRoomId = await gateway.createRoom(
          name: 'Plain Room',
          enableEncryption: false,
        );
        final family = Family(
          familyRoomId: plainRoomId,
          familyName: 'Unsafe',
          latitude: 1.0,
          longitude: 2.0,
          addressText: '1 Main St',
          lastUpdated: 100,
        );

        await expectLater(
          service.saveFamilyProfile(family, const []),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          service.sendFamilyLocation(plainRoomId, 1.0, 2.0),
          throwsA(isA<StateError>()),
        );
      },
    );

    test('sendFamilyLocation emits encrypted non-state timeline event', () async {
      final family = await service.createOrGetFamilySpace('Smith Family');

      await service.sendFamilyLocation(family.familyRoomId, 34.06, -118.44);

      final timeline = await gateway.readTimelineEvents(
        family.familyRoomId,
        eventTypes: [carpoolFamilyLocationEventType],
      );
      expect(timeline, hasLength(1));
      expect(timeline.single.stateKey, isNull);
      expect(timeline.single.content['latitude'], 34.06);
      expect(timeline.single.content['longitude'], -118.44);
    });
  });

  group('Org Space, Knock & Circles', () {
    test(
      'createOrganization sets join_rules knock, schedules PL 50, ical_lock PL 0, and supports approve/reject',
      () async {
        final org = await service.createOrganization(
          'Lincoln Soccer',
          'https://example.org/soccer.ics',
        );

        final rooms = await gateway.listRooms();
        final orgSpace = rooms.firstWhere((r) => r.roomId == org.matrixSpaceId);
        expect(orgSpace.isSpace, isTrue);
        expect(orgSpace.roomType, carpoolOrganizationType);

        final joinRules = await gateway.getRoomState(
          org.matrixSpaceId,
          'm.room.join_rules',
        );
        expect(joinRules?['join_rule'], 'knock');

        final powerLevels = await gateway.getRoomState(
          org.matrixSpaceId,
          'm.room.power_levels',
        );
        final eventsMap = Map<String, dynamic>.from(powerLevels?['events'] as Map);
        expect(eventsMap[carpoolSchedulesEventType], 50);
        expect(eventsMap[carpoolIcalLockEventType], 0);
        expect(await dbService.getOrganization(org.orgId), isNotNull);

        gateway.seedPendingKnock(
          org.matrixSpaceId,
          '@newbie1:matrix.example.org',
          displayName: 'Newbie One',
          reason: 'Team parent',
        );
        gateway.seedPendingKnock(
          org.matrixSpaceId,
          '@newbie2:matrix.example.org',
          displayName: 'Newbie Two',
        );

        final knocks = await service.listPendingKnocks(org.matrixSpaceId);
        expect(knocks.map((k) => k.userId).toSet(), {
          '@newbie1:matrix.example.org',
          '@newbie2:matrix.example.org',
        });

        await service.approveKnock(org.matrixSpaceId, '@newbie1:matrix.example.org');
        await service.rejectKnock(org.matrixSpaceId, '@newbie2:matrix.example.org');

        expect(await service.listPendingKnocks(org.matrixSpaceId), isEmpty);
      },
    );

    test(
      'createCircleForOrg sets restricted join_rules allowing orgSpaceId, enables encryption, and initializes driver pool',
      () async {
        final org = await service.createOrganization('Lincoln Soccer', '');
        final circle = await service.createCircleForOrg(
          org.orgId,
          'U10 Westside',
          '500 Field Rd',
        );

        expect(circle.orgId, org.orgId);
        expect(circle.matrixRoomId, circle.circleId);
        expect(await gateway.isEncryptedRoom(circle.matrixRoomId), isTrue);
        expect(gateway.spaceChildrenOf(org.orgId), contains(circle.matrixRoomId));

        final joinRules = await gateway.getRoomState(
          circle.matrixRoomId,
          'm.room.join_rules',
        );
        expect(joinRules?['join_rule'], 'restricted');
        final allow = joinRules?['allow'] as List;
        expect(allow.first['room_id'], org.orgId);
        expect(allow.first['type'], 'm.room_membership');

        final driversState = await gateway.getRoomState(
          circle.matrixRoomId,
          carpoolCircleDriversEventType,
        );
        expect(driversState?['drivers'], isA<List>());

        final powerLevels = await gateway.getRoomState(
          circle.matrixRoomId,
          'm.room.power_levels',
        );
        final eventsMap = Map<String, dynamic>.from(powerLevels?['events'] as Map);
        expect(eventsMap[carpoolCircleDriversEventType], 0);
        expect(eventsMap[carpoolOrgParticipantsEventType], 0);
      },
    );

    test(
      'registerPotentialDriver allows PL 0 member without moderator bottleneck and preserves existing drivers',
      () async {
        final org = await service.createOrganization('Lincoln Soccer', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U10', '');

        await service.registerPotentialDriver(
          circle.matrixRoomId,
          '@driver1:matrix.example.org',
        );
        // Second driver registers with PL 0.
        expect(
          await gateway.getPowerLevel(
            circle.matrixRoomId,
            '@driver2:matrix.example.org',
          ),
          0,
        );
        await service.registerPotentialDriver(
          circle.matrixRoomId,
          '@driver2:matrix.example.org',
        );

        final state = await gateway.getRoomState(
          circle.matrixRoomId,
          carpoolCircleDriversEventType,
        );
        expect(
          state?['drivers'],
          containsAll([
            '@driver1:matrix.example.org',
            '@driver2:matrix.example.org',
          ]),
        );
        expect(
          service.potentialDriversForCircle(circle.matrixRoomId),
          {'@driver1:matrix.example.org', '@driver2:matrix.example.org'},
        );
      },
    );

    test(
      'inviteMember, updateRoomPowerLevels, and share URI/email helpers work',
      () async {
        final org = await service.createOrganization('Lincoln Soccer', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U10 West', '');

        await service.inviteMember(circle.matrixRoomId, '@alice:matrix.example.org');
        await service.updateRoomPowerLevels(
          circle.matrixRoomId,
          '@alice:matrix.example.org',
          50,
        );
        expect(
          await gateway.getPowerLevel(circle.matrixRoomId, '@alice:matrix.example.org'),
          50,
        );

        final shareUri = service.generateCircleShareUri(
          circle.matrixRoomId,
          'U10 West',
        );
        expect(shareUri, startsWith('https://matrix.to/#/'));
        expect(shareUri, contains(Uri.encodeComponent(circle.matrixRoomId)));
        expect(shareUri, contains('U10%20West'));

        final mailto = service.generateEmailInviteLink(
          circle.matrixRoomId,
          'U10 West',
          'parent@example.org',
        );
        expect(mailto, startsWith('mailto:parent@example.org?subject='));
        expect(mailto, contains(Uri.encodeComponent('matrix.example.org')));
      },
    );
  });

  group('iCal Sync', () {
    test('shouldSyncIcalFeed and recordIcalFeedSynced manage org.carpool.ical_lock', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');

      expect(await service.shouldSyncIcalFeed(org.orgId, 'sched-1'), isTrue);
      await service.recordIcalFeedSynced(org.orgId, 'sched-1');
      expect(await service.shouldSyncIcalFeed(org.orgId, 'sched-1'), isFalse);

      // Different schedule ID has its own lock state key.
      expect(await service.shouldSyncIcalFeed(org.orgId, 'sched-2'), isTrue);
    });

    test('importIcsContent parses events, saves locally, and publishes org.carpool.schedules when PL >= 50', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');

      final count = await service.importIcsContent(
        orgSpaceId: org.orgId,
        scheduleId: org.orgId,
        icsContent: _sampleIcs,
      );

      expect(count, 2);
      final localEvents = await dbService.getIcalEvents(org.orgId);
      expect(localEvents.map((e) => e.title), ['Soccer Practice', 'Away Match']);

      final remoteSchedule = await gateway.getRoomState(
        org.orgId,
        carpoolSchedulesEventType,
        stateKey: org.orgId,
      );
      expect(remoteSchedule, isNotNull);
      expect((remoteSchedule?['events'] as List), hasLength(2));
    });

    test('importIcsContent stores locally but skips remote org.carpool.schedules when PL < 50', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');
      await gateway.setPowerLevel(org.orgId, gateway.userId, 0);

      final count = await service.importIcsContent(
        orgSpaceId: org.orgId,
        scheduleId: 'sched-low-pl',
        icsContent: _sampleIcs,
      );

      expect(count, 2);
      expect(await dbService.getIcalEvents('sched-low-pl'), hasLength(2));
      expect(
        await gateway.getRoomState(
          org.orgId,
          carpoolSchedulesEventType,
          stateKey: 'sched-low-pl',
        ),
        isNull,
      );
    });

    test('syncIcalUrlOnDemand imports on HTTP 200 and records lock', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');

      final count = await service.syncIcalUrlOnDemand(
        orgSpaceId: org.orgId,
        scheduleId: org.orgId,
        feedUrl: 'https://calendar.example.org/team.ics',
      );

      expect(count, 2);
      expect(await dbService.getIcalEvents(org.orgId), hasLength(2));
      expect(await service.shouldSyncIcalFeed(org.orgId, org.orgId), isFalse);
    });

    test('syncIcalUrlOnDemand throws IcalCorsBlockedException on CORS/network failure', () async {
      final failingService = CarpoolMatrixService(
        gateway: gateway,
        dbService: dbService,
        httpClient: MockClient((_) async {
          throw http.ClientException('XMLHttpRequest error (CORS blocked)');
        }),
      );
      addTearDown(failingService.dispose);

      final org = await failingService.createOrganization('Lincoln Soccer', '');

      await expectLater(
        failingService.syncIcalUrlOnDemand(
          orgSpaceId: org.orgId,
          scheduleId: org.orgId,
          feedUrl: 'https://nocors.example.org/feed.ics',
        ),
        throwsA(
          isA<IcalCorsBlockedException>().having(
            (e) => e.message,
            'message',
            allOf(contains('.ics'), contains('Web')),
          ),
        ),
      );
    });

    test('syncIcalUrlOnDemand throws IcalCorsBlockedException on non-200 HTTP response', () async {
      final httpErrorService = CarpoolMatrixService(
        gateway: gateway,
        dbService: dbService,
        httpClient: MockClient((_) async => http.Response('Forbidden', 403)),
      );
      addTearDown(httpErrorService.dispose);

      final org = await httpErrorService.createOrganization('Lincoln Soccer', '');

      await expectLater(
        httpErrorService.syncIcalUrlOnDemand(
          orgSpaceId: org.orgId,
          scheduleId: org.orgId,
          feedUrl: 'https://forbidden.example.org/feed.ics',
        ),
        throwsA(isA<IcalCorsBlockedException>()),
      );
    });
  });

  group('Circle Events & Encrypted Chat', () {
    test('all circle events include circle_room_id and schedule_id', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');
      final circle = await service.createCircleForOrg(org.orgId, 'U10', '');
      final circleId = circle.matrixRoomId;
      final scheduleId = org.orgId;
      const eventTs = 1800000000000;

      await service.publishOrgParticipants(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        participants: [
          OrganizationParticipant(
            id: 'p1',
            orgId: org.orgId,
            memberId: 'child_1',
            circleId: circle.circleId,
          ),
        ],
      );
      final participantsState = await gateway.getRoomState(
        circleId,
        carpoolOrgParticipantsEventType,
        stateKey: gateway.userId,
      );
      expect(participantsState?['circle_room_id'], circleId);
      expect(participantsState?['schedule_id'], scheduleId);

      service.startSyncIngestion();
      await service.sendSignup(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        memberId: 'child_1',
        role: 'rider',
        status: 'scheduled',
        eventTimestamp: eventTs,
        handoffPinRequired: true,
        handoffPin: '9876',
      );
      await _pumpEventLoop();
      await service.claimPassengerRide(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        eventTimestamp: eventTs,
        passengerMemberId: 'child_1',
        driverMemberId: 'driver_a',
      );
      await service.transferRouteSegment(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        eventTimestamp: eventTs,
        fromDriverId: 'driver_a',
        toDriverId: 'driver_b',
        passengerMemberIds: ['child_1'],
      );
      await service.sendScheduleAnnouncement(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        title: 'Rain Delay',
        message: 'Starts 15m late',
        isUrgent: true,
      );
      await service.sendCheckin(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        eventTimestamp: eventTs,
        memberId: 'child_1',
        checkInType: 'pickup',
        driverId: 'driver_b',
      );
      await service.sendAlert(
        circleRoomId: circleId,
        scheduleId: scheduleId,
        alertType: 'traffic',
        message: 'Heavy traffic on 405',
      );

      final timeline = await gateway.readTimelineEvents(circleId);
      final byType = {for (final e in timeline) e.type: e};

      for (final type in [
        carpoolSignupEventType,
        carpoolClaimRideEventType,
        carpoolTransferRouteEventType,
        carpoolUrgentAlertEventType,
        carpoolCheckinEventType,
        carpoolAlertEventType,
      ]) {
        expect(byType[type]?.content['circle_room_id'], circleId, reason: type);
        expect(byType[type]?.content['schedule_id'], scheduleId, reason: type);
      }

      // Raw handoff PIN must never be broadcast on the Matrix room timeline.
      expect(byType[carpoolSignupEventType]?.content.containsKey('handoff_pin'), isFalse);

      final signups = await dbService.getSignupsByEvent(scheduleId, eventTs);
      expect(signups.single.circleRoomId, circleId);
      expect(signups.single.claimedByDriverId, 'driver_b');
      expect(signups.single.transferredFromDriverId, 'driver_a');
      expect(signups.single.handoffPin, '9876');
    });

    test('sendChatMessage sends inside encrypted room and rejects unencrypted or hidden rooms', () async {
      final org = await service.createOrganization('Lincoln Soccer', '');
      final circle = await service.createCircleForOrg(org.orgId, 'U10', '');
      service.startSyncIngestion();

      final sent = await service.sendChatMessage(
        roomId: circle.matrixRoomId,
        content: 'On my way!',
        senderName: 'Jordan',
        scheduleId: org.orgId,
      );
      await _pumpEventLoop();

      final timeline = await gateway.readTimelineEvents(
        circle.matrixRoomId,
        eventTypes: ['m.room.message'],
      );
      expect(timeline, hasLength(1));
      expect(timeline.single.eventId, sent.id);
      expect(timeline.single.content['body'], 'On my way!');

      // Echoed roomEvent deduplicates by eventId instead of creating a second row.
      final msgs = await dbService.getChatMessages(circle.matrixRoomId);
      expect(msgs, hasLength(1));
      expect(msgs.single.content, 'On my way!');

      final plainRoomId = await gateway.createRoom(name: 'Plain');
      await expectLater(
        service.sendChatMessage(
          roomId: plainRoomId,
          content: 'Nope',
          senderName: 'Jordan',
        ),
        throwsA(isA<StateError>()),
      );

      final grantRoomId = await gateway.createRoom(
        name: 'Carpool Consent',
        roomType: carpoolPiiGrantRoomType,
        enableEncryption: true,
        verifiedDevicesOnly: true,
      );
      await expectLater(
        service.sendChatMessage(
          roomId: grantRoomId,
          content: 'Should fail',
          senderName: 'Jordan',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('Live Sync Ingestion', () {
    test(
      'ingests decrypted org.carpool.* and m.room.message events, skips undecrypted/redacted/state-PII, and filters hidden rooms',
      () async {
        service.startSyncIngestion();
        final family = await service.createOrGetFamilySpace('Lee Family');
        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');
        final grantRoomId = await gateway.createRoom(
          name: 'Carpool Consent: Lee',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
          verifiedDevicesOnly: true,
        );
        final gpsRoomId = await gateway.createRoom(
          name: 'Carpool Route: U12',
          roomType: carpoolRouteGpsRoomType,
          enableEncryption: true,
          verifiedDevicesOnly: true,
        );

        // Undecrypted event followed by decrypted emission.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'ENCRYPTED_CIPHERTEXT'},
          timestampMs: 1000,
          isUndecrypted: true,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {
            'msgtype': 'm.text',
            'body': 'Leaving in 5 mins',
            'sender_name': 'Bob',
          },
          timestampMs: 1000,
        ));
        // Redacted message must be skipped.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_redacted',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'Deleted'},
          timestampMs: 1100,
          redacted: true,
        ));
        // Chat inside hidden PII grant / GPS route rooms must be filtered out.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_grant',
          roomId: grantRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'Hidden grant msg'},
          timestampMs: 1200,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_gps',
          roomId: gpsRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'Hidden gps msg'},
          timestampMs: 1250,
        ));

        // State event org.carpool.family.profile must be ignored (only timeline allowed).
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$fam_state',
          roomId: family.familyRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolFamilyProfileEventType,
          stateKey: '',
          content: const {
            'family_name': 'BAD STATE PROFILE',
            'home_location': {'latitude': 0.0, 'longitude': 0.0, 'address_text': 'LEAK'},
          },
          timestampMs: 1300,
        ));
        // Valid timeline family profile.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$fam_tl',
          roomId: family.familyRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolFamilyProfileEventType,
          stateKey: null,
          content: const {
            'family_name': 'Lee Updated',
            'last_updated': 2000,
            'home_location': {
              'latitude': 34.1,
              'longitude': -118.4,
              'address_text': '456 Oak Ave',
            },
            'members': [
              {'member_id': 'm1', 'name': 'Maya', 'role': 'child'},
            ],
          },
          timestampMs: 1400,
        ));

        // Org schedule with embedded events.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$sched_1',
          roomId: org.orgId,
          senderId: gateway.userId,
          type: carpoolSchedulesEventType,
          stateKey: 'sched_u12',
          content: {
            'schedule_id': 'sched_u12',
            'title': 'U12 Matches',
            'events': [
              {
                'id': 'ev1',
                'schedule_id': 'sched_u12',
                'title': 'Saturday Match',
                'start_time': 5000,
                'end_time': 8600,
              },
            ],
          },
          timestampMs: 1500,
        ));

        // Drivers, participants, signup, claim, transfer, announcement, checkin.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$drv_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolCircleDriversEventType,
          stateKey: '',
          content: const {
            'drivers': ['@bob:matrix.example.org'],
          },
          timestampMs: 1600,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$part_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolOrgParticipantsEventType,
          stateKey: '@bob:matrix.example.org',
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'participants': [
              {'id': 'op1', 'org_id': org.orgId, 'member_id': 'm1'},
            ],
          },
          timestampMs: 1650,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$su_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolSignupEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'event_timestamp': 5000,
            'member_id': 'm1',
            'role': 'rider',
            'status': 'scheduled',
          },
          timestampMs: 1700,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$cl_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolClaimRideEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'event_timestamp': 5000,
            'passenger_member_id': 'm1',
            'driver_member_id': 'drv_a',
          },
          timestampMs: 1800,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$tr_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolTransferRouteEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'event_timestamp': 5000,
            'from_driver_id': 'drv_a',
            'to_driver_id': 'drv_b',
            'passenger_ids': ['m1'],
          },
          timestampMs: 1900,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$ann_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'org.carpool.announcement',
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'title': 'Bring Water',
            'message': 'Sunny day',
          },
          timestampMs: 2000,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$chk_1',
          roomId: circle.matrixRoomId,
          senderId: '@bob:matrix.example.org',
          type: carpoolCheckinEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': 'sched_u12',
            'schedule_event_timestamp': 5000,
            'event_timestamp': 5100,
            'member_id': 'm1',
            'checkin_type': 'pickup',
            'driver_id': 'drv_b',
          },
          timestampMs: 2100,
        ));

        await _pumpEventLoop();

        final msgs = await dbService.getChatMessages(circle.matrixRoomId);
        expect(msgs, hasLength(1));
        expect(msgs.single.content, 'Leaving in 5 mins');
        expect(await dbService.getChatMessages(grantRoomId), isEmpty);
        expect(await dbService.getChatMessages(gpsRoomId), isEmpty);

        final ingestedFamily = await dbService.getFamily(family.familyRoomId);
        expect(ingestedFamily?.familyName, 'Lee Updated');
        expect(ingestedFamily?.addressText, '456 Oak Ave');
        expect(
          (await dbService.getFamilyMembers(family.familyRoomId)).single.name,
          'Maya',
        );

        expect(await dbService.getIcalEvents('sched_u12'), hasLength(1));
        expect(
          service.potentialDriversForCircle(circle.matrixRoomId),
          {'@bob:matrix.example.org'},
        );
        final participants = await dbService.getOrgParticipants(org.orgId);
        expect(participants.single.circleRoomId, circle.matrixRoomId);

        final signups = await dbService.getSignupsByEvent('sched_u12', 5000);
        expect(signups.single.circleRoomId, circle.matrixRoomId);
        expect(signups.single.claimedByDriverId, 'drv_b');
        expect(signups.single.transferredFromDriverId, 'drv_a');

        final anns = await dbService.getAnnouncements('sched_u12');
        expect(anns.single.circleRoomId, circle.matrixRoomId);
        expect(anns.single.title, 'Bring Water');

        final attendance = await dbService.getAttendanceRecords('sched_u12', 5000);
        expect(attendance.single.circleRoomId, circle.matrixRoomId);
        expect(attendance.single.checkInType, 'pickup');
      },
    );

    test(
      'fires onMemberLeftCircle only for joined members leaving a Circle (not Spaces, family room, grant/gps rooms, or knock rejections)',
      () async {
        final leftEvents = <(String, String)>[];
        service.onMemberLeftCircle = (circleRoomId, userId) async {
          leftEvents.add((circleRoomId, userId));
        };
        service.startSyncIngestion();

        final family = await service.createOrGetFamilySpace('Lee Family');
        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');
        final grantRoomId = await gateway.createRoom(
          name: 'Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
        );
        final gpsRoomId = await gateway.createRoom(
          name: 'GPS',
          roomType: carpoolRouteGpsRoomType,
          enableEncryption: true,
        );

        // Knock rejection on Org Space must NOT trigger hook.
        gateway.seedPendingKnock(org.orgId, '@knocker:matrix.example.org');
        await service.rejectKnock(org.orgId, '@knocker:matrix.example.org');

        // Leaving Family Room, Grants Room, GPS Room must NOT trigger hook.
        await gateway.joinRoomAs('@u1:matrix.example.org', family.familyRoomId);
        await gateway.kick(family.familyRoomId, '@u1:matrix.example.org');
        await gateway.joinRoomAs('@u1:matrix.example.org', grantRoomId);
        await gateway.kick(grantRoomId, '@u1:matrix.example.org');
        await gateway.joinRoomAs('@u1:matrix.example.org', gpsRoomId);
        await gateway.kick(gpsRoomId, '@u1:matrix.example.org');

        // Leaving Circle MUST trigger hook.
        await gateway.joinRoomAs('@driver:matrix.example.org', circle.matrixRoomId);
        await gateway.kick(circle.matrixRoomId, '@driver:matrix.example.org');
        await _pumpEventLoop();

        expect(leftEvents, [(circle.matrixRoomId, '@driver:matrix.example.org')]);
      },
    );

    test(
      'ignores spoofed org.carpool.organization and org.carpool.schedules so onMemberLeftCircle stays active',
      () async {
        final leftEvents = <(String, String)>[];
        service.onMemberLeftCircle = (circleRoomId, userId) async {
          leftEvents.add((circleRoomId, userId));
        };
        service.startSyncIngestion();

        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');

        // Spoofed org metadata (both timeline and state) inside a Circle room.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$spoof_org_tl',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolOrganizationType,
          stateKey: null,
          content: const {'name': 'Fake Org Timeline'},
          timestampMs: 1000,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$spoof_org_state',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolOrganizationType,
          stateKey: '',
          content: const {'name': 'Fake Org State'},
          timestampMs: 1100,
        ));

        // Spoofed schedules (non-state timeline on Org Space, and state on Circle room).
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$spoof_sched_tl',
          roomId: org.orgId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolSchedulesEventType,
          stateKey: null,
          content: {
            'schedule_id': 'spoof_tl',
            'title': 'Spoofed Timeline',
            'events': [
              {
                'id': 'sp1',
                'schedule_id': 'spoof_tl',
                'title': 'Bad Event',
                'start_time': 1000,
                'end_time': 2000,
              },
            ],
          },
          timestampMs: 1200,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$spoof_sched_circle',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolSchedulesEventType,
          stateKey: 'spoof_circle',
          content: {
            'schedule_id': 'spoof_circle',
            'title': 'Spoofed Circle',
            'events': [
              {
                'id': 'sp2',
                'schedule_id': 'spoof_circle',
                'title': 'Bad Event 2',
                'start_time': 1000,
                'end_time': 2000,
              },
            ],
          },
          timestampMs: 1300,
        ));

        await gateway.joinRoomAs('@driver:matrix.example.org', circle.matrixRoomId);
        await gateway.kick(circle.matrixRoomId, '@driver:matrix.example.org');
        await _pumpEventLoop();

        expect(await dbService.getOrganization(circle.matrixRoomId), isNull);
        expect(await dbService.getIcalEvents('spoof_tl'), isEmpty);
        expect(await dbService.getIcalEvents('spoof_circle'), isEmpty);
        expect(leftEvents, [(circle.matrixRoomId, '@driver:matrix.example.org')]);
      },
    );

    test(
      'enforces room types for child invites, family profile/location writes & ingestion, and stale profile regression guard',
      () async {
        service.startSyncIngestion();
        final family = await service.createOrGetFamilySpace('Lee Family');
        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');
        final grantRoomId = await gateway.createRoom(
          name: 'Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
        );

        // Child invite must reject pii_grant rooms as well as Circle rooms.
        await expectLater(
          service.inviteFamilyMember(
            familySpaceId: service.activeFamilySpaceId!,
            familyRoomId: grantRoomId,
            userId: '@kid:matrix.example.org',
            isParent: false,
          ),
          throwsA(isA<ArgumentError>()),
        );
        await expectLater(
          service.inviteFamilyMember(
            familySpaceId: service.activeFamilySpaceId!,
            familyRoomId: circle.matrixRoomId,
            userId: '@kid:matrix.example.org',
            isParent: false,
          ),
          throwsA(isA<ArgumentError>()),
        );

        // saveFamilyProfile and sendFamilyLocation must reject an encrypted Circle room.
        final fakeCircleFamily = Family(
          familyRoomId: circle.matrixRoomId,
          familyName: 'Leaked',
          latitude: 1.0,
          longitude: 2.0,
          addressText: 'Secret Rd',
          lastUpdated: 3000,
        );
        await expectLater(
          service.saveFamilyProfile(fakeCircleFamily, const []),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          service.sendFamilyLocation(circle.matrixRoomId, 1.0, 2.0),
          throwsA(isA<StateError>()),
        );

        // Ingesting org.carpool.family.profile from an encrypted Circle room is ignored.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$fam_circle',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolFamilyProfileEventType,
          stateKey: null,
          content: const {
            'family_name': 'Spoofed Circle Family',
            'last_updated': 5000,
            'home_location': {'latitude': 0.0, 'longitude': 0.0, 'address_text': 'X'},
          },
          timestampMs: 5000,
        ));

        // Newer profile followed by stale older event must NOT regress cached Family.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$fam_new',
          roomId: family.familyRoomId,
          senderId: gateway.userId,
          type: carpoolFamilyProfileEventType,
          stateKey: null,
          content: const {
            'family_name': 'Lee Current',
            'last_updated': 4000,
            'home_location': {
              'latitude': 34.2,
              'longitude': -118.5,
              'address_text': '789 Pine St',
            },
            'members': [
              {'member_id': 'c1', 'name': 'Current Kid', 'role': 'child'},
            ],
          },
          timestampMs: 4000,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$fam_stale',
          roomId: family.familyRoomId,
          senderId: gateway.userId,
          type: carpoolFamilyProfileEventType,
          stateKey: null,
          content: const {
            'family_name': 'Lee Stale',
            'last_updated': 2000,
            'home_location': {
              'latitude': 0.0,
              'longitude': 0.0,
              'address_text': 'Old St',
            },
            'members': [
              {'member_id': 'c1', 'name': 'Stale Kid', 'role': 'child'},
            ],
          },
          timestampMs: 2000,
        ));
        await _pumpEventLoop();

        expect(await dbService.getFamily(circle.matrixRoomId), isNull);
        final cached = await dbService.getFamily(family.familyRoomId);
        expect(cached?.familyName, 'Lee Current');
        expect(cached?.addressText, '789 Pine St');
        expect(
          (await dbService.getFamilyMembers(family.familyRoomId)).single.name,
          'Current Kid',
        );
      },
    );

    test(
      'syncIcalUrlOnDemand skips recordIcalFeedSynced when PL < 50 or count == 0',
      () async {
        final org = await service.createOrganization('Lincoln Soccer', '');

        // PL < 50 must NOT record shared org.carpool.ical_lock.
        await gateway.setPowerLevel(org.orgId, gateway.userId, 0);
        final countLowPl = await service.syncIcalUrlOnDemand(
          orgSpaceId: org.orgId,
          scheduleId: 'sched-low',
          feedUrl: 'https://calendar.example.org/team.ics',
        );
        expect(countLowPl, 2);
        expect(
          await gateway.getRoomState(
            org.orgId,
            carpoolIcalLockEventType,
            stateKey: 'sched-low',
          ),
          isNull,
        );

        // PL >= 50 with empty calendar (count == 0) must NOT record lock.
        await gateway.setPowerLevel(org.orgId, gateway.userId, 50);
        final emptyService = CarpoolMatrixService(
          gateway: gateway,
          dbService: dbService,
          httpClient: MockClient(
            (_) async => http.Response('BEGIN:VCALENDAR\nEND:VCALENDAR', 200),
          ),
        );
        addTearDown(emptyService.dispose);
        final countEmpty = await emptyService.syncIcalUrlOnDemand(
          orgSpaceId: org.orgId,
          scheduleId: 'sched-empty',
          feedUrl: 'https://calendar.example.org/empty.ics',
        );
        expect(countEmpty, 0);
        expect(
          await gateway.getRoomState(
            org.orgId,
            carpoolIcalLockEventType,
            stateKey: 'sched-empty',
          ),
          isNull,
        );
      },
    );

    test(
      'ignores mismatched circle_room_id, non-state drivers/participants, spoofed org_id, and fails closed on unknown room types for chat',
      () async {
        service.startSyncIngestion();
        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');

        // Non-state org.carpool.circle.drivers and org_participants must be ignored.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$drv_tl',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolCircleDriversEventType,
          stateKey: null,
          content: const {'drivers': ['@attacker:matrix.example.org']},
          timestampMs: 1000,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$part_tl',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolOrgParticipantsEventType,
          stateKey: null,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'participants': [
              {'id': 'bad_p', 'org_id': org.orgId, 'member_id': 'bad'},
            ],
          },
          timestampMs: 1050,
        ));
        // Spoofed org_id inside state org_participants must be ignored.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$part_spoof_org',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolOrgParticipantsEventType,
          stateKey: '@attacker:matrix.example.org',
          content: {
            'circle_room_id': circle.matrixRoomId,
            'participants': [
              {'id': 'spoof_p', 'org_id': '!other_org:matrix.example.org', 'member_id': 'x'},
            ],
          },
          timestampMs: 1075,
        ));

        // Mismatched circle_room_id on Circle timeline events must be ignored.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$su_mismatch',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolSignupEventType,
          content: const {
            'circle_room_id': '!other_circle:matrix.example.org',
            'schedule_id': 'sched_mismatch',
            'event_timestamp': 9000,
            'member_id': 'm_bad',
            'role': 'rider',
            'status': 'scheduled',
          },
          timestampMs: 1100,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$ann_mismatch',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolScheduleAnnouncementEventType,
          content: const {
            'circle_room_id': '!other_circle:matrix.example.org',
            'schedule_id': 'sched_mismatch',
            'title': 'Bad Ann',
            'message': 'Spoofed',
          },
          timestampMs: 1150,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$chk_mismatch',
          roomId: circle.matrixRoomId,
          senderId: '@attacker:matrix.example.org',
          type: carpoolCheckinEventType,
          content: const {
            'circle_room_id': '!other_circle:matrix.example.org',
            'schedule_id': 'sched_mismatch',
            'schedule_event_timestamp': 9000,
            'member_id': 'm_bad',
            'checkin_type': 'pickup',
          },
          timestampMs: 1200,
        ));

        // Unknown / unregistered room type must fail closed for m.room.message.
        final untypedRoomId = await gateway.createRoom(
          name: 'Untyped',
          enableEncryption: true,
        );
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_untyped',
          roomId: untypedRoomId,
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'Should be dropped'},
          timestampMs: 1300,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$msg_unknown',
          roomId: '!unregistered:matrix.example.org',
          senderId: '@bob:matrix.example.org',
          type: 'm.room.message',
          content: const {'msgtype': 'm.text', 'body': 'Also dropped'},
          timestampMs: 1350,
        ));
        await _pumpEventLoop();

        expect(service.potentialDriversForCircle(circle.matrixRoomId), isEmpty);
        expect(await dbService.getOrgParticipants(org.orgId), isEmpty);
        expect(await dbService.getSignupsByEvent('sched_mismatch', 9000), isEmpty);
        expect(await dbService.getAnnouncements('sched_mismatch'), isEmpty);
        expect(await dbService.getAttendanceRecords('sched_mismatch', 9000), isEmpty);
        expect(await dbService.getChatMessages(untypedRoomId), isEmpty);
        expect(
          await dbService.getChatMessages('!unregistered:matrix.example.org'),
          isEmpty,
        );
      },
    );

    test(
      'does not write local SQLite when remote send fails in saveFamilyProfile, claimPassengerRide, or transferRouteSegment',
      () async {
        final family = await service.createOrGetFamilySpace('Lee Family');
        final org = await service.createOrganization('Westside AYSO', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');

        await service.sendSignup(
          circleRoomId: circle.matrixRoomId,
          scheduleId: org.orgId,
          memberId: 'child_1',
          role: 'rider',
          status: 'scheduled',
          eventTimestamp: 7000,
        );

        gateway.failSendsOffline = true;
        await expectLater(
          service.saveFamilyProfile(
            Family(
              familyRoomId: family.familyRoomId,
              familyName: 'Should Not Save',
              latitude: 9.0,
              longitude: 9.0,
              addressText: 'Ghost St',
              lastUpdated: 9999,
            ),
            const [],
          ),
          throwsA(isA<Exception>()),
        );
        await expectLater(
          service.claimPassengerRide(
            circleRoomId: circle.matrixRoomId,
            scheduleId: org.orgId,
            eventTimestamp: 7000,
            passengerMemberId: 'child_1',
            driverMemberId: 'drv_a',
          ),
          throwsA(isA<Exception>()),
        );
        await expectLater(
          service.transferRouteSegment(
            circleRoomId: circle.matrixRoomId,
            scheduleId: org.orgId,
            eventTimestamp: 7000,
            fromDriverId: 'drv_a',
            toDriverId: 'drv_b',
            passengerMemberIds: ['child_1'],
          ),
          throwsA(isA<Exception>()),
        );
        gateway.failSendsOffline = false;

        expect((await dbService.getFamily(family.familyRoomId))?.familyName, 'Lee Family');
        final signup = (await dbService.getSignupsByEvent(org.orgId, 7000)).single;
        expect(signup.status, 'scheduled');
        expect(signup.claimedByDriverId, isEmpty);
        expect(signup.transferredFromDriverId, isEmpty);
      },
    );

    test(
      'hydrateActiveFamilyRoom restores activeFamilyRoomId/SpaceId on restart without creating rooms or borrowing unrelated cached families',
      () async {
        final createdFamily = await service.createOrGetFamilySpace('Lee Family');
        final createdSpaceId = service.activeFamilySpaceId;

        // Simulate app restart with fresh CarpoolMatrixService instance.
        final restartedService = CarpoolMatrixService(
          gateway: gateway,
          dbService: dbService,
        );
        addTearDown(restartedService.dispose);
        expect(restartedService.activeFamilyRoomId, isNull);
        expect(restartedService.activeFamilySpaceId, isNull);

        restartedService.startSyncIngestion();
        final hydrated = await restartedService.hydrateActiveFamilyRoom();
        expect(hydrated, createdFamily.familyRoomId);
        expect(restartedService.activeFamilyRoomId, createdFamily.familyRoomId);
        expect(restartedService.activeFamilySpaceId, createdSpaceId);

        // Fresh gateway with only an unrelated cached_families row must stay null.
        final isolatedGateway = FakeMatrixGateway();
        await isolatedGateway.loginPassword(
          username: '@new:matrix.example.org',
          password: 'pw',
          homeserverUrl: 'https://matrix.example.org',
        );
        final isolatedDb = DatabaseService();
        await isolatedDb.initDatabase(inMemoryPath: inMemoryDatabasePath);
        await isolatedDb.insertFamily(Family(
          familyRoomId: '!unrelated:matrix.example.org',
          familyName: 'Other Family',
          latitude: 1.0,
          longitude: 2.0,
          addressText: 'Elsewhere',
          lastUpdated: 0,
        ));
        final isolatedService = CarpoolMatrixService(
          gateway: isolatedGateway,
          dbService: isolatedDb,
        );
        addTearDown(() async {
          isolatedService.dispose();
          isolatedGateway.dispose();
          await isolatedDb.db.close();
        });
        expect(await isolatedService.hydrateActiveFamilyRoom(), isNull);
        expect(isolatedService.activeFamilyRoomId, isNull);
      },
    );

    test(
      'sendSignup, signup ingestion, claim, and transfer persist authoritative ownerUserId',
      () async {
        service.startSyncIngestion();
        final org = await service.createOrganization('Owner MXID Org', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U10', '');

        final sent = await service.sendSignup(
          circleRoomId: circle.matrixRoomId,
          scheduleId: org.orgId,
          memberId: 'member_self_1',
          role: 'driver',
          status: 'scheduled',
          eventTimestamp: 9000,
        );
        expect(sent.ownerUserId, gateway.userId);
        final storedSent = (await dbService.getSignupsByEvent(org.orgId, 9000))
            .singleWhere((s) => s.memberId == 'member_self_1');
        expect(storedSent.ownerUserId, gateway.userId);

        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$su_ext_owner',
          roomId: circle.matrixRoomId,
          senderId: '@otherparent:matrix.example.org',
          type: carpoolSignupEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': org.orgId,
            'member_id': 'member_456',
            'owner_user_id': '@spoofed:matrix.example.org',
            'role': 'rider',
            'status': 'requested',
            'event_timestamp': 9000,
          },
          timestampMs: 9001,
        ));
        await _pumpEventLoop();

        var ext = (await dbService.getSignupsByEvent(org.orgId, 9000))
            .singleWhere((s) => s.memberId == 'member_456');
        expect(ext.ownerUserId, '@otherparent:matrix.example.org');

        await service.claimPassengerRide(
          circleRoomId: circle.matrixRoomId,
          scheduleId: org.orgId,
          eventTimestamp: 9000,
          passengerMemberId: 'member_456',
          driverMemberId: 'member_self_1',
        );
        ext = (await dbService.getSignupsByEvent(org.orgId, 9000))
            .singleWhere((s) => s.memberId == 'member_456');
        expect(ext.ownerUserId, '@otherparent:matrix.example.org');

        await service.transferRouteSegment(
          circleRoomId: circle.matrixRoomId,
          scheduleId: org.orgId,
          eventTimestamp: 9000,
          fromDriverId: 'member_self_1',
          toDriverId: 'member_backup',
          passengerMemberIds: const ['member_456'],
        );
        ext = (await dbService.getSignupsByEvent(org.orgId, 9000))
            .singleWhere((s) => s.memberId == 'member_456');
        expect(ext.ownerUserId, '@otherparent:matrix.example.org');
      },
    );

    test(
      'empty .ics import does not wipe shared org.carpool.schedules and incoming org.carpool.alert persists as urgent announcement',
      () async {
        service.startSyncIngestion();
        final org = await service.createOrganization('Alert & ICS Org', '');
        final circle = await service.createCircleForOrg(org.orgId, 'U12', '');

        const validIcs = 'BEGIN:VCALENDAR\r\n'
            'BEGIN:VEVENT\r\n'
            'UID:evt-1\r\n'
            'SUMMARY:Practice\r\n'
            'DTSTART:20270110T160000Z\r\n'
            'DTEND:20270110T170000Z\r\n'
            'END:VEVENT\r\n'
            'END:VCALENDAR\r\n';
        expect(
          await service.importIcsContent(
            orgSpaceId: org.orgId,
            scheduleId: org.orgId,
            icsContent: validIcs,
          ),
          1,
        );
        final beforeEmpty = await gateway.getRoomState(
          org.orgId,
          carpoolSchedulesEventType,
          stateKey: org.orgId,
        );
        expect((beforeEmpty?['events'] as List), hasLength(1));

        // Importing corrupt/empty .ics must NOT overwrite shared state.
        expect(
          await service.importIcsContent(
            orgSpaceId: org.orgId,
            scheduleId: org.orgId,
            icsContent: 'NOT A VALID ICS FILE',
          ),
          0,
        );
        final afterEmpty = await gateway.getRoomState(
          org.orgId,
          carpoolSchedulesEventType,
          stateKey: org.orgId,
        );
        expect((afterEmpty?['events'] as List), hasLength(1));

        // Incoming org.carpool.alert persists to cached_announcements as urgent.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$alert_delay_1',
          roomId: circle.matrixRoomId,
          senderId: '@driver2:matrix.example.org',
          type: carpoolAlertEventType,
          content: {
            'circle_room_id': circle.matrixRoomId,
            'schedule_id': org.orgId,
            'event_timestamp': 55555,
            'alert_type': 'delay_10m',
            'message': 'Driver reported a 10-minute traffic delay.',
          },
          timestampMs: 55555,
        ));
        await _pumpEventLoop();

        final anns = await dbService.getAnnouncements(org.orgId);
        expect(anns, hasLength(1));
        expect(anns.single.circleRoomId, circle.matrixRoomId);
        expect(anns.single.isUrgent, isTrue);
        expect(anns.single.message, contains('10-minute traffic delay'));
      },
    );

    test('createOrGetFamilySpace links orphan family_room via setSpaceChild', () async {
      final spaceId = await gateway.createRoom(
        name: 'Orphan Family Space',
        isSpace: true,
        roomType: carpoolFamilySpaceType,
        joinRule: 'invite',
      );
      final orphanRoomId = await gateway.createRoom(
        name: 'Orphan Family Room',
        roomType: carpoolFamilyRoomType,
        joinRule: 'invite',
        enableEncryption: true,
      );
      expect(gateway.spaceChildrenOf(spaceId), isNot(contains(orphanRoomId)));

      final fam = await service.createOrGetFamilySpace('Orphan');
      expect(fam.familyRoomId, orphanRoomId);
      expect(gateway.spaceChildrenOf(spaceId), contains(orphanRoomId));
    });
  });
}

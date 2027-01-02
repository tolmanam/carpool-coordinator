import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/models/models.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('DatabaseService Tests', () {
    late DatabaseService dbService;

    setUp(() async {
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
    });

    test('Insert and retrieve family and family members keyed by familyRoomId', () async {
      final family = Family(
        familyRoomId: '!fam_connor:matrix.org',
        familyName: 'The Connor Family',
        latitude: 34.0194,
        longitude: -118.4912,
        addressText: '734 Ocean Avenue',
        lastUpdated: 1698391800000,
      );

      await dbService.insertFamily(family);
      final fetchedFamily = await dbService.getFamily('!fam_connor:matrix.org');

      expect(fetchedFamily, isNotNull);
      expect(fetchedFamily!.familyRoomId, equals('!fam_connor:matrix.org'));
      expect(fetchedFamily.familyName, equals('The Connor Family'));

      final member = FamilyMember(
        memberId: 'mem_1',
        familyRoomId: '!fam_connor:matrix.org',
        name: 'John Connor',
        role: 'child',
        isAdult: false,
        canDrive: false,
        email: 'john@example.com',
        phone: '555-0199',
        emergencyContact: 'Sarah Connor',
      );

      await dbService.insertFamilyMember(member);
      final members = await dbService.getFamilyMembers('!fam_connor:matrix.org');

      expect(members.length, equals(1));
      expect(members.first.familyRoomId, equals('!fam_connor:matrix.org'));
      expect(members.first.name, equals('John Connor'));
      expect(members.first.isAdult, isFalse);
      expect(members.first.email, equals('john@example.com'));
    });

    test('Organization omits locationPrivacyEnforced and circles/participants persist circleRoomId', () async {
      final org = Organization(
        orgId: '!org_space:matrix.org',
        name: 'Westside Gymnastics',
        icalFeedUrl: 'https://example.com/gymnastics.ics',
      );
      expect(org.toMap().containsKey('location_privacy_enforced'), isFalse);
      await dbService.insertOrganization(org);

      final tableInfo = await dbService.db.rawQuery('PRAGMA table_info(cached_organizations)');
      final columnNames = tableInfo.map((row) => row['name'] as String).toList();
      expect(columnNames, isNot(contains('location_privacy_enforced')));

      final fetchedOrg = await dbService.getOrganization('!org_space:matrix.org');
      expect(fetchedOrg, isNotNull);
      expect(fetchedOrg!.name, equals('Westside Gymnastics'));

      final circle = CarpoolCircle(
        circleId: 'circle_1',
        orgId: '!org_space:matrix.org',
        name: 'Tuesday Carpool Circle',
        matrixRoomId: '!circle_1:matrix.org',
      );
      await dbService.insertCarpoolCircle(circle);

      final circles = await dbService.getCarpoolCircles('!org_space:matrix.org');
      expect(circles.length, equals(1));
      expect(circles.first.name, equals('Tuesday Carpool Circle'));

      final participant = OrganizationParticipant(
        id: 'p_1',
        orgId: '!org_space:matrix.org',
        memberId: 'mem_1',
        circleId: 'circle_1',
        circleRoomId: '!circle_1:matrix.org',
      );
      await dbService.insertOrgParticipant(participant);

      final participants = await dbService.getOrgParticipants('!org_space:matrix.org');
      expect(participants.length, equals(1));
      expect(participants.first.memberId, equals('mem_1'));
      expect(participants.first.circleRoomId, equals('!circle_1:matrix.org'));

      final chatMsg = ChatMessage(
        id: 'msg_1',
        roomId: '!circle_1:matrix.org',
        senderId: '@alice:matrix.org',
        senderName: 'Alice',
        content: 'Hi everyone!',
        timestamp: 1698391800000,
      );
      await dbService.insertChatMessage(chatMsg);

      final msgs = await dbService.getChatMessages('!circle_1:matrix.org');
      expect(msgs.length, equals(1));
      expect(msgs.first.content, equals('Hi everyone!'));
    });

    test('getSignupsByEvent returns only signups for matching scheduleId and eventTimestamp with circleRoomId', () async {
      final ts1 = 1700000000000;
      final ts2 = 1700000001000;
      await dbService.insertSignup(Signup(
        id: 'a',
        scheduleId: 'sched1',
        circleRoomId: '!circle_1:matrix.org',
        eventTimestamp: ts1,
        memberId: 'm1',
        ownerUserId: '@driver:matrix.org',
        role: 'driver',
        status: 'scheduled',
      ));
      await dbService.insertSignup(Signup(
        id: 'b',
        scheduleId: 'sched1',
        circleRoomId: '!circle_1:matrix.org',
        eventTimestamp: ts2,
        memberId: 'm2',
        role: 'rider',
        status: 'scheduled',
      ));
      await dbService.insertSignup(Signup(
        id: 'c',
        scheduleId: 'sched2',
        circleRoomId: '!circle_2:matrix.org',
        eventTimestamp: ts1,
        memberId: 'm3',
        role: 'rider',
        status: 'scheduled',
      ));

      final results = await dbService.getSignupsByEvent('sched1', ts1);
      expect(results.length, equals(1));
      expect(results.first.memberId, equals('m1'));
      expect(results.first.ownerUserId, equals('@driver:matrix.org'));
      expect(results.first.circleRoomId, equals('!circle_1:matrix.org'));

      final ts2Results = await dbService.getSignupsByEvent('sched1', ts2);
      expect(ts2Results.single.ownerUserId, isEmpty);
    });

    test('AttendanceRecord and Announcement round-trip with circleRoomId', () async {
      await dbService.insertAttendanceRecord(AttendanceRecord(
        id: 'att_1',
        scheduleId: 'sched_1',
        circleRoomId: '!circle_1:matrix.org',
        eventTimestamp: 1000,
        memberId: 'child_1',
        checkInType: 'pickup',
        timestamp: 1050,
        driverId: '@driver:matrix.org',
      ));
      final attendance = await dbService.getAttendanceRecords('sched_1', 1000);
      expect(attendance.length, equals(1));
      expect(attendance.first.circleRoomId, equals('!circle_1:matrix.org'));

      await dbService.insertAnnouncement(Announcement(
        id: 'ann_1',
        scheduleId: 'sched_1',
        circleRoomId: '!circle_1:matrix.org',
        title: 'Running late',
        message: '5 minutes behind',
        isUrgent: true,
        timestamp: 2000,
      ));
      final announcements = await dbService.getAnnouncements('sched_1');
      expect(announcements.length, equals(1));
      expect(announcements.first.circleRoomId, equals('!circle_1:matrix.org'));
    });

    test('Insert and retrieve schedule and signups', () async {
      final schedule = Schedule(
        scheduleId: 'sched_soccer',
        title: 'Westside Soccer',
        icalFeedUrl: 'https://example.com/feed.ics',
        latitude: 34.0415,
        longitude: -118.4520,
        addressText: 'Clover Park Field 2',
      );

      await dbService.insertSchedule(schedule);
      final schedules = await dbService.getSchedules();

      expect(schedules.length, equals(1));
      expect(schedules.first.title, equals('Westside Soccer'));

      final signup = Signup(
        id: 'signup_1',
        scheduleId: 'sched_soccer',
        circleRoomId: '!circle_soccer:matrix.org',
        eventTimestamp: 1698393600000,
        memberId: 'mem_1',
        role: 'rider',
        status: 'scheduled',
      );

      await dbService.insertSignup(signup);
      final signups = await dbService.getSignups('sched_soccer');

      expect(signups.length, equals(1));
      expect(signups.first.role, equals('rider'));
      expect(signups.first.circleRoomId, equals('!circle_soccer:matrix.org'));
    });

    test('Foreign key cascades delete child records when parent rows are deleted', () async {
      await dbService.insertFamily(Family(
        familyRoomId: '!fam_alice:matrix.org',
        familyName: 'Alice Family',
        latitude: 34.0,
        longitude: -118.0,
        addressText: '1 Main St',
        lastUpdated: 0,
      ));
      await dbService.insertFamilyMember(FamilyMember(
        memberId: 'mem_cascade',
        familyRoomId: '!fam_alice:matrix.org',
        name: 'Child A',
        role: 'child',
      ));
      await dbService.insertOrganization(Organization(
        orgId: 'org_cascade',
        name: 'Cascade Org',
        icalFeedUrl: '',
      ));
      await dbService.insertCarpoolCircle(CarpoolCircle(
        circleId: 'circle_cascade',
        orgId: 'org_cascade',
        name: 'Cascade Circle',
      ));

      await dbService.db.delete(
        'cached_families',
        where: 'family_room_id = ?',
        whereArgs: ['!fam_alice:matrix.org'],
      );
      expect(await dbService.getFamilyMembers('!fam_alice:matrix.org'), isEmpty);

      await dbService.deleteOrganization('org_cascade');
      expect(await dbService.getCarpoolCircles('org_cascade'), isEmpty);
    });

    test('ConsentedPiiRecord persists isolated from cached_families and supports grant replacement and revocation', () async {
      const familyRoomId = '!fam_bob:matrix.org';
      const circleRoomId = '!circle_1:matrix.org';
      const otherCircleRoomId = '!circle_2:matrix.org';
      const driverUserId = '@driver1:matrix.org';
      const otherDriverUserId = '@driver2:matrix.org';

      // Verify PK columns on consented_pii_cache
      final piiTableInfo = await dbService.db.rawQuery('PRAGMA table_info(consented_pii_cache)');
      final pkCols = piiTableInfo
          .where((row) => (row['pk'] as int? ?? 0) > 0)
          .toList()
        ..sort((a, b) => (a['pk'] as int).compareTo(b['pk'] as int));
      expect(
        pkCols.map((row) => row['name'] as String).toList(),
        equals(['family_room_id', 'circle_room_id', 'member_id', 'driver_user_id']),
      );

      // Upsert into consented_pii_cache without any matching row in cached_families
      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        memberId: 'child_a',
        driverUserId: driverUserId,
        grantedFields: {PiiField.addressCoords, PiiField.medicalNotes},
        addressText: '123 Maple St',
        latitude: 34.1001,
        longitude: -118.2002,
        custodyScheduleJson: '{"1":{"address":"123 Maple St"}}',
        medicalNotes: 'Peanut allergy (EpiPen)',
        emergencyContact: 'Should not be stored',
        updatedAt: 1000,
      ));
      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        memberId: 'child_b',
        driverUserId: driverUserId,
        grantedFields: {PiiField.emergencyContact},
        addressText: 'Should not be stored',
        latitude: 99.0,
        longitude: 99.0,
        emergencyContact: 'Bob 555-0100',
        updatedAt: 1000,
      ));
      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        memberId: 'child_a',
        driverUserId: otherDriverUserId,
        grantedFields: {PiiField.addressCoords},
        addressText: '123 Maple St',
        latitude: 34.1001,
        longitude: -118.2002,
        updatedAt: 1000,
      ));
      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: familyRoomId,
        circleRoomId: otherCircleRoomId,
        memberId: 'child_a',
        driverUserId: driverUserId,
        grantedFields: {PiiField.addressCoords},
        addressText: '123 Maple St',
        latitude: 34.1001,
        longitude: -118.2002,
        updatedAt: 1000,
      ));

      expect(await dbService.getFamily(familyRoomId), isNull);
      expect(await dbService.getFamilyMembers(familyRoomId), isEmpty);

      final childAForDriver1 = await dbService.getConsentedPii(
        circleRoomId: circleRoomId,
        memberId: 'child_a',
        driverUserId: driverUserId,
      );
      expect(childAForDriver1, isNotNull);
      expect(childAForDriver1!.grantedFields, equals({PiiField.addressCoords, PiiField.medicalNotes}));
      expect(childAForDriver1.addressText, equals('123 Maple St'));
      expect(childAForDriver1.medicalNotes, equals('Peanut allergy (EpiPen)'));
      expect(childAForDriver1.emergencyContact, isEmpty);

      final childBForDriver1 = await dbService.getConsentedPii(
        circleRoomId: circleRoomId,
        memberId: 'child_b',
        driverUserId: driverUserId,
      );
      expect(childBForDriver1, isNotNull);
      expect(childBForDriver1!.addressText, isEmpty);
      expect(childBForDriver1.latitude, isNull);
      expect(childBForDriver1.longitude, isNull);
      expect(childBForDriver1.emergencyContact, equals('Bob 555-0100'));

      // Replace grant for (familyRoomId, circleRoomId, driverUserId):
      // drops medicalNotes on child_a and removes child_b completely.
      await dbService.replaceConsentedPiiForGrant(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
        records: [
          ConsentedPiiRecord(
            familyRoomId: familyRoomId,
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driverUserId,
            grantedFields: {PiiField.addressCoords},
            addressText: '123 Maple St',
            latitude: 34.1001,
            longitude: -118.2002,
            medicalNotes: 'Peanut allergy (EpiPen)', // must be dropped
            updatedAt: 2000,
          ),
        ],
      );

      final updatedChildA = await dbService.getConsentedPii(
        circleRoomId: circleRoomId,
        memberId: 'child_a',
        driverUserId: driverUserId,
      );
      expect(updatedChildA, isNotNull);
      expect(updatedChildA!.grantedFields, equals({PiiField.addressCoords}));
      expect(updatedChildA.medicalNotes, isEmpty);
      expect(
        await dbService.getConsentedPii(
          circleRoomId: circleRoomId,
          memberId: 'child_b',
          driverUserId: driverUserId,
        ),
        isNull,
      );

      // Other driver in same circle is untouched
      expect(
        await dbService.getConsentedPii(
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: otherDriverUserId,
        ),
        isNotNull,
      );

      // deleteConsentedPiiForGrant removes only targeted grant
      await dbService.deleteConsentedPiiForGrant(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
      );
      final remainingInCircle = await dbService.getConsentedPiiForCircle(circleRoomId);
      expect(remainingInCircle.length, equals(1));
      expect(remainingInCircle.first.driverUserId, equals(otherDriverUserId));

      // deleteConsentedPiiForCircle removes only that circle
      await dbService.deleteConsentedPiiForCircle(circleRoomId);
      expect(await dbService.getConsentedPiiForCircle(circleRoomId), isEmpty);
      expect(await dbService.getConsentedPiiForCircle(otherCircleRoomId), hasLength(1));

      // Ownership guard: a foreign (grantRoomId, senderId) cannot overwrite or delete existing rows
      await dbService.replaceConsentedPiiForGrant(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
        grantRoomId: '!victim_grant:matrix.org',
        senderId: '@victim:matrix.org',
        records: [
          ConsentedPiiRecord(
            familyRoomId: familyRoomId,
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driverUserId,
            grantedFields: {PiiField.addressCoords},
            addressText: '123 Maple St',
            updatedAt: 100,
          ),
        ],
      );
      final rejected = await dbService.replaceConsentedPiiForGrant(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
        grantRoomId: '!evil_grant:matrix.org',
        senderId: '@mallory:matrix.org',
        records: [
          ConsentedPiiRecord(
            familyRoomId: familyRoomId,
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driverUserId,
            grantedFields: {PiiField.addressCoords},
            addressText: 'POISONED',
            updatedAt: 9999,
          ),
        ],
      );
      expect(rejected, isFalse);
      await dbService.deleteConsentedPiiForGrant(
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
        grantRoomId: '!evil_grant:matrix.org',
        senderId: '@mallory:matrix.org',
      );
      final preserved = await dbService.getConsentedPii(
        circleRoomId: circleRoomId,
        memberId: 'child_a',
        driverUserId: driverUserId,
      );
      expect(preserved, isNotNull);
      expect(preserved!.addressText, equals('123 Maple St'));
      expect(preserved.grantRoomId, equals('!victim_grant:matrix.org'));
      expect(preserved.senderId, equals('@victim:matrix.org'));
    });

    test('cached_pending_events stores and returns room_id alongside schedule_id', () async {
      await dbService.insertPendingEvent(
        'evt_loc_1',
        'org.carpool.location',
        '!route_room_1:matrix.org',
        'sched_soccer',
        '{"latitude":34.05,"longitude":-118.45}',
      );

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(1));
      expect(pending.first['id'], equals('evt_loc_1'));
      expect(pending.first['event_type'], equals('org.carpool.location'));
      expect(pending.first['room_id'], equals('!route_room_1:matrix.org'));
      expect(pending.first['schedule_id'], equals('sched_soccer'));
      expect(pending.first['payload_json'], equals('{"latitude":34.05,"longitude":-118.45}'));
    });

    test('purgeAllData clears cached domain tables, consented_pii_cache, and local settings', () async {
      await dbService.setSetting('notification_sound', 'Chime');
      await dbService.insertPendingEvent(
        'evt_1',
        'org.carpool.alert',
        '!circle_1:matrix.org',
        'sched_1',
        '{}',
      );
      await dbService.insertAttendanceRecord(AttendanceRecord(
        id: 'att_1',
        scheduleId: 'sched_1',
        circleRoomId: '!circle_1:matrix.org',
        eventTimestamp: 1000,
        memberId: 'm1',
        checkInType: 'pickup',
        timestamp: 1000,
        driverId: 'drv_1',
      ));
      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: '!fam_1:matrix.org',
        circleRoomId: '!circle_1:matrix.org',
        memberId: 'child_1',
        driverUserId: '@driver:matrix.org',
        grantedFields: {PiiField.addressCoords},
        addressText: '1 Main St',
        latitude: 34.0,
        longitude: -118.0,
        updatedAt: 1000,
      ));

      await dbService.purgeAllData();

      expect(await dbService.getSetting('notification_sound'), isNull);
      expect(await dbService.getPendingEvents(), isEmpty);
      expect(await dbService.getAttendanceRecords('sched_1', 1000), isEmpty);
      expect(await dbService.getConsentedPiiForCircle('!circle_1:matrix.org'), isEmpty);
    });
  });
}

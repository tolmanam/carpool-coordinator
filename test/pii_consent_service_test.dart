import 'dart:io';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:carpool_coordinator/services/pii_consent_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

Future<void> _pumpEventLoop() async {
  await Future<void>.delayed(const Duration(milliseconds: 100));
}

Future<void> _seedFamily({
  required DatabaseService db,
  required String familyRoomId,
  String familyName = 'Smith Family',
  String addressText = '123 Maple St',
  double latitude = 34.0194,
  double longitude = -118.4912,
  int lastUpdated = 1000,
  List<FamilyMember>? members,
}) async {
  await db.insertFamily(Family(
    familyRoomId: familyRoomId,
    familyName: familyName,
    latitude: latitude,
    longitude: longitude,
    addressText: addressText,
    lastUpdated: lastUpdated,
  ));
  final effectiveMembers = members ??
      [
        FamilyMember(
          memberId: 'child_a',
          familyRoomId: familyRoomId,
          name: 'Alice Smith',
          role: 'child',
          isAdult: false,
          medicalNotes: 'Peanut allergy',
          emergencyContact: 'Mom 555-0100',
          custodyScheduleJson: '{"1":{"address":"123 Maple St"}}',
        ),
        FamilyMember(
          memberId: 'child_b',
          familyRoomId: familyRoomId,
          name: 'Bob Smith',
          role: 'child',
          isAdult: false,
          medicalNotes: 'Asthma inhaler',
          emergencyContact: 'Dad 555-0101',
          custodyScheduleJson: '{"2":{"address":"456 Oak Ave"}}',
        ),
      ];
  for (final member in effectiveMembers) {
    await db.insertFamilyMember(member);
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const parent1 = '@parent1:example.org';
  const parent2 = '@parent2:example.org';
  const child1 = '@child1:example.org';
  const driver1 = '@driver1:example.org';
  const driver2 = '@driver2:example.org';
  const hs = 'https://matrix.example.org';

  late FakeMatrixGateway gateway;
  late Directory tempDir;
  late int dbSeq;
  late DatabaseService parentDb;
  late PiiConsentService parentService;
  late String familySpaceId;
  late String familyRoomId;
  late String orgSpaceId;
  late String circleRoomId;
  late String otherCircleRoomId;

  Future<DatabaseService> openIsolatedDb(String label) async {
    final db = DatabaseService();
    await db.initDatabase(
      inMemoryPath: '${tempDir.path}/${label}_${dbSeq++}.db',
    );
    return db;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pii_consent_test_');
    dbSeq = 0;

    gateway = FakeMatrixGateway();
    await gateway.loginPassword(
      username: parent1,
      password: 'pw',
      homeserverUrl: hs,
    );
    gateway.addUserDevice(parent1, 'PARENT1_DEV', verified: true);
    gateway.addUserDevice(parent2, 'PARENT2_DEV', verified: true);
    gateway.addUserDevice(driver1, 'DRIVER1_DEV', verified: false);
    gateway.addUserDevice(driver2, 'DRIVER2_DEV', verified: true);

    parentDb = await openIsolatedDb('parent');

    familySpaceId = await gateway.createRoom(
      name: 'Smith Family Space',
      isSpace: true,
      roomType: carpoolFamilySpaceType,
      joinRule: 'invite',
      initialPowerLevels: {
        'users': {parent1: 100, parent2: 100, child1: 0},
        'users_default': 0,
      },
    );
    familyRoomId = await gateway.createRoom(
      name: 'Smith Family',
      roomType: carpoolFamilyRoomType,
      joinRule: 'invite',
      enableEncryption: true,
      initialPowerLevels: {
        'users': {parent1: 100, parent2: 100, child1: 0},
        'users_default': 0,
      },
    );
    await gateway.setSpaceChild(familySpaceId, familyRoomId);
    await gateway.joinRoomAs(parent2, familyRoomId);
    await gateway.joinRoomAs(child1, familyRoomId);
    await gateway.setPowerLevel(familyRoomId, parent2, 100);
    await gateway.setPowerLevel(familyRoomId, child1, 0);

    orgSpaceId = await gateway.createRoom(
      name: 'Westside Soccer',
      isSpace: true,
      roomType: carpoolOrganizationType,
      joinRule: 'knock',
    );
    circleRoomId = await gateway.createRoom(
      name: 'U10 Tuesday Circle',
      roomType: carpoolCircleRoomType,
      joinRule: 'restricted',
      allowRoomIds: [orgSpaceId],
      enableEncryption: true,
    );
    otherCircleRoomId = await gateway.createRoom(
      name: 'U12 Thursday Circle',
      roomType: carpoolCircleRoomType,
      joinRule: 'restricted',
      allowRoomIds: [orgSpaceId],
      enableEncryption: true,
    );
    await gateway.setSpaceChild(orgSpaceId, circleRoomId);
    await gateway.setSpaceChild(orgSpaceId, otherCircleRoomId);

    await _seedFamily(db: parentDb, familyRoomId: familyRoomId);

    parentService = PiiConsentService(
      gateway: gateway,
      dbService: parentDb,
    );
  });

  tearDown(() async {
    parentService.dispose();
    gateway.dispose();
    await parentDb.db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<DatabaseService> switchToUser(String userId) async {
    final session = gateway.userDevices[userId]?.keys.first ?? 'DEV_SWITCH';
    gateway.seedRestorableSession(
      userId: userId,
      homeserver: hs,
      deviceId: session,
    );
    await gateway.restoreSession();
    return openIsolatedDb(userId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_'));
  }

  Future<void> restoreParent() async {
    gateway.seedRestorableSession(
      userId: parent1,
      homeserver: hs,
      deviceId: 'PARENT1_DEV',
    );
    await gateway.restoreSession();
  }

  group('Family Grants Subspace & Space Isolation', () {
    test(
      'ensureFamilyGrantsSubspace creates invite-only parents-only subspace and excludes kids',
      () async {
        final grantsSpaceId =
            await parentService.ensureFamilyGrantsSubspace(familyRoomId);
        final reusedId =
            await parentService.ensureFamilyGrantsSubspace(familyRoomId);

        expect(reusedId, grantsSpaceId);
        expect(await gateway.roomType(grantsSpaceId), carpoolFamilyGrantsSpaceType);

        final joinRules =
            await gateway.getRoomState(grantsSpaceId, 'm.room.join_rules');
        expect(joinRules?['join_rule'], 'invite');

        // Co-parent (PL 100) is invited with PL 100; child (PL 0) is excluded.
        expect(await gateway.getPowerLevel(grantsSpaceId, parent1), 100);
        expect(await gateway.getPowerLevel(grantsSpaceId, parent2), 100);
        expect(await gateway.getPowerLevel(grantsSpaceId, child1), 0);

        // Verify child1 has no invite/join membership in grants subspace.
        final childDb = await switchToUser(child1);
        final childRooms =
            await gateway.listRooms(memberships: const ['join', 'invite']);
        expect(childRooms.any((r) => r.roomId == grantsSpaceId), isFalse);
        await childDb.db.close();
        await restoreParent();

        final parent2Db = await switchToUser(parent2);
        final parent2Rooms =
            await gateway.listRooms(memberships: const ['join', 'invite']);
        expect(
          parent2Rooms.any(
            (r) => r.roomId == grantsSpaceId && r.membership == 'invite',
          ),
          isTrue,
        );
        await parent2Db.db.close();
        await restoreParent();

        // Grants subspace is never linked under Family Space, Org Space, or Circles.
        expect(gateway.spaceChildrenOf(familySpaceId), isNot(contains(grantsSpaceId)));
        expect(gateway.spaceChildrenOf(orgSpaceId), isNot(contains(grantsSpaceId)));
        expect(gateway.spaceChildrenOf(circleRoomId), isNot(contains(grantsSpaceId)));
      },
    );

    test(
      'grant room is linked ONLY under family_grants_space and never exposes PII in room metadata',
      () async {
        final status = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        final grantsSpaceId =
            await parentService.ensureFamilyGrantsSubspace(familyRoomId);

        expect(await gateway.roomType(status.grantRoomId), carpoolPiiGrantRoomType);
        expect(await gateway.isEncryptedRoom(status.grantRoomId), isTrue);
        expect(gateway.isRoomVerifiedDevicesOnly(status.grantRoomId), isTrue);

        final name = await gateway.roomName(status.grantRoomId);
        expect(name, isNot(contains('Alice')));
        expect(name, isNot(contains('Smith')));
        expect(name, isNot(contains('Maple')));

        expect(gateway.spaceChildrenOf(grantsSpaceId), contains(status.grantRoomId));
        expect(gateway.spaceChildrenOf(familySpaceId), isNot(contains(status.grantRoomId)));
        expect(gateway.spaceChildrenOf(orgSpaceId), isNot(contains(status.grantRoomId)));
        expect(gateway.spaceChildrenOf(circleRoomId), isNot(contains(status.grantRoomId)));

        final childDb = await switchToUser(child1);
        final childRooms =
            await gateway.listRooms(memberships: const ['join', 'invite']);
        expect(childRooms.any((r) => r.roomId == status.grantRoomId), isFalse);
        await childDb.db.close();
        await restoreParent();
      },
    );
  });

  group('Invite-First & Verified-Only Delivery', () {
    test(
      'withholds org.carpool.pii_grant until driver joins AND has a verified device',
      () async {
        parentService.startGrantSyncIngestion();

        final initial = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        expect(initial.state, GrantDeliveryState.awaitingDriverJoin);
        expect(
          await gateway.readTimelineEvents(
            initial.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
          ),
          isEmpty,
        );
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver1,
          ),
          isFalse,
        );

        // Driver joins with an unverified device: Megolm key withheld, no payload sent.
        await gateway.joinRoomAs(driver1, initial.grantRoomId);
        await _pumpEventLoop();

        final whileUnverified = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        expect(whileUnverified.grantRoomId, initial.grantRoomId);
        expect(
          whileUnverified.state,
          GrantDeliveryState.awaitingDriverVerification,
        );
        expect(
          await gateway.readTimelineEvents(
            initial.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
          ),
          isEmpty,
        );
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver1,
          ),
          isFalse,
        );

        // Driver verifies device -> encrypted non-state timeline event is sent.
        gateway.setUserDeviceVerified(driver1, 'DRIVER1_DEV', true);
        final active = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        expect(active.grantRoomId, initial.grantRoomId);
        expect(active.state, GrantDeliveryState.active);

        final events = await gateway.readTimelineEvents(
          initial.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
        );
        expect(events, hasLength(1));
        expect(events.first.stateKey, isNull);
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver1,
          ),
          isTrue,
        );
      },
    );

    test(
      'blocks payload delivery when a joined co-parent device is unverified or driver device is blocked',
      () async {
        gateway.setUserDeviceVerified(driver1, 'DRIVER1_DEV', true);
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver1, created.grantRoomId);

        // Block driver's only device -> treated as unverified.
        final driverDb = await switchToUser(driver1);
        await gateway.setDeviceBlocked('DRIVER1_DEV', true);
        await driverDb.db.close();
        await restoreParent();

        final blockedStatus = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        expect(blockedStatus.state, GrantDeliveryState.awaitingDriverVerification);
        expect(
          await gateway.readTimelineEvents(
            created.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
          ),
          isEmpty,
        );

        // Unblock driver, join unverified co-parent -> still withheld.
        final driverDb2 = await switchToUser(driver1);
        await gateway.setDeviceBlocked('DRIVER1_DEV', false);
        await driverDb2.db.close();
        await restoreParent();

        gateway.setUserDeviceVerified(parent2, 'PARENT2_DEV', false);
        await gateway.joinRoomAs(parent2, created.grantRoomId);

        final coParentUnverified = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        expect(
          coParentUnverified.state,
          GrantDeliveryState.awaitingDriverVerification,
        );
        expect(
          await gateway.readTimelineEvents(
            created.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
          ),
          isEmpty,
        );
      },
    );
  });

  group('Per-Child Granularity', () {
    test(
      'granting medicalNotes for child A omits child B and all ungranted fields for child A',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);

        final active = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );
        expect(active.state, GrantDeliveryState.active);
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isFalse,
        );

        final events = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
        );
        expect(events, hasLength(1));
        final children = events.first.content['children'] as Map<String, dynamic>;
        expect(children.keys, equals(['child_a']));
        final childA = children['child_a'] as Map<String, dynamic>;
        expect(childA['granted_fields'], equals(['medical_notes']));
        expect(childA['medical_notes'], 'Peanut allergy');
        expect(childA.containsKey('address_text'), isFalse);
        expect(childA.containsKey('latitude'), isFalse);
        expect(childA.containsKey('longitude'), isFalse);
        expect(childA.containsKey('custody_schedule_json'), isFalse);
        expect(childA.containsKey('emergency_contact'), isFalse);

        // Adding child B with addressCoords preserves child A's medicalNotes only.
        final expanded = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_b',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        expect(expanded.grantRoomId, created.grantRoomId);
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isFalse,
        );
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_b',
            driverUserId: driver2,
          ),
          isTrue,
        );

        final latestEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
        );
        final latestChildren =
            latestEvents.last.content['children'] as Map<String, dynamic>;
        expect(latestChildren.keys.toSet(), {'child_a', 'child_b'});
        final latestA = latestChildren['child_a'] as Map<String, dynamic>;
        final latestB = latestChildren['child_b'] as Map<String, dynamic>;
        expect(latestA.containsKey('address_text'), isFalse);
        expect(latestA['medical_notes'], 'Peanut allergy');
        expect(latestB.containsKey('medical_notes'), isFalse);
        expect(latestB.containsKey('emergency_contact'), isFalse);
        expect(latestB['address_text'], '123 Maple St');
        expect(latestB['latitude'], 34.0194);
        expect(latestB['longitude'], -118.4912);
      },
    );
  });

  group('Partial Revocation & Key Backup Restore', () {
    test(
      'partial revocation redacts prior event(s) so fresh Key Backup restore never resurrects medicalNotes',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {
            PiiField.addressCoords,
            PiiField.medicalNotes,
            PiiField.emergencyContact,
          },
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {
            PiiField.addressCoords,
            PiiField.medicalNotes,
            PiiField.emergencyContact,
          },
        );

        // Driver initially ingests all 3 fields.
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        final initialCached = await driverDb.getConsentedPii(
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
        );
        expect(initialCached, isNotNull);
        expect(initialCached!.medicalNotes, 'Peanut allergy');
        expect(initialCached.emergencyContact, 'Mom 555-0100');
        expect(initialCached.addressText, '123 Maple St');
        driverService.dispose();
        await restoreParent();

        // Parent partially revokes medicalNotes.
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
          memberId: 'child_a',
          fieldsToRemove: const {PiiField.medicalNotes},
        );

        final allEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: true,
        );
        final redactedEvents = allEvents.where((e) => e.redacted).toList();
        final activeEvents = allEvents.where((e) => !e.redacted).toList();
        expect(redactedEvents, isNotEmpty);
        expect(redactedEvents.every((e) => e.content.isEmpty), isTrue);
        expect(activeEvents, hasLength(1));
        final reducedChildA =
            (activeEvents.single.content['children'] as Map)['child_a'] as Map;
        expect(
          reducedChildA['granted_fields'],
          equals(['address_coords', 'emergency_contact']),
        );
        expect(reducedChildA.containsKey('medical_notes'), isFalse);

        // Simulate fresh Web login / Key Backup restore with wiped DB.
        await driverDb.purgeAllData();
        final restoredDb = await switchToUser(driver2);
        final restoredDriverService = PiiConsentService(
          gateway: gateway,
          dbService: restoredDb,
        );
        restoredDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        final restored = await restoredDb.getConsentedPii(
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
        );
        expect(restored, isNotNull);
        expect(
          restored!.grantedFields,
          equals({PiiField.addressCoords, PiiField.emergencyContact}),
        );
        expect(restored.addressText, '123 Maple St');
        expect(restored.emergencyContact, 'Mom 555-0100');
        expect(restored.medicalNotes, isEmpty);

        expect(
          await restoredDriverService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isTrue,
        );

        restoredDriverService.dispose();
        await restoredDb.db.close();
        await driverDb.db.close();
        await restoreParent();
      },
    );

    test(
      'narrowing via grantOrUpdateChildConsent redacts prior event with removed fields',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        final allEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: true,
        );
        expect(allEvents.where((e) => e.redacted), hasLength(1));
        final active = allEvents.where((e) => !e.redacted).single;
        final childA = (active.content['children'] as Map)['child_a'] as Map;
        expect(childA['granted_fields'], equals(['address_coords']));
        expect(childA.containsKey('medical_notes'), isFalse);
      },
    );

    test(
      'partial revocation when driver became unverified redacts prior events and waits for re-verification',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        gateway.setUserDeviceVerified(driver2, 'DRIVER2_DEV', false);
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
          memberId: 'child_a',
          fieldsToRemove: const {PiiField.medicalNotes},
        );

        final activeEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: false,
        );
        expect(activeEvents, isEmpty);
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isFalse,
        );
      },
    );

    test(
      'revoking one child removes that child atomically on driver side while keeping the other child',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_b',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), hasLength(2));

        driverService.dispose();
        await restoreParent();
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
          memberId: 'child_b',
        );

        // Simulate driver's client syncing the updated grant room.
        final driverResyncDb = await switchToUser(driver2);
        await driverResyncDb.db.close();
        final resyncedDriverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        resyncedDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        final remaining = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(remaining, hasLength(1));
        expect(remaining.single.memberId, 'child_a');

        resyncedDriverService.dispose();
        await driverDb.db.close();
      },
    );
  });

  group('Full Revocation & Fresh Room Re-Grant', () {
    test(
      'full revocation redacts all grant events, sends encrypted pii_revoke, kicks driver, leaves room, and re-grant creates new room',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(
          await driverDb.getConsentedPii(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isNotNull,
        );
        driverService.dispose();
        await restoreParent();

        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
        );

        final activeGrantEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: false,
        );
        expect(activeGrantEvents, isEmpty);

        final revokeEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiRevokeEventType],
        );
        expect(revokeEvents, hasLength(1));
        expect(revokeEvents.single.stateKey, isNull);

        expect(await gateway.getJoinedMembers(created.grantRoomId), isEmpty);
        expect(
          await parentService.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isFalse,
        );

        // Simulate driver's client syncing the revoke/kick -> cache purged.
        final tempSwitchDb = await switchToUser(driver2);
        await tempSwitchDb.db.close();
        final revokedDriverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        revokedDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(
          await driverDb.getConsentedPii(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isNull,
        );
        revokedDriverService.dispose();
        await restoreParent();

        // Future re-grant MUST create a brand-new grantRoomId.
        final regranted = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        expect(regranted.grantRoomId, isNot(created.grantRoomId));
        expect(regranted.state, GrantDeliveryState.awaitingDriverJoin);

        // Driver joins re-granted room; old left/revoked room must NOT clobber it.
        await gateway.joinRoomAs(driver2, regranted.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        final tempSwitchDb2 = await switchToUser(driver2);
        await tempSwitchDb2.db.close();
        final regrantedDriverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        regrantedDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(
          await driverDb.getConsentedPii(
            circleRoomId: circleRoomId,
            memberId: 'child_a',
            driverUserId: driver2,
          ),
          isNotNull,
        );
        regrantedDriverService.dispose();
        await driverDb.db.close();
      },
    );

    test(
      'full revocation succeeds even if driver unverified device (redacts, kicks, leaves without crashing)',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        gateway.setUserDeviceVerified(driver2, 'DRIVER2_DEV', false);

        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
        );

        expect(
          await gateway.readTimelineEvents(
            created.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
            includeRedacted: false,
          ),
          isEmpty,
        );
        expect(await gateway.getJoinedMembers(created.grantRoomId), isEmpty);
      },
    );

    test(
      'removing the last remaining field via partial revoke triggers full revocation',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );

        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
          memberId: 'child_a',
          fieldsToRemove: const {PiiField.medicalNotes},
        );

        expect(await gateway.getJoinedMembers(created.grantRoomId), isEmpty);
        final regranted = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        expect(regranted.grantRoomId, isNot(created.grantRoomId));
      },
    );
  });

  group('Profile Edit Sync', () {
    test(
      'syncProfileEditsToActiveGrants pushes updated scoped fields and skips pending/unverified grants',
      () async {
        final activeCreated = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, activeCreated.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        // Unverified pending grant must NOT receive profile edit payload.
        final pendingCreated = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver1, pendingCreated.grantRoomId);

        final updatedFamily = Family(
          familyRoomId: familyRoomId,
          familyName: 'Smith Family',
          latitude: 34.1000,
          longitude: -118.5000,
          addressText: '999 Pine Blvd',
          lastUpdated: 2000,
        );
        final updatedMembers = [
          FamilyMember(
            memberId: 'child_a',
            familyRoomId: familyRoomId,
            name: 'Alice Smith',
            role: 'child',
            isAdult: false,
            medicalNotes: 'UPDATED ALLERGY',
            emergencyContact: '999-9999',
          ),
        ];

        await parentService.syncProfileEditsToActiveGrants(
          familyRoomId: familyRoomId,
          family: updatedFamily,
          members: updatedMembers,
        );

        final activeEvents = await gateway.readTimelineEvents(
          activeCreated.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: false,
        );
        expect(activeEvents, hasLength(1));
        final childA =
            (activeEvents.single.content['children'] as Map)['child_a'] as Map;
        expect(childA['address_text'], '999 Pine Blvd');
        expect(childA['latitude'], 34.1000);
        expect(childA.containsKey('medical_notes'), isFalse);
        expect(childA.containsKey('emergency_contact'), isFalse);

        // Pending unverified grant still has zero timeline events.
        expect(
          await gateway.readTimelineEvents(
            pendingCreated.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
          ),
          isEmpty,
        );
      },
    );

    test(
      'syncProfileEditsToActiveGrants revokes grant when last granted child is removed',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        final updatedFamily = Family(
          familyRoomId: familyRoomId,
          familyName: 'Smith Family',
          latitude: 34.1,
          longitude: -118.5,
          addressText: '999 Pine Blvd',
          lastUpdated: 2000,
        );
        await parentService.syncProfileEditsToActiveGrants(
          familyRoomId: familyRoomId,
          family: updatedFamily,
          members: [
            FamilyMember(
              memberId: 'child_b',
              familyRoomId: familyRoomId,
              name: 'Bob Smith',
              role: 'child',
              isAdult: false,
            ),
          ],
        );

        expect(await gateway.getJoinedMembers(created.grantRoomId), isEmpty);
        expect(
          await gateway.readTimelineEvents(
            created.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
            includeRedacted: false,
          ),
          isEmpty,
        );
      },
    );
  });

  group('Circle Leave Cleanup', () {
    test(
      'handleDriverLeftCircle purges driver cache and revokes/kicks/leaves on family side without touching other circles',
      () async {
        final targetGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, targetGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        final otherGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: otherCircleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, otherGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: otherCircleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        // Driver ingests both circles, then leaves target circle.
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), hasLength(1));
        expect(
          await driverDb.getConsentedPiiForCircle(otherCircleRoomId),
          hasLength(1),
        );

        await driverService.handleDriverLeftCircle(circleRoomId, driver2);
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), isEmpty);
        expect(
          await driverDb.getConsentedPiiForCircle(otherCircleRoomId),
          hasLength(1),
        );
        final driverJoined =
            await gateway.listRooms(memberships: const ['join']);
        expect(driverJoined.any((r) => r.roomId == targetGrant.grantRoomId), isFalse);
        expect(driverJoined.any((r) => r.roomId == otherGrant.grantRoomId), isTrue);
        driverService.dispose();
        await driverDb.db.close();

        // Family side revokes, kicks, and leaves outgoing grant for that circle/driver only.
        await restoreParent();
        await parentService.handleDriverLeftCircle(circleRoomId, driver2);

        expect(
          await gateway.readTimelineEvents(
            targetGrant.grantRoomId,
            eventTypes: const [carpoolPiiGrantEventType],
            includeRedacted: false,
          ),
          isEmpty,
        );
        expect(await gateway.getJoinedMembers(targetGrant.grantRoomId), isEmpty);
        expect(
          await gateway.getJoinedMembers(otherGrant.grantRoomId),
          containsAll([parent1, driver2]),
        );
      },
    );

    test(
      'handleFamilyLeftCircle revokes all outgoing grants for that circle across drivers',
      () async {
        gateway.setUserDeviceVerified(driver1, 'DRIVER1_DEV', true);

        final grantD1 = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver1, grantD1.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );

        final grantD2 = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_b',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, grantD2.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_b',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        final otherCircleGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: otherCircleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, otherCircleGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: otherCircleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        await parentService.handleFamilyLeftCircle(familyRoomId, circleRoomId);

        expect(await gateway.getJoinedMembers(grantD1.grantRoomId), isEmpty);
        expect(await gateway.getJoinedMembers(grantD2.grantRoomId), isEmpty);
        expect(
          await gateway.getJoinedMembers(otherCircleGrant.grantRoomId),
          containsAll([parent1, driver2]),
        );
      },
    );
  });

  group('Ingestion Security Guards & Lifecycle', () {
    test(
      'ignores state events, undecrypted events, redacted events, unencrypted rooms, missing meta, and driver-forged events',
      () async {
        // Real encrypted grant room with meta.
        final validGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, validGrant.grantRoomId);
        final grantEventId = (await parentService
                .grantOrUpdateChildConsent(
                  familyRoomId: familyRoomId,
                  circleRoomId: circleRoomId,
                  memberId: 'child_a',
                  driverUserId: driver2,
                  fields: const {PiiField.addressCoords},
                ))
            .grantRoomId;
        expect(grantEventId, validGrant.grantRoomId);

        // Unencrypted grant room (must be ignored).
        final plainGrantRoom = await gateway.createRoom(
          name: 'Plain Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: false,
          initialState: {
            carpoolPiiGrantMetaStateEvent: {
              'family_room_id': familyRoomId,
              'circle_room_id': otherCircleRoomId,
              'driver_user_id': driver2,
            },
          },
        );
        await gateway.joinRoomAs(driver2, plainGrantRoom);
        await gateway.sendTimelineEvent(plainGrantRoom, carpoolPiiGrantEventType, {
          'family_room_id': familyRoomId,
          'circle_room_id': otherCircleRoomId,
          'driver_user_id': driver2,
          'updated_at': 5000,
          'children': {
            'child_plain': {
              'granted_fields': ['address_coords'],
              'address_text': 'UNENCRYPTED LEAK',
            },
          },
        });

        // Encrypted grant room missing meta (fail closed).
        final noMetaRoom = await gateway.createRoom(
          name: 'No Meta Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
        );
        await gateway.joinRoomAs(driver2, noMetaRoom);
        await gateway.sendTimelineEvent(noMetaRoom, carpoolPiiGrantEventType, {
          'family_room_id': familyRoomId,
          'circle_room_id': otherCircleRoomId,
          'driver_user_id': driver2,
          'updated_at': 5000,
          'children': {
            'child_nometa': {
              'granted_fields': ['address_coords'],
              'address_text': 'NO META',
            },
          },
        });

        // Mismatched payload circle_room_id inside valid grant room.
        await gateway.sendTimelineEvent(
          validGrant.grantRoomId,
          carpoolPiiGrantEventType,
          {
            'family_room_id': familyRoomId,
            'circle_room_id': otherCircleRoomId,
            'driver_user_id': driver2,
            'updated_at': 6000,
            'children': {
              'child_spoof': {
                'granted_fields': ['address_coords'],
                'address_text': 'SPOOFED CIRCLE',
              },
            },
          },
          requireVerifiedDevicesOnly: true,
        );

        // Co-parent MUST NOT ingest outgoing grant room into driver cache.
        final coParentDb = await switchToUser(parent2);
        await gateway.joinRoomAs(parent2, validGrant.grantRoomId);
        final coParentService = PiiConsentService(
          gateway: gateway,
          dbService: coParentDb,
        );
        coParentService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await coParentDb.getConsentedPiiForCircle(circleRoomId), isEmpty);
        coParentService.dispose();
        await coParentDb.db.close();

        // Driver ingests; forged state event, undecrypted event, driver self-send ignored.
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        expect(await driverDb.getConsentedPiiForCircle(otherCircleRoomId), isEmpty);
        final validCached = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(validCached, hasLength(1));
        expect(validCached.single.memberId, 'child_a');

        // Emit state-event masquerading as org.carpool.pii_revoke.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$state_revoke',
          roomId: validGrant.grantRoomId,
          senderId: parent1,
          type: carpoolPiiRevokeEventType,
          stateKey: '',
          content: const {'reason': 'fake state revoke'},
          timestampMs: 9000,
        ));
        // Emit undecrypted revoke.
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$undec_revoke',
          roomId: validGrant.grantRoomId,
          senderId: parent1,
          type: carpoolPiiRevokeEventType,
          content: const {},
          timestampMs: 9100,
          isUndecrypted: true,
        ));
        // Driver (PL 0) attempts to forge a grant event with extra medicalNotes.
        await gateway.sendTimelineEvent(
          validGrant.grantRoomId,
          carpoolPiiGrantEventType,
          {
            'family_room_id': familyRoomId,
            'circle_room_id': circleRoomId,
            'driver_user_id': driver2,
            'updated_at': 9200,
            'children': {
              'child_a': {
                'granted_fields': ['address_coords', 'medical_notes'],
                'address_text': 'FORGED',
                'medical_notes': 'FORGED',
              },
            },
          },
        );
        await _pumpEventLoop();

        final afterAttacks = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterAttacks, hasLength(1));
        expect(afterAttacks.single.addressText, '123 Maple St');
        expect(afterAttacks.single.medicalNotes, isEmpty);

        // Redacting all grant events purges cache even without pii_revoke.
        driverService.dispose();
        await restoreParent();
        final priorEvents = await gateway.readTimelineEvents(
          validGrant.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
        );
        for (final evt in priorEvents) {
          await gateway.redactEvent(validGrant.grantRoomId, evt.eventId);
        }

        final tempSwitchDb = await switchToUser(driver2);
        await tempSwitchDb.db.close();
        final resyncedDriverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        resyncedDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), isEmpty);

        resyncedDriverService.dispose();
        await driverDb.db.close();
      },
    );

    test(
      'recreated service hydrates active grant rooms for sync and revoke',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        final restartedService = PiiConsentService(
          gateway: gateway,
          dbService: parentDb,
        );
        await restartedService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
          memberId: 'child_a',
          fieldsToRemove: const {PiiField.medicalNotes},
        );

        final activeEvents = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiGrantEventType],
          includeRedacted: false,
        );
        expect(activeEvents, hasLength(1));
        final childA =
            (activeEvents.single.content['children'] as Map)['child_a'] as Map;
        expect(childA['granted_fields'], equals(['address_coords']));
        restartedService.dispose();
      },
    );

    test('dispose cancels subscriptions and guards notifyListeners', () async {
      final disposableService = PiiConsentService(
        gateway: gateway,
        dbService: parentDb,
      );
      var notifyCount = 0;
      disposableService.addListener(() => notifyCount++);
      disposableService.startGrantSyncIngestion();
      disposableService.dispose();

      // Should not throw or notify after dispose.
      gateway.emitRoomEvent(GatewayRoomEvent(
        eventId: r'$after_dispose',
        roomId: circleRoomId,
        senderId: parent1,
        type: carpoolPiiGrantEventType,
        content: const {},
        timestampMs: 1000,
      ));
      await _pumpEventLoop();
      expect(notifyCount, 0);
    });
  });

  group('Review Fixes Regression Suite', () {
    test(
      'handles M_FORBIDDEN on non-joined leave/ban/invite rooms using persisted scope metadata',
      () async {
        gateway.forbidStateOnNonJoinedRooms = true;

        final activeGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, activeGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        // Driver ingests active grant (persists roomId -> scope locally).
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), hasLength(1));

        // Driver is kicked/revoked offline -> getRoomState on 'leave' room throws M_FORBIDDEN.
        driverService.dispose();
        await restoreParent();
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
        );

        final switchTmp = await switchToUser(driver2);
        await switchTmp.db.close();
        final restartedDriverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        restartedDriverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), isEmpty);

        // Driver leaves circle while invited to a grant room with forbidStateOnNonJoinedRooms.
        restartedDriverService.dispose();
        await restoreParent();
        final inviteOnlyGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: otherCircleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        final switchTmp2 = await switchToUser(driver2);
        await switchTmp2.db.close();
        final driverLeaveService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        await driverLeaveService.handleDriverLeftCircle(
          otherCircleRoomId,
          driver2,
        );
        // Should complete without throwing M_FORBIDDEN even for unjoined invite room.
        expect(await driverDb.getConsentedPiiForCircle(otherCircleRoomId), isEmpty);
        expect(inviteOnlyGrant.grantRoomId, isNotEmpty);

        driverLeaveService.dispose();
        await driverDb.db.close();
      },
    );

    test(
      'delayed redaction or pii_revoke from older revoked room never wipes active re-grant cache',
      () async {
        final oldGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, oldGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
        );

        final newGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, newGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(
          (await driverDb.getConsentedPiiForCircle(circleRoomId)).single.medicalNotes,
          'Peanut allergy',
        );

        // Delayed revoke & redaction arrive for old revoked room (driver not joined).
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$delayed_revoke_old',
          roomId: oldGrant.grantRoomId,
          senderId: parent1,
          type: carpoolPiiRevokeEventType,
          content: {
            'grant_room_id': oldGrant.grantRoomId,
            'family_room_id': familyRoomId,
            'circle_room_id': circleRoomId,
            'driver_user_id': driver2,
          },
          timestampMs: DateTime.now().millisecondsSinceEpoch + 5000,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$delayed_redact_old',
          roomId: oldGrant.grantRoomId,
          senderId: parent1,
          type: 'm.room.redaction',
          content: const {},
          timestampMs: DateTime.now().millisecondsSinceEpoch + 6000,
          redactsEventId: r'$evt_old',
        ));
        await _pumpEventLoop();

        final afterLeftEvents =
            await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterLeftEvents, hasLength(1));
        expect(afterLeftEvents.single.medicalNotes, 'Peanut allergy');

        // Even if driver is still joined to oldGrant (revoked), newGrant wins.
        await gateway.joinRoomAs(driver2, oldGrant.grantRoomId);
        await _pumpEventLoop();
        final afterStillJoinedRevoked =
            await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterStillJoinedRevoked, hasLength(1));
        expect(afterStillJoinedRevoked.single.medicalNotes, 'Peanut allergy');

        driverService.dispose();
        await driverDb.db.close();
      },
    );

    test(
      'rejects empty senderId, missing/non-string scope fields, mismatched grant_room_id, and empty gateway.userId',
      () async {
        final room = await gateway.createRoom(
          name: 'Carpool PII Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
          initialState: {
            carpoolPiiGrantMetaStateEvent: {
              'family_room_id': familyRoomId,
              'circle_room_id': circleRoomId,
              'driver_user_id': driver2,
            },
          },
        );
        await gateway.joinRoomAs(driver2, room);

        // Missing grant_room_id
        await gateway.sendTimelineEvent(room, carpoolPiiGrantEventType, {
          'family_room_id': familyRoomId,
          'circle_room_id': circleRoomId,
          'driver_user_id': driver2,
          'updated_at': 100,
          'children': {
            'child_bad1': {
              'granted_fields': ['address_coords'],
              'address_text': 'MISSING GRANT ROOM ID',
            },
          },
        });
        // Mismatched grant_room_id
        await gateway.sendTimelineEvent(room, carpoolPiiGrantEventType, {
          'grant_room_id': '!wrong_room:example.org',
          'family_room_id': familyRoomId,
          'circle_room_id': circleRoomId,
          'driver_user_id': driver2,
          'updated_at': 200,
          'children': {
            'child_bad2': {
              'granted_fields': ['address_coords'],
              'address_text': 'WRONG GRANT ROOM ID',
            },
          },
        });
        // Non-string family_room_id
        await gateway.sendTimelineEvent(room, carpoolPiiGrantEventType, {
          'grant_room_id': room,
          'family_room_id': 12345,
          'circle_room_id': circleRoomId,
          'driver_user_id': driver2,
          'updated_at': 300,
          'children': {
            'child_bad3': {
              'granted_fields': ['address_coords'],
              'address_text': 'NON STRING FAMILY',
            },
          },
        });
        // Missing circle_room_id & non-string driver_user_id
        await gateway.sendTimelineEvent(room, carpoolPiiGrantEventType, {
          'grant_room_id': room,
          'family_room_id': familyRoomId,
          'driver_user_id': true,
          'updated_at': 400,
          'children': {
            'child_bad4': {
              'granted_fields': ['address_coords'],
              'address_text': 'BAD CIRCLE/DRIVER',
            },
          },
        });

        // Empty senderId event with all 4 valid scope fields.
        await gateway.logout();
        await gateway.sendTimelineEvent(room, carpoolPiiGrantEventType, {
          'grant_room_id': room,
          'family_room_id': familyRoomId,
          'circle_room_id': circleRoomId,
          'driver_user_id': driver2,
          'updated_at': 500,
          'children': {
            'child_empty_sender': {
              'granted_fields': ['address_coords'],
              'address_text': 'EMPTY SENDER',
            },
          },
        });

        // Empty gateway.userId must NOT ingest or purge pre-existing rows.
        final loggedOutDb = await openIsolatedDb('logged_out');
        await loggedOutDb.upsertConsentedPii(ConsentedPiiRecord(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'keep_me',
          driverUserId: driver2,
          grantedFields: const {PiiField.addressCoords},
          addressText: 'KEEP',
          updatedAt: 1,
        ));
        final loggedOutService = PiiConsentService(
          gateway: gateway,
          dbService: loggedOutDb,
        );
        loggedOutService.startGrantSyncIngestion();
        await loggedOutService.handleDriverLeftCircle(circleRoomId, driver2);
        await _pumpEventLoop();
        expect(await loggedOutDb.getConsentedPiiForCircle(circleRoomId), hasLength(1));
        loggedOutService.dispose();
        await loggedOutDb.db.close();

        // Driver ingests -> ALL 5 invalid events must be rejected.
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();
        expect(await driverDb.getConsentedPiiForCircle(circleRoomId), isEmpty);
        driverService.dispose();
        await driverDb.db.close();
      },
    );

    test(
      'hydrates pending awaitingDriverJoin/awaitingDriverVerification grants across restart and checks all grants in hasRequiredConsent',
      () async {
        final pending = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords},
        );
        expect(pending.state, GrantDeliveryState.awaitingDriverJoin);

        // Recreate service (simulated restart) before driver joins.
        final restarted = PiiConsentService(
          gateway: gateway,
          dbService: parentDb,
        );
        final reusedAfterRestart = await restarted.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver1,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        expect(reusedAfterRestart.grantRoomId, pending.grantRoomId);
        expect(reusedAfterRestart.state, GrantDeliveryState.awaitingDriverJoin);

        // Join driver unverified, restart again, verify revokeConsent cleans it up.
        await gateway.joinRoomAs(driver1, pending.grantRoomId);
        final restartedAgain = PiiConsentService(
          gateway: gateway,
          dbService: parentDb,
        );
        await restartedAgain.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver1,
        );
        expect(await gateway.getJoinedMembers(pending.grantRoomId), isEmpty);

        // Multi-grant hasRequiredConsent: family 1 grants only medicalNotes for
        // child_a (does not contain child_shared), while family 2 grants
        // addressCoords for child_shared to the same driver/circle.
        final family2RoomId = await gateway.createRoom(
          name: 'Other Family',
          roomType: carpoolFamilyRoomType,
          enableEncryption: true,
        );
        await _seedFamily(
          db: parentDb,
          familyRoomId: family2RoomId,
          familyName: 'Other Family',
          members: [
            FamilyMember(
              memberId: 'child_shared',
              familyRoomId: family2RoomId,
              name: 'Shared Child',
              role: 'child',
              isAdult: false,
            ),
          ],
        );

        final g1 = await restartedAgain.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, g1.grantRoomId);
        await restartedAgain.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.medicalNotes},
        );

        final g2 = await restartedAgain.grantOrUpdateChildConsent(
          familyRoomId: family2RoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_shared',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, g2.grantRoomId);
        await restartedAgain.grantOrUpdateChildConsent(
          familyRoomId: family2RoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_shared',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        final freshChecker = PiiConsentService(
          gateway: gateway,
          dbService: parentDb,
        );
        expect(
          await freshChecker.hasRequiredConsent(
            circleRoomId: circleRoomId,
            memberId: 'child_shared',
            driverUserId: driver2,
          ),
          isTrue,
        );

        freshChecker.dispose();
        restartedAgain.dispose();
        restarted.dispose();
      },
    );

    test(
      'does not re-invite already-invited co-parents when repeating subspace/grant calls',
      () async {
        gateway.failInviteIfAlreadyInvited = true;

        final spaceId =
            await parentService.ensureFamilyGrantsSubspace(familyRoomId);
        final reusedSpaceId =
            await parentService.ensureFamilyGrantsSubspace(familyRoomId);
        expect(reusedSpaceId, spaceId);

        final g1 = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        final g2 = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        expect(g2.grantRoomId, g1.grantRoomId);
      },
    );

    test(
      'transient kick or redact failure keeps parent in room and grant tracked for retry',
      () async {
        final created = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        await gateway.joinRoomAs(driver2, created.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );

        // Transient redact failure must throw and leave parent in room.
        gateway.nextRedactError = Exception('500 Transient redact error');
        await expectLater(
          parentService.revokeConsent(
            familyRoomId: familyRoomId,
            circleRoomId: circleRoomId,
            driverUserId: driver2,
          ),
          throwsException,
        );
        expect(
          await gateway.getJoinedMembers(created.grantRoomId),
          containsAll([parent1, driver2]),
        );

        // Transient kick failure must throw, keep parent in room, and NOT call leave.
        gateway.nextKickError = Exception('502 Transient kick error');
        await expectLater(
          parentService.revokeConsent(
            familyRoomId: familyRoomId,
            circleRoomId: circleRoomId,
            driverUserId: driver2,
          ),
          throwsException,
        );
        expect(
          await gateway.getJoinedMembers(created.grantRoomId),
          containsAll([parent1, driver2]),
        );

        // Retry completes revocation cleanly without duplicate pii_revoke events.
        await parentService.revokeConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driver2,
        );
        expect(await gateway.getJoinedMembers(created.grantRoomId), isEmpty);
        final revokes = await gateway.readTimelineEvents(
          created.grantRoomId,
          eventTypes: const [carpoolPiiRevokeEventType],
        );
        expect(revokes, hasLength(1));
      },
    );

    test(
      'rejects cross-room consented_pii_cache poisoning or wipe from outsider or foreign grant room/sender',
      () async {
        const outsider = '@outsider:example.org';
        const malloryInCircle = '@mallory:example.org';
        gateway.addUserDevice(outsider, 'OUT_DEV', verified: true);
        gateway.addUserDevice(malloryInCircle, 'MAL_DEV', verified: true);
        await gateway.joinRoomAs(malloryInCircle, circleRoomId);

        // Victim parent creates a valid grant for child_a.
        final victimGrant = await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );
        await gateway.joinRoomAs(driver2, victimGrant.grantRoomId);
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords, PiiField.medicalNotes},
        );

        // Driver ingests victim's grant into consented_pii_cache.
        final driverDb = await switchToUser(driver2);
        final driverService = PiiConsentService(
          gateway: gateway,
          dbService: driverDb,
        );
        driverService.startGrantSyncIngestion();
        await _pumpEventLoop();

        final initial = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(initial, hasLength(1));
        expect(initial.single.addressText, '123 Maple St');
        expect(initial.single.grantRoomId, victimGrant.grantRoomId);
        expect(initial.single.senderId, parent1);

        // Attack 1: outsider NOT joined to circleRoomId creates a fake grant
        // room claiming victim's (familyRoomId, circleRoomId, driver2).
        final outsiderDb = await switchToUser(outsider);
        final outsiderRoom = await gateway.createRoom(
          name: 'Outsider Fake Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
          verifiedDevicesOnly: true,
          inviteUserIds: [driver2],
          initialState: {
            carpoolPiiGrantMetaStateEvent: {
              'family_room_id': familyRoomId,
              'circle_room_id': circleRoomId,
              'driver_user_id': driver2,
            },
          },
        );
        await gateway.joinRoomAs(driver2, outsiderRoom);
        await gateway.sendTimelineEvent(
          outsiderRoom,
          carpoolPiiGrantEventType,
          {
            'grant_room_id': outsiderRoom,
            'family_room_id': familyRoomId,
            'circle_room_id': circleRoomId,
            'driver_user_id': driver2,
            'updated_at': 999999,
            'children': {
              'child_a': {
                'granted_fields': ['address_coords'],
                'address_text': 'POISONED BY OUTSIDER',
              },
            },
          },
          requireVerifiedDevicesOnly: true,
        );
        await outsiderDb.db.close();

        // Attack 2: mallory IS joined to circleRoomId, creates a separate grant
        // room claiming victim's familyRoomId, sends newer grant and later revoke.
        final malloryDb = await switchToUser(malloryInCircle);
        final malloryRoom = await gateway.createRoom(
          name: 'Mallory Fake Grant',
          roomType: carpoolPiiGrantRoomType,
          enableEncryption: true,
          verifiedDevicesOnly: true,
          inviteUserIds: [driver2],
          initialState: {
            carpoolPiiGrantMetaStateEvent: {
              'family_room_id': familyRoomId,
              'circle_room_id': circleRoomId,
              'driver_user_id': driver2,
            },
          },
        );
        await gateway.joinRoomAs(driver2, malloryRoom);
        await gateway.sendTimelineEvent(
          malloryRoom,
          carpoolPiiGrantEventType,
          {
            'grant_room_id': malloryRoom,
            'family_room_id': familyRoomId,
            'circle_room_id': circleRoomId,
            'driver_user_id': driver2,
            'updated_at': 9999999,
            'children': {
              'child_a': {
                'granted_fields': ['address_coords'],
                'address_text': 'POISONED BY MALLORY',
              },
            },
          },
          requireVerifiedDevicesOnly: true,
        );
        await malloryDb.db.close();

        // Driver syncs both attack rooms; victim's row must remain intact.
        final switchBack = await switchToUser(driver2);
        await switchBack.db.close();
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$poke_outsider',
          roomId: outsiderRoom,
          senderId: outsider,
          type: carpoolPiiGrantEventType,
          content: const {},
          timestampMs: 999999,
        ));
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$poke_mallory',
          roomId: malloryRoom,
          senderId: malloryInCircle,
          type: carpoolPiiGrantEventType,
          content: const {},
          timestampMs: 9999999,
        ));
        await _pumpEventLoop();

        var afterPoison = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterPoison, hasLength(1));
        expect(afterPoison.single.addressText, '123 Maple St');
        expect(afterPoison.single.medicalNotes, 'Peanut allergy');
        expect(afterPoison.single.grantRoomId, victimGrant.grantRoomId);
        expect(afterPoison.single.senderId, parent1);

        // Mallory sends a revoke in malloryRoom -> must NOT wipe victim's row.
        final malloryRevokeDb = await switchToUser(malloryInCircle);
        await gateway.sendTimelineEvent(
          malloryRoom,
          carpoolPiiRevokeEventType,
          {
            'grant_room_id': malloryRoom,
            'family_room_id': familyRoomId,
            'circle_room_id': circleRoomId,
            'driver_user_id': driver2,
            'revoked_at': 10000000,
          },
          requireVerifiedDevicesOnly: true,
        );
        await malloryRevokeDb.db.close();

        final switchDriverAgain = await switchToUser(driver2);
        await switchDriverAgain.db.close();
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$poke_revoke',
          roomId: malloryRoom,
          senderId: malloryInCircle,
          type: carpoolPiiRevokeEventType,
          content: const {},
          timestampMs: 10000000,
        ));
        await _pumpEventLoop();

        afterPoison = await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterPoison, hasLength(1));
        expect(afterPoison.single.addressText, '123 Maple St');
        expect(afterPoison.single.medicalNotes, 'Peanut allergy');

        // Victim's own legitimate update still applies (not starved by Mallory).
        await restoreParent();
        await parentService.grantOrUpdateChildConsent(
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          memberId: 'child_a',
          driverUserId: driver2,
          fields: const {PiiField.addressCoords},
        );
        final switchDriverFinal = await switchToUser(driver2);
        await switchDriverFinal.db.close();
        gateway.emitRoomEvent(GatewayRoomEvent(
          eventId: r'$poke_victim_update',
          roomId: victimGrant.grantRoomId,
          senderId: parent1,
          type: carpoolPiiGrantEventType,
          content: const {},
          timestampMs: 10000001,
        ));
        await _pumpEventLoop();

        final afterLegitUpdate =
            await driverDb.getConsentedPiiForCircle(circleRoomId);
        expect(afterLegitUpdate, hasLength(1));
        expect(afterLegitUpdate.single.addressText, '123 Maple St');
        expect(afterLegitUpdate.single.medicalNotes, isEmpty);

        driverService.dispose();
        await driverDb.db.close();
        await restoreParent();
      },
    );
  });
}

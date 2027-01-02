import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/active_route_room_service.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

Future<void> _pumpEventLoop() async {
  await Future<void>.delayed(const Duration(milliseconds: 30));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const driver = '@driver1:example.org';
  const ridingParentA = '@parentA:example.org';
  const ridingParentB = '@parentB:example.org';
  const nonRidingParent = '@nonrider:example.org';
  const hs = 'https://matrix.example.org';

  late FakeMatrixGateway gateway;
  late DatabaseService dbService;
  late ActiveDriveOutbox outbox;
  late ActiveRouteRoomService routeService;
  late String orgSpaceId;
  late String circleRoomId;

  setUp(() async {
    gateway = FakeMatrixGateway();
    await gateway.loginPassword(
      username: driver,
      password: 'pw',
      homeserverUrl: hs,
    );
    gateway.addUserDevice(driver, 'DRV_DEV', verified: true);
    gateway.addUserDevice(ridingParentA, 'PA_DEV', verified: true);
    gateway.addUserDevice(ridingParentB, 'PB_DEV', verified: true);
    gateway.addUserDevice(nonRidingParent, 'NR_DEV', verified: true);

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
    await gateway.setSpaceChild(orgSpaceId, circleRoomId);
    await gateway.joinRoomAs(ridingParentA, circleRoomId);
    await gateway.joinRoomAs(ridingParentB, circleRoomId);
    await gateway.joinRoomAs(nonRidingParent, circleRoomId);

    dbService = DatabaseService();
    await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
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
    gateway.dispose();
    await dbService.purgeAllData();
    await dbService.db.close();
  });

  group('ActiveRouteRoomService', () {
    test('startRouteRoom creates invite-only E2EE verified-only room for riding parents only and never links to Space', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA, ridingParentB, driver],
      );

      expect(routeRoomId, isNotEmpty);
      expect(routeRoomId, isNot(equals(circleRoomId)));
      expect(await gateway.roomType(routeRoomId), equals(carpoolRouteGpsRoomType));
      expect(await gateway.isEncryptedRoom(routeRoomId), isTrue);
      expect(gateway.isRoomVerifiedDevicesOnly(routeRoomId), isTrue);

      final joinRule = await gateway.getRoomState(routeRoomId, 'm.room.join_rules');
      expect(joinRule?['join_rule'], equals('invite'));

      final invited = await gateway.getInvitedMembers(routeRoomId);
      final joined = await gateway.getJoinedMembers(routeRoomId);
      expect(invited, unorderedEquals([ridingParentA, ridingParentB]));
      expect(joined, equals([driver]));
      expect(invited, isNot(contains(nonRidingParent)));

      // Never linked as m.space.child of Org Space or Circle room.
      expect(gateway.spaceChildrenOf(orgSpaceId), isNot(contains(routeRoomId)));
      expect(
        await gateway.getRoomState(orgSpaceId, 'm.space.child', stateKey: routeRoomId),
        isNull,
      );
      expect(
        await gateway.getRoomState(circleRoomId, 'm.space.child', stateKey: routeRoomId),
        isNull,
      );
    });

    test('startRouteRoom reuses active room for same scope and invites new riding parents', () async {
      final firstId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA],
      );
      await gateway.joinRoomAs(ridingParentA, firstId);

      final secondId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA, ridingParentB],
      );

      expect(secondId, equals(firstId));
      expect(await gateway.getJoinedMembers(firstId), unorderedEquals([driver, ridingParentA]));
      expect(await gateway.getInvitedMembers(firstId), equals([ridingParentB]));
    });

    test('sendRouteLocation sends encrypted org.carpool.location solely to routeRoomId and never to circleRoomId', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA],
      );
      await gateway.joinRoomAs(ridingParentA, routeRoomId);

      await routeService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: 'sched_tue',
        lat: 34.0522,
        lng: -118.2437,
        etaUpdates: const [
          {'member_id': 'kid_a', 'eta_timestamp': 1700000600000},
        ],
      );

      final routeTimeline = await gateway.readTimelineEvents(routeRoomId);
      expect(routeTimeline.length, equals(1));
      expect(routeTimeline.first.type, equals('org.carpool.location'));
      expect(routeTimeline.first.content['latitude'], equals(34.0522));
      expect(routeTimeline.first.content['longitude'], equals(-118.2437));
      expect(routeTimeline.first.content['schedule_id'], equals('sched_tue'));
      expect(routeTimeline.first.content['route_room_id'], equals(routeRoomId));

      // Circle room must NEVER receive location events.
      expect(await gateway.readTimelineEvents(circleRoomId), isEmpty);
    });

    test('sendRouteLocation refuses to send to Circle room or non-route room and does not queue', () async {
      await expectLater(
        () => routeService.sendRouteLocation(
          routeRoomId: circleRoomId,
          scheduleId: 'sched_tue',
          lat: 34.05,
          lng: -118.24,
          etaUpdates: const [],
        ),
        throwsStateError,
      );

      expect(await gateway.readTimelineEvents(circleRoomId), isEmpty);
      expect(await dbService.getPendingEvents(), isEmpty);
    });

    test('sendRouteLocation rejects without leaking or queueing when joined riding parent has no verified device', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA],
      );
      gateway.setUserDeviceVerified(ridingParentA, 'PA_DEV', false);
      await gateway.joinRoomAs(ridingParentA, routeRoomId);

      await expectLater(
        () => routeService.sendRouteLocation(
          routeRoomId: routeRoomId,
          scheduleId: 'sched_tue',
          lat: 34.0522,
          lng: -118.2437,
          etaUpdates: const [],
        ),
        throwsStateError,
      );

      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
      expect(await dbService.getPendingEvents(), isEmpty);
    });

    test('sendRouteLocation queues into ActiveDriveOutbox on transient connectivity failure and flushes on reconnect', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA],
      );
      await gateway.joinRoomAs(ridingParentA, routeRoomId);

      gateway.failSendsOffline = true;
      await routeService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: 'sched_tue',
        lat: 34.0600,
        lng: -118.2500,
        etaUpdates: const [
          {'member_id': 'kid_a', 'eta_timestamp': 1700000900000},
        ],
      );

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(1));
      expect(pending.first['event_type'], equals('org.carpool.location'));
      expect(pending.first['room_id'], equals(routeRoomId));
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);

      gateway.failSendsOffline = false;
      gateway.emitSyncCompleted();
      await _pumpEventLoop();

      expect(await dbService.getPendingEvents(), isEmpty);
      final routeTimeline = await gateway.readTimelineEvents(routeRoomId);
      expect(routeTimeline.length, equals(1));
      expect(routeTimeline.first.content['latitude'], equals(34.0600));
    });

    test('removeRiderFromRoute kicks departing rider parent and keeps remaining riders active', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA, ridingParentB],
      );
      await gateway.joinRoomAs(ridingParentA, routeRoomId);
      await gateway.joinRoomAs(ridingParentB, routeRoomId);

      await routeService.removeRiderFromRoute(routeRoomId, ridingParentB);

      final joined = await gateway.getJoinedMembers(routeRoomId);
      expect(joined, unorderedEquals([driver, ridingParentA]));
      expect(joined, isNot(contains(ridingParentB)));

      await routeService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: 'sched_tue',
        lat: 34.0700,
        lng: -118.2600,
        etaUpdates: const [],
      );
      expect((await gateway.readTimelineEvents(routeRoomId)).length, equals(1));
    });

    test('completeRoute clears pending outbox entries for route room, leaves room, and blocks subsequent sends', () async {
      final routeRoomId = await routeService.startRouteRoom(
        circleRoomId: circleRoomId,
        scheduleId: 'sched_tue',
        eventTimestamp: 1700000000000,
        ridingParentUserIds: [ridingParentA],
      );
      await gateway.joinRoomAs(ridingParentA, routeRoomId);

      gateway.failSendsOffline = true;
      await routeService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: 'sched_tue',
        lat: 34.0800,
        lng: -118.2700,
        etaUpdates: const [],
      );
      await outbox.enqueue(
        eventType: 'org.carpool.alert',
        roomId: circleRoomId,
        scheduleId: 'sched_tue',
        payload: {'message': 'Route alert'},
      );
      expect((await dbService.getPendingEvents()).length, equals(2));

      gateway.failSendsOffline = false;
      await routeService.completeRoute(routeRoomId);

      final joinedRooms = await gateway.listRooms(memberships: const ['join']);
      expect(joinedRooms.any((r) => r.roomId == routeRoomId), isFalse);

      // Route outbox entry cleared; Circle entry preserved.
      final remaining = await dbService.getPendingEvents();
      expect(remaining.length, equals(1));
      expect(remaining.first['room_id'], equals(circleRoomId));

      // Flushing never delivers anything to the completed route room.
      await outbox.flush();
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);

      // Subsequent sendRouteLocation on completed route throws cleanly.
      await expectLater(
        () => routeService.sendRouteLocation(
          routeRoomId: routeRoomId,
          scheduleId: 'sched_tue',
          lat: 34.0900,
          lng: -118.2800,
          etaUpdates: const [],
        ),
        throwsStateError,
      );
    });
  });
}

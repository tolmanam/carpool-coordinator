import 'dart:convert';

import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_matrix_gateway.dart';

Future<void> _pumpEventLoop() async {
  await Future<void>.delayed(const Duration(milliseconds: 30));
}

/// Gateway wrapper that injects an async delay and tracks raw [sendTimelineEvent]
/// invocations (including `txnId` order) for concurrency and idempotency tests.
class _SpyDelayedGateway extends FakeMatrixGateway {
  Duration sendDelay = Duration.zero;
  final List<({String roomId, String eventType, String? txnId, Map<String, dynamic> content})>
      recordedSends = [];
  Future<void> Function(int sendIndex)? onBeforeSend;

  @override
  Future<String> sendTimelineEvent(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String? txnId,
    bool requireVerifiedDevicesOnly = false,
  }) async {
    final idx = recordedSends.length;
    if (onBeforeSend != null) {
      await onBeforeSend!(idx);
    }
    if (sendDelay > Duration.zero) {
      await Future<void>.delayed(sendDelay);
    }
    final eventId = await super.sendTimelineEvent(
      roomId,
      eventType,
      content,
      txnId: txnId,
      requireVerifiedDevicesOnly: requireVerifiedDevicesOnly,
    );
    recordedSends.add((
      roomId: roomId,
      eventType: eventType,
      txnId: txnId,
      content: Map<String, dynamic>.from(content),
    ));
    return eventId;
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const driver = '@driver1:example.org';
  const parentA = '@parentA:example.org';
  const hs = 'https://matrix.example.org';

  late _SpyDelayedGateway gateway;
  late DatabaseService dbService;
  late ActiveDriveOutbox outbox;
  late String circleRoomId;
  late String routeRoomId;

  setUp(() async {
    gateway = _SpyDelayedGateway();
    await gateway.loginPassword(
      username: driver,
      password: 'pw',
      homeserverUrl: hs,
    );
    gateway.addUserDevice(driver, 'DRV_DEV', verified: true);
    gateway.addUserDevice(parentA, 'PA_DEV', verified: true);

    circleRoomId = await gateway.createRoom(
      name: 'Tuesday Circle',
      roomType: carpoolCircleRoomType,
      joinRule: 'restricted',
      enableEncryption: true,
    );
    routeRoomId = await gateway.createRoom(
      name: 'Carpool Route: sched_1',
      roomType: carpoolRouteGpsRoomType,
      joinRule: 'invite',
      enableEncryption: true,
      verifiedDevicesOnly: true,
      inviteUserIds: const [parentA],
    );
    await gateway.joinRoomAs(parentA, routeRoomId);

    dbService = DatabaseService();
    await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
    outbox = ActiveDriveOutbox(gateway: gateway, dbService: dbService);
  });

  tearDown(() async {
    outbox.dispose();
    gateway.dispose();
    await dbService.purgeAllData();
    await dbService.db.close();
  });

  group('ActiveDriveOutbox (US-207 Dead-Zone Queue)', () {
    test('enqueue persists location, checkin, and alert events to cached_pending_events', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.01, 'longitude': -118.41, 'seq': 1},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.checkin',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'member_id': 'kid_1', 'checkin_type': 'pickup'},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.alert',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'alert_type': 'delay_10m', 'message': 'Traffic'},
      );

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(3));
      expect(pending[0]['event_type'], equals('org.carpool.location'));
      expect(pending[0]['room_id'], equals(routeRoomId));
      expect(pending[1]['event_type'], equals('org.carpool.checkin'));
      expect(pending[1]['room_id'], equals(circleRoomId));
      expect(pending[2]['event_type'], equals('org.carpool.alert'));
      expect(pending[2]['room_id'], equals(circleRoomId));
    });

    test('flush replays events in strict FIFO order on syncCompleted reusing id as txnId', () async {
      gateway.failSendsOffline = true;

      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.01, 'longitude': -118.41, 'seq': 1},
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await outbox.enqueue(
        eventType: 'org.carpool.checkin',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'member_id': 'kid_1', 'seq': 2},
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.02, 'longitude': -118.42, 'seq': 3},
      );

      final queuedBefore = await dbService.getPendingEvents();
      final queuedIds = queuedBefore.map((r) => r['id'] as String).toList();
      expect(queuedIds.toSet().length, equals(3));

      // Still offline: syncCompleted must not delete items.
      gateway.emitSyncCompleted();
      await _pumpEventLoop();
      expect((await dbService.getPendingEvents()).length, equals(3));

      // Reconnect -> auto-flush via syncCompleted.
      gateway.failSendsOffline = false;
      gateway.emitSyncCompleted();
      await _pumpEventLoop();

      expect(await dbService.getPendingEvents(), isEmpty);
      expect(gateway.recordedSends.length, equals(3));
      expect(gateway.recordedSends[0].txnId, equals(queuedIds[0]));
      expect(gateway.recordedSends[0].content['seq'], equals(1));
      expect(gateway.recordedSends[1].txnId, equals(queuedIds[1]));
      expect(gateway.recordedSends[1].content['seq'], equals(2));
      expect(gateway.recordedSends[2].txnId, equals(queuedIds[2]));
      expect(gateway.recordedSends[2].content['seq'], equals(3));

      final routeEvents = await gateway.readTimelineEvents(routeRoomId);
      final circleEvents = await gateway.readTimelineEvents(circleRoomId);
      expect(routeEvents.length, equals(2));
      expect(circleEvents.length, equals(1));
    });

    test('concurrent flush calls are deduplicated and share active flush', () async {
      gateway.sendDelay = const Duration(milliseconds: 40);

      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.01, 'longitude': -118.41},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.alert',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'alert_type': 'delay_5m', 'message': 'Minor delay'},
      );

      await Future.wait([
        outbox.flush(),
        outbox.flush(),
        outbox.flush(),
      ]);

      expect(gateway.recordedSends.length, equals(2));
      expect(await dbService.getPendingEvents(), isEmpty);
      expect((await gateway.readTimelineEvents(routeRoomId)).length, equals(1));
      expect((await gateway.readTimelineEvents(circleRoomId)).length, equals(1));
    });

    test('transient failure mid-flush preserves FIFO order without dropping later items', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'seq': 1},
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'seq': 2},
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await outbox.enqueue(
        eventType: 'org.carpool.alert',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'seq': 3},
      );

      gateway.onBeforeSend = (idx) async {
        if (idx == 1) {
          gateway.failNextSend = true;
        }
      };

      await outbox.flush();

      final remaining = await dbService.getPendingEvents();
      expect(remaining.length, equals(2));
      expect(jsonDecode(remaining[0]['payload_json'] as String)['seq'], equals(2));
      expect(jsonDecode(remaining[1]['payload_json'] as String)['seq'], equals(3));

      gateway.onBeforeSend = null;
      await outbox.flush();
      expect(await dbService.getPendingEvents(), isEmpty);
      expect(
        gateway.recordedSends.map((s) => s.content['seq']).toList(),
        equals([1, 2, 3]),
      );
    });

    test('drops queued entries for rooms the user is no longer joined to', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.checkin',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'member_id': 'kid_1'},
      );

      await gateway.leave(routeRoomId);
      await outbox.flush();

      expect(await dbService.getPendingEvents(), isEmpty);
      expect(
        gateway.recordedSends.map((s) => s.roomId).toList(),
        equals([circleRoomId]),
      );
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
    });

    test('clearForRoom removes only that room pending entries', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.alert',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'message': 'Keep me'},
      );

      await outbox.clearForRoom(routeRoomId);
      final remaining = await dbService.getPendingEvents();
      expect(remaining.length, equals(1));
      expect(remaining.first['room_id'], equals(circleRoomId));

      await outbox.flush();
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
      expect((await gateway.readTimelineEvents(circleRoomId)).length, equals(1));
    });

    test('never sends queued location events after purgeAllData() or logout()', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );
      await outbox.enqueue(
        eventType: 'org.carpool.checkin',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'member_id': 'kid_1'},
      );

      await dbService.purgeAllData();
      await gateway.logout();
      await outbox.flush();

      expect(gateway.recordedSends, isEmpty);
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
      expect(await gateway.readTimelineEvents(circleRoomId), isEmpty);
    });

    test('stops mid-flush and never sends remaining items if purgeAllData() runs during in-flight send', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.checkin',
        roomId: circleRoomId,
        scheduleId: 'sched_1',
        payload: {'seq': 1},
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'seq': 2, 'latitude': 34.1, 'longitude': -118.2},
      );

      gateway.onBeforeSend = (idx) async {
        if (idx == 0) {
          await dbService.purgeAllData();
        }
      };

      await outbox.flush();

      expect(gateway.recordedSends.length, equals(1));
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
    });

    test('never sends queued location events for a deactivated route room even if still joined', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );

      await outbox.deactivateRoom(routeRoomId);
      await outbox.flush();

      expect(gateway.recordedSends, isEmpty);
      expect(await dbService.getPendingEvents(), isEmpty);
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
    });

    test('never leaks queued location event to an unverified riding parent on flush', () async {
      gateway.failSendsOffline = true;
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );

      gateway.setUserDeviceVerified(parentA, 'PA_DEV', false);
      gateway.failSendsOffline = false;
      await outbox.flush();

      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
      expect(await dbService.getPendingEvents(), isEmpty);
    });

    test('re-sending same queued txnId after post-ack drop is idempotent', () async {
      await outbox.enqueue(
        eventType: 'org.carpool.location',
        roomId: routeRoomId,
        scheduleId: 'sched_1',
        payload: {'latitude': 34.05, 'longitude': -118.25},
      );
      final row = (await dbService.getPendingEvents()).single;
      final txnId = row['id'] as String;

      // Simulate server already accepted this txnId before client saw ack.
      await gateway.sendTimelineEvent(
        routeRoomId,
        'org.carpool.location',
        {'latitude': 34.05, 'longitude': -118.25},
        txnId: txnId,
        requireVerifiedDevicesOnly: true,
      );

      await outbox.flush();
      expect(await dbService.getPendingEvents(), isEmpty);
      expect((await gateway.readTimelineEvents(routeRoomId)).length, equals(1));
    });
  });
}

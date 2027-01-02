import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/active_route_room_service.dart';
import 'package:carpool_coordinator/services/background_streaming_service.dart';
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

  const driver = '@driver:example.org';
  const parentA = '@parentA:example.org';
  const hs = 'https://matrix.example.org';

  late FakeMatrixGateway gateway;
  late DatabaseService dbService;
  late ActiveDriveOutbox outbox;
  late ActiveRouteRoomService routeService;
  late BackgroundStreamingService streamingService;
  late String circleRoomId;
  late String routeRoomId;

  setUp(() async {
    gateway = FakeMatrixGateway();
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

    dbService = DatabaseService();
    await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
    outbox = ActiveDriveOutbox(gateway: gateway, dbService: dbService);
    routeService = ActiveRouteRoomService(
      gateway: gateway,
      dbService: dbService,
      outbox: outbox,
    );
    streamingService = BackgroundStreamingService(
      activeRouteRoomService: routeService,
    );

    routeRoomId = await routeService.startRouteRoom(
      circleRoomId: circleRoomId,
      scheduleId: 'schedule_test_101',
      eventTimestamp: 1700000000000,
      ridingParentUserIds: const [parentA],
    );
    await gateway.joinRoomAs(parentA, routeRoomId);
  });

  tearDown(() async {
    streamingService.dispose();
    routeService.dispose();
    outbox.dispose();
    gateway.dispose();
    await dbService.purgeAllData();
    await dbService.db.close();
  });

  group('BackgroundStreamingService Unit Tests', () {
    test('Starts and stops background location streaming and emits initial location solely to route room', () async {
      expect(streamingService.isBackgroundStreamingActive, isFalse);
      expect(streamingService.activeScheduleId, isNull);
      expect(streamingService.activeRouteRoomId, isNull);

      await streamingService.startBackgroundLocationStreaming(
        routeRoomId: routeRoomId,
        scheduleId: 'schedule_test_101',
        initialLat: 34.05,
        initialLng: -118.24,
      );

      expect(streamingService.isBackgroundStreamingActive, isTrue);
      expect(streamingService.activeScheduleId, equals('schedule_test_101'));
      expect(streamingService.activeRouteRoomId, equals(routeRoomId));

      final routeEvents = await gateway.readTimelineEvents(routeRoomId);
      expect(routeEvents.length, equals(1));
      expect(routeEvents.first.type, equals('org.carpool.location'));
      expect(routeEvents.first.content['latitude'], equals(34.05));
      expect(routeEvents.first.content['longitude'], equals(-118.24));
      expect(await gateway.readTimelineEvents(circleRoomId), isEmpty);

      await streamingService.stopBackgroundLocationStreaming();

      expect(streamingService.isBackgroundStreamingActive, isFalse);
      expect(streamingService.activeScheduleId, isNull);
      expect(streamingService.activeRouteRoomId, isNull);
    });

    test('Queues initial location into ActiveDriveOutbox during dead zone and flushes on reconnect', () async {
      gateway.failSendsOffline = true;

      await streamingService.startBackgroundLocationStreaming(
        routeRoomId: routeRoomId,
        scheduleId: 'schedule_test_101',
        initialLat: 34.05,
        initialLng: -118.24,
      );

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(1));
      expect(pending.first['room_id'], equals(routeRoomId));
      expect(pending.first['event_type'], equals('org.carpool.location'));

      gateway.failSendsOffline = false;
      gateway.emitSyncCompleted();
      await _pumpEventLoop();

      expect(await dbService.getPendingEvents(), isEmpty);
      final routeEvents = await gateway.readTimelineEvents(routeRoomId);
      expect(routeEvents.length, equals(1));
      expect(routeEvents.first.content['latitude'], equals(34.05));
    });

    test('stopBackgroundLocationStreaming with completeRoute clears outbox and leaves route room', () async {
      gateway.failSendsOffline = true;
      await streamingService.startBackgroundLocationStreaming(
        routeRoomId: routeRoomId,
        scheduleId: 'schedule_test_101',
        initialLat: 34.05,
        initialLng: -118.24,
      );
      expect((await dbService.getPendingEvents()).length, equals(1));

      gateway.failSendsOffline = false;
      await streamingService.stopBackgroundLocationStreaming(completeRoute: true);

      expect(streamingService.isBackgroundStreamingActive, isFalse);
      expect(await dbService.getPendingEvents(), isEmpty);
      final joined = await gateway.listRooms(memberships: const ['join']);
      expect(joined.any((r) => r.roomId == routeRoomId), isFalse);
    });

    test('Refuses to start streaming when joined riding parent has no verified device', () async {
      gateway.setUserDeviceVerified(parentA, 'PA_DEV', false);

      await expectLater(
        () => streamingService.startBackgroundLocationStreaming(
          routeRoomId: routeRoomId,
          scheduleId: 'schedule_test_101',
          initialLat: 34.05,
          initialLng: -118.24,
        ),
        throwsStateError,
      );

      expect(streamingService.isBackgroundStreamingActive, isFalse);
      expect(streamingService.activeRouteRoomId, isNull);
      expect(await dbService.getPendingEvents(), isEmpty);
      expect(await gateway.readTimelineEvents(routeRoomId), isEmpty);
    });

    test('Emits periodic location ticks and stops cleanly on stopBackgroundLocationStreaming', () async {
      await streamingService.startBackgroundLocationStreaming(
        routeRoomId: routeRoomId,
        scheduleId: 'schedule_test_101',
        updateIntervalSeconds: 1,
        initialLat: 34.05,
        initialLng: -118.24,
      );

      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final countBeforeStop = (await gateway.readTimelineEvents(routeRoomId)).length;
      expect(countBeforeStop, greaterThanOrEqualTo(2));

      await streamingService.stopBackgroundLocationStreaming();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect((await gateway.readTimelineEvents(routeRoomId)).length, equals(countBeforeStop));
      expect(await gateway.readTimelineEvents(circleRoomId), isEmpty);
    });

    test('Periodic timer cancels itself when route is deactivated externally via completeRoute', () async {
      await streamingService.startBackgroundLocationStreaming(
        routeRoomId: routeRoomId,
        scheduleId: 'schedule_test_101',
        updateIntervalSeconds: 1,
        initialLat: 34.05,
        initialLng: -118.24,
      );
      expect(streamingService.isBackgroundStreamingActive, isTrue);

      await routeService.completeRoute(routeRoomId);
      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(streamingService.isBackgroundStreamingActive, isFalse);
      expect(streamingService.activeRouteRoomId, isNull);
    });
  });
}

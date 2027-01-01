import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'package:carpool_coordinator/services/background_streaming_service.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/in_memory_device_key_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late DatabaseService dbService;
  late MatrixService matrixService;
  late BackgroundStreamingService streamingService;
  late List<http.Request> capturedRequests;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    capturedRequests = [];
    dbService = DatabaseService();
    await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);

    final client = MockClient((request) async {
      capturedRequests.add(request);
      if (request.url.path.endsWith('/login')) {
        return http.Response(
          jsonEncode({
            'access_token': 'tok_123',
            'user_id': '@driver:matrix.org',
            'device_id': 'DEV_STREAM',
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/sync')) {
        return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
      }
      if (request.url.path.contains('/_matrix/client/v3/pushers/set')) {
        return http.Response('{}', 200);
      }
      return http.Response('{}', 200);
    });

    matrixService = MatrixService(
      dbService: dbService,
      client: client,
      deviceKeyStore: InMemoryDeviceKeyStore(),
    );
    streamingService = BackgroundStreamingService(
      matrixService: matrixService,
      client: client,
    );
  });

  tearDown(() async {
    await streamingService.stopBackgroundLocationStreaming();
    await dbService.purgeAllData();
  });

  group('BackgroundStreamingService Unit Tests', () {
    test('Starts and stops background location streaming and emits initial location', () async {
      expect(streamingService.isBackgroundStreamingActive, false);
      expect(streamingService.activeScheduleId, null);

      await streamingService.startBackgroundLocationStreaming(
        'schedule_test_101',
        initialLat: 34.05,
        initialLng: -118.24,
      );

      expect(streamingService.isBackgroundStreamingActive, true);
      expect(streamingService.activeScheduleId, 'schedule_test_101');

      final pending = await dbService.getPendingEvents();
      expect(pending.length, equals(1));
      final payload = jsonDecode(pending.first['payload_json'] as String) as Map<String, dynamic>;
      expect(payload['latitude'], equals(34.05));
      expect(payload['longitude'], equals(-118.24));

      await streamingService.stopBackgroundLocationStreaming();

      expect(streamingService.isBackgroundStreamingActive, false);
      expect(streamingService.activeScheduleId, null);
    });

    test('Registers Matrix Push Gateway pusher online with expected HTTP payload', () async {
      await matrixService.login('@driver:matrix.org', 'password', homeserverUrl: 'https://matrix.org');
      capturedRequests.clear();

      final success = await streamingService.registerPushGatewayPusher(
        pushkey: 'real_pushkey_xyz123',
        appId: 'org.carpool.coordinator',
        appDisplayName: 'Carpool Coordinator App',
        deviceDisplayName: 'Pixel 8 Pro',
      );

      expect(success, true);
      final req = capturedRequests.firstWhere((r) => r.url.path == '/_matrix/client/v3/pushers/set');
      expect(req.method, equals('POST'));
      expect(req.headers['Authorization'], equals('Bearer tok_123'));
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['pushkey'], equals('real_pushkey_xyz123'));
      expect(body['kind'], equals('http'));
      expect(body['app_id'], equals('org.carpool.coordinator'));
      expect(body['data']['url'], equals('https://matrix.org/_matrix/push/v1/notify'));
    });

    test('Returns false when Push Gateway registration fails with HTTP 500', () async {
      final failingClient = MockClient((request) async {
        if (request.url.path.endsWith('/login')) {
          return http.Response(
            jsonEncode({
              'access_token': 'tok_123',
              'user_id': '@driver:matrix.org',
              'device_id': 'DEV_FAIL',
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/sync')) {
          return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
        }
        if (request.url.path.endsWith('/pushers/set')) {
          return http.Response('Server Error', 500);
        }
        return http.Response('{}', 200);
      });
      final failMatrix = MatrixService(
        dbService: dbService,
        client: failingClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      final failStreaming = BackgroundStreamingService(
        matrixService: failMatrix,
        client: failingClient,
      );
      await failMatrix.login('@driver:matrix.org', 'password', homeserverUrl: 'https://matrix.org');

      final success = await failStreaming.registerPushGatewayPusher(
        pushkey: 'pushkey',
        appId: 'org.carpool.coordinator',
        appDisplayName: 'Carpool Coordinator App',
        deviceDisplayName: 'Pixel 8 Pro',
      );
      expect(success, false);
    });

    test('Dispatches high priority alert push notification with urgent_push_alert type', () async {
      await streamingService.sendHighPriorityAlertPushNotification(
        'schedule_test_101',
        'Severe Delay',
        'Driver delayed by 15 minutes due to heavy traffic',
      );

      final pendingEvents = await dbService.getPendingEvents();
      expect(pendingEvents.length, equals(1));
      final payload = jsonDecode(pendingEvents.first['payload_json'] as String) as Map<String, dynamic>;
      expect(payload['alert_type'], equals('urgent_push_alert'));
      expect(payload['message'], equals('Severe Delay: Driver delayed by 15 minutes due to heavy traffic'));
    });
  });
}

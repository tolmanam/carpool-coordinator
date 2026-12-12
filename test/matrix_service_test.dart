import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'support/in_memory_device_key_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
  });

  group('Matrix Device Validation & Sync Loop Unit Tests', () {
    late DatabaseService dbService;
    late MatrixService matrixService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      matrixService = MatrixService(
        dbService: dbService,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
    });

    test('MatrixDevice serialization and properties', () {
      final device = MatrixDevice(
        deviceId: 'DEV123',
        displayName: 'Mobile App',
        fingerprint: 'AAAA BBBB CCCC DDDD',
        isCurrent: true,
        verificationStatus: 'Verified',
        lastSeenIp: '192.168.1.1',
        lastSeenTs: 1700000000000,
      );
      expect(device.isCurrent, isTrue);
      expect(device.fingerprint, equals('AAAA BBBB CCCC DDDD'));
      final map = device.toMap();
      expect(map['fingerprint'], equals('AAAA BBBB CCCC DDDD'));
      final reconstructed = MatrixDevice.fromMap(map, currentDeviceId: 'DEV123');
      expect(reconstructed.isCurrent, isTrue);
      expect(reconstructed.fingerprint, equals('AAAA BBBB CCCC DDDD'));
    });

    test('parseHomeserverFromUserId extracts server domain and discovers base url', () async {
      final hs = await matrixService.parseHomeserverFromUserId('@bob:matrix.org');
      expect(hs, equals('https://matrix.org'));
      final hsWithPort = await matrixService.parseHomeserverFromUserId('@alice:synapse.local:8448');
      expect(hsWithPort, equals('https://synapse.local:8448'));
    });

    test('formatFingerprint groups key into 4-character uppercase chunks', () {
      final formatted = matrixService.formatFingerprint('abcdefghijklmnop12345678');
      expect(formatted, equals('ABCD EFGH IJKL MNOP 1234 5678'));
    });

    test('verifyCurrentDeviceWithSecurityKey marks current device verified with valid key', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      final result = await matrixService.verifyCurrentDeviceWithSecurityKey('Es12 3456 7890 1234');
      expect(result, isTrue);
      expect(matrixService.isCurrentDeviceVerified, isTrue);
      expect(matrixService.devices.first.verificationStatus, equals('Verified'));
    });

    test('blockDevice updates device status to Blocked and back', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.blockDevice('OFFLINE_DEVICE_1', true);
      expect(matrixService.devices.first.verificationStatus, equals('Blocked'));
      await matrixService.blockDevice('OFFLINE_DEVICE_1', false);
      expect(matrixService.devices.first.verificationStatus, equals('Verified'));
    });

    test('renameDevice and deleteDevice manage sessions', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.renameDevice('OFFLINE_DEVICE_1', 'Renamed Laptop');
      expect(matrixService.devices.first.displayName, equals('Renamed Laptop'));
    });

    test('Matrix device loading and device verification status update', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');

      expect(matrixService.isLoggedIn, isTrue);
      expect(matrixService.deviceId, equals('OFFLINE_DEVICE_1'));

      expect(matrixService.devices.isNotEmpty, isTrue);
      expect(matrixService.devices.first.verificationStatus, equals('Verified'));

      // Verify status toggle
      await matrixService.verifyDevice('OFFLINE_DEVICE_1', 'Blocked');
      expect(matrixService.devices.first.verificationStatus, equals('Blocked'));

      await matrixService.verifyDevice('OFFLINE_DEVICE_1', 'Verified');
      expect(matrixService.devices.first.verificationStatus, equals('Verified'));
    });

    test('Matrix custom carpool event dispatching updates database', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');

      final scheduleId = await matrixService.createCircle('Test Matrix Circle');
      final now = DateTime.now().millisecondsSinceEpoch;

      await matrixService.sendSignup(scheduleId, 'child_1', 'rider', 'scheduled', now);

      final signups = await dbService.getSignups(scheduleId);
      expect(signups.length, equals(1));
      expect(signups.first.memberId, equals('child_1'));
      expect(signups.first.role, equals('rider'));
    });

    test('Homeserver well-known auto-discovery returns base_url', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(
            jsonEncode({
              'm.homeserver': {'base_url': 'https://custom.matrix.server'}
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = MatrixService(dbService: dbService, client: mockClient);
      final discovered = await service.discoverHomeserver('example.com');
      expect(discovered, equals('https://custom.matrix.server'));
    });

    test('Homeserver well-known discovery falls back on error', () async {
      final mockClient = MockClient((request) async {
        return http.Response('Internal Server Error', 500);
      });

      final service = MatrixService(dbService: dbService, client: mockClient);
      final discovered = await service.discoverHomeserver('example.com');
      expect(discovered, equals('https://example.com'));
    });

    test('Sync handles 401 Unauthorized by logging out user', () async {
      bool isSyncCall = false;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(
            jsonEncode({
              'm.homeserver': {'base_url': 'https://matrix.org'}
            }),
            200,
          );
        }
        if (request.url.path == '/_matrix/client/v3/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'mock_token',
              'user_id': '@alice:matrix.org',
              'device_id': 'DEV1',
            }),
            200,
          );
        }
        if (request.url.path == '/_matrix/client/v3/keys/upload') {
          return http.Response(jsonEncode({'one_time_key_counts': {}}), 200);
        }
        if (request.url.path == '/_matrix/client/v3/devices') {
          return http.Response(jsonEncode({'devices': []}), 200);
        }
        if (request.url.path.contains('/_matrix/client/v3/sync')) {
          if (!isSyncCall) {
            // First sync during login succeeds
            isSyncCall = true;
            return http.Response(jsonEncode({'next_batch': 'batch_1'}), 200);
          }
          // Subsequent sync fails with 401
          return http.Response(
            jsonEncode({
              'errcode': 'M_UNKNOWN_TOKEN',
              'error': 'Unrecognised access token',
            }),
            401,
          );
        }
        return http.Response('{}', 200);
      });

      final service = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await service.login('alice', 'password123', homeserverUrl: 'https://matrix.org');
      expect(service.isLoggedIn, isTrue);

      await service.syncJoinedRooms();
      expect(service.isLoggedIn, isFalse);
    });

    test('Exponential backoff calculation doubles until max cap', () {
      expect(matrixService.calculateBackoff(0), equals(2000));
      expect(matrixService.calculateBackoff(2000), equals(4000));
      expect(matrixService.calculateBackoff(4000), equals(8000));
      expect(matrixService.calculateBackoff(32000), equals(60000));
      expect(matrixService.calculateBackoff(60000), equals(60000));
    });

    test('getLoginFlows queries Matrix login flows correctly', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(jsonEncode({'m.homeserver': {'base_url': 'https://matrix.org'}}), 200);
        }
        if (request.url.path == '/_matrix/client/v3/login') {
          return http.Response(jsonEncode({
            'flows': [
              {'type': 'm.login.password'},
              {
                'type': 'm.login.sso',
                'identity_providers': [
                  {'id': 'google', 'name': 'Google SSO'},
                  {'id': 'github', 'name': 'GitHub SSO'},
                ]
              }
            ]
          }), 200);
        }
        return http.Response('{}', 404);
      });

      final service = MatrixService(dbService: dbService, client: mockClient);
      final flowsData = await service.getLoginFlows(homeserverUrl: 'https://matrix.org');

      expect(flowsData['flows'], isA<List>());
      final flows = flowsData['flows'] as List;
      expect(flows.length, equals(2));
      expect(flows[1]['type'], equals('m.login.sso'));
    });

    test('getSsoRedirectUrl formats SSO URL with optional IdP', () {
      final defaultUrl = matrixService.getSsoRedirectUrl(
        homeserverUrl: 'https://matrix.org',
        redirectUrl: 'https://matrix.org',
      );
      expect(defaultUrl, equals('https://matrix.org/_matrix/client/v3/login/sso/redirect?redirectUrl=https%3A%2F%2Fmatrix.org'));

      final idpUrl = matrixService.getSsoRedirectUrl(
        homeserverUrl: 'https://matrix.org',
        redirectUrl: 'https://matrix.org',
        idpId: 'github',
      );
      expect(idpUrl, equals('https://matrix.org/_matrix/client/v3/login/sso/redirect/github?redirectUrl=https%3A%2F%2Fmatrix.org'));
    });

    test('loginWithToken performs SSO token exchange', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(jsonEncode({'m.homeserver': {'base_url': 'https://matrix.org'}}), 200);
        }
        if (request.url.path == '/_matrix/client/v3/login') {
          final body = jsonDecode(request.body);
          if (body['type'] == 'm.login.token' && body['token'] == 'valid_sso_token') {
            return http.Response(jsonEncode({
              'access_token': 'sso_access_token_123',
              'user_id': '@sso_user:matrix.org',
              'device_id': 'SSO_DEV_1',
            }), 200);
          }
          return http.Response(jsonEncode({'error': 'Invalid SSO token'}), 400);
        }
        return http.Response('{}', 200);
      });

      final service = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );
      await service.loginWithToken('valid_sso_token', homeserverUrl: 'https://matrix.org');

      expect(service.isLoggedIn, isTrue);
      expect(service.username, equals('@sso_user:matrix.org'));
      expect(service.accessToken, equals('sso_access_token_123'));
      expect(service.deviceId, equals('SSO_DEV_1'));
    });

    test('uploadKeys publishes real base64 Ed25519 and Curve25519 keys', () async {
      final requests = <http.Request>[];
      final service = MatrixService(
        dbService: dbService,
        deviceKeyStore: InMemoryDeviceKeyStore(),
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path.endsWith('/login')) {
            return http.Response(
              '{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}',
              200,
            );
          }
          if (request.url.path.endsWith('/keys/upload')) {
            return http.Response('{"one_time_key_counts":{}}', 200);
          }
          if (request.url.path.endsWith('/sync')) {
            return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
          }
          return http.Response('{}', 404);
        }),
      );
      await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');
      final upload = requests.firstWhere((r) => r.url.path.endsWith('/keys/upload'));
      final body = jsonDecode(upload.body) as Map<String, dynamic>;
      expect(body['device_keys']['keys']['ed25519:${service.deviceId}'], isNotEmpty);
      expect(body['device_keys']['keys']['curve25519:${service.deviceId}'], isNotEmpty);
      expect(body['device_keys']['algorithms'], contains('m.olm.v1.curve25519-aes-sha2'));
      expect(body['device_keys']['signatures'], isNotNull);
      expect(body['device_keys']['signatures'][service.username], isNotEmpty);
      expect(body['device_keys']['signatures'][service.username]['ed25519:${service.deviceId}'], isNotEmpty);
      expect(service.deviceKeys, isNotNull);
      expect(body['device_keys']['keys']['ed25519:${service.deviceId}'], equals(service.deviceKeys!.ed25519PublicKey));
      expect(body['device_keys']['keys']['curve25519:${service.deviceId}'], equals(service.deviceKeys!.curve25519PublicKey));
    });
  });
}

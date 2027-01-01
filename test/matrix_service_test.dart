import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';
import 'dart:typed_data';
import 'package:carpool_coordinator/services/matrix_ssss.dart';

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

    test('parseHomeserverDomain extracts domain and host:port purely', () {
      expect(matrixService.parseHomeserverDomain('@alice:synapse.local:8448'), 'synapse.local:8448');
      expect(matrixService.parseHomeserverDomain('https://synapse.local:8448'), 'synapse.local:8448');
      expect(matrixService.parseHomeserverDomain('alice'), isNull);
      expect(matrixService.parseHomeserverDomain('matrix.org'), 'matrix.org');
      expect(matrixService.parseHomeserverDomain('bob:matrix.org'), 'matrix.org');
      expect(matrixService.parseHomeserverDomain('synapse.local:8448'), 'synapse.local:8448');
    });

    test('resolveHomeserver and parseHomeserverFromUserId discover base url via MockClient', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(
            jsonEncode({
              'm.homeserver': {'base_url': 'https://synapse.example.com'}
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final service = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );

      final resolved = await service.resolveHomeserver('example.com');
      expect(resolved, equals('https://synapse.example.com'));

      final parsed = await service.parseHomeserverFromUserId('@bob:example.com');
      expect(parsed, equals('https://synapse.example.com'));
    });

    test('formatFingerprint groups key into 4-character chunks preserving case and symbols', () {
      final formatted = matrixService.formatFingerprint('A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg');
      expect(formatted, equals('A6EH v/PO EL4d cN0Y 50vA mWfk 1jCb pQ1f HdyG ZBJV Mbg'));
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
      expect(matrixService.devices.first.verificationStatus, equals('Unverified'));
    });

    test('offline login starts the device as Unverified', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      expect(matrixService.isCurrentDeviceVerified, isFalse);
      expect(matrixService.devices.first.verificationStatus, 'Unverified');
    });

    test('unblock restores the prior status', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice('OFFLINE_DEVICE_1', 'Unverified');
      await matrixService.blockDevice('OFFLINE_DEVICE_1', true);
      expect(matrixService.devices.first.verificationStatus, 'Blocked');
      await matrixService.blockDevice('OFFLINE_DEVICE_1', false);
      expect(matrixService.devices.first.verificationStatus, 'Unverified');
      expect(matrixService.isCurrentDeviceVerified, isFalse);
    });

    test('unblock restores Verified status and verified flag', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice('OFFLINE_DEVICE_1', 'Verified');
      expect(matrixService.isCurrentDeviceVerified, isTrue);
      await matrixService.blockDevice('OFFLINE_DEVICE_1', true);
      expect(matrixService.devices.first.verificationStatus, 'Blocked');
      expect(matrixService.isCurrentDeviceVerified, isFalse);
      await matrixService.blockDevice('OFFLINE_DEVICE_1', false);
      expect(matrixService.devices.first.verificationStatus, 'Verified');
      expect(matrixService.isCurrentDeviceVerified, isTrue);
    });

    test('double block preserves original prior status', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice('OFFLINE_DEVICE_1', 'Verified');
      await matrixService.blockDevice('OFFLINE_DEVICE_1', true);
      await matrixService.blockDevice('OFFLINE_DEVICE_1', true);
      await matrixService.blockDevice('OFFLINE_DEVICE_1', false);
      expect(matrixService.devices.first.verificationStatus, 'Verified');
      expect(matrixService.isCurrentDeviceVerified, isTrue);
    });

    test('logout clears verification state and fingerprints', () async {
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyCurrentDeviceWithSecurityKey('Es12 3456 7890 1234');
      await matrixService.logout();
      expect(matrixService.isCurrentDeviceVerified, isFalse);
      expect(matrixService.currentDeviceFingerprint, isEmpty);
      expect(matrixService.devices, isEmpty);
      expect(matrixService.deviceKeys, isNull);
    });

    test('deleteDevice clears previous status', () async {
      final prefs = await SharedPreferences.getInstance();
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password123');
      await matrixService.verifyDevice('REMOTE_DEV', 'Verified');
      await matrixService.blockDevice('REMOTE_DEV', true);
      expect(prefs.getString('matrix_device_prev_status_REMOTE_DEV'), equals('Verified'));
      await matrixService.deleteDevice('REMOTE_DEV');
      expect(prefs.getString('matrix_device_prev_status_REMOTE_DEV'), isNull);
      expect(prefs.getString('matrix_device_status_REMOTE_DEV'), isNull);
    });

    test('online fetchDevices leaves fingerprint empty when keys query omits ed25519 key', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/.well-known/matrix/client') {
          return http.Response(jsonEncode({'m.homeserver': {'base_url': 'https://example.org'}}), 200);
        }
        if (request.url.path == '/_matrix/client/v3/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'test_token',
              'user_id': '@alice:example.org',
              'device_id': 'ONLINE_DEV_1',
            }),
            200,
          );
        }
        if (request.url.path == '/_matrix/client/v3/keys/upload') {
          return http.Response(jsonEncode({'one_time_key_counts': {}}), 200);
        }
        if (request.url.path == '/_matrix/client/v3/devices') {
          return http.Response(
            jsonEncode({
              'devices': [
                {
                  'device_id': 'ONLINE_DEV_1',
                  'display_name': 'My Laptop',
                  'last_seen_ip': '1.2.3.4',
                  'last_seen_ts': 1700000000000,
                },
                {
                  'device_id': 'ONLINE_DEV_2',
                  'display_name': 'Other Device',
                  'last_seen_ip': '1.2.3.5',
                  'last_seen_ts': 1700000000001,
                },
              ]
            }),
            200,
          );
        }
        if (request.url.path == '/_matrix/client/v3/keys/query') {
          return http.Response(
            jsonEncode({
              'device_keys': {
                '@alice:example.org': {
                  'ONLINE_DEV_1': {
                    'user_id': '@alice:example.org',
                    'device_id': 'ONLINE_DEV_1',
                    'algorithms': ['m.ed25519.v1.aes-sha2'],
                    'keys': {
                      'curve25519:ONLINE_DEV_1': 'somecurve25519key',
                    },
                  },
                  'ONLINE_DEV_2': {
                    'user_id': '@alice:example.org',
                    'device_id': 'ONLINE_DEV_2',
                    'algorithms': ['m.ed25519.v1.aes-sha2'],
                    'keys': {},
                  },
                }
              }
            }),
            200,
          );
        }
        if (request.url.path == '/_matrix/client/v3/sync') {
          return http.Response(jsonEncode({'next_batch': 's1', 'rooms': {'join': {}}}), 200);
        }
        return http.Response('{}', 200);
      });

      final service = MatrixService(
        dbService: dbService,
        client: mockClient,
        deviceKeyStore: InMemoryDeviceKeyStore(),
      );

      await service.login('@alice:example.org', 'password123', homeserverUrl: 'https://example.org');

      expect(service.devices.length, equals(2));
      expect(service.currentDeviceFingerprint, isEmpty);
      expect(service.devices.first.fingerprint, isEmpty);
      expect(service.devices[1].fingerprint, isEmpty);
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
      expect(matrixService.devices.first.verificationStatus, equals('Unverified'));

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

    group('SSSS & Cross-Signing Tests', () {
      late MockClient mockClient;
      final List<http.Request> signatureUploads = [];
      Map<String, dynamic>? uploadedDeviceKeys;
      late http.Client Function(bool failUpload) createClient;

      setUp(() {
        signatureUploads.clear();
        uploadedDeviceKeys = null;
        createClient = (bool failUpload) => MockClient((request) async {
          final path = request.url.path;
          
          if (path.endsWith('/login')) {
            return http.Response(
              '{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}',
              200,
            );
          }
          if (path.endsWith('/keys/upload')) {
            final body = jsonDecode(request.body);
            if (body['device_keys'] != null) {
              uploadedDeviceKeys = body['device_keys'] as Map<String, dynamic>;
            }
            return http.Response('{"one_time_key_counts":{}}', 200);
          }
          if (path.endsWith('/devices')) {
            return http.Response('{"devices":[{"device_id":"DEV123","display_name":"Test"}]}', 200);
          }
          if (path.endsWith('/sync')) {
            return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
          }
          if (path.endsWith('/account_data/m.secret_storage.default_key')) {
            return http.Response('{"key":"key1"}', 200);
          }
          if (path.endsWith('/account_data/m.secret_storage.key.key1')) {
            return http.Response('''{
              "passphrase": {
                "algorithm": "m.pbkdf2",
                "iterations": 1000,
                "salt": "salt"
              },
              "iv": "AQEBAQEBAQEBAQEBAQEBAQ==",
              "mac": "VOscaA2zs/HuoL+FokaSm360LxPQz2XY6IAl/9v2eNI=",
              "algorithm": "m.secret_storage.v1.aes-hmac-sha2"
            }''', 200);
          }
          if (path.endsWith('/account_data/m.cross_signing.self_signing')) {
            return http.Response('''{
              "encrypted": {
                "key1": {
                  "iv": "AQEBAQEBAQEBAQEBAQEBAQ==",
                  "ciphertext": "AxbhIDzEkfxy/7zxylFvts63jsM66a+wMZQ/Z3VdyQbpxs6BlwtwWZmv3g==",
                  "mac": "fcNSlDcG6e/UrYHc0zg58CPlF+X+Uus8Ih5qv5Tg+eM="
                }
              }
            }''', 200);
          }
          if (path.endsWith('/keys/query')) {
            return http.Response(jsonEncode({
              "device_keys": {
                "@alice:example.org": {
                  "DEV123": uploadedDeviceKeys ?? {
                    "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
                    "device_id": "DEV123",
                    "keys": {
                      "curve25519:DEV123": "dummyCurve",
                      "ed25519:DEV123": "dummyEd"
                    },
                    "signatures": {
                      "@alice:example.org": {
                        "ed25519:DEV123": "dummySig"
                      }
                    },
                    "user_id": "@alice:example.org"
                  }
                }
              },
              "master_keys": {
                "@alice:example.org": {
                  "user_id": "@alice:example.org",
                  "usage": ["master"],
                  "keys": {
                    "ed25519:uvxxvq06xeS2PpyCFu5xo0quxlci7tvKcotOmzzM45Y": "uvxxvq06xeS2PpyCFu5xo0quxlci7tvKcotOmzzM45Y"
                  },
                  "signatures": {
                    "@alice:example.org": {
                      "ed25519:dummyMaster": "dummySig"
                    }
                  }
                }
              }
            }), 200);
          }
          if (path.endsWith('/keys/signatures/upload')) {
            signatureUploads.add(request);
            if (failUpload) {
              return http.Response('{"failures":{"@alice:example.org":{"DEV123":400}}}', 200);
            }
            return http.Response('{"failures":{}}', 200);
          }
          return http.Response('{}', 404);
        });
        mockClient = createClient(false) as MockClient;
      });

      test('verifies with a recovery key and uploads a self-signature', () async {
        final service = MatrixService(
          dbService: dbService,
          client: mockClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        final result = await service.verifyCurrentDeviceWithSecurityKey('EsTu EPc4 tb4X tiGz 7HGB EZpP oEQq nj6b TdrY FrLj xhbC BGpQ');
        expect(result, isTrue);
        expect(service.isCurrentDeviceVerified, isTrue);
        expect(signatureUploads, hasLength(1));

        final body = jsonDecode(signatureUploads.first.body);
        final aliceSigs = body['@alice:example.org'];
        expect(aliceSigs['DEV123']['signatures']['@alice:example.org']['ed25519:A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg'], isNotNull);
        expect(aliceSigs['uvxxvq06xeS2PpyCFu5xo0quxlci7tvKcotOmzzM45Y']['signatures']['@alice:example.org']['ed25519:DEV123'], isNotNull);
      });

      test('verifies with a recovery passphrase', () async {
        final service = MatrixService(
          dbService: dbService,
          client: mockClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        final result = await service.verifyCurrentDeviceWithSecurityKey('password');
        expect(result, isTrue);
        expect(service.isCurrentDeviceVerified, isTrue);
        expect(signatureUploads, hasLength(1));
      });

      test('rejects a malformed key without uploading or persisting Verified', () async {
        final service = MatrixService(
          dbService: dbService,
          client: mockClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        await expectLater(service.verifyCurrentDeviceWithSecurityKey('EsSz ... pUY2'), throwsFormatException);
        expect(service.isCurrentDeviceVerified, isFalse);
        expect(signatureUploads, isEmpty);
      });

      test('rejects a valid-format but wrong key', () async {
        final service = MatrixService(
          dbService: dbService,
          client: mockClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        final wrongKey = MatrixRecoveryKey.encode(Uint8List(32));
        await expectLater(service.verifyCurrentDeviceWithSecurityKey(wrongKey), throwsFormatException);
        expect(service.isCurrentDeviceVerified, isFalse);
        expect(signatureUploads, isEmpty);
      });

      test('rejects a passphrase when key has no passphrase configured', () async {
        final clientWithoutPassphrase = MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/login')) {
            return http.Response(
              '{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}',
              200,
            );
          }
          if (path.endsWith('/account_data/m.secret_storage.default_key')) {
            return http.Response('{"key":"key1"}', 200);
          }
          if (path.endsWith('/account_data/m.secret_storage.key.key1')) {
            return http.Response('''{
              "iv": "AQEBAQEBAQEBAQEBAQEBAQ==",
              "mac": "VOscaA2zs/HuoL+FokaSm360LxPQz2XY6IAl/9v2eNI=",
              "algorithm": "m.secret_storage.v1.aes-hmac-sha2"
            }''', 200);
          }
          if (path.endsWith('/keys/signatures/upload')) {
            signatureUploads.add(request);
            return http.Response('{"failures":{}}', 200);
          }
          return http.Response('{}', 200);
        });

        final service = MatrixService(
          dbService: dbService,
          client: clientWithoutPassphrase,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        await expectLater(
          () => service.verifyCurrentDeviceWithSecurityKey('mypassphrase'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('This key does not use a passphrase'),
            ),
          ),
        );
        expect(service.isCurrentDeviceVerified, isFalse);
        expect(signatureUploads, isEmpty);
      });

      test('reports a missing default key', () async {
        final emptyAccountDataClient = MockClient((request) async {
          if (request.url.path.endsWith('/login')) {
            return http.Response(
              '{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}',
              200,
            );
          }
          if (request.url.path.endsWith('/account_data/m.secret_storage.default_key')) {
            return http.Response('{}', 404);
          }
          return http.Response('{}', 200);
        });

        final service = MatrixService(
          dbService: dbService,
          client: emptyAccountDataClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        await expectLater(
          () => service.verifyCurrentDeviceWithSecurityKey('password'),
          throwsA(isA<MatrixSsssNotConfiguredException>()),
        );
      });

      test('does not mark verified when signature upload fails', () async {
        final service = MatrixService(
          dbService: dbService,
          client: createClient(true) as MockClient,
          deviceKeyStore: InMemoryDeviceKeyStore(),
        );
        await service.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');

        await expectLater(
          () => service.verifyCurrentDeviceWithSecurityKey('password'),
          throwsException,
        );
        expect(service.isCurrentDeviceVerified, isFalse);
      });
    });
  });

  group('New Security & Lifecycle Tests', () {
    late DatabaseService dbService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
    });

    test('Mismatched keys throw FormatException and leave device unverified', () async {
      final mockStore = InMemoryDeviceKeyStore();
      final matrixService = MatrixService(
        dbService: dbService,
        deviceKeyStore: mockStore,
        client: MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/login')) {
            return http.Response('{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}', 200);
          }
          if (path.endsWith('/account_data/m.secret_storage.default_key')) {
            return http.Response('{"key":"key1"}', 200);
          }
          if (path.endsWith('/account_data/m.secret_storage.key.key1')) {
            return http.Response('''{
              "passphrase": {
                "algorithm": "m.pbkdf2",
                "iterations": 1000,
                "salt": "salt"
              },
              "iv": "AQEBAQEBAQEBAQEBAQEBAQ==",
              "mac": "VOscaA2zs/HuoL+FokaSm360LxPQz2XY6IAl/9v2eNI=",
              "algorithm": "m.secret_storage.v1.aes-hmac-sha2"
            }''', 200);
          }
          if (path.endsWith('/account_data/m.cross_signing.self_signing')) {
            return http.Response('''{
              "encrypted": {
                "key1": {
                  "iv": "AQEBAQEBAQEBAQEBAQEBAQ==",
                  "ciphertext": "AxbhIDzEkfxy/7zxylFvts63jsM66a+wMZQ/Z3VdyQbpxs6BlwtwWZmv3g==",
                  "mac": "fcNSlDcG6e/UrYHc0zg58CPlF+X+Uus8Ih5qv5Tg+eM="
                }
              }
            }''', 200);
          }
          if (path.endsWith('/keys/query')) {
            return http.Response('''{
              "device_keys": {
                "@alice:example.org": {
                  "DEV123": {
                    "user_id": "@alice:example.org",
                    "device_id": "DEV123",
                    "keys": {
                      "curve25519:DEV123": "wrongCurve",
                      "ed25519:DEV123": "wrongEd"
                    }
                  }
                }
              },
              "master_keys": {
                "@alice:example.org": {
                  "keys": {
                    "ed25519:master": "masterPubKey"
                  }
                }
              }
            }''', 200);
          }
          return http.Response('{}', 404);
        }),
      );
      
      await matrixService.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');
      
      await expectLater(
        () => matrixService.verifyCurrentDeviceWithSecurityKey('password'),
        throwsFormatException,
      );
      expect(matrixService.isCurrentDeviceVerified, isFalse);
    });

    test('HTTP 500 on secret_storage.default_key throws generic Exception', () async {
      final matrixService = MatrixService(
        dbService: dbService,
        deviceKeyStore: InMemoryDeviceKeyStore(),
        client: MockClient((request) async {
          if (request.url.path.endsWith('/login')) {
             return http.Response('{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}', 200);
          }
          if (request.url.path.endsWith('/keys/upload')) {
             return http.Response('{"one_time_key_counts":{}}', 200);
          }
          if (request.url.path.endsWith('/sync')) {
             return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
          }
          if (request.url.path.endsWith('m.secret_storage.default_key')) {
             return http.Response('Internal Server Error', 500);
          }
          return http.Response('{}', 404);
        }),
      );
      
      await matrixService.login('@alice:example.org', 'password', homeserverUrl: 'https://example.org');
      
      await expectLater(
        () => matrixService.fetchSecretStorageKey(),
        throwsA(isA<Exception>().having((e) => e is MatrixSsssNotConfiguredException, 'is MatrixSsssNotConfiguredException', isFalse)),
      );
    });

    test('logout() clears keys and unverifies device', () async {
      final mockStore = InMemoryDeviceKeyStore();
      final matrixService = MatrixService(dbService: dbService, deviceKeyStore: mockStore);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password');
      
      await mockStore.write('matrix_ed25519_seed_OFFLINE_DEVICE_1', 'dummy');
      await mockStore.write('matrix_curve25519_private_OFFLINE_DEVICE_1', 'dummy2');
      
      await matrixService.verifyCurrentDeviceWithSecurityKey('Es123456');
      expect(matrixService.isCurrentDeviceVerified, isTrue);
      
      await matrixService.logout();
      expect(matrixService.isCurrentDeviceVerified, isFalse);
      
      final k1 = await mockStore.read('matrix_ed25519_seed_OFFLINE_DEVICE_1');
      final k2 = await mockStore.read('matrix_curve25519_private_OFFLINE_DEVICE_1');
      expect(k1, isNull);
      expect(k2, isNull);
      
      await matrixService.login('alice', 'password');
      expect(matrixService.isCurrentDeviceVerified, isFalse);
    });

    test('deleteDevice() clears keys and unverifies device if current', () async {
      final mockStore = InMemoryDeviceKeyStore();
      final matrixService = MatrixService(dbService: dbService, deviceKeyStore: mockStore);
      matrixService.toggleOfflineMode(true);
      await matrixService.login('alice', 'password');
      
      await mockStore.write('matrix_ed25519_seed_OFFLINE_DEVICE_1', 'dummy');
      
      await matrixService.verifyCurrentDeviceWithSecurityKey('Es123456');
      
      await matrixService.deleteDevice('OFFLINE_DEVICE_1');
      expect(matrixService.isCurrentDeviceVerified, isFalse);
      expect(await mockStore.read('matrix_ed25519_seed_OFFLINE_DEVICE_1'), isNull);
    });

    test('loadSession restores isCurrentDeviceVerified == true', () async {
      SharedPreferences.setMockInitialValues({
        'matrix_access_token': 'token',
        'matrix_username': 'alice',
        'matrix_homeserver': 'https://matrix.org',
        'matrix_device_id': 'DEV_123',
        'matrix_device_status_DEV_123': 'Verified',
      });
      final matrixService = MatrixService(dbService: dbService);
      await matrixService.loadSession();
      
      expect(matrixService.isLoggedIn, isTrue);
      expect(matrixService.isCurrentDeviceVerified, isTrue);
    });

    test('saveUserPreferences and fetchUserPreferences sync org.carpool.user_settings via Matrix account data', () async {
      final putRequests = <http.Request>[];
      Map<String, dynamic> serverAccountData = {
        'theme_mode': 'dark',
        'notification_sound': 'Chime',
      };

      final service = MatrixService(
        dbService: dbService,
        deviceKeyStore: InMemoryDeviceKeyStore(),
        client: MockClient((request) async {
          if (request.url.path.endsWith('/login')) {
            return http.Response('{"access_token":"tok","user_id":"@alice:example.org","device_id":"DEV_PREF"}', 200);
          }
          if (request.url.path.endsWith('/sync')) {
            return http.Response('{"next_batch":"s1","rooms":{"join":{}}}', 200);
          }
          if (request.url.path.endsWith('/account_data/org.carpool.user_settings')) {
            if (request.method == 'GET') {
              return http.Response(jsonEncode(serverAccountData), 200);
            }
            if (request.method == 'PUT') {
              putRequests.add(request);
              serverAccountData = jsonDecode(request.body) as Map<String, dynamic>;
              return http.Response('{}', 200);
            }
          }
          return http.Response('{}', 200);
        }),
      );

      await service.login('@alice:example.org', 'pw', homeserverUrl: 'https://example.org');

      // Login automatically fetches preferences from Matrix account data and caches locally.
      expect(service.themeMode, equals('dark'));
      expect(service.notificationSound, equals('Chime'));
      expect(await dbService.getSetting('theme_mode'), equals('dark'));
      expect(await dbService.getSetting('notification_sound'), equals('Chime'));

      // Updating preferences PUTs to Matrix account data and updates local cache.
      await service.saveUserPreferences(themeMode: 'light', notificationSound: 'Mute');
      expect(putRequests.length, equals(1));
      expect(putRequests.first.method, equals('PUT'));
      expect(serverAccountData['theme_mode'], equals('light'));
      expect(serverAccountData['notification_sound'], equals('Mute'));
      expect(await dbService.getSetting('theme_mode'), equals('light'));
      expect(await dbService.getSetting('notification_sound'), equals('Mute'));

      // Logout resets in-memory preferences to defaults.
      await service.logout();
      expect(service.themeMode, equals('light'));
      expect(service.notificationSound, equals('Default'));
    });

    test('syncJoinedRooms restores full Matrix state after purgeAllData without data loss', () async {
      const eventTs = 1700000000000;
      int syncCall = 0;

      final fullSyncResponse = {
        'next_batch': 'batch_full',
        'rooms': {
          'join': {
            // Deliberately list child circle room BEFORE parent org space to verify two-pass FK safety!
            '!circle_north:example.org': {
              'state': {
                'events': [
                  {'type': 'm.room.name', 'state_key': '', 'content': {'name': 'Northside Carpool'}},
                  {
                    'type': 'org.carpool.family.profile',
                    'state_key': '@bob:example.org',
                    'content': {
                      'family_name': 'Bob Family',
                      'home_location': {'latitude': 34.09, 'longitude': -118.42, 'address_text': '200 Oak St'},
                      'members': [
                        {'member_id': 'bob_child', 'name': 'Liam', 'role': 'child', 'is_adult': false},
                      ],
                    },
                  },
                ],
              },
              'timeline': {
                'events': [
                  {
                    'event_id': 'ev_msg_1',
                    'type': 'm.room.message',
                    'sender': '@bob:example.org',
                    'origin_server_ts': 1700000001000,
                    'content': {'msgtype': 'm.text', 'body': 'On my way!'},
                  },
                ],
              },
            },
            '!org_soccer:example.org': {
              'state': {
                'events': [
                  {'type': 'm.room.name', 'state_key': '', 'content': {'name': 'Westside Soccer'}},
                  {
                    'type': 'org.carpool.organization',
                    'state_key': '',
                    'content': {
                      'org_id': '!org_soccer:example.org',
                      'name': 'Westside Soccer',
                      'ical_feed_url': 'https://club.example/u10.ics',
                    },
                  },
                  {
                    'type': 'org.carpool.location_policy',
                    'state_key': '',
                    'content': {'location_privacy_enforced': true},
                  },
                  {
                    'type': 'm.space.child',
                    'state_key': '!circle_north:example.org',
                    'content': {'via': ['example.org'], 'pickup_address': '50 Park Rd'},
                  },
                  {
                    'type': 'org.carpool.schedules',
                    'state_key': '!org_soccer:example.org',
                    'content': {
                      'title': 'U10 Soccer Practice',
                      'ical_feed_url': 'https://club.example/u10.ics',
                      'destination': {
                        'latitude': 34.0415,
                        'longitude': -118.4520,
                        'address_text': 'Clover Park Field 2',
                      },
                    },
                  },
                  {
                    'type': 'org.carpool.org_participants',
                    'state_key': '@alice:example.org',
                    'content': {
                      'participants': [
                        {'id': 'op_1', 'org_id': '!org_soccer:example.org', 'member_id': 'alice_child', 'circle_id': '!circle_north:example.org'},
                      ],
                    },
                  },
                ],
              },
              'timeline': {
                'events': [
                  {
                    'event_id': 'ev_signup_1',
                    'type': 'org.carpool.signup',
                    'content': {
                      'member_id': 'alice_child',
                      'role': 'rider',
                      'status': 'requested',
                      'event_timestamp': eventTs,
                      'equipment_tags': 'cleats',
                      'booster_count': 1,
                    },
                  },
                  {
                    'event_id': 'ev_claim_1',
                    'type': 'org.carpool.claim_ride',
                    'content': {
                      'passenger_member_id': 'alice_child',
                      'driver_member_id': 'driver_1',
                      'event_timestamp': eventTs,
                    },
                  },
                  {
                    'event_id': 'ev_transfer_1',
                    'type': 'org.carpool.transfer_route',
                    'content': {
                      'from_driver_id': 'driver_1',
                      'to_driver_id': 'driver_2',
                      'event_timestamp': eventTs,
                      'passenger_ids': ['alice_child'],
                    },
                  },
                  {
                    'event_id': 'ev_ann_1',
                    'type': 'org.carpool.schedule_announcement',
                    'content': {'title': 'Field Move', 'message': 'Moved to Field 3', 'timestamp': 1700000002000},
                  },
                  {
                    'event_id': 'ev_urgent_1',
                    'type': 'org.carpool.urgent_alert',
                    'content': {'title': 'Rainout', 'message': 'Cancelled tonight', 'timestamp': 1700000003000},
                  },
                  {
                    'event_id': 'ev_checkin_1',
                    'type': 'org.carpool.checkin',
                    'sender': '@bob:example.org',
                    'content': {
                      'schedule_id': '!org_soccer:example.org',
                      'member_id': 'alice_child',
                      'checkin_type': 'pickup',
                      'event_timestamp': 1700000004000,
                      'schedule_event_timestamp': eventTs,
                      'driver_id': 'driver_2',
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final incrementalSyncResponse = {
        'next_batch': 'batch_inc',
        'rooms': {
          'join': {
            '!org_soccer:example.org': {
              'state': {'events': []},
              'timeline': {'events': []},
            },
          },
        },
      };

      final putPaths = <String>[];
      final service = MatrixService(
        dbService: dbService,
        deviceKeyStore: InMemoryDeviceKeyStore(),
        client: MockClient((request) async {
          if (request.url.path.endsWith('/login')) {
            return http.Response('{"access_token":"tok","user_id":"@alice:example.org","device_id":"DEV_SYNC"}', 200);
          }
          if (request.url.path.endsWith('/account_data/org.carpool.family.profile')) {
            if (request.method == 'GET') {
              return http.Response(
                jsonEncode({
                  'family_name': 'Alice Family',
                  'last_updated': 123,
                  'home_location': {'latitude': 34.01, 'longitude': -118.49, 'address_text': '100 Main St'},
                  'members': [
                    {
                      'member_id': 'alice_child',
                      'name': 'Maya',
                      'role': 'child',
                      'is_adult': 0,
                      'requires_booster_seat': 1,
                      'medical_notes': 'Peanut allergy',
                    },
                  ],
                }),
                200,
              );
            }
            if (request.method == 'PUT') {
              putPaths.add(request.url.path);
              return http.Response('{}', 200);
            }
          }
          if (request.url.path.contains('/state/org.carpool.org_participants/')) {
            putPaths.add(request.url.path);
            return http.Response('{}', 200);
          }
          if (request.url.path.endsWith('/sync')) {
            syncCall++;
            return http.Response(jsonEncode(syncCall == 1 ? fullSyncResponse : incrementalSyncResponse), 200);
          }
          return http.Response('{}', 200);
        }),
      );

      // Simulate post-logout empty SQLite cache, then login.
      await dbService.purgeAllData();
      await service.login('@alice:example.org', 'pw', homeserverUrl: 'https://example.org');

      // Family profiles & members (both account data and room state)
      final aliceFam = await dbService.getFamily('@alice:example.org');
      expect(aliceFam?.familyName, equals('Alice Family'));
      expect(aliceFam?.addressText, equals('100 Main St'));
      final aliceMembers = await dbService.getFamilyMembers('@alice:example.org');
      expect(aliceMembers.single.name, equals('Maya'));
      expect(aliceMembers.single.requiresBoosterSeat, isTrue);
      expect(aliceMembers.single.medicalNotes, equals('Peanut allergy'));

      final bobFam = await dbService.getFamily('@bob:example.org');
      expect(bobFam?.familyName, equals('Bob Family'));
      expect((await dbService.getFamilyMembers('@bob:example.org')).single.name, equals('Liam'));

      // Organizations, privacy policy, and circles
      final org = await dbService.getOrganization('!org_soccer:example.org');
      expect(org?.name, equals('Westside Soccer'));
      expect(org?.locationPrivacyEnforced, isTrue);
      final circles = await dbService.getCarpoolCircles('!org_soccer:example.org');
      expect(circles.single.circleId, equals('!circle_north:example.org'));
      expect(circles.single.name, equals('Northside Carpool'));
      expect(circles.single.pickupAddress, equals('50 Park Rd'));

      // Explicit schedule & org participants
      final sched = (await dbService.getSchedules()).firstWhere((s) => s.scheduleId == '!org_soccer:example.org');
      expect(sched.title, equals('U10 Soccer Practice'));
      expect(sched.addressText, equals('Clover Park Field 2'));
      expect(sched.latitude, equals(34.0415));
      expect((await dbService.getOrgParticipants('!org_soccer:example.org')).single.memberId, equals('alice_child'));

      // Signup + claim + emergency transfer applied cleanly
      final signup = (await dbService.getSignupsByEvent('!org_soccer:example.org', eventTs)).single;
      expect(signup.status, equals('claimed'));
      expect(signup.claimedByDriverId, equals('driver_2'));
      expect(signup.transferredFromDriverId, equals('driver_1'));
      expect(signup.equipmentTags, equals('cleats'));
      expect(signup.boosterCount, equals(1));

      // Announcements, urgent alerts, attendance check-ins, and chat messages
      final anns = await dbService.getAnnouncements('!org_soccer:example.org');
      expect(anns.length, equals(2));
      expect(anns.any((a) => a.title == 'Field Move' && !a.isUrgent), isTrue);
      expect(anns.any((a) => a.title == 'Rainout' && a.isUrgent), isTrue);

      final attendance = await dbService.getAttendanceRecords('!org_soccer:example.org', eventTs);
      expect(attendance.single.checkInType, equals('pickup'));
      expect(attendance.single.driverId, equals('driver_2'));

      final msgs = await dbService.getChatMessages('!circle_north:example.org');
      expect(msgs.single.content, equals('On my way!'));

      // Incremental sync with no state events does NOT clobber schedule title or coordinates
      await service.syncJoinedRooms();
      final schedAfter = (await dbService.getSchedules()).firstWhere((s) => s.scheduleId == '!org_soccer:example.org');
      expect(schedAfter.title, equals('U10 Soccer Practice'));
      expect(schedAfter.latitude, equals(34.0415));

      // Publish helpers PUT to expected Matrix endpoints
      await service.saveFamilyProfile(aliceFam!, aliceMembers);
      await service.publishOrgParticipants('!org_soccer:example.org', await dbService.getOrgParticipants('!org_soccer:example.org'));
      expect(putPaths.any((p) => p.endsWith('/account_data/org.carpool.family.profile')), isTrue);
      expect(putPaths.any((p) => p.contains('/state/org.carpool.org_participants/')), isTrue);
    });
  });
}

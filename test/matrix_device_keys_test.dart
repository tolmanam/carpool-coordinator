import 'dart:convert';
import 'dart:typed_data';

import 'package:carpool_coordinator/services/matrix_device_keys.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/in_memory_device_key_store.dart';

void main() {
  final seed = Uint8List.fromList(List<int>.generate(32, (i) => i));

  group('Base64 unpadded helpers', () {
    test('encodeBase64Unpadded trims padding', () {
      expect(encodeBase64Unpadded(utf8.encode('any carpool')), 'YW55IGNhcnBvb2w');
      expect(encodeBase64Unpadded(<int>[1, 2, 3]), 'AQID');
      expect(encodeBase64Unpadded(<int>[1, 2]), 'AQI');
      expect(encodeBase64Unpadded(<int>[1]), 'AQ');
    });

    test('decodeBase64Unpadded handles unpadded and padded strings', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final unpadded = encodeBase64Unpadded(bytes);
      expect(unpadded.endsWith('='), isFalse);
      expect(decodeBase64Unpadded(unpadded), bytes);
      expect(decodeBase64Unpadded(base64.encode(bytes)), bytes);
    });
  });

  group('canonicalJsonString', () {
    test('canonical JSON sorts keys and drops signatures/unsigned', () {
      expect(
        canonicalJsonString({
          'b': 2,
          'a': 1,
          'signatures': <String, dynamic>{},
          'unsigned': <String, dynamic>{},
        }),
        '{"a":1,"b":2}',
      );
    });

    test('does not drop signatures or unsigned nested inside sub-maps', () {
      expect(
        canonicalJsonString({
          'payload': {
            'signatures': {'keep': true},
          },
          'signatures': {'drop': true},
        }),
        '{"payload":{"signatures":{"keep":true}}}',
      );
    });
  });

  group('MatrixDeviceKeys', () {
    test('derives the known Ed25519 public key', () async {
      final keys = await MatrixDeviceKeys.fromSeed(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        seed: seed,
      );
      expect(
        keys.ed25519PublicKey,
        'A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg',
      );
      expect(keys.userId, '@alice:example.org');
      expect(keys.deviceId, 'DEV123');
      expect(keys.ed25519Seed, seed);
      expect(keys.curve25519PrivateKey.length, 32);
      expect(keys.curve25519PublicKey.isNotEmpty, isTrue);
    });

    test('accepts optional curve25519Seed deterministically', () async {
      final curveSeed = Uint8List.fromList(List<int>.generate(32, (i) => 32 - i));
      final keys = await MatrixDeviceKeys.fromSeed(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        seed: seed,
        curve25519Seed: curveSeed,
      );
      expect(keys.curve25519PrivateKey, curveSeed);

      final keys2 = await MatrixDeviceKeys.fromSeed(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        seed: seed,
        curve25519Seed: curveSeed,
      );
      expect(keys2.curve25519PublicKey, keys.curve25519PublicKey);
    });

    test('signs canonical JSON deterministically', () async {
      final keys = await MatrixDeviceKeys.fromSeed(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        seed: seed,
      );
      final signed = await keys.sign({
        'user_id': '@alice:example.org',
        'device_id': 'DEV123',
      });
      expect(
        signed['signatures']['@alice:example.org']['ed25519:DEV123'],
        'WNEBEz0yeHbb9rvROvHP8A0koMbtEBnqdsNarHGu9A8f2I3CGeo+q/rArfWOCM1jPqR5Y/IwSUG+MibB8MLmCQ',
      );
    });

    test('signJson does not mutate input object and preserves existing signatures', () async {
      final input = <String, dynamic>{
        'device_id': 'DEV123',
        'user_id': '@alice:example.org',
        'signatures': <String, dynamic>{
          '@bob:example.org': <String, dynamic>{
            'ed25519:BOBDEV': 'existing-signature',
          },
        },
      };

      final signed = await signJson(
        input,
        seed: seed,
        userId: '@alice:example.org',
        keyId: 'DEV123',
      );

      // Input was not mutated
      expect(input['signatures']['@alice:example.org'], isNull);

      // Result contains both Bob's signature and Alice's signature
      final signatures = signed['signatures'] as Map<String, dynamic>;
      expect(signatures['@bob:example.org']['ed25519:BOBDEV'], 'existing-signature');
      expect(
        signatures['@alice:example.org']['ed25519:DEV123'],
        'WNEBEz0yeHbb9rvROvHP8A0koMbtEBnqdsNarHGu9A8f2I3CGeo+q/rArfWOCM1jPqR5Y/IwSUG+MibB8MLmCQ',
      );
    });

    test('toDeviceKeysJson produces valid device keys structure', () async {
      final keys = await MatrixDeviceKeys.fromSeed(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        seed: seed,
      );
      final json = keys.toDeviceKeysJson();

      expect(json['user_id'], '@alice:example.org');
      expect(json['device_id'], 'DEV123');
      expect(json['algorithms'], <String>[
        'm.olm.v1.curve25519-aes-sha2',
        'm.megolm.v1.aes-sha2',
      ]);
      expect(json['keys'], <String, dynamic>{
        'curve25519:DEV123': keys.curve25519PublicKey,
        'ed25519:DEV123': keys.ed25519PublicKey,
      });
      expect(json.containsKey('signatures'), isFalse);
    });

    test('loadOrCreate persists and reloads the same keys', () async {
      final store = InMemoryDeviceKeyStore();
      final first = await MatrixDeviceKeys.loadOrCreate(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        store: store,
      );
      final second = await MatrixDeviceKeys.loadOrCreate(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        store: store,
      );
      expect(second.ed25519PublicKey, first.ed25519PublicKey);
      expect(second.curve25519PublicKey, first.curve25519PublicKey);
      expect(second.ed25519Seed, first.ed25519Seed);
      expect(second.curve25519PrivateKey, first.curve25519PrivateKey);

      // Verify keys written to store
      final edSeedStored = await store.read('matrix_ed25519_seed_DEV123');
      final curvePrivStored = await store.read('matrix_curve25519_private_DEV123');
      expect(edSeedStored, isNotNull);
      expect(curvePrivStored, isNotNull);
      expect(decodeBase64Unpadded(edSeedStored!), first.ed25519Seed);
      expect(decodeBase64Unpadded(curvePrivStored!), first.curve25519PrivateKey);
    });

    test('loadOrCreate regenerates keys if stored value is invalid', () async {
      final store = InMemoryDeviceKeyStore();
      await store.write('matrix_ed25519_seed_DEV123', 'invalid-base64-or-length');
      await store.write('matrix_curve25519_private_DEV123', 'invalid');

      final keys = await MatrixDeviceKeys.loadOrCreate(
        userId: '@alice:example.org',
        deviceId: 'DEV123',
        store: store,
      );

      expect(keys.ed25519Seed.length, 32);
      expect(keys.curve25519PrivateKey.length, 32);
      final newEdStored = await store.read('matrix_ed25519_seed_DEV123');
      expect(decodeBase64Unpadded(newEdStored!), keys.ed25519Seed);
    });
  });
}

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:canonical_json/canonical_json.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Abstract key-value store for persisting cryptographic device keys securely.
abstract class DeviceKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// [DeviceKeyStore] implementation backed by [FlutterSecureStorage].
class FlutterSecureDeviceKeyStore implements DeviceKeyStore {
  final FlutterSecureStorage _storage;

  FlutterSecureDeviceKeyStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Encodes [bytes] as standard unpadded base64.
String encodeBase64Unpadded(List<int> bytes) {
  return base64.encode(bytes).replaceAll('=', '');
}

/// Decodes an unpadded (or padded) base64 string to bytes.
Uint8List decodeBase64Unpadded(String value) {
  final trimmed = value.trim();
  final remainder = trimmed.length % 4;
  final padded = remainder == 0 ? trimmed : trimmed + ('=' * (4 - remainder));
  return Uint8List.fromList(base64.decode(padded));
}

/// Returns canonical JSON string representation of [object] after removing
/// top-level `signatures` and `unsigned` fields.
String canonicalJsonString(Map<String, dynamic> object) {
  final copy = Map<String, dynamic>.from(object);
  copy.remove('signatures');
  copy.remove('unsigned');
  return utf8.decode(canonicalJson.encode(copy));
}

/// Signs canonical JSON representation of [object] with Ed25519 [seed],
/// attaching the unpadded base64 signature under
/// `signatures[userId]['ed25519:<keyId>']`.
///
/// Does not mutate the input [object].
Future<Map<String, dynamic>> signJson(
  Map<String, dynamic> object, {
  required Uint8List seed,
  required String userId,
  required String keyId,
}) async {
  final result = Map<String, dynamic>.from(object);

  final Map<String, dynamic> signatures;
  if (result.containsKey('signatures') && result['signatures'] is Map) {
    signatures = <String, dynamic>{};
    final existingSignatures = result['signatures'] as Map;
    for (final entry in existingSignatures.entries) {
      if (entry.value is Map) {
        signatures[entry.key.toString()] =
            Map<String, dynamic>.from(entry.value as Map);
      } else {
        signatures[entry.key.toString()] = entry.value;
      }
    }
  } else {
    signatures = <String, dynamic>{};
  }

  final copyForSigning = Map<String, dynamic>.from(object);
  copyForSigning.remove('signatures');
  copyForSigning.remove('unsigned');
  final bytesToSign = canonicalJson.encode(copyForSigning);

  final ed25519 = Ed25519();
  final keyPair = await ed25519.newKeyPairFromSeed(seed);
  final signature = await ed25519.sign(bytesToSign, keyPair: keyPair);
  final signatureBase64 = encodeBase64Unpadded(signature.bytes);

  final userSignatures = signatures[userId] is Map
      ? Map<String, dynamic>.from(signatures[userId] as Map)
      : <String, dynamic>{};
  userSignatures['ed25519:$keyId'] = signatureBase64;
  signatures[userId] = userSignatures;

  result['signatures'] = signatures;
  return result;
}

/// Matrix device cryptographic identity keys (Ed25519 signing key and
/// X25519/Curve25519 key-agreement key).
class MatrixDeviceKeys {
  final String userId;
  final String deviceId;
  final Uint8List ed25519Seed;
  final Uint8List curve25519PrivateKey;
  final String ed25519PublicKey;
  final String curve25519PublicKey;

  MatrixDeviceKeys({
    required this.userId,
    required this.deviceId,
    required this.ed25519Seed,
    required this.curve25519PrivateKey,
    required this.ed25519PublicKey,
    required this.curve25519PublicKey,
  });

  /// Produces the unsigned Matrix device keys object payload.
  Map<String, dynamic> toDeviceKeysJson() {
    return <String, dynamic>{
      'user_id': userId,
      'device_id': deviceId,
      'algorithms': <String>[
        'm.olm.v1.curve25519-aes-sha2',
        'm.megolm.v1.aes-sha2',
      ],
      'keys': <String, dynamic>{
        'curve25519:$deviceId': curve25519PublicKey,
        'ed25519:$deviceId': ed25519PublicKey,
      },
    };
  }

  /// Signs [object] using this device's Ed25519 key and returns the signed object.
  Future<Map<String, dynamic>> sign(Map<String, dynamic> object) {
    return signJson(
      object,
      seed: ed25519Seed,
      userId: userId,
      keyId: deviceId,
    );
  }

  /// Instantiates [MatrixDeviceKeys] deterministically from [seed] and optional
  /// [curve25519Seed].
  static Future<MatrixDeviceKeys> fromSeed({
    required String userId,
    required String deviceId,
    required Uint8List seed,
    Uint8List? curve25519Seed,
  }) async {
    if (seed.length != 32) {
      throw ArgumentError.value(
        seed.length,
        'seed',
        'Ed25519 seed must be 32 bytes',
      );
    }

    final curveSeed = curve25519Seed ?? _generateRandomBytes(32);
    if (curveSeed.length != 32) {
      throw ArgumentError.value(
        curveSeed.length,
        'curve25519Seed',
        'Curve25519 seed must be 32 bytes',
      );
    }

    final edPair = await Ed25519().newKeyPairFromSeed(seed);
    final edPub = await edPair.extractPublicKey();
    final ed25519PublicKey = encodeBase64Unpadded(edPub.bytes);

    final curvePair = await X25519().newKeyPairFromSeed(curveSeed);
    final curvePub = await curvePair.extractPublicKey();
    final curve25519PublicKey = encodeBase64Unpadded(curvePub.bytes);

    return MatrixDeviceKeys(
      userId: userId,
      deviceId: deviceId,
      ed25519Seed: seed,
      curve25519PrivateKey: curveSeed,
      ed25519PublicKey: ed25519PublicKey,
      curve25519PublicKey: curve25519PublicKey,
    );
  }

  /// Loads existing keys from [store] or generates new ones if absent or invalid.
  static Future<MatrixDeviceKeys> loadOrCreate({
    required String userId,
    required String deviceId,
    required DeviceKeyStore store,
  }) async {
    final edKeyName = 'matrix_ed25519_seed_$deviceId';
    final curveKeyName = 'matrix_curve25519_private_$deviceId';

    final rawEdSeed = await store.read(edKeyName);
    final rawCurveSeed = await store.read(curveKeyName);

    Uint8List? edSeed;
    if (rawEdSeed != null && rawEdSeed.isNotEmpty) {
      try {
        final decoded = decodeBase64Unpadded(rawEdSeed);
        if (decoded.length == 32) {
          await Ed25519().newKeyPairFromSeed(decoded);
          edSeed = decoded;
        }
      } catch (_) {
        edSeed = null;
      }
    }
    if (edSeed == null) {
      edSeed = _generateRandomBytes(32);
      await store.write(edKeyName, encodeBase64Unpadded(edSeed));
    }

    Uint8List? curveSeed;
    if (rawCurveSeed != null && rawCurveSeed.isNotEmpty) {
      try {
        final decoded = decodeBase64Unpadded(rawCurveSeed);
        if (decoded.length == 32) {
          await X25519().newKeyPairFromSeed(decoded);
          curveSeed = decoded;
        }
      } catch (_) {
        curveSeed = null;
      }
    }
    if (curveSeed == null) {
      curveSeed = _generateRandomBytes(32);
      await store.write(curveKeyName, encodeBase64Unpadded(curveSeed));
    }

    return fromSeed(
      userId: userId,
      deviceId: deviceId,
      seed: edSeed,
      curve25519Seed: curveSeed,
    );
  }

  static Uint8List _generateRandomBytes(int length) {
    final rnd = Random.secure();
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = rnd.nextInt(256);
    }
    return bytes;
  }

  /// Deletes persisted keys for the given [deviceId] from [store].
  static Future<void> deleteKeys({
    required String deviceId,
    required DeviceKeyStore store,
  }) async {
    await store.delete('matrix_ed25519_seed_$deviceId');
    await store.delete('matrix_curve25519_private_$deviceId');
  }
}

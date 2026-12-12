import 'dart:convert';

import 'package:base58check/base58.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';

/// The base58 alphabet used by Matrix recovery keys.
const String _base58Alphabet =
    '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

/// First two bytes of every decoded Matrix recovery key.
const List<int> _recoveryKeyPrefix = <int>[0x8B, 0x01];

/// Length of the raw key protected by a recovery key.
const int _recoveryKeyLength = 32;

/// The only secret storage key algorithm supported by this implementation.
const String _aesHmacSha2Algorithm = 'm.secret_storage.v1.aes-hmac-sha2';

/// The only passphrase key derivation algorithm supported by this
/// implementation.
const String _pbkdf2Algorithm = 'm.pbkdf2';

/// Thrown when a Matrix account has no usable secret storage configured.
class MatrixSsssNotConfiguredException implements Exception {
  final String message;

  const MatrixSsssNotConfiguredException(this.message);

  @override
  String toString() => 'MatrixSsssNotConfiguredException: $message';
}

/// Codec for Matrix recovery keys.
///
/// A recovery key is the base58 encoding of the two-byte prefix `0x8B 0x01`,
/// the 32-byte key, and a parity byte (the XOR of all preceding bytes). It is
/// normally displayed as 12 groups of four characters.
class MatrixRecoveryKey {
  MatrixRecoveryKey._();

  /// Returns whether [input] can be decoded as a valid recovery key.
  ///
  /// This is intentionally strict: it returns `false` for anything that is not
  /// exactly a well-formed recovery key, so that passphrases are not mistaken
  /// for keys.
  static bool looksLike(String input) {
    final compact = _stripWhitespace(input);
    // 35 bytes (2-byte prefix + 32-byte key + parity byte) encode to 48
    // base58 characters.
    if (compact.length != 48) {
      return false;
    }
    for (final rune in compact.runes) {
      if (!_base58Alphabet.contains(String.fromCharCode(rune))) {
        return false;
      }
    }
    try {
      decode(compact);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// Decodes a recovery key, ignoring whitespace.
  ///
  /// Throws a [FormatException] when the key is not valid base58, has the
  /// wrong length, uses the wrong prefix, or fails its parity check.
  static Uint8List decode(String input) {
    final compact = _stripWhitespace(input);
    if (compact.isEmpty) {
      throw const FormatException('Recovery key is empty');
    }

    late final List<int> decoded;
    try {
      decoded = const Base58Codec(_base58Alphabet).decode(compact);
    } on FormatException {
      throw const FormatException('Recovery key is not valid base58');
    } on RangeError {
      throw const FormatException('Recovery key is not valid base58');
    }

    final expectedLength = _recoveryKeyPrefix.length + _recoveryKeyLength + 1;
    if (decoded.length != expectedLength) {
      throw FormatException(
        'Recovery key has invalid length: expected $expectedLength bytes, '
        'got ${decoded.length}',
      );
    }

    for (var i = 0; i < _recoveryKeyPrefix.length; i++) {
      if (decoded[i] != _recoveryKeyPrefix[i]) {
        throw const FormatException('Recovery key has an invalid prefix');
      }
    }

    var parity = 0;
    for (var i = 0; i < decoded.length - 1; i++) {
      parity ^= decoded[i];
    }
    if (parity != decoded.last) {
      throw const FormatException('Recovery key has an invalid parity byte');
    }

    return Uint8List.fromList(
      decoded.sublist(
        _recoveryKeyPrefix.length,
        _recoveryKeyPrefix.length + _recoveryKeyLength,
      ),
    );
  }

  /// Encodes [key] as a recovery key, formatted in groups of four characters.
  ///
  /// Throws an [ArgumentError] when [key] is not 32 bytes long.
  static String encode(Uint8List key) {
    if (key.length != _recoveryKeyLength) {
      throw ArgumentError.value(
        key.length,
        'key',
        'A recovery key must protect exactly $_recoveryKeyLength bytes',
      );
    }

    final bytes = Uint8List(_recoveryKeyPrefix.length + key.length + 1)
      ..setAll(0, _recoveryKeyPrefix)
      ..setAll(_recoveryKeyPrefix.length, key);

    var parity = 0;
    for (var i = 0; i < bytes.length - 1; i++) {
      parity ^= bytes[i];
    }
    bytes[bytes.length - 1] = parity;

    final encoded = const Base58Codec(_base58Alphabet).encode(bytes);

    final groups = <String>[];
    for (var i = 0; i < encoded.length; i += 4) {
      final end = i + 4 < encoded.length ? i + 4 : encoded.length;
      groups.add(encoded.substring(i, end));
    }
    return groups.join(' ');
  }

  static String _stripWhitespace(String input) =>
      input.replaceAll(RegExp(r'\s+'), '');
}

/// PBKDF2 parameters for a passphrase-protected secret storage key.
class SecretStoragePassphrase {
  final String algorithm;
  final int iterations;
  final String salt;
  final int bits;

  const SecretStoragePassphrase({
    required this.algorithm,
    required this.iterations,
    required this.salt,
    this.bits = 256,
  });
}

/// A Matrix secret storage key description (`m.secret_storage.key.<id>`).
class SecretStorageKeyDescription {
  final String keyId;
  final String algorithm;
  final String iv;
  final String mac;
  final SecretStoragePassphrase? passphrase;

  const SecretStorageKeyDescription({
    required this.keyId,
    required this.algorithm,
    required this.iv,
    required this.mac,
    this.passphrase,
  });

  /// Parses a key description from account data.
  ///
  /// Throws a [FormatException] when the algorithm is missing or unsupported.
  factory SecretStorageKeyDescription.fromJson(
    String keyId,
    Map<String, dynamic> json,
  ) {
    final algorithm = json['algorithm'];
    if (algorithm is! String || algorithm.isEmpty) {
      throw const FormatException(
        'Secret storage key description is missing its algorithm',
      );
    }
    if (algorithm != _aesHmacSha2Algorithm) {
      throw FormatException(
        'Unsupported secret storage key algorithm: $algorithm',
      );
    }

    final iv = json['iv'];
    if (iv != null && iv is! String) {
      throw const FormatException(
        'Secret storage key description has an invalid IV',
      );
    }
    final mac = json['mac'];
    if (mac != null && mac is! String) {
      throw const FormatException(
        'Secret storage key description has an invalid MAC',
      );
    }

    SecretStoragePassphrase? passphrase;
    final passphraseJson = json['passphrase'];
    if (passphraseJson != null) {
      if (passphraseJson is! Map) {
        throw const FormatException(
          'Secret storage key description has invalid passphrase information',
        );
      }
      final map = Map<String, dynamic>.from(passphraseJson);
      final passphraseAlgorithm = map['algorithm'];
      final iterations = map['iterations'];
      final salt = map['salt'];
      final bits = map['bits'] ?? 256;
      if (passphraseAlgorithm is! String ||
          iterations is! int ||
          salt is! String ||
          bits is! int) {
        throw const FormatException(
          'Secret storage key description has incomplete passphrase '
          'information',
        );
      }
      passphrase = SecretStoragePassphrase(
        algorithm: passphraseAlgorithm,
        iterations: iterations,
        salt: salt,
        bits: bits,
      );
    }

    return SecretStorageKeyDescription(
      keyId: keyId,
      algorithm: algorithm,
      iv: iv as String? ?? '',
      mac: mac as String? ?? '',
      passphrase: passphrase,
    );
  }
}

/// Matrix Secret Storage (SSSS) cryptographic primitives.
///
/// Only the `m.secret_storage.v1.aes-hmac-sha2` algorithm with optional
/// `m.pbkdf2` passphrase derivation is supported. Callers are responsible for
/// keeping recovery keys and passphrases out of persistent storage.
class MatrixSecretStorage {
  MatrixSecretStorage._();

  /// Derives a secret storage key from a user [passphrase].
  ///
  /// PBKDF2-HMAC-SHA512 can take several seconds for real accounts (~500,000
  /// iterations), so the work runs in the background via Flutter's [compute]
  /// off the UI thread (while remaining compatible with web builds).
  static Future<Uint8List> deriveKeyFromPassphrase(
    String passphrase,
    SecretStoragePassphrase info,
  ) async {
    if (info.algorithm != _pbkdf2Algorithm) {
      throw FormatException(
        'Unsupported passphrase key algorithm: ${info.algorithm}',
      );
    }
    if (info.iterations <= 0) {
      throw const FormatException(
        'PBKDF2 iteration count must be positive',
      );
    }
    if (info.bits <= 0 || info.bits % 8 != 0) {
      throw const FormatException(
        'PBKDF2 key length must be a positive multiple of 8 bits',
      );
    }
    if (info.salt.isEmpty) {
      throw const FormatException('PBKDF2 salt cannot be empty');
    }

    final salt = Uint8List.fromList(utf8.encode(info.salt));
    final params = _Pbkdf2Params(
      passphrase: passphrase,
      salt: salt,
      iterations: info.iterations,
      bits: info.bits,
    );

    final derived = await compute(_derivePbkdf2, params);
    return Uint8List.fromList(derived);
  }

  /// Returns whether [key] matches the key check in [description].
  static Future<bool> checkKey(
    Uint8List key,
    SecretStorageKeyDescription description,
  ) async {
    if (description.algorithm != _aesHmacSha2Algorithm) {
      throw FormatException(
        'Unsupported secret storage key algorithm: ${description.algorithm}',
      );
    }

    final iv = _decodeBase64(description.iv, 'iv');
    _checkIvLength(iv);
    final expectedMac = _decodeBase64(description.mac, 'mac');

    final derived = await _deriveKey(key, '');
    final aesKey = derived.sublist(0, 32);
    final hmacKey = derived.sublist(32, 64);

    const cipher = DartAesCtr.with256bits(
      macAlgorithm: MacAlgorithm.empty,
      counterBits: 128,
    );
    final encrypted = await cipher.encrypt(
      List<int>.filled(32, 0),
      secretKey: SecretKey(aesKey),
      nonce: iv,
    );

    final mac = await Hmac.sha256().calculateMac(
      encrypted.cipherText,
      secretKey: SecretKey(hmacKey),
    );

    return _constantTimeEquals(Uint8List.fromList(mac.bytes), expectedMac);
  }

  /// Decrypts the secret named [secretName] from [payload].
  ///
  /// [payload] is the encrypted secret data (with `iv`, `ciphertext`, and
  /// `mac` base64 strings) from the account's secret storage.
  ///
  /// Throws a [FormatException] when the payload is malformed or the MAC does
  /// not match.
  static Future<String> decrypt(
    Uint8List key,
    String secretName,
    Map<String, dynamic> payload,
  ) async {
    final iv = _decodeBase64(payload['iv'], 'iv');
    _checkIvLength(iv);
    final ciphertext = _decodeBase64(payload['ciphertext'], 'ciphertext');
    final expectedMac = _decodeBase64(payload['mac'], 'mac');

    final derived = await _deriveKey(key, secretName);
    final aesKey = derived.sublist(0, 32);
    final hmacKey = derived.sublist(32, 64);

    final computedMac = await Hmac.sha256().calculateMac(
      ciphertext,
      secretKey: SecretKey(hmacKey),
    );
    if (!_constantTimeEquals(
      Uint8List.fromList(computedMac.bytes),
      expectedMac,
    )) {
      throw const FormatException(
        'Encrypted secret failed its MAC check',
      );
    }

    const cipher = DartAesCtr.with256bits(
      macAlgorithm: MacAlgorithm.empty,
      counterBits: 128,
    );
    final clearText = await cipher.decrypt(
      SecretBox(ciphertext, nonce: iv, mac: Mac.empty),
      secretKey: SecretKey(aesKey),
    );
    return utf8.decode(clearText);
  }

  /// Derives the 64-byte AES/HMAC key pair for [name] from [key].
  ///
  /// The first 32 bytes are the AES key, the remaining 32 bytes the HMAC key.
  static Future<Uint8List> _deriveKey(Uint8List key, String name) async {
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 64);
    final derived = await hkdf.deriveKey(
      secretKey: SecretKey(key),
      nonce: List<int>.filled(8, 0),
      info: utf8.encode(name),
    );
    return Uint8List.fromList(derived.bytes);
  }

  /// Runs PBKDF2-HMAC-SHA512 in a worker for [compute].
  static Future<List<int>> _derivePbkdf2(_Pbkdf2Params params) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha512(),
      iterations: params.iterations,
      bits: params.bits,
    );
    final secretKey = await pbkdf2.deriveKeyFromPassword(
      password: params.passphrase,
      nonce: params.salt,
    );
    return secretKey.extractBytes();
  }

  /// Decodes base64, tolerating omitted padding.
  static Uint8List _decodeBase64(Object? value, String field) {
    if (value is! String) {
      throw FormatException('Missing base64 value for $field');
    }
    final padded = value + '=' * ((4 - value.length % 4) % 4);
    try {
      return Uint8List.fromList(base64.decode(padded));
    } on FormatException {
      throw FormatException('Invalid base64 value for $field');
    }
  }

  static void _checkIvLength(Uint8List iv) {
    if (iv.length != 16) {
      throw FormatException(
        'Invalid AES-CTR IV length: expected 16 bytes, got ${iv.length}',
      );
    }
  }

  /// Compares two byte sequences without early exit.
  static bool _constantTimeEquals(List<int> a, List<int> b) {
    var difference = a.length ^ b.length;
    final length = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}

class _Pbkdf2Params {
  final String passphrase;
  final Uint8List salt;
  final int iterations;
  final int bits;

  const _Pbkdf2Params({
    required this.passphrase,
    required this.salt,
    required this.iterations,
    required this.bits,
  });
}

import 'dart:typed_data';

import 'package:carpool_coordinator/services/matrix_ssss.dart';
import 'package:flutter_test/flutter_test.dart';

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final key = Uint8List.fromList(List<int>.generate(32, (i) => i));

  test('encodes the canonical recovery-key vector', () {
    expect(
      MatrixRecoveryKey.encode(key),
      'EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1',
    );
  });

  test('decodes with arbitrary whitespace', () {
    expect(
      MatrixRecoveryKey.decode(
          'EsSz\nykH7 LCZx 7Cae\ncmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1'),
      key,
    );
  });

  test('rejects bad parity, prefix, and length', () {
    expect(
        () => MatrixRecoveryKey.decode(
            'EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY2'),
        throwsFormatException);
    expect(() => MatrixRecoveryKey.decode('not-a-key'), throwsFormatException);
  });

  test('looksLikeRecoveryKey distinguishes keys from passphrases', () {
    expect(
        MatrixRecoveryKey.looksLike(
            'EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1'),
        isTrue);
    expect(
        MatrixRecoveryKey.looksLike('correct horse battery staple'), isFalse);
  });

  test('checks a known key/mac pair', () async {
    final description = SecretStorageKeyDescription.fromJson('key1', {
      'algorithm': 'm.secret_storage.v1.aes-hmac-sha2',
      'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
      'mac': 'Gv+0yDqPNdj9zSgvL1FUew0ODALBHY/PO5cLnkGX55w=',
    });
    expect(await MatrixSecretStorage.checkKey(key, description), isTrue);
    expect(await MatrixSecretStorage.checkKey(Uint8List(32), description),
        isFalse);
  });

  test('defaults passphrase bits to 256 when omitted from key description', () {
    final description = SecretStorageKeyDescription.fromJson('key1', {
      'algorithm': 'm.secret_storage.v1.aes-hmac-sha2',
      'passphrase': {
        'algorithm': 'm.pbkdf2',
        'iterations': 500000,
        'salt': 'salt',
      },
    });
    expect(description.passphrase, isNotNull);
    expect(description.passphrase!.bits, 256);
  });

  test('derives a passphrase key with PBKDF2-HMAC-SHA512', () async {
    await expectLater(
      MatrixSecretStorage.deriveKeyFromPassphrase(
        'password',
        const SecretStoragePassphrase(
            algorithm: 'm.pbkdf2', iterations: 1000, salt: '', bits: 256),
      ),
      throwsFormatException,
    );

    final derived = await MatrixSecretStorage.deriveKeyFromPassphrase(
      'password',
      const SecretStoragePassphrase(
          algorithm: 'm.pbkdf2', iterations: 1000, salt: 'salt', bits: 256),
    );
    expect(hex(derived),
        'afe6c5530785b6cc6b1c6453384731bd5ee432ee549fd42fb6695779ad8a1c5b');
  });

  test('decrypts a known secret payload', () async {
    final plaintext =
        await MatrixSecretStorage.decrypt(key, 'm.cross_signing.self_signing', {
      'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
      'ciphertext':
          '2VT2VI90aFWwGXFzQpORhZy3AesH6V2rtThppVnhIE2DsC07eA/USYZshw==',
      'mac': '4puzfI9LUfi+TRqTKfZHCIgFDlc9PBp46n2X4+bkf/I=',
    });
    expect(plaintext, 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8');
  });

  test('rejects a bad MAC', () async {
    await expectLater(
      MatrixSecretStorage.decrypt(key, 'm.cross_signing.self_signing', {
        'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
        'ciphertext':
            '2VT2VI90aFWwGXFzQpORhZy3AesH6V2rtThppVnhIE2DsC07eA/USYZshw==',
        'mac': 'AAAA',
      }),
      throwsFormatException,
    );
  });
}

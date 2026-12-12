# Matrix Login & Security Key Device Verification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish the Matrix login overhaul and replace the simulated device-verification toggle with real Matrix Secret Storage (SSSS) recovery-key/passphrase verification and cross-signing, following the Element and Cinny flow.

**Architecture:** Add a small, testable SSSS crypto layer (`matrix_ssss.dart`) and a device-key layer (`matrix_device_keys.dart`). `MatrixService` fetches `m.secret_storage.*` account data, validates the recovery key or passphrase against the key's `iv`/`mac`, decrypts `m.cross_signing.self_signing`, signs the current device key with Ed25519, and uploads signatures to `/keys/signatures/upload`. The UI follows Element's single "Security Key" field (try key first, then passphrase) and Cinny's unverified banner/session cards.

**Tech Stack:** Flutter 3.41+ / Dart 3.11+, `provider`, `http`, `shared_preferences`, `cryptography` (AES-CTR, HMAC, HKDF, PBKDF2, Ed25519, X25519), `canonical_json`, `base58check`, `flutter_secure_storage`.

**Spec:** `docs/superpowers/specs/2026-11-21-matrix-login-device-verification-design.md`

## Global Constraints

- Do not prefill usernames or passwords in user-facing login fields.
- Matrix ID parsing must preserve host **and** port: `@alice:synapse.local:8448` → `https://synapse.local:8448`.
- Recovery keys use the Matrix Cryptographic Key Representation: Base58, alphabet `123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz`, 35 decoded bytes = `0x8B 0x01` + 32-byte key + XOR parity byte. Encoded length is **48 characters**, displayed in groups of 4 (the old "58 chars" note in the spec is wrong).
- SSSS key algorithm is `m.secret_storage.v1.aes-hmac-sha2`.
- Key derivation: HKDF-SHA256, salt = 8 zero bytes, info = secret name; first 32 bytes = AES-256-CTR key, last 32 bytes = HMAC-SHA256 key.
- Key check: AES-CTR-encrypt 32 zero bytes using the key description's `iv` and the empty-string name, then HMAC-SHA256; compare with `mac` ignoring trailing base64 `=`.
- Passphrase derivation: PBKDF2-HMAC-SHA512 using `salt`, `iterations`, and `bits` from `m.secret_storage.key.<keyId>.passphrase` (`bits` defaults to 256).
- Cross-signing secrets (`m.cross_signing.self_signing`, `m.cross_signing.master`) decrypt to an **unpadded base64 Ed25519 seed** (32 bytes), not JSON.
- Signatures are over Matrix canonical JSON of the object with `signatures` and `unsigned` removed.
- Never persist the recovery key or passphrase. Persist only verification status in `SharedPreferences`; store device private keys in `flutter_secure_storage`.
- Keep offline mode working; offline verification remains explicitly simulated.
- Do not change existing SQLite schemas or carpool circle events.

## Review Focus

1. **Full Matrix ID with port** — `@alice:synapse.local:8448` must resolve to `https://synapse.local:8448`; test in Task 7.
2. **Recovery key with spaces/newlines** — all whitespace must be stripped before Base58 decoding; test in Task 1.
3. **Wrong key or passphrase** — must show an inline error, must not mark the device verified, and must not persist `Verified`; test in Task 4 and Task 6.
4. **Account has no SSSS default key** — must show "No recovery key set up" guidance, not crash or silently succeed; test in Task 4 and Task 6.
5. **Already verified or blocked session** — verified session hides the banner and shows a green shield; block persists as `Blocked` and unblock restores the prior state; test in Task 5 and Task 6.

---

## File Map

| File | Action | Responsibility |
|---|---|---|
| `pubspec.yaml` | Modify | Add `cryptography`, `canonical_json`, `base58check`, `flutter_secure_storage` |
| `lib/services/matrix_ssss.dart` | Create | Recovery-key codec, passphrase derivation, key check, secret decrypt |
| `lib/services/matrix_device_keys.dart` | Create | Ed25519/X25519 device key generation, secure persistence, canonical-JSON signing |
| `test/support/in_memory_device_key_store.dart` | Create | Shared in-memory `DeviceKeyStore` for tests |
| `lib/services/matrix_service.dart` | Modify | Real key upload, SSSS verification flow, device management fixes |
| `lib/screens/settings_screen.dart` | Modify | Unverified banner, Element-style Security Key dialog, session cards, confirmations |
| `lib/screens/login_screen.dart` | Modify | Pure Matrix-ID parsing, dynamic flows, SSO provider buttons |
| `test/matrix_ssss_test.dart` | Create | Crypto vectors and failure cases |
| `test/matrix_device_keys_test.dart` | Create | Key generation, canonical JSON, signature verification |
| `test/matrix_service_test.dart` | Modify | Mocked SSSS flow, upload, device management |
| `test/settings_device_verification_test.dart` | Modify | Provider fix, banner/dialog, verified/blocked states |
| `test/login_screen_test.dart` | Modify | No-isolate DB factory, auto-detect, flows, SSO |
| `docs/ROADMAP.md`, `README.md`, `docs/USER_STORIES.md`, `docs/architecture.md` | Modify | Document the completed feature |

---

## Task 0: Establish a Real Flutter Test Baseline

**Files:** none (environment only)

**Interfaces:** Produces a working `flutter` command for every later task.

- [x] **Step 1: Install/run Flutter**

Docker is unavailable in this environment and podman's rootless mapping is misconfigured, so install Flutter stable locally instead of using the CI image:

```bash
curl -L --fail -o /tmp/opencode/flutter.tar.xz \
  https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.50.1-stable.tar.xz
mkdir -p "$HOME/.local/share"
tar -xf /tmp/opencode/flutter.tar.xz -C "$HOME/.local/share"
rm /tmp/opencode/flutter.tar.xz
export PATH="$HOME/.local/share/flutter/bin:$PATH"
flutter --version
```

Record the exact version in the ledger. If Docker becomes available, prefer the project CI image (`ghcr.io/cirrusci/flutter:stable`) so the SDK matches CI.

- [x] **Step 2: Fetch dependencies and record the baseline**

```bash
flutter pub get
flutter analyze
flutter test
```

Expected: existing tests pass; the new tests currently fail. Record the failures in `.superpowers/sdd/2026-11-21-matrix-login-device-verification/progress.md`. Known expected failures:
- `settings_device_verification_test.dart`: `ProviderNotFoundException` for `DatabaseService`.
- `settings_device_verification_test.dart`: `find.textContaining('Current Device')` finds two widgets.
- New widget tests may hang on `databaseFactoryFfi`.
- `matrix_service_test.dart` homeserver test performs a real 5-second network lookup.

- [x] **Step 3: No commit** (environment only)

---

## Task 1: SSSS Crypto Primitives

**Files:**
- Modify: `pubspec.yaml`
- Create: `lib/services/matrix_ssss.dart`
- Test: `test/matrix_ssss_test.dart`

**Interfaces:**
- Produces:
  - `class MatrixRecoveryKey { static bool looksLike(String input); static Uint8List decode(String input); static String encode(Uint8List key); }`
  - `class SecretStoragePassphrase { final String algorithm; final int iterations; final String salt; final int bits; }`
  - `class SecretStorageKeyDescription { final String keyId; final String algorithm; final String iv; final String mac; final SecretStoragePassphrase? passphrase; factory SecretStorageKeyDescription.fromJson(String keyId, Map<String, dynamic> json); }`
  - `class MatrixSecretStorage { static Future<Uint8List> deriveKeyFromPassphrase(String passphrase, SecretStoragePassphrase info); static Future<bool> checkKey(Uint8List key, SecretStorageKeyDescription description); static Future<String> decrypt(Uint8List key, String secretName, Map<String, dynamic> payload); }`
  - `class MatrixSsssNotConfiguredException implements Exception { final String message; }`

- [x] **Step 1: Add dependencies**

In `pubspec.yaml` add:

```yaml
  cryptography: ^2.9.0
  canonical_json: ^1.1.3
  base58check: ^2.0.0
  flutter_secure_storage: ^9.2.2
```

Run `flutter pub get`.

- [x] **Step 2: Write the failing crypto-vector tests**

Create `test/matrix_ssss_test.dart` with these assertions:

```dart
String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

final key = Uint8List.fromList(List<int>.generate(32, (i) => i));

test('encodes the canonical recovery-key vector', () {
  expect(
    MatrixRecoveryKey.encode(key),
    'EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1',
  );
});

test('decodes with arbitrary whitespace', () {
  expect(MatrixRecoveryKey.decode('EsSz\nykH7 LCZx 7Cae\ncmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1'), key);
});

test('rejects bad parity, prefix, and length', () {
  expect(() => MatrixRecoveryKey.decode('EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY2'), throwsFormatException);
  expect(() => MatrixRecoveryKey.decode('not-a-key'), throwsFormatException);
});

test('looksLikeRecoveryKey distinguishes keys from passphrases', () {
  expect(MatrixRecoveryKey.looksLike('EsSz ykH7 LCZx 7Cae cmKD wcmY JRXi Ybtu 8iQ3 t8Ez nRwK pUY1'), isTrue);
  expect(MatrixRecoveryKey.looksLike('correct horse battery staple'), isFalse);
});

test('checks a known key/mac pair', () async {
  final description = SecretStorageKeyDescription.fromJson('key1', {
    'algorithm': 'm.secret_storage.v1.aes-hmac-sha2',
    'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
    'mac': 'Gv+0yDqPNdj9zSgvL1FUew0ODALBHY/PO5cLnkGX55w=',
  });
  expect(await MatrixSecretStorage.checkKey(key, description), isTrue);
  expect(await MatrixSecretStorage.checkKey(Uint8List(32), description), isFalse);
});

test('derives a passphrase key with PBKDF2-HMAC-SHA512', () async {
  final derived = await MatrixSecretStorage.deriveKeyFromPassphrase(
    'password',
    SecretStoragePassphrase(algorithm: 'm.pbkdf2', iterations: 1000, salt: 'salt', bits: 256),
  );
  expect(hex(derived), 'afe6c5530785b6cc6b1c6453384731bd5ee432ee549fd42fb6695779ad8a1c5b');
});

test('decrypts a known secret payload', () async {
  final plaintext = await MatrixSecretStorage.decrypt(key, 'm.cross_signing.self_signing', {
    'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
    'ciphertext': '2VT2VI90aFWwGXFzQpORhZy3AesH6V2rtThppVnhIE2DsC07eA/USYZshw==',
    'mac': '4puzfI9LUfi+TRqTKfZHCIgFDlc9PBp46n2X4+bkf/I=',
  });
  expect(plaintext, 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8');
});

test('rejects a bad MAC', () async {
  await expectLater(
    MatrixSecretStorage.decrypt(key, 'm.cross_signing.self_signing', {
      'iv': 'AAAAAAAAAAAAAAAAAAAAAA==',
      'ciphertext': '2VT2VI90aFWwGXFzQpORhZy3AesH6V2rtThppVnhIE2DsC07eA/USYZshw==',
      'mac': 'AAAA',
    }),
    throwsFormatException,
  );
});
```

- [x] **Step 3: Run the tests to verify they fail**

Run: `flutter test test/matrix_ssss_test.dart`
Expected: FAIL because `matrix_ssss.dart` does not exist.

- [x] **Step 4: Implement `lib/services/matrix_ssss.dart`**

Import `Base58Codec` with `package:base58check/base58.dart` and construct it with `Base58Codec('123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz')`. Its `decode` returns `List<int>`; wrap it in `Uint8List.fromList`. Run PBKDF2 with Flutter's `compute` (`package:flutter/foundation.dart`) so it runs off the UI thread on native and still works on web; encode `info.salt` with `utf8.encode(info.salt)` (NOT base64-decoded, matching Matrix spec / Element / Cinny). Use `cryptography`:
- `Hkdf(hmac: Hmac.sha256(), outputLength: 64).deriveKey(secretKey: SecretKey(key), nonce: List.filled(8, 0), info: utf8.encode(name))`
- `DartAesCtr.with256bits(macAlgorithm: MacAlgorithm.empty, counterBits: 128)` with `nonce: iv` (import `package:cryptography/dart.dart`; the factory default only increments 64 counter bits, while Matrix/OpenSSL use the full 128-bit counter)
- `Hmac.sha256().calculateMac(ciphertext, secretKey: SecretKey(hmacKey))`
- `Pbkdf2(macAlgorithm: Hmac.sha512(), iterations: info.iterations, bits: info.bits)`
- Compare MACs in constant time (XOR all bytes), not with `==`.

Decode base64 with padding tolerance (`base64.decode(value + '=' * ((4 - value.length % 4) % 4))`). Compare MACs with padding stripped. Throw `FormatException` for invalid key format, bad MAC, or unknown algorithm.

- [x] **Step 5: Run the tests to verify they pass**

Run: `flutter test test/matrix_ssss_test.dart`
Expected: PASS (all 8 tests).

- [x] **Step 6: Commit**

```bash
git add pubspec.yaml pubspec.lock lib/services/matrix_ssss.dart test/matrix_ssss_test.dart
git commit -m "feat(crypto): implement Matrix SSSS recovery key and secret decryption"
```

---

## Task 2: Device Key Generation, Secure Storage, and Canonical Signing

**Files:**
- Create: `lib/services/matrix_device_keys.dart`
- Create: `test/support/in_memory_device_key_store.dart`
- Test: `test/matrix_device_keys_test.dart`

**Interfaces:**
- Produces:
  - `abstract class DeviceKeyStore { Future<String?> read(String key); Future<void> write(String key, String value); Future<void> delete(String key); }`
  - `class FlutterSecureDeviceKeyStore implements DeviceKeyStore { FlutterSecureDeviceKeyStore([FlutterSecureStorage? storage]); }`
  - `class MatrixDeviceKeys { final String userId; final String deviceId; final Uint8List ed25519Seed; final Uint8List curve25519PrivateKey; String get ed25519PublicKey; String get curve25519PublicKey; Map<String, dynamic> toDeviceKeysJson(); Future<Map<String, dynamic>> sign(Map<String, dynamic> object); static Future<MatrixDeviceKeys> fromSeed({required String userId, required String deviceId, required Uint8List seed}); static Future<MatrixDeviceKeys> loadOrCreate({required String userId, required String deviceId, required DeviceKeyStore store}); }`
  - `Future<Map<String, dynamic>> signJson(Map<String, dynamic> object, {required Uint8List seed, required String userId, required String keyId})` — canonical JSON + Ed25519 signature under `ed25519:<keyId>`. `MatrixDeviceKeys.sign` delegates to it with `seed = ed25519Seed`, `keyId = deviceId`.
  - `String canonicalJsonString(Map<String, dynamic> object)` — removes `signatures`/`unsigned`, then returns canonical JSON.
  - `String encodeBase64Unpadded(List<int> bytes); Uint8List decodeBase64Unpadded(String value);`
  - Test helper (defined in `test/support/in_memory_device_key_store.dart`): `class InMemoryDeviceKeyStore implements DeviceKeyStore` backed by a `Map<String, String>`. `String hex(List<int> bytes)` stays local to each test file.

- [x] **Step 1: Write the failing tests**

```dart
final seed = Uint8List.fromList(List<int>.generate(32, (i) => i));

test('derives the known Ed25519 public key', () async {
  final keys = await MatrixDeviceKeys.fromSeed(userId: '@alice:example.org', deviceId: 'DEV123', seed: seed);
  expect(keys.ed25519PublicKey, 'A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg');
});

test('signs canonical JSON deterministically', () async {
  final keys = await MatrixDeviceKeys.fromSeed(userId: '@alice:example.org', deviceId: 'DEV123', seed: seed);
  final signed = keys.sign({'user_id': '@alice:example.org', 'device_id': 'DEV123'});
  expect(
    signed['signatures']['@alice:example.org']['ed25519:DEV123'],
    'WNEBEz0yeHbb9rvROvHP8A0koMbtEBnqdsNarHGu9A8f2I3CGeo+q/rArfWOCM1jPqR5Y/IwSUG+MibB8MLmCQ',
  );
});

test('canonical JSON sorts keys and drops signatures/unsigned', () {
  expect(canonicalJsonString({'b': 2, 'a': 1, 'signatures': {}, 'unsigned': {}}), '{"a":1,"b":2}');
});

test('loadOrCreate persists and reloads the same keys', () async {
  final store = InMemoryDeviceKeyStore();
  final first = await MatrixDeviceKeys.loadOrCreate(userId: '@alice:example.org', deviceId: 'DEV123', store: store);
  final second = await MatrixDeviceKeys.loadOrCreate(userId: '@alice:example.org', deviceId: 'DEV123', store: store);
  expect(second.ed25519PublicKey, first.ed25519PublicKey);
  expect(second.curve25519PublicKey, first.curve25519PublicKey);
});
```

- [x] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/matrix_device_keys_test.dart`
Expected: FAIL because the file does not exist.

- [x] **Step 3: Implement `lib/services/matrix_device_keys.dart`**

Use `Ed25519().newKeyPairFromSeed(seed)` and `X25519().newKeyPairFromSeed(curve25519Seed)`. Public keys come from `keyPair.publicKey.bytes`, encoded unpadded; the stored Curve25519 private value is the 32-byte seed used to re-derive the key pair. `sign(object)`:
1. Copy the map, remove `signatures` and `unsigned`.
2. `utf8.decode(canonicalJson.encode(copy))` from `canonical_json` (`canonicalJson.encode` returns `List<int>` bytes, not a `String`).
3. `Ed25519().sign(bytes, keyPair: keyPair)`.
4. Return the object with `signatures[userId]['ed25519:<deviceId>'] = encodeBase64Unpadded(signature.bytes)`.

`loadOrCreate` reads `matrix_ed25519_seed_<deviceId>` and `matrix_curve25519_private_<deviceId>` from the `DeviceKeyStore`, generating and writing them when absent. `FlutterSecureDeviceKeyStore` wraps `FlutterSecureStorage`; tests use `InMemoryDeviceKeyStore` so no platform channel is touched.

- [x] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/matrix_device_keys_test.dart`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/services/matrix_device_keys.dart test/support/in_memory_device_key_store.dart test/matrix_device_keys_test.dart
git commit -m "feat(crypto): add Ed25519/X25519 device keys and canonical signing"
```

---

## Task 3: Publish Real Device Keys at Login

**Files:**
- Modify: `lib/services/matrix_service.dart` (`uploadKeys`, around line 540)
- Test: `test/matrix_service_test.dart`

**Interfaces:**
- Consumes: `MatrixDeviceKeys.loadOrCreate(...)`, `MatrixDeviceKeys.toDeviceKeysJson()`, `DeviceKeyStore`.
- Produces: `MatrixService({required DatabaseService dbService, http.Client? client, DeviceKeyStore? deviceKeyStore})`, `MatrixDeviceKeys? get deviceKeys`, and a real `uploadKeys()` payload.

- [x] **Step 1: Write the failing test**

Add a MockClient-based test:

```dart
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
  final body = jsonDecode(upload.body);
  expect(body['device_keys']['keys']['ed25519:${service.deviceId}'], isNotEmpty);
  expect(body['device_keys']['keys']['curve25519:${service.deviceId}'], isNotEmpty);
  expect(body['device_keys']['algorithms'], contains('m.olm.v1.curve25519-aes-sha2'));
  expect(body['device_keys']['signatures'][service.username], isNotEmpty);
});
```

- [x] **Step 2: Run the test to verify it fails**

Run: `flutter test test/matrix_service_test.dart -n "uploadKeys publishes"`
Expected: FAIL because the current payload uses `ed25519_<id>_pubkey` and the misspelled `m.olsen.v1...`.

- [x] **Step 3: Implement the real upload**

In `uploadKeys()`:
1. Add an optional `DeviceKeyStore? deviceKeyStore` constructor parameter; default to `FlutterSecureDeviceKeyStore()`. Store it in a field and expose `MatrixDeviceKeys? get deviceKeys`.
2. Load/create `MatrixDeviceKeys` for `_username` and `_deviceId` using that store.
3. Build the device-keys object with `algorithms: ['m.olm.v1.curve25519-aes-sha2', 'm.megolm.v1.aes-sha2']`.
4. Add the self-signature from `MatrixDeviceKeys.sign(...)`.
5. POST to `/_matrix/client/v3/keys/upload` with `device_keys` and keep the existing one-time-key behavior.
6. Keep the offline/no-login early return.
7. Update every existing online `MatrixService(...)` construction in `test/matrix_service_test.dart` to pass `deviceKeyStore: InMemoryDeviceKeyStore()` and import `test/support/in_memory_device_key_store.dart`.

- [x] **Step 4: Run the test to verify it passes**

Run: `flutter test test/matrix_service_test.dart -n "uploadKeys publishes"`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/services/matrix_service.dart test/matrix_service_test.dart
git commit -m "feat(matrix): publish real device keys with Ed25519 self-signature"
```

---

## Task 4: Real SSSS Verification and Cross-Signing in `MatrixService`

**Files:**
- Modify: `lib/services/matrix_service.dart` (`verifyCurrentDeviceWithSecurityKey`, `fetchDevices`)
- Test: `test/matrix_service_test.dart`

**Interfaces:**
- Consumes: `MatrixRecoveryKey`, `MatrixSecretStorage`, `MatrixSsssNotConfiguredException` (Task 1); `MatrixDeviceKeys`, `DeviceKeyStore` (Tasks 2–3).
- Produces:
  - `Future<SecretStorageKeyDescription> fetchSecretStorageKey()`
  - `Future<bool> verifyCurrentDeviceWithSecurityKey(String keyOrPassphrase)`
  - `bool get isCurrentDeviceVerified`, `String get currentDeviceFingerprint`

- [x] **Step 1: Write the failing tests**

Use a MockClient that serves the login side effects and the SSSS endpoints:
- `POST /_matrix/client/v3/login` → `{"access_token":"token","user_id":"@alice:example.org","device_id":"DEV123"}`
- `POST /_matrix/client/v3/keys/upload` → `{"one_time_key_counts":{}}`
- `GET /_matrix/client/v3/devices` → `{"devices":[{"device_id":"DEV123","display_name":"Test"}]}`
- `GET /_matrix/client/v3/sync` → `{"next_batch":"s1","rooms":{"join":{}}}`
- `GET /_matrix/client/v3/user/@alice:example.org/account_data/m.secret_storage.default_key` → `{"key":"key1"}`
- `GET .../m.secret_storage.key.key1` → the known key description from Task 1
- `GET .../m.cross_signing.self_signing` → MSC1946 envelope `{"encrypted":{"key1":{"iv":"AAAAAAAAAAAAAAAAAAAAAA==","ciphertext":"2VT2VI90aFWwGXFzQpORhZy3AesH6V2rtThppVnhIE2DsC07eA/USYZshw==","mac":"4puzfI9LUfi+TRqTKfZHCIgFDlc9PBp46n2X4+bkf/I="}}}` with the known ciphertext from Task 1
- `POST /_matrix/client/v3/keys/query` → device keys for `DEV123` plus `master_keys["@alice:example.org"]`
- `POST /_matrix/client/v3/keys/signatures/upload` → `{"failures":{}}`

Construct the service with `deviceKeyStore: InMemoryDeviceKeyStore()` and call `login(...)` before verifying.

Tests:

```dart
test('verifies with a recovery key and uploads a self-signature', () async { ... expect(result, isTrue); expect(service.isCurrentDeviceVerified, isTrue); expect(signatureUploads, hasLength(1)); });

test('verifies with a recovery passphrase', () async { ... });

test('rejects a malformed key without uploading or persisting Verified', () async { await expectLater(service.verifyCurrentDeviceWithSecurityKey('EsSz ... pUY2'), throwsFormatException); expect(service.isCurrentDeviceVerified, isFalse); expect(signatureUploads, isEmpty); });

test('rejects a valid-format but wrong key', () async {
  final wrongKey = MatrixRecoveryKey.encode(Uint8List(32));
  await expectLater(service.verifyCurrentDeviceWithSecurityKey(wrongKey), throwsFormatException);
  expect(service.isCurrentDeviceVerified, isFalse);
  expect(signatureUploads, isEmpty);
});

test('reports a missing default key', () async { ... expect(() => service.verifyCurrentDeviceWithSecurityKey(key), throwsA(isA<MatrixSsssNotConfiguredException>())); });

test('does not mark verified when signature upload fails', () async { ... expect(service.isCurrentDeviceVerified, isFalse); });
```

- [x] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/matrix_service_test.dart -n "verifies with a recovery key"`
Expected: FAIL because the current method only checks `length >= 6` and posts a fabricated signature.

- [x] **Step 3: Implement the flow**

`verifyCurrentDeviceWithSecurityKey(input)`:
1. If offline: keep the simulated path (mark verified, persist status, notify).
2. Require `_isLoggedIn`; otherwise throw `StateError`.
3. `fetchSecretStorageKey()`:
   - GET `m.secret_storage.default_key`; 404/empty → throw `MatrixSsssNotConfiguredException`.
   - GET `m.secret_storage.key.<keyId>`; build `SecretStorageKeyDescription`.
   - Reject algorithms other than `m.secret_storage.v1.aes-hmac-sha2`.
4. Resolve the key:
   - If `MatrixRecoveryKey.looksLike(input)` → decode.
   - Else if `description.passphrase != null` → derive via PBKDF2.
   - Else throw `FormatException('This key does not use a passphrase')`.
   - If `checkKey` fails and the other interpretation is available, retry once (Element behavior: key first, then passphrase).
   - If both fail → `FormatException('Wrong security key or passphrase')`.
5. Decrypt `m.cross_signing.self_signing` with `MatrixSecretStorage.decrypt(key, 'm.cross_signing.self_signing', (payload['encrypted'] as Map<String, dynamic>)[keyDescription.keyId])`, then `decodeBase64Unpadded`.
6. Fetch `/keys/query` for `{_username: [_deviceId]}`; require `device_keys[_username][_deviceId]` and `master_keys[_username]`.
7. Sign the device key with the self-signing key (`Ed25519().newKeyPairFromSeed(decryptedSeed)`), and sign the master key with the device Ed25519 key.
8. POST `/keys/signatures/upload` with `{userId: {deviceId: signedDevice, masterPubKey: signedMaster}}`, where `masterPubKey` is the master key's unprefixed public key (e.g. `<masterPubKey>`).
9. If the response contains non-empty `failures`, throw. Also throw if the account data or key query response is missing the required fields.
10. Persist `matrix_device_status_<deviceId> = 'Verified'`, update `_devices` and `_isCurrentDeviceVerified`, call `notifyListeners()`, return `true`.

Add `MatrixSsssNotConfiguredException` (or reuse `FormatException` with a specific message; the tests above expect a typed exception, so add the class in `matrix_ssss.dart`).

- [x] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/matrix_service_test.dart -n "recovery"`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/services/matrix_service.dart lib/services/matrix_ssss.dart test/matrix_service_test.dart
git commit -m "feat(matrix): verify sessions with real SSSS and cross-signing"
```

---

## Task 5: Device Management Correctness

**Files:**
- Modify: `lib/services/matrix_service.dart` (`fetchDevices`, `blockDevice`, `logout`, `deleteDevice`, `verifyDevice`)
- Test: `test/matrix_service_test.dart`

**Interfaces:**
- Produces: correct default status, persisted block/unblock, and clean logout state.

- [x] **Step 1: Write the failing tests**

```dart
test('offline login starts the device as Unverified', () async {
  service.toggleOfflineMode(true);
  await service.login('alice', 'password123');
  expect(service.isCurrentDeviceVerified, isFalse);
  expect(service.devices.first.verificationStatus, 'Unverified');
});

test('unblock restores the prior status', () async {
  service.toggleOfflineMode(true);
  await service.login('alice', 'password123');
  await service.verifyDevice('OFFLINE_DEVICE_1', 'Unverified');
  await service.blockDevice('OFFLINE_DEVICE_1', true);
  expect(service.devices.first.verificationStatus, 'Blocked');
  await service.blockDevice('OFFLINE_DEVICE_1', false);
  expect(service.devices.first.verificationStatus, 'Unverified');
  expect(service.isCurrentDeviceVerified, isFalse);
});

test('logout clears verification state and fingerprints', () async {
  service.toggleOfflineMode(true);
  await service.login('alice', 'password123');
  await service.verifyCurrentDeviceWithSecurityKey('Es12 3456 7890 1234');
  await service.logout();
  expect(service.isCurrentDeviceVerified, isFalse);
  expect(service.currentDeviceFingerprint, isEmpty);
  expect(service.devices, isEmpty);
});
```

- [x] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/matrix_service_test.dart -n "offline login starts"`
Expected: FAIL because offline defaults to `Verified`.

- [x] **Step 3: Implement the fixes**

- `fetchDevices()` offline default → `'Unverified'`.
- `blockDevice(id, true)` stores the previous status under `matrix_device_prev_status_<id>`; `blockDevice(id, false)` restores it (default `'Unverified'`).
- In both branches, set `_isCurrentDeviceVerified = (restoredStatus == 'Verified')` for the current device; never use `!blocked`.
- `logout()` resets `_isCurrentDeviceVerified = false` and `_currentDeviceFingerprint = ''` in addition to the existing state clears.
- Remove fabricated online fingerprints: if `keys/query` has no `ed25519:<deviceId>`, leave `fingerprint` empty and let the UI show "Not published". Keep the clearly-labeled offline mock fingerprint for offline mode.
- Update the existing tests that assume offline login starts as `Verified`:
  - `blockDevice updates device status to Blocked and back`: unblock now expects `'Unverified'`.
  - `Matrix device loading and device verification status update`: initial status now expects `'Unverified'`.

- [x] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/matrix_service_test.dart`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/services/matrix_service.dart test/matrix_service_test.dart
git commit -m "fix(matrix): correct device verification defaults and lifecycle"
```

---

## Task 6: Settings UI — Element-Style Verification and Session Cards

**Files:**
- Modify: `lib/screens/settings_screen.dart`
- Test: `test/settings_device_verification_test.dart`

**Interfaces:**
- Consumes: `MatrixService.isCurrentDeviceVerified`, `verifyCurrentDeviceWithSecurityKey`, `fetchSecretStorageKey`, `renameDevice`, `blockDevice`, `deleteDevice`.

- [x] **Step 1: Fix the widget-test harness and write the failing tests**

In `test/settings_device_verification_test.dart`:
- Use `databaseFactoryFfiNoIsolate`.
- Wrap the screen in `MultiProvider` with both `Provider<DatabaseService>.value(value: dbService)` and `ChangeNotifierProvider<MatrixService>.value(...)`.
- Replace `find.textContaining('Current Device')` with `find.text('Current Device (Offline Mock)')`.
- Call `await tester.ensureVisible(...)` before tapping the banner button.
- Add `tearDown(() async { await dbService.db.close(); });` (`DatabaseService` has no `close()` method).

Add tests:

```dart
testWidgets('verified session hides the banner and shows a green shield', (tester) async {
  await matrixService.verifyDevice(matrixService.deviceId, 'Verified');
  await tester.pumpWidget(createWidgetUnderTest());
  await tester.pumpAndSettle();
  expect(find.text('Current Session is Unverified'), findsNothing);
  expect(find.byIcon(Icons.verified_user), findsOneWidget);
});

class _WrongKeyMatrixService extends MatrixService {
  _WrongKeyMatrixService({required super.dbService});
  @override
  Future<bool> verifyCurrentDeviceWithSecurityKey(String input) async {
    throw Exception('Wrong security key or passphrase');
  }
}

testWidgets('wrong security key shows an inline error and keeps the banner', (tester) async {
  matrixService = _WrongKeyMatrixService(dbService: dbService);
  matrixService.toggleOfflineMode(true);
  await matrixService.login('alice', 'password123');
  await matrixService.verifyDevice(matrixService.deviceId, 'Unverified');
  await tester.pumpWidget(createWidgetUnderTest());
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Verify with Security Key'));
  await tester.tap(find.text('Verify with Security Key'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
    'wrong',
  );
  await tester.tap(find.widgetWithText(ElevatedButton, 'Verify Session'));
  await tester.pumpAndSettle();
  expect(find.textContaining('Wrong security key'), findsOneWidget);
  expect(find.text('Current Session is Unverified'), findsOneWidget);
});

testWidgets('blocking a device persists the red blocked state', (tester) async {
  await tester.pumpWidget(createWidgetUnderTest());
  await tester.pumpAndSettle();
  await matrixService.blockDevice(matrixService.deviceId, true);
  await tester.pumpAndSettle();
  expect(find.textContaining('Status: Blocked'), findsOneWidget);
  expect(find.byIcon(Icons.block), findsOneWidget);
});
```

- [x] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/settings_device_verification_test.dart`
Expected: FAIL (provider error, duplicate matcher, missing UI states).

- [x] **Step 3: Implement the UI**

- Keep the amber banner only when `!matrix.isCurrentDeviceVerified`.
- Replace the dialog with Element's single-field flow:
  - Title: "Verify Session" (update the existing test's expected title from "Verify Session with Security Key").
  - One `TextField` labelled "Security Key" (obscure text), helper text "Enter your recovery key (48 characters, starts with Es) or recovery passphrase."
  - Submit calls `verifyCurrentDeviceWithSecurityKey`; on failure show inline `errorText` with the exception message, stripping `Exception: ` and `FormatException: ` prefixes.
  - Show a spinner and disable the button while verifying.
  - On success close, show a green snackbar, and the banner disappears via `notifyListeners`.
  - If `MatrixSsssNotConfiguredException`, show "No recovery key is set up for this account. Set one up in Element or Cinny first."
- Device cards: add `Last seen: <ip> • <formatted date>` from `lastSeenIp`/`lastSeenTs`; show `Fingerprint: Not published` when empty.
- Add a confirmation dialog before "Sign Out This Device" / "Log Out Device".
- Keep the action menu: Verify with Security Key (current + unverified), View Fingerprint, Rename, Block/Unblock, Sign Out/Log Out.

- [x] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/settings_device_verification_test.dart`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/screens/settings_screen.dart test/settings_device_verification_test.dart
git commit -m "feat(settings): Element-style security key verification and session cards"
```

---

## Task 7: Login Screen Completion

**Files:**
- Modify: `lib/screens/login_screen.dart`
- Modify: `lib/services/matrix_service.dart` (split parsing from discovery)
- Test: `test/login_screen_test.dart`
- Test: `test/matrix_service_test.dart` (remove the network-dependent parse test)

**Interfaces:**
- Produces:
  - `String? parseHomeserverDomain(String userIdOrHomeserver)` (pure)
  - `Future<String> resolveHomeserver(String domainOrUrl)` (network, wraps `discoverHomeserver`)
  - `Future<String> parseHomeserverFromUserId(String input)` (kept for compatibility)

- [x] **Step 1: Write the failing tests**

- Switch the DB factory to `databaseFactoryFfiNoIsolate`.
- In `test/matrix_service_test.dart`, replace the network-dependent `parseHomeserverFromUserId` test with a MockClient-backed discovery test and pure `parseHomeserverDomain` assertions:
  ```dart
  expect(matrixService.parseHomeserverDomain('@alice:synapse.local:8448'), 'synapse.local:8448');
  expect(matrixService.parseHomeserverDomain('https://synapse.local:8448'), 'synapse.local:8448');
  expect(matrixService.parseHomeserverDomain('alice'), isNull);
  ```
- Add:

```dart
testWidgets('entering a Matrix ID auto-detects host and port', (tester) async {
  await tester.pumpWidget(createWidgetUnderTest());
  await tester.enterText(find.widgetWithText(TextField, 'Username or Matrix ID'), '@alice:synapse.local:8448');
  await tester.pumpAndSettle();
  final customChip = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Custom Server'));
  expect(customChip.selected, isTrue);
  expect(find.widgetWithText(TextField, 'Homeserver URL'), findsOneWidget);
  final field = tester.widget<TextField>(find.widgetWithText(TextField, 'Homeserver URL'));
  expect(field.controller?.text, 'https://synapse.local:8448');
});

testWidgets('SSO button lists identity providers', (tester) async {
  matrixService = MatrixService(
    dbService: dbService,
    client: MockClient((request) async {
      if (request.url.path.endsWith('/login')) {
        return http.Response(
          '{"flows":[{"type":"m.login.sso","identity_providers":['
          '{"id":"google","name":"Google"},{"id":"github","name":"GitHub"}]}]}',
          200,
        );
      }
      return http.Response('{}', 404);
    }),
  );
  await tester.pumpWidget(createWidgetUnderTest());
  await tester.pumpAndSettle();
  await tester.tap(find.text('Single Sign-On (SSO / OIDC)'));
  await tester.pumpAndSettle();
  expect(find.text('Google'), findsOneWidget);
  expect(find.text('GitHub'), findsOneWidget);
});
```

- [x] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/login_screen_test.dart`
Expected: FAIL (no auto-detect assertion, no provider buttons, possible hang on `databaseFactoryFfi`).

- [x] **Step 3: Implement**

- Add the pure `parseHomeserverDomain` to `MatrixService`; make `parseHomeserverFromUserId` call `resolveHomeserver`.
  - `@alice:synapse.local:8448` → `synapse.local:8448` (split on the first `:` only).
  - `https://synapse.local:8448` → `synapse.local:8448` (use `Uri.host` + port).
  - `synapse.local:8448` → unchanged.
  - Bare `alice` → `null`.
- In `LoginScreen._onUsernameChanged`, use the pure parser (no network) to set `_homeserverController.text = 'https://$domain'` and `_isCustomHomeserver = (domain != 'matrix.org')`.
- On custom-homeserver change, debounce 500 ms and call `getLoginFlows`; show a small status row: "Password login available", "SSO available", or "Server unreachable".
- In the SSO dialog, render one `OutlinedButton.icon` per `identity_providers` entry (e.g. Google/GitHub); tapping one selects it and reveals the token field. All provider names stay visible so the user can choose.
- Keep the password visibility toggle, device-name field, and clean empty controllers.
- Default device name to "Carpool Coordinator App".

- [x] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/login_screen_test.dart`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add lib/screens/login_screen.dart lib/services/matrix_service.dart test/login_screen_test.dart
git commit -m "feat(login): auto-detect homeserver and surface login flows"
```

---

## Task 8: Full Regression, Review Focus, and Docs

**Files:**
- Modify: `README.md`, `docs/ROADMAP.md`, `docs/USER_STORIES.md`, `docs/architecture.md`
- Modify: `docs/superpowers/plans/2026-11-21-matrix-login-device-verification.md`, `docs/superpowers/specs/2026-11-21-matrix-login-device-verification-design.md`
- Test: all suites

- [x] **Step 1: Run the full suite**

```bash
flutter analyze
flutter test
```

Expected: `flutter analyze` reports no errors (warnings from deprecated `withOpacity` are acceptable); all tests pass.

- [x] **Step 2: Verify the five Review Focus cases manually/with tests**

1. `@alice:synapse.local:8448` → `https://synapse.local:8448` (Task 7 test).
2. Recovery key with spaces/newlines decodes (Task 1 test).
3. Wrong key/passphrase → inline error, no `Verified` persistence (Task 4 + Task 6 tests).
4. No SSSS default key → typed exception and UI guidance (Task 4 + Task 6 tests).
5. Verified hides banner; block persists and unblock restores prior state (Task 5 + Task 6 tests).

- [x] **Step 3: Update docs**

- `README.md`: add Phase 9 "Matrix Login & Security Key Verification" with the new capabilities.
- `docs/ROADMAP.md`: add a Phase 9 section and extend the test table with the new test files.
- `docs/USER_STORIES.md`: update US-405's description and test mapping to the SSSS/cross-signing flow.
- `docs/architecture.md`: update the Device Verification State Machine with the SSSS → cross-signing → signature-upload flow.
- Plan/spec: tick all checkboxes, correct "58 chars" to "48 characters", and reconcile test filenames (`matrix_ssss_test.dart`, `matrix_device_keys_test.dart`, `settings_device_verification_test.dart`, `login_screen_test.dart`).

- [x] **Step 4: Commit**

```bash
git add README.md docs/ROADMAP.md docs/USER_STORIES.md docs/architecture.md docs/superpowers/plans/2026-11-21-matrix-login-device-verification.md docs/superpowers/specs/2026-11-21-matrix-login-device-verification-design.md
git commit -m "docs: document Matrix login and SSSS device verification"
```

- [x] **Step 5: Final feature commit**

If the working tree still has the original uncommitted changes, stage and commit them as one coherent feature (or split by task as above). Confirm `git status` is clean.

---

## Execution Handoff

- **Recommended:** subagent-driven-development, because Tasks 1–4 are interface-coupled crypto work where a fresh reviewer catching a wrong HKDF/MAC detail is cheaper than debugging it later.
- **Alternative:** executing-plans in-session if you want to move fast and review the whole branch at the end.

Before implementation, confirm:
1. The plan location (this working copy vs. `docs/superpowers/plans/`).
2. Whether real device-key generation/upload (Task 3) is in scope, or whether verification should remain local-only until the app moves to a real Matrix SDK. The plan assumes it is in scope because cross-signing signatures are meaningless without published device keys.

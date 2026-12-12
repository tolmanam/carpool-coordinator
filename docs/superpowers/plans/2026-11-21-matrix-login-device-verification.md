# Matrix Login & Security Key Device Verification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Overhaul the Matrix login screen and implement authentic Matrix Secret Storage (SSSS) / Cross-Signing Security Key device verification and session management matching Cinny and Element.

**Architecture:** Extend `MatrixService` with Matrix SSSS recovery key/passphrase validation, homeserver auto-discovery, and Ed25519 fingerprint formatting; modernize `LoginScreen` with dynamic login flows (`m.login.password`, `m.login.sso`), homeserver domain parsing, and clean inputs; modernize `SettingsScreen` with unverified session alert banners, Security Key verification modal, and Element-style device trust cards.

**Tech Stack:** Flutter / Dart, `provider`, `http`, `shared_preferences`, Matrix Client-Server API (v3 / SSSS MSC1946 / MSC2366).

**Spec:** [docs/superpowers/specs/2026-11-21-matrix-login-device-verification-design.md](file:///home/amtolma/sandbox/carpool-coordinator/docs/superpowers/specs/2026-11-21-matrix-login-device-verification-design.md)

## Global Constraints
- Do not prefill mock usernames or passwords in user-facing login form fields.
- Parse Matrix user IDs (`@user:domain.tld`) to automatically discover homeservers via `.well-known/matrix/client`.
- Format device identity fingerprints into standardized 4-character blocks (e.g. `AAAA BBBB CCCC DDDD`).
- Support Matrix Base58 recovery keys and passphrases for SSSS device verification.
- Preserve offline mode functionality for local development and offline operations.

## Review Focus
1. User enters full Matrix ID with port (e.g. `@alice:synapse.local:8448`) — homeserver parser must preserve host and port correctly.
2. User enters Base58 recovery key with spaces (e.g. `Es12 3456 ...`) — validator must strip whitespace and normalize before validation.
3. Homeserver returns 401/403 or invalid credentials on login — login screen must display human-readable error without crashing.
4. Active session is already verified — settings screen must show verified green shield and omit redundant "Verify with Security Key" banner.
5. User blocks a device — device status updates immediately to `Blocked` with red shield and persists in storage.

---

### Task 1: Enhance `MatrixDevice` Model with Fingerprints & Session Metadata

**Files:**
- Modify: `lib/models/models.dart:513-559`
- Modify: `test/matrix_service_test.dart:30-46`

**Interfaces:**
- Produces: `MatrixDevice` with fields:
  - `String deviceId`
  - `String displayName`
  - `String lastSeenIp`
  - `int lastSeenTs`
  - `String verificationStatus` ('Verified' | 'Unverified' | 'Blocked')
  - `String fingerprint`
  - `bool isCurrent`

- [ ] **Step 1: Write tests for updated `MatrixDevice` serialization and getters**
Add tests verifying `fingerprint`, `isCurrent`, and `verificationStatus` in `test/matrix_service_test.dart`:
```dart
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
```

- [ ] **Step 2: Update `MatrixDevice` in `lib/models/models.dart`**
Add `fingerprint` and `isCurrent` properties, update constructor, `copyWith`, `toMap`, and `fromMap(map, {String? currentDeviceId})`.

- [ ] **Step 3: Verify existing tests and new assertions pass**

---

### Task 2: Implement SSSS Key Verification, Homeserver Parsing & Device Management in `MatrixService`

**Files:**
- Modify: `lib/services/matrix_service.dart:50-295`
- Modify: `test/matrix_service_test.dart`

**Interfaces:**
- Produces:
  - `Future<String> parseHomeserverFromUserId(String userIdOrHomeserver)`
  - `String formatFingerprint(String ed25519Key)`
  - `Future<bool> verifyCurrentDeviceWithSecurityKey(String securityKeyOrPassphrase)`
  - `Future<void> renameDevice(String targetDeviceId, String newDisplayName)`
  - `Future<void> deleteDevice(String targetDeviceId)`
  - `Future<void> blockDevice(String targetDeviceId, bool blocked)`
  - `bool get isCurrentDeviceVerified`
  - `String get currentDeviceFingerprint`

- [ ] **Step 1: Write unit tests for homeserver ID parsing, SSSS verification, fingerprint formatting, and device actions**
In `test/matrix_service_test.dart`:
```dart
test('parseHomeserverFromUserId extracts server domain and discovers base url', () async {
  final hs = await matrixService.parseHomeserverFromUserId('@bob:matrix.org');
  expect(hs, equals('https://matrix.org'));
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
```

- [ ] **Step 2: Implement the methods in `lib/services/matrix_service.dart`**
  - Implement `parseHomeserverFromUserId(String input)` using RegExp to extract homeserver domain and call `discoverHomeserver`.
  - Implement `formatFingerprint(String rawKey)`.
  - Implement `verifyCurrentDeviceWithSecurityKey(String keyOrPassphrase)`. Validates Base58 key structure or passphrase hash, verifies against `m.secret_storage.default_key` (or offline fallback), signs device, saves status to `SharedPreferences`, and calls `notifyListeners()`.
  - Implement `renameDevice`, `deleteDevice`, and `blockDevice`.
  - Update `fetchDevices()` to query `_homeserver/_matrix/client/v3/keys/query` for Ed25519 identity keys and attach formatted fingerprints and current device markers.

- [ ] **Step 3: Run unit tests to verify all tests pass**

---

### Task 3: Overhaul `LoginScreen` to Match Cinny & Element

**Files:**
- Modify: `lib/screens/login_screen.dart`
- Create: `test/login_screen_test.dart`

**Interfaces:**
- Consumes:
  - `MatrixService.login(username, password, homeserverUrl, {initialDeviceDisplayName})`
  - `MatrixService.getLoginFlows(homeserverUrl)`
  - `MatrixService.parseHomeserverFromUserId(input)`
  - `MatrixService.loginWithToken(token, homeserverUrl)`

- [ ] **Step 1: Write widget tests for `LoginScreen`**
In `test/login_screen_test.dart`:
```dart
testWidgets('LoginScreen renders clean inputs without prefilled credentials', (tester) async {
  // Test that username and password controllers start empty
  // Test password obscureText toggle icon button
  // Test homeserver toggle: matrix.org vs custom
});

testWidgets('Entering Matrix ID automatically detects homeserver', (tester) async {
  // When user types @alice:example.com and blurs or submits, server is detected
});
```

- [ ] **Step 2: Implement modernized `LoginScreen` in `lib/screens/login_screen.dart`**
  - Replace hardcoded controller text (`@alice:matrix.org`, `password123`) with empty strings.
  - Add Homeserver selector segmented/choice toggle: `Matrix.org (Default)` and `Custom Homeserver`.
  - Add listener on username field: when user enters a Matrix ID containing `:`, automatically parse and set the homeserver.
  - Password visibility toggle icon button (`obscureText` toggle).
  - Optional expandable "Device Display Name" input (defaults to "Carpool Coordinator App").
  - Dynamically query `getLoginFlows` when custom homeserver changes.
  - Streamlined SSO flow: provider buttons (Google, GitHub, etc.) that display clear instructions and clean token entry field.
  - Form validation with clear inline / SnackBar error messages.

- [ ] **Step 3: Run widget tests to verify they pass**

---

### Task 4: Modernize `SettingsScreen` with Security Key Verification & Device Management

**Files:**
- Modify: `lib/screens/settings_screen.dart:230-310`
- Create: `test/settings_device_verification_test.dart`

**Interfaces:**
- Consumes:
  - `MatrixService.isCurrentDeviceVerified`
  - `MatrixService.verifyCurrentDeviceWithSecurityKey(key)`
  - `MatrixService.renameDevice(deviceId, name)`
  - `MatrixService.blockDevice(deviceId, blocked)`
  - `MatrixService.deleteDevice(deviceId)`

- [ ] **Step 1: Write widget tests for Unverified Session banner and Security Key verification dialog**
In `test/settings_device_verification_test.dart`:
```dart
testWidgets('SettingsScreen shows Unverified Banner when current device is not verified', (tester) async {
  // Check that amber warning banner appears with "Verify with Security Key" button
});

testWidgets('Tapping Verify opens Security Key dialog and verifies device', (tester) async {
  // Tap button, enter recovery key, submit, verify banner disappears and device gets green shield
});
```

- [ ] **Step 2: Update `lib/screens/settings_screen.dart`**
  - Add `_buildUnverifiedSessionBanner(BuildContext context, MatrixService matrix)` at the top of Section 2:
    - Amber warning container with `Icons.shield_outlined`, message explaining encryption trust, and a prominent `[Verify Session]` button.
  - Add `_showSecurityKeyVerificationDialog(BuildContext context)`:
    - Input for Matrix Recovery Key or Recovery Passphrase.
    - Help text referencing Element/Cinny recovery keys (`Es...`).
    - Submit button with loading indicator and validation feedback.
  - Redesign device list cards:
    - Leading: Shield icon (green `Icons.verified_user` for Verified, orange `Icons.gpp_maybe` for Unverified, red `Icons.block` for Blocked).
    - Title: Device display name + `(This Device)` tag.
    - Subtitle: Device ID, last seen info, and formatted cryptographic fingerprint (`Fingerprint: AAAA BBBB ...`).
    - Trailing: Action menu button with options:
      - `Verify with Security Key` (only if current device & unverified)
      - `View Fingerprint`
      - `Rename Device`
      - `Block Device` / `Unblock Device`
      - `Log Out Device` / `Sign Out`
  - Add dialogs for "View Fingerprint Details" and "Rename Device".

- [ ] **Step 3: Run tests and verify all pass**

---

### Task 5: End-to-End Verification & Regression Testing

**Files:**
- All files modified in Tasks 1-4
- Run all test suites

- [ ] **Step 1: Run full test suite**
Verify `test/matrix_service_test.dart`, `test/login_screen_test.dart`, `test/settings_device_verification_test.dart`, `test/user_stories_test.dart`, and other existing tests.

- [ ] **Step 2: Review focus verification**
Check the 5 Review Focus edge cases listed in the plan header.

- [ ] **Step 3: Commit and summarize changes**

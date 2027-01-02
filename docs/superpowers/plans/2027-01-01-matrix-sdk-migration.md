# Matrix SDK Migration, Spaces Topology & Consent-Gated PII Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the hand-rolled Matrix REST/SSSS/device-key/stub stack with `matrix ^21.0.0` + `flutter_vodozemac ^0.10.0`, organized around Matrix Spaces (`Family Space`, `Parent-Only Grants Subspace`, `Org Space` with `knock` + `invite`), encrypted timeline events for per-child consent-gated PII, scoped Active Route GPS rooms, Active Drive dead-zone queueing, and reconciled documentation.

**Architecture:** Split the 2,300-line `MatrixService` god class into six focused services over `package:matrix` (`Client` + `MatrixSdkDatabase` on `sqflite` native / `IndexedDB` web) and `flutter_vodozemac`: `MatrixClientFactory`, `MatrixSessionService`, `MatrixVerificationService`, `CarpoolMatrixService`, `PiiConsentService`, and `ActiveRouteRoomService` + `ActiveDriveOutbox`. Thin Dart abstract gateways wrap SDK `Client`/`Room` calls so unit and widget tests run fast without network access or the removed `_isOffline` demo mode.

**Tech Stack:** Flutter `3.44.0`, Dart `>=3.12.0 <4.0.0`, `matrix ^21.0.0`, `flutter_vodozemac ^0.10.0`, `provider ^6.1.6`, `sqflite ^2.4.7`, `sqflite_common_ffi ^2.4.8`, `sqflite_common_ffi_web ^1.1.1`, `path_provider`, `file_picker`, `shared_preferences`, `http`.

**Spec:** [2027-01-01-matrix-sdk-migration-design.md](file:///home/amtolma/sandbox/carpool-coordinator/docs/superpowers/specs/2027-01-01-matrix-sdk-migration-design.md)

## Global Constraints

- Dart SDK `>=3.12.0 <4.0.0`, Flutter `3.44.0` (matching `.gitlab-ci.yml`).
- Dependencies: `matrix: ^21.0.0`, `flutter_vodozemac: ^0.10.0`; remove `cryptography`, `canonical_json`, and `base58check`.
- Phase 1 platforms: **Android** (`android/`) and **Web** (`web/` with `web/pkg/` Vodozemac WASM assets).
- Apple-readiness: **zero `dart:io` imports** in shared services or screens; use conditional imports (`native` vs `web`) for `MatrixSdkDatabase` initialization and SSO redirect handling.
- **Clean break**: no dual-read compatibility or migration code for legacy account-data `org.carpool.family.profile` or old Org-Space event layouts; remove `_isOffline`, `toggleOfflineMode`, and `OFFLINE_DEVICE_*`.
- **Never store PII in Matrix state events**: `org.carpool.family.profile`, `org.carpool.pii_grant`, and `org.carpool.location` MUST be **encrypted non-state timeline events**.
- **Verified devices only**: PII Grant rooms and Active Route GPS rooms MUST enable verified-device-only Megolm key sharing.
- **No PII/GPS leakage via Space hierarchy**: PII Grant rooms and Active Route GPS rooms MUST NEVER be linked as `m.space.child` of the Organization Space or Circle room; outgoing PII Grant rooms live only in the parent-only `org.carpool.family_grants_space` (kids excluded).
- **No local fake trust**: device verification status MUST come from the SDK's cross-signing/crypto state (`Verified` / `Unverified` / `Blocked`), never from `SharedPreferences`.
- **Environment note**: `flutter`/`dart` are not installed in this agent sandbox; run all `flutter pub get`, `flutter test`, `flutter build apk`, and `flutter build web` steps in a Flutter-enabled environment or CI. Also verify exact `matrix ^21.0.0` / `flutter_vodozemac ^0.10.0` method names upon `flutter pub get` before finalizing call sites.

## Review Focus

1. **Unverified driver device on PII Grant or Active Route GPS room** — driver joins from an unverified device; app must withhold the Megolm key and show `"Waiting for driver to verify device"` rather than encrypting to an unverified device. *(Pinned in Task 6 & Task 7 tests.)*
2. **Partial revocation surviving fresh Web login / Key Backup restore** — parent revokes `medical_notes` while keeping `address_coords`, and prior grant event is redacted; driver restores from Key Backup and must NOT see `medical_notes` resurrected in `consented_pii_cache`. *(Pinned in Task 6 test.)*
3. **Child account isolation in Family Space** — kid with their own Matrix login joins Family Space (PL 0); kid must NOT be invited to or receive `org.carpool.family_grants_space` or any outgoing PII Grant rooms. *(Pinned in Task 5 & Task 6 tests.)*
4. **CORS-blocked `.ics` URL on Web** — Web user clicks on-demand URL sync against a feed without CORS headers; app must catch cleanly and surface the `.ics` file-upload fallback rather than crashing or hanging. *(Pinned in Task 5 & Task 8 tests.)*
5. **Active Drive dead-zone flush after logout or room departure** — driver queues `org.carpool.location` while offline, then logs out (`purgeAllData()`) or leaves the route; outbox must drop/never send queued location events to a departed/purged route room. *(Pinned in Task 7 test.)*

---

### File Structure

| Action | File | Responsibility |
| :--- | :--- | :--- |
| Modify | `pubspec.yaml`, `.github/workflows/deploy_web.yml`, `.github/workflows/ci.yml` | Add `matrix`, `flutter_vodozemac`, `path_provider`, `file_picker`; remove old crypto pkgs; fetch `vodozemac-web.zip` in Web CI. |
| Delete | `lib/services/matrix_ssss.dart`, `lib/services/matrix_device_keys.dart`, `lib/services/matrix_rust_sdk_*.dart`, `test/matrix_ssss_test.dart`, `test/matrix_device_keys_test.dart`, `test/matrix_rust_sdk_test.dart`, `test/support/in_memory_device_key_store.dart` | Remove superseded hand-rolled crypto and stub FFI files. |
| Create | `lib/services/matrix_client_factory.dart`, `lib/services/matrix_client_factory_native.dart`, `lib/services/matrix_client_factory_web.dart` | Platform-conditional `vod.init()` + `MatrixSdkDatabase` + `matrix.Client` creation (zero `dart:io` in shared code). |
| Modify | `lib/models/models.dart`, `lib/services/database_service.dart` | `Family`/`FamilyMember` keyed by `familyRoomId`; drop `locationPrivacyEnforced`; add `PiiField`, `PiiGrantPayload`, `ConsentedPiiRecord`, `consented_pii_cache`, `circle_room_id` columns, and `room_id` on `cached_pending_events`. |
| Create | `lib/services/matrix_gateway.dart`, `test/support/fake_matrix_gateway.dart` | Minimal abstract interface over SDK `Client`/rooms/events for clean unit & widget testing without `_isOffline`. |
| Create | `lib/services/matrix_session_service.dart` | Discovery, login flows, password/SSO login, session restore, `org.carpool.user_settings` account data, server logout + purge. |
| Create | `lib/services/matrix_verification_service.dart` | Recovery Key/Passphrase SSSS unlock, server-side Key Backup (`m.megolm_backup.v1`), SAS emoji verification, server-backed device trust/block/rename/delete. |
| Create | `lib/services/carpool_matrix_service.dart` | Family Space/Room, Org Space (`knock`/`invite`), Circle rooms (`restricted`), driver pool, schedules/`ical_lock`/`.ics` import, Circle events, encrypted chat, live sync listeners. |
| Create | `lib/services/pii_consent_service.dart` | Parent-only Grants Subspace, per-child E2EE PII Grant rooms (invite-first, encrypted timeline events, partial/full revocation + redaction + kick/leave, fresh room on re-grant, `consented_pii_cache` sync & purge). |
| Create | `lib/services/active_route_room_service.dart`, `lib/services/active_drive_outbox.dart` | Scoped E2EE Active Route GPS rooms (verified-only) + dead-zone outbox queue with idempotent `txnId` flush. |
| Modify | `lib/services/background_streaming_service.dart`, `lib/main.dart`, `lib/screens/{login,settings,circles,schedule,active_route}_screen.dart` | Wire new services and UI flows; remove `MatrixService` references. |
| Delete | `lib/services/matrix_service.dart` | Retired after callers migrate. |
| Modify | `test/database_service_test.dart`, `test/login_screen_test.dart`, `test/settings_device_verification_test.dart`, `test/schedule_screen_test.dart`, `test/active_route_screen_test.dart`, `test/user_stories_test.dart`, `test/background_streaming_test.dart` | Replace `_isOffline` & `MockClient` tests with `FakeMatrixGateway` tests. |
| Modify | `docs/MATRIX_CONNECTION.md`, `docs/architecture.md`, `docs/database.md`, `docs/ROADMAP.md`, `docs/USER_STORIES.md`, `docs/CONFIGURATION.md` | Reconcile all docs with the SDK architecture. |

---

### Task 1: Dependencies, Legacy Cleanup, Platform Client Factory & Web WASM CI

**Files:**
- Modify: `pubspec.yaml`
- Modify: `.github/workflows/deploy_web.yml`
- Delete: `lib/services/matrix_ssss.dart`, `lib/services/matrix_device_keys.dart`, `lib/services/matrix_rust_sdk_binding.dart`, `lib/services/matrix_rust_sdk_ffi_native.dart`, `lib/services/matrix_rust_sdk_ffi_stub.dart`, `test/matrix_ssss_test.dart`, `test/matrix_device_keys_test.dart`, `test/matrix_rust_sdk_test.dart`, `test/support/in_memory_device_key_store.dart`
- Create: `lib/services/matrix_client_factory.dart`
- Create: `lib/services/matrix_client_factory_native.dart`
- Create: `lib/services/matrix_client_factory_web.dart`
- Create: `lib/services/sso_redirect_helper.dart` (abstract URI builder for Android App Links / Web query param / future Apple Universal Links)

**Interfaces:**
- Produces:
  - `Future<Client> createMatrixClient({required String clientName})` in `lib/services/matrix_client_factory.dart`
  - `abstract class SsoRedirectHelper { String buildRedirectUrl(); String? extractLoginToken(Uri callbackUri); }`

- [ ] **Step 1: Update `pubspec.yaml` dependencies**
  Add `matrix: ^21.0.0`, `flutter_vodozemac: ^0.10.0`, `path_provider: ^2.1.5`, and `file_picker: ^10.0.0`. Remove `cryptography`, `canonical_json`, and `base58check`.

- [ ] **Step 2: Delete superseded crypto/stub files**
  Remove the 5 `lib/services/` files and 4 `test/` files listed above.

- [ ] **Step 3: Implement conditional `MatrixClientFactory` and `SsoRedirectHelper`**
  - `matrix_client_factory_native.dart`: opens `sqflite.openDatabase(p.join((await getApplicationSupportDirectory()).path, 'matrix_sdk.db'))` and calls `MatrixSdkDatabase.init('carpool_matrix', database: db)`.
  - `matrix_client_factory_web.dart`: calls `MatrixSdkDatabase.init('carpool_matrix')` (uses `IndexedDB` automatically; no `dart:io`).
  - `matrix_client_factory.dart`: selects platform helper via `if (dart.library.io)` / `if (dart.library.js_interop)` (keeping shared code free of `dart:io`), calls `await vod.init()`, and returns a configured `matrix.Client` with `enableEncryption: true` and `shareKeysWith: ShareKeysWith.crossSignedIfEnabled` (confirm exact enum/flag name in `matrix ^21.0.0` upon `pub get`).

- [ ] **Step 4: Add Vodozemac WASM setup step to `.github/workflows/deploy_web.yml`**
  Right after `Setup Web SQLite (WASM & Worker)`, download `vodozemac-web.zip` matching the locked `vodozemac` version from `pubspec.lock` and unzip into `web/pkg/` before `flutter build web --release`.

- [ ] **Step 5: Verify dependencies and Web WASM assets**
  Run: `flutter pub get && flutter analyze lib/services/matrix_client_factory.dart lib/services/sso_redirect_helper.dart`
  Expected: exits 0 with no analyzer errors.

- [ ] **Step 6: Commit**
  ```bash
  git add pubspec.yaml pubspec.lock .github/workflows/deploy_web.yml lib/services/ test/
  git commit -m "chore: switch deps to matrix + flutter_vodozemac and add platform factory"
  ```

---

### Task 2: Domain Models & `DatabaseService` Schema Update (Clean Break)

**Files:**
- Modify: `lib/models/models.dart`
- Modify: `lib/services/database_service.dart`
- Modify: `test/database_service_test.dart`

**Interfaces:**
- Produces:
  - `enum PiiField { addressCoords, medicalNotes, emergencyContact }`
  - `class ConsentedPiiRecord` (`familyRoomId`, `circleRoomId`, `memberId`, `driverUserId`, `grantedFields`, `addressText`, `latitude`, `longitude`, `custodyScheduleJson`, `medicalNotes`, `emergencyContact`, `updatedAt`)
  - `Family.familyRoomId` (replaces `Family.matrixId`, DB column `family_room_id`)
  - `FamilyMember.familyRoomId` (replaces `FamilyMember.matrixId`, DB column `family_room_id`)
  - `Signup.circleRoomId`, `AttendanceRecord.circleRoomId`, `Announcement.circleRoomId`, `OrganizationParticipant.circleRoomId`
  - `DatabaseService` methods:
    - `Future<void> upsertConsentedPii(ConsentedPiiRecord record)`
    - `Future<List<ConsentedPiiRecord>> getConsentedPiiForCircle(String circleRoomId)`
    - `Future<ConsentedPiiRecord?> getConsentedPii({required String circleRoomId, required String memberId, required String driverUserId})`
    - `Future<void> deleteConsentedPiiForCircle(String circleRoomId)`
    - `Future<void> deleteConsentedPiiForGrant({required String familyRoomId, required String circleRoomId, required String driverUserId})`
    - `Future<void> replaceConsentedPiiForGrant({required String familyRoomId, required String circleRoomId, required String driverUserId, required List<ConsentedPiiRecord> records})`
    - `Future<void> insertPendingEvent(String id, String eventType, String roomId, String scheduleId, String payloadJson)`
    - `Future<void> purgeAllData()` (also deletes `consented_pii_cache`)

- [ ] **Step 1: Write failing tests in `test/database_service_test.dart`**
  Add tests asserting:
  - `Family` and `FamilyMember` round-trip with `familyRoomId` and cascade-delete on `cached_families`.
  - `Organization` no longer exposes `locationPrivacyEnforced`.
  - `ConsentedPiiRecord` persists in `consented_pii_cache` isolated from `cached_families`/`cached_family_members`, supports `replaceConsentedPiiForGrant` (dropping revoked fields/children), `deleteConsentedPiiForCircle`, and is cleared by `purgeAllData()`.
  - `cached_pending_events` stores and returns `room_id` alongside `schedule_id` for Active Drive routing.

- [ ] **Step 2: Run test to verify it fails**
  Run: `flutter test test/database_service_test.dart`
  Expected: FAIL (missing `familyRoomId`, `ConsentedPiiRecord`, `consented_pii_cache`, `room_id`).

- [ ] **Step 3: Implement model and schema updates**
  Update `lib/models/models.dart` and `lib/services/database_service.dart` (clean-break `version: 1` schema with `consented_pii_cache` PK `(family_room_id, circle_room_id, member_id, driver_user_id)` and `room_id` on `cached_pending_events`). Note: keep `cached_chat_messages` / `cached_signups` etc. as lightweight reactive UI caches populated by live SDK sync listeners.

- [ ] **Step 4: Run test to verify it passes**
  Run: `flutter test test/database_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/models/models.dart lib/services/database_service.dart test/database_service_test.dart
  git commit -m "feat(db): key families by roomId and add isolated consented_pii_cache"
  ```

---

### Task 3: `MatrixGateway` Test Seam & `MatrixSessionService`

**Files:**
- Create: `lib/services/matrix_gateway.dart`
- Create: `test/support/fake_matrix_gateway.dart`
- Create: `lib/services/matrix_session_service.dart`
- Create: `test/matrix_session_service_test.dart`

**Interfaces:**
- Produces:
  - `abstract class MatrixGateway` — thin seam exposing auth (`discoverHomeserver`, `getLoginFlows`, `loginPassword`, `loginToken`, `restoreSession`, `logout`), account data (`getAccountData`, `setAccountData`), room/Space operations, timeline send/redact, knock/invite/kick/leave, encryption/SSSS/key backup/SAS/device methods, and sync event streams.
  - `class SdkMatrixGateway implements MatrixGateway` — concrete adapter delegating to `package:matrix` `Client`.
  - `class FakeMatrixGateway implements MatrixGateway` — in-memory test double supporting multi-user/multi-device simulation, unverified devices, redactions, CORS failure hooks, and offline send failures.
  - `class MatrixSessionService extends ChangeNotifier`:
    - `bool get isLoggedIn`, `String get userId`, `String get homeserver`, `String get deviceId`, `String get themeMode`, `String get notificationSound`, `SyncStatus get syncStatus`
    - `String? parseHomeserverDomain(String input)`
    - `Future<String> discoverHomeserver(String domainOrUrl)`
    - `Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl})`
    - `String getSsoRedirectUrl({String? homeserverUrl, String? idpId})`
    - `Future<void> loadSession()`
    - `Future<void> login(String username, String password, {String? homeserverUrl, String? initialDeviceDisplayName})`
    - `Future<void> loginWithToken(String token, {String? homeserverUrl, String? initialDeviceDisplayName})`
    - `Future<void> saveUserPreferences({String? themeMode, String? notificationSound})`
    - `Future<void> logout()` (calls `gateway.logout()` → `POST /_matrix/client/v3/logout` + clears SDK store, then `dbService.purgeAllData()`, then clears local prefs/state)

- [ ] **Step 1: Write failing tests in `test/matrix_session_service_test.dart`**
  Cover:
  - `parseHomeserverDomain` preserves `host:port` for `@alice:example.org:8448`.
  - `login` stores session via SDK, restores `org.carpool.user_settings`, notifies listeners.
  - `logout` calls server/SDK logout AND calls `dbService.purgeAllData()` (verifying `consented_pii_cache` and `cached_pending_events` are wiped) and resets `isLoggedIn`, `themeMode`, `notificationSound`.
  - No `isOffline` / `toggleOfflineMode` / `OFFLINE_DEVICE_*` surface exists.

- [ ] **Step 2: Run test to verify it fails**
  Run: `flutter test test/matrix_session_service_test.dart`
  Expected: FAIL (classes not defined).

- [ ] **Step 3: Implement `MatrixGateway`, `FakeMatrixGateway`, and `MatrixSessionService`**
  Keep `SdkMatrixGateway` as the only file importing `package:matrix` directly where practical (so unit tests stay pure Dart & fast).

- [ ] **Step 4: Run test to verify it passes**
  Run: `flutter test test/matrix_session_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/services/matrix_gateway.dart lib/services/matrix_session_service.dart test/support/fake_matrix_gateway.dart test/matrix_session_service_test.dart
  git commit -m "feat(matrix): add MatrixGateway seam and MatrixSessionService"
  ```

---

### Task 4: `MatrixVerificationService` (Recovery Key, Key Backup, SAS Emoji & Device Trust)

**Files:**
- Create: `lib/services/matrix_verification_service.dart`
- Create: `test/matrix_verification_service_test.dart`

**Interfaces:**
- Consumes: `MatrixGateway`
- Produces:
  - `class MatrixVerificationService extends ChangeNotifier`:
    - `bool get isCurrentDeviceVerified`
    - `bool get isKeyBackupEnabled`
    - `List<MatrixDevice> get devices` (trust derived strictly from SDK `verified` / `blocked` flags)
    - `Stream<SasVerificationSession> get incomingVerifications`
    - `Future<void> refreshDevices()`
    - `Future<void> verifyWithRecoveryKeyOrPassphrase(String keyOrPassphrase)` (unlocks SSSS via SDK, handles accounts omitting optional `iv`/`mac`, unlocks/enables server-side Key Backup `m.megolm_backup.v1` and restores room keys, refreshes device trust)
    - `Future<SasVerificationSession> startEmojiVerification({String? targetDeviceId})`
    - `Future<void> confirmEmojiMatch(SasVerificationSession session)`
    - `Future<void> cancelVerification(SasVerificationSession session)`
    - `Future<void> blockDevice(String deviceId, bool blocked)` (sets SDK crypto `blocked` flag so Megolm keys stop being shared to that device)
    - `Future<void> renameDevice(String deviceId, String displayName)`
    - `Future<void> deleteDevice(String deviceId)` (triggers logout if `deviceId == currentDeviceId`)

- [ ] **Step 1: Write failing tests in `test/matrix_verification_service_test.dart`**
  Cover:
  - Recovery Key unlock succeeds even when SSSS key description omits optional `iv`/`mac`, enables/unlocks Key Backup, restores keys, and flips `isCurrentDeviceVerified` from server/SDK state.
  - Wrong Recovery Key/passphrase throws and leaves `isCurrentDeviceVerified == false`.
  - SAS emoji verification flows through incoming request → accept → confirm → device marked `Verified`.
  - `blockDevice(id, true)` updates SDK crypto `blocked` state (not `SharedPreferences`); unblocking restores SDK verification state.
  - Server-verified device (verified from another Element/Cinny session) appears `Verified` immediately on `refreshDevices()` with no local prefs entry.

- [ ] **Step 2: Run test to verify it fails**
  Run: `flutter test test/matrix_verification_service_test.dart`
  Expected: FAIL (class not defined).

- [ ] **Step 3: Implement `MatrixVerificationService`**
  Ensure zero `SharedPreferences` reads/writes for verification status, and ensure encryption/upload failures propagate with actionable error messages (never swallowed).

- [ ] **Step 4: Run test to verify it passes**
  Run: `flutter test test/matrix_verification_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/services/matrix_verification_service.dart test/matrix_verification_service_test.dart
  git commit -m "feat(crypto): add MatrixVerificationService with SSSS, key backup, and SAS"
  ```

---

### Task 5: `CarpoolMatrixService` (Spaces, Circles, Encrypted Profiles, iCal & Live Sync)

**Files:**
- Create: `lib/services/carpool_matrix_service.dart`
- Create: `test/carpool_matrix_service_test.dart`

**Interfaces:**
- Consumes: `MatrixGateway`, `DatabaseService`, `IcalParserService`, `http.Client`
- Produces:
  - `class CarpoolMatrixService extends ChangeNotifier`:
    - **Family Space & Room**:
      - `Future<Family> createOrGetFamilySpace(String familyName)` (creates `m.space` tagged `org.carpool.family_space` + E2EE `invite`-only `org.carpool.family_room` child; parents PL 100)
      - `Future<void> inviteFamilyMember({required String familySpaceId, required String familyRoomId, required String userId, required bool isParent})` (parents PL 100, kids PL 0; **kids are NOT invited to `family_grants_space`**)
      - `Future<void> saveFamilyProfile(Family family, List<FamilyMember> members)` (sends **encrypted timeline event** `org.carpool.family.profile` — NEVER a state event — and notifies optional callback hook for `PiiConsentService`)
      - `Future<void> sendFamilyLocation(String familyRoomId, double lat, double lng)` (encrypted `org.carpool.family_location`)
    - **Org Space & Circles**:
      - `Future<Organization> createOrganization(String name, String icalFeedUrl)` (`m.space`, `join_rules: knock`, `org.carpool.organization`, `org.carpool.schedules` PL ≥ 50, `org.carpool.ical_lock` PL 0)
      - `Future<List<KnockRequest>> listPendingKnocks(String orgSpaceId)`
      - `Future<void> approveKnock(String orgSpaceId, String userId)` / `Future<void> rejectKnock(String orgSpaceId, String userId)`
      - `Future<CarpoolCircle> createCircleForOrg(String orgId, String circleName, String pickupAddress)` (`m.space.child`, E2EE, `join_rules: restricted` allowing `orgId`, initializes `org.carpool.circle.drivers`)
      - `Future<void> registerPotentialDriver(String circleRoomId, String userId)` (no moderator bottleneck required)
      - `Future<void> inviteMember(String roomId, String matrixId)`
      - `Future<void> updateRoomPowerLevels(String roomId, String targetUserId, int powerLevel)`
      - `String generateCircleShareUri(String roomId, String title)` / `String generateEmailInviteLink(...)`
    - **iCal Sync**:
      - `Future<bool> shouldSyncIcalFeed(String orgSpaceId, String scheduleId, {int intervalMinutes = 120})`
      - `Future<void> recordIcalFeedSynced(String orgSpaceId, String scheduleId)`
      - `Future<int> importIcsContent({required String orgSpaceId, required String scheduleId, required String icsContent})` (parses & publishes `org.carpool.schedules` if PL ≥ 50; stores locally in `local_ical_events`)
      - `Future<int> syncIcalUrlOnDemand({required String orgSpaceId, required String scheduleId, required String feedUrl})` (catches CORS/network errors and throws typed `IcalCorsBlockedException` with clear guidance to upload `.ics` file on Web)
    - **Circle Events (all carry `circle_room_id` + `schedule_id`)**:
      - `publishOrgParticipants`, `sendSignup`, `claimPassengerRide`, `transferRouteSegment`, `sendScheduleAnnouncement`, `sendCheckin`, `sendAlert`, `sendChatMessage`
    - **Callbacks / Live Sync**:
      - `void startSyncIngestion()` — subscribes to gateway streams for incoming encrypted `org.carpool.family.profile`, `org.carpool.schedules`, `org.carpool.circle.drivers`, `org.carpool.org_participants`, `org.carpool.signup`, `org.carpool.claim_ride`, `org.carpool.transfer_route`, `org.carpool.announcement` / `urgent_alert`, `org.carpool.checkin`, `m.room.message`, and Circle membership leaves (firing `onMemberLeftCircle` hook for `PiiConsentService`).

- [ ] **Step 1: Write failing tests in `test/carpool_matrix_service_test.dart`**
  Cover:
  - `saveFamilyProfile` emits an **encrypted non-state timeline event** `org.carpool.family.profile` (assert `stateKey == null`).
  - `inviteFamilyMember(isParent: false)` invites child with PL 0 to Family Space & Family Room only — never to `family_grants_space` *(Review Focus #3)*.
  - `createOrganization` sets `join_rules: knock`, `org.carpool.schedules` power level `50`, and `org.carpool.ical_lock` power level `0`; `approveKnock` / `rejectKnock` work cleanly.
  - `createCircleForOrg` sets `join_rules: restricted` allowing `orgSpaceId` and enables `m.room.encryption`.
  - `importIcsContent` parses events and publishes `org.carpool.schedules` to the Org Space; `syncIcalUrlOnDemand` throws `IcalCorsBlockedException` on CORS/network failure *(Review Focus #4)*.
  - Live sync ingests incoming `m.room.message` and `org.carpool.*` events into `DatabaseService` (including `circle_room_id`).
  - `sendChatMessage` sends inside encrypted Circle/Family room (no plaintext REST bypass).

- [ ] **Step 2: Run test to verify it fails**
  Run: `flutter test test/carpool_matrix_service_test.dart`
  Expected: FAIL.

- [ ] **Step 3: Implement `CarpoolMatrixService`**
  Keep `IcalCorsBlockedException` typed so UI shows the `.ics` upload fallback cleanly. No `dart:io` imports.

- [ ] **Step 4: Run test to verify it passes**
  Run: `flutter test test/carpool_matrix_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/services/carpool_matrix_service.dart test/carpool_matrix_service_test.dart
  git commit -m "feat(carpool): add CarpoolMatrixService with Spaces, knock, and live sync"
  ```

---

### Task 6: `PiiConsentService` (Parent-Only Grants Subspace & Per-Child Grant Rooms)

**Files:**
- Create: `lib/services/pii_consent_service.dart`
- Create: `test/pii_consent_service_test.dart`

**Interfaces:**
- Consumes: `MatrixGateway`, `DatabaseService`
- Produces:
  - `enum GrantDeliveryState { awaitingDriverJoin, awaitingDriverVerification, active, revoked }`
  - `class PiiGrantStatus` (`grantRoomId`, `familyRoomId`, `circleRoomId`, `driverUserId`, `childrenFields: Map<String, Set<PiiField>>`, `state: GrantDeliveryState`, `updatedAt`)
  - `class PiiConsentService extends ChangeNotifier`:
    - `Future<String> ensureFamilyGrantsSubspace(String familyRoomId)` (creates `invite`-only `m.space` tagged `org.carpool.family_grants_space`, parents PL 100 ONLY — kids excluded)
    - `Future<PiiGrantStatus> grantOrUpdateChildConsent({required String familyRoomId, required String circleRoomId, required String memberId, required String driverUserId, required Set<PiiField> fields})`
    - `Future<bool> hasRequiredConsent({required String circleRoomId, required String memberId, required String driverUserId})` (returns `true` iff active grant includes `PiiField.addressCoords`)
    - `Future<void> syncProfileEditsToActiveGrants({required String familyRoomId, required Family family, required List<FamilyMember> members})`
    - `Future<void> revokeConsent({required String familyRoomId, required String circleRoomId, required String driverUserId, String? memberId, Set<PiiField>? fieldsToRemove})` (partial: new reduced event + redact prior; full: redact all + `org.carpool.pii_revoke` + kick driver + leave room; future re-grant always creates a **fresh** room)
    - `Future<void> handleDriverLeftCircle(String circleRoomId, String driverUserId)`
    - `Future<void> handleFamilyLeftCircle(String familyRoomId, String circleRoomId)`
    - `void startGrantSyncIngestion()` (resolves latest non-redacted encrypted `org.carpool.pii_grant` timeline event into `consented_pii_cache`; purges on `org.carpool.pii_revoke` or redaction)

- [ ] **Step 1: Write failing tests in `test/pii_consent_service_test.dart`**
  Cover:
  - Grant room is linked under `org.carpool.family_grants_space` (never under Org Space, Circle room, or shared Family Space — kids excluded) *(Review Focus #3)*.
  - Per-child granularity: granting `medical_notes` for child A does NOT include child B or child A's `emergency_contact`.
  - **Invite-first & verified-only**: before driver joins → `awaitingDriverJoin` (no `org.carpool.pii_grant` sent yet). Driver joins with unverified device → `awaitingDriverVerification` (Megolm key withheld, payload NOT sent) *(Review Focus #1)*. Driver verifies device → encrypted timeline event `org.carpool.pii_grant` sent (`stateKey == null`) → `active`.
  - **Partial revocation + Key Backup restore**: revoking `medical_notes` publishes reduced `org.carpool.pii_grant` and **redacts** prior event(s); re-running timeline ingestion (simulating fresh Web login / Key Backup restore) populates only `address_coords` and NEVER resurrects `medical_notes` *(Review Focus #2)*.
  - Full revocation redacts all grant events, sends `org.carpool.pii_revoke`, kicks driver, leaves room; subsequent re-grant creates a **new** `grantRoomId`.
  - `handleDriverLeftCircle` purges `consented_pii_cache` on driver side and revokes/kicks/leaves on family side.

- [ ] **Step 2: Run test to verify it fails**
  Run: `flutter test test/pii_consent_service_test.dart`
  Expected: FAIL.

- [ ] **Step 3: Implement `PiiConsentService`**
  Ensure `org.carpool.pii_grant` and `org.carpool.pii_revoke` are strictly encrypted non-state timeline events (`stateKey == null`), and `consented_pii_cache` is the only local store holding received driver-side PII.

- [ ] **Step 4: Run test to verify it passes**
  Run: `flutter test test/pii_consent_service_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/services/pii_consent_service.dart test/pii_consent_service_test.dart
  git commit -m "feat(privacy): add PiiConsentService with per-child E2EE grant rooms"
  ```

---

### Task 7: `ActiveRouteRoomService` & `ActiveDriveOutbox` (Scoped GPS + US-207 Dead-Zone Queue)

**Files:**
- Create: `lib/services/active_drive_outbox.dart`
- Create: `lib/services/active_route_room_service.dart`
- Modify: `lib/services/background_streaming_service.dart`
- Create: `test/active_drive_outbox_test.dart`
- Create: `test/active_route_room_service_test.dart`
- Modify: `test/background_streaming_test.dart`

**Interfaces:**
- Consumes: `MatrixGateway`, `DatabaseService`
- Produces:
  - `class ActiveDriveOutbox`:
    - `Future<void> enqueue({required String eventType, required String roomId, required String scheduleId, required Map<String, dynamic> payload})`
    - `Future<void> flush()` (FIFO, reuses queued `id` as idempotent `txnId`, skips/deletes entries for rooms the user is no longer joined to or active on, guards concurrent flushes)
    - `Future<void> clearForRoom(String roomId)`
  - `class ActiveRouteRoomService extends ChangeNotifier`:
    - `Future<String> startRouteRoom({required String circleRoomId, required String scheduleId, required int eventTimestamp, required List<String> ridingParentUserIds})` (`invite`-only, E2EE, **verified-devices-only**, never linked to Org/Circle Space)
    - `Future<void> sendRouteLocation({required String routeRoomId, required String scheduleId, required double lat, required double lng, required List<Map<String, dynamic>> etaUpdates})` (sends encrypted `org.carpool.location` solely to `routeRoomId`; queues in `ActiveDriveOutbox` on send failure)
    - `Future<void> removeRiderFromRoute(String routeRoomId, String parentUserId)`
    - `Future<void> completeRoute(String routeRoomId)` (clears pending outbox entries for `routeRoomId`, leaves room)

- [ ] **Step 1: Write failing tests**
  - `test/active_route_room_service_test.dart`: verifies route room invites only riding parents, enables verified-only encryption *(Review Focus #1)*, never sends `org.carpool.location` to the Circle room, removes a departing rider's parent, and queues failed sends into `ActiveDriveOutbox`.
  - `test/active_drive_outbox_test.dart`: verifies FIFO idempotent `txnId` flush on reconnect, concurrent flush deduplication, and **drops/never sends queued location events after `completeRoute()` or `purgeAllData()`** *(Review Focus #5)*.
  - Update `test/background_streaming_test.dart` to use `ActiveRouteRoomService` (removing mocked Push Gateway pusher assertion).

- [ ] **Step 2: Run tests to verify they fail**
  Run: `flutter test test/active_drive_outbox_test.dart test/active_route_room_service_test.dart test/background_streaming_test.dart`
  Expected: FAIL.

- [ ] **Step 3: Implement `ActiveDriveOutbox`, `ActiveRouteRoomService`, and update `BackgroundStreamingService`**
  Keep `BackgroundStreamingService` cleanly scoped to Active Drive streaming via `ActiveRouteRoomService` (OS Push Gateway pusher deferred out of Phase 1).

- [ ] **Step 4: Run tests to verify they pass**
  Run: `flutter test test/active_drive_outbox_test.dart test/active_route_room_service_test.dart test/background_streaming_test.dart`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add lib/services/active_drive_outbox.dart lib/services/active_route_room_service.dart lib/services/background_streaming_service.dart test/active_drive_outbox_test.dart test/active_route_room_service_test.dart test/background_streaming_test.dart
  git commit -m "feat(route): add scoped Active Route GPS rooms and dead-zone outbox"
  ```

---

### Task 8: Retire `MatrixService`, Wire Providers & Update UI Screens + Tests

**Files:**
- Modify: `lib/main.dart`
- Modify: `lib/screens/login_screen.dart`
- Modify: `lib/screens/settings_screen.dart`
- Modify: `lib/screens/circles_screen.dart`
- Modify: `lib/screens/schedule_screen.dart`
- Modify: `lib/screens/active_route_screen.dart`
- Delete: `lib/services/matrix_service.dart`
- Modify: `test/login_screen_test.dart`, `test/settings_device_verification_test.dart`, `test/schedule_screen_test.dart`, `test/active_route_screen_test.dart`, `test/user_stories_test.dart`

**Interfaces:**
- Consumes: all services produced in Tasks 1–7.
- Produces: complete working UI wired to the new service layer with zero references to `MatrixService`, `isOffline`, `toggleOfflineMode`, or `OFFLINE_DEVICE_*`.

- [ ] **Step 1: Wire `main.dart` providers**
  Initialize `DatabaseService`, `createMatrixClient`, `SdkMatrixGateway`, `MatrixSessionService`, `MatrixVerificationService`, `CarpoolMatrixService`, `PiiConsentService`, `ActiveDriveOutbox`, `ActiveRouteRoomService`, and `BackgroundStreamingService`; call `await sessionService.loadSession()` before `runApp`.

- [ ] **Step 2: Update `login_screen.dart`**
  Use `MatrixSessionService`; remove all `isOffline` branches; retain auto-discovery, dynamic login flows, password login, and SSO token login (via `SsoRedirectHelper`).

- [ ] **Step 3: Update `settings_screen.dart`**
  - Recovery Key / Passphrase + Key Backup unlock dialog wired to `MatrixVerificationService.verifyWithRecoveryKeyOrPassphrase`.
  - Interactive **SAS emoji verification** dialog/sheet (both incoming and outgoing).
  - Server-backed device list with `Verified` / `Unverified` / `Blocked` shields wired to SDK `blockDevice`, `renameDevice`, and `deleteDevice`.
  - Family Space / Family Room creation & parent/kid invite controls (PL 100 parents, PL 0 kids).
  - Logout confirmation calls `sessionService.logout()` (which performs server logout, SDK store purge, and `dbService.purgeAllData()`).

- [ ] **Step 4: Update `circles_screen.dart`**
  - Org Space **knock request approval queue** (approve/reject) + invite dialog.
  - Remove the redundant `location_privacy_enforced` toggle.
  - Add **Per-Child PII Consent** sheet (lists drivers from Circle's `org.carpool.circle.drivers`, per-child toggles for `address_coords`/`medical_notes`/`emergency_contact`, status badges `awaitingDriverJoin` / `awaitingDriverVerification` / `active`, revoke action, and brief E2EE caveat disclosure).
  - Add **Web `.ics` file upload** (`file_picker`) + on-demand URL sync button showing CORS fallback prompt on `IcalCorsBlockedException`.
  - Filter out `org.carpool.pii_grant` and `org.carpool.route_gps_room` from chat room lists.

- [ ] **Step 5: Update `schedule_screen.dart` & `active_route_screen.dart`**
  - `schedule_screen.dart`: use `familyRoomId` and `circleRoomId`; enforce consent gate (`PiiConsentService.hasRequiredConsent`) before confirming a rider onto a driver's route or allowing a driver to claim a rider, showing `"Parental consent required before joining this driver's route"` with direct shortcut to consent sheet.
  - `active_route_screen.dart`: use `ActiveRouteRoomService` for live GPS room + `ActiveDriveOutbox` for dead-zone queueing; read rider PII from own Family Room or `consented_pii_cache` (showing `"Address pending parental consent"` if absent).

- [ ] **Step 6: Delete `lib/services/matrix_service.dart` and update widget/integration tests**
  Replace all `toggleOfflineMode(true)` calls across the 5 test files with `FakeMatrixGateway`. Add widget test coverage for:
  - Knock approval queue in `CirclesScreen`.
  - CORS fallback prompt offering `.ics` upload *(Review Focus #4)*.
  - Consent gate blocking rider join until `addressCoords` is granted.
  - SAS emoji dialog + Recovery Key + Key Backup status in `SettingsScreen`.

- [ ] **Step 7: Verify full test suite & analyzer**
  Run: `grep -rn "MatrixService\|isOffline\|toggleOfflineMode\|OFFLINE_DEVICE" lib/ test/ && flutter analyze && flutter test`
  Expected: grep returns zero matches; `flutter analyze` and `flutter test` exit 0.

- [ ] **Step 8: Commit**
  ```bash
  git add lib/ test/
  git commit -m "feat(ui): migrate screens and tests to Matrix SDK services and remove legacy MatrixService"
  ```

---

### Task 9: Documentation Reconciliation

**Files:**
- Modify: `docs/MATRIX_CONNECTION.md`
- Modify: `docs/architecture.md`
- Modify: `docs/database.md`
- Modify: `docs/ROADMAP.md`
- Modify: `docs/USER_STORIES.md`
- Modify: `docs/CONFIGURATION.md`

- [ ] **Step 1: Update `docs/MATRIX_CONNECTION.md`**
  Replace hand-rolled HTTP/backoff/SSSS specs with how the app configures `matrix ^21.0.0` + `flutter_vodozemac ^0.10.0`, `MatrixSdkDatabase`, Web WASM assets (`web/pkg/`), server-side Key Backup, verified-device-only policy, and `ActiveDriveOutbox`.

- [ ] **Step 2: Update `docs/architecture.md` & `docs/database.md`**
  Document Family Space/Room, Parent-Only Grants Subspace, Org Space (`knock` + `invite`), `restricted` Circle rooms, encrypted timeline PII events (`org.carpool.family.profile`, `org.carpool.pii_grant`), Active Route GPS rooms, `family_room_id`, `circle_room_id`, `consented_pii_cache`, and remove inaccurate SQLCipher / full-offline-mirror claims.

- [ ] **Step 3: Update `docs/ROADMAP.md`, `docs/USER_STORIES.md`, & `docs/CONFIGURATION.md`**
  Reconcile `[x]`/`[ ]` statuses honestly (marking OS push gateway, real device GPS plugin, and Apple platform scaffolding as deferred/pending; marking `US-405`, `US-109`, `US-307`, `US-310`, `US-207`, and `US-406` accurately); fix `CONFIGURATION.md` to match Light/Dark-only themes and `org.carpool.user_settings` account data sync.

- [ ] **Step 4: Commit**
  ```bash
  git add docs/
  git commit -m "docs: reconcile specs with Matrix SDK, Spaces, and consent-gated PII"
  ```

---

## Self-Review Checklist (Completed)

- **Spec coverage:** Every section of `2027-01-01-matrix-sdk-migration-design.md` maps to a task: SDK & Web WASM + Apple-readiness (Task 1), `family_room_id` + `consented_pii_cache` + `room_id` outbox (Task 2), auth/session/logout (Task 3), SSSS/Key Backup/SAS/blocking (Task 4), Spaces/Family/Org `knock`/Circle/iCal Web upload + live sync (Task 5), parent-only Grants Subspace + per-child E2EE grant rooms + revocation/redaction/leave (Task 6), scoped Active Route GPS rooms + dead-zone outbox (Task 7), UI + test migration + `MatrixService` removal (Task 8), docs cleanup (Task 9).
- **Review Focus:** All 5 failure modes are listed once and explicitly assigned to owning tasks (Tasks 5, 6, 7, 8).
- **No placeholders or duplicated code bodies:** Exact signatures and invariants are specified; implementation details left to the builder match §6 of the spec.
- **Note on verification:** Because `flutter`/`dart` are unavailable in this agent environment, execution must run in a Flutter-enabled environment or CI to validate exact `matrix ^21.0.0` API names, tests, APK build, and Web WASM build.

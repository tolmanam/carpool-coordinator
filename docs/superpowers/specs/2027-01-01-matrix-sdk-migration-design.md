# Matrix SDK Migration, Spaces Topology & Consent-Gated PII Design

**Date:** 2027-01-01
**Status:** Ready for user approval (post-builder-check)

---

## 1. Intent & Why

The current Matrix layer in Carpool Coordinator hand-rolls Matrix Client-Server REST calls, Secret Storage (SSSS), Ed25519/X25519 device keys, and a non-cryptographic `MatrixRustSdkBinding` stub. Device verification and Recovery Key unlocking are broken in real-world scenarios (missing optional `iv`/`mac` crashes `checkKey()`, device trust is tracked only in local `SharedPreferences` rather than cross-signing signatures, `uploadKeys()` silently swallows failures, encrypted rooms send plaintext `m.room.message`, and `sendEncryptedLocation()` sends plaintext coordinates under `encrypted_*` keys).

This project makes a **clean break** from the hand-rolled Matrix stack and legacy event layout, replacing it with the established Flutter/Dart Matrix SDK (**`matrix ^21.0.0` + `flutter_vodozemac ^0.10.0`**). It organizes all app rooms cleanly inside Matrix Spaces (`m.space`) so accounts shared with Element/Cinny stay tidy, enforces **real cryptographic privacy** for family PII and live driver GPS, drops the unused `_isOffline` demo/test mode in favor of focused **Active Drive dead-zone queueing**, and cleans up stale documentation.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Real Matrix SDK & E2EE**: Use `matrix ^21.0.0` + `flutter_vodozemac ^0.10.0` (Rust/Vodozemac Olm & Megolm) for sync, retries/backoff, `401`/`429` handling, key upload/replenishment, E2EE room messaging, SSSS, cross-signing, **server-side Key Backup (`m.megolm_backup.v1`)**, and server logout.
- **Device Verification & Key Recovery (US-405)**:
  - Support **Recovery Key / Recovery Passphrase** unlocking (handling accounts with or without optional `iv`/`mac`).
  - Enable/require **server-side Key Backup (`m.megolm_backup.v1`)** unlocked via Recovery Key so new logins and cleared Web `IndexedDB` stores recover encrypted Family Room profiles, PII Grant history, and chat.
  - Support **interactive emoji (SAS) verification** across devices (matching Element/Cinny UX).
  - Share encryption keys **only with verified devices** in PII Grant rooms and Active Route GPS rooms.
  - Derive device trust (`Verified`, `Unverified`, `Blocked`) directly from the SDK's cross-signing and crypto trust state (no `SharedPreferences` fake status).
  - Wire "Block Device" in Settings to the SDK's real `blocked` flag so blocked devices stop receiving Megolm keys.
- **Spaces & Room Topology**:
  - **Family Space** (`m.space`, `org.carpool.family_space`, `invite`-only) containing the private **Family Room** (both parents manage kids' profiles/schedules, family chat, direct kid location sharing for kids with their own logins).
  - **Parent-Only Grants Subspace** (`m.space`, `org.carpool.family_grants_space`, `invite`-only, parents only — kids excluded) holding outgoing **PII Grant rooms** so kids with their own logins cannot see grant metadata.
  - **Organization / Carpool Space** (`m.space`, `org.carpool.organization`, `join_rules: knock` so both direct invites and `matrix.to`/QR join requests work) grouping **Carpool Circle child rooms** (`m.space.child`, `join_rules: restricted` to members of the Organization Space).
  - **Hidden E2EE PII Grant rooms** (`invite`-only, **encrypted timeline events**, never state events!) enforcing **per-child, per-driver** express parental consent.
  - **Scoped Active Route GPS rooms** (`invite`-only, E2EE, verified devices only) restricting live driver GPS (`org.carpool.location`) strictly to families with participants on that active route.
- **Consent-Gated PII Lifecycle (US-109, US-307, US-310)**:
  - Any Circle member can volunteer to drive without waiting on a moderator.
  - **Riders can only join/be confirmed on a driver's carpool route after parental consent** to share the required PII with that driver is granted.
  - Per-child consent toggles (`address_coords`, `medical_notes`, `emergency_contact`) per `(circle, child, driver)`.
  - Redact server-side PII events, kick/leave the grant room, and purge local app copies when consent is revoked or a user leaves a Circle.
- **Phase 1 Platforms & Apple Readiness**:
  - Full Phase 1 support for **Android** and **Web** (including `flutter_vodozemac` WASM/JS assets in `web/pkg/` and `IndexedDB` storage via `MatrixSdkDatabase`).
  - Keep **Apple (iOS/macOS)** readiness clean: zero `dart:io` imports in shared code, conditional storage init, `flutter_vodozemac` (supports Apple SPM), and abstracted SSO redirect handling.
- **Focused Offline Support (US-207)**:
  - Drop `_isOffline` demo/test mode (`toggleOfflineMode`, `OFFLINE_DEVICE_*`, mock verification paths).
  - Keep **Active Drive dead-zone queueing** (`location`, `checkin`, `alert` queued locally and flushed with idempotent `txnId` on reconnect).
- **In-App Real-Time Matrix Updates & iCal Sync**:
  - Deliver all updates (iCal schedule changes, signups, route claims, alerts, consent changes, chat) in real time via the SDK's continuous `/sync` loop on both Web and Mobile.
  - Background iCal fetching runs on mobile only (using `org.carpool.ical_lock`). Web users can **manually upload an `.ics` file** (no CORS dependency) or trigger **on-demand URL sync** (with clear fallback guidance if CORS blocks the fetch).
- **Clean Break & Cleanup**:
  - No dual-read compatibility or migration code for legacy account-data `org.carpool.family.profile` or old Org-Space event layouts.
  - Remove `matrix_ssss.dart`, `matrix_device_keys.dart`, `matrix_rust_sdk_*.dart`, and related legacy tests.
  - Reconcile stale docs (`ROADMAP.md`, `CONFIGURATION.md`, `MATRIX_CONNECTION.md`, `architecture.md`, `database.md`, `USER_STORIES.md`).

### Non-Goals
- **Background OS push notifications (FCM/APNs)**: Requires a push gateway server (e.g., Sygnal or UnifiedPush), deferred out of Phase 1.
- **Full offline-first mirroring of all Matrix rooms/state in app SQLite**: Handled by the SDK's `MatrixSdkDatabase`.
- **Direct `matrix-rust-sdk` FFI/WASM custom bridge**: Unnecessary complexity compared to `matrix` + `flutter_vodozemac`.
- **True OS-level background GPS plugin / Apple platform scaffolding (`ios/`, `macos/`)**: Kept clean for later; Phase 1 targets Android and Web.
- **1-on-1 chat DMs in UI (US-402)**: Omitted from Carpool Coordinator UI as before.

### Anti-Goals
- **Never store PII in Matrix state events**: Standard Matrix (`m.megolm.v1.aes-sha2`) does **not** encrypt state events (`state_key` events are stored/federated in plaintext on homeservers). `org.carpool.family.profile` and `org.carpool.pii_grant` MUST be **encrypted timeline (non-state) events**.
- Never publish raw home addresses, coordinates, custody addresses, medical notes, or emergency contacts into a shared Organization Space or Circle room.
- Never broadcast live driver GPS to Circle members who do not have a participant on that specific route.
- Never trust client-local `SharedPreferences` strings as cryptographic verification status.
- Never silently swallow key upload, signature upload, or encryption failures.
- Never re-introduce fake/plaintext "encrypted" wrappers (like `encrypted_latitude` or Base64 stub encryption).
- Never couple shared services/screens to `dart:io`.

---

## 3. Constraints

- **SDK versions**: Dart `>=3.12.0 <4.0.0`, Flutter `3.44.0` (matching `.gitlab-ci.yml`), `matrix ^21.0.0`, `flutter_vodozemac ^0.10.0`.
- **Phase 1 targets**: Android (`android/`) and Web (`web/`).
- **CI**: `.gitlab-ci.yml` currently runs `flutter test` and `flutter build apk --release`; Web build + WASM asset checks should be verified alongside Android.
- **Local environment note**: `flutter`/`dart` are not installed in this agent sandbox; final `flutter pub get`, `flutter test`, `flutter build apk`, and `flutter build web` verification must run in a Flutter-enabled environment or CI.
- **No custom backend server**: All coordination, profiles, schedules, consents, and real-time updates flow solely through standard federated Matrix homeservers.

---

## 4. Approaches Considered

### Approach A (Selected): `matrix` + `flutter_vodozemac` with Matrix Spaces & Hidden E2EE Scoped Rooms
- Uses `package:matrix` `Client` + `flutter_vodozemac` with server-side Key Backup and verified-device-only key sharing for sensitive rooms.
- Uses **Family Space**, **Parent-Only Grants Subspace**, and **Org/Carpool Space** (`knock` + `invite`) for clean separation in Element/Cinny and `restricted` join rules on Circle child rooms.
- Shares **per-child** approved PII via hidden `invite`-only E2EE **PII Grant rooms** (encrypted timeline events; one per `(family, circle, driver)` grant) and shares live driver GPS via hidden `invite`-only E2EE **Active Route rooms** (driver + riding families only).
- *Trade-offs*: Creates extra hidden encrypted rooms and requires room filtering so they don't appear in chat UI.
- *Why picked*: Cryptographically enforces parental consent and route-scoped GPS across multi-device logins, Web `IndexedDB` clears, and offline periods while keeping Element/Cinny accounts organized.

### Approach B: `matrix` + `flutter_vodozemac` with Encrypted `to_device` Payloads
- Avoids extra rooms by sending PII and live GPS via encrypted `to_device` messages.
- *Trade-offs*: Ephemeral—if a driver adds a new device, clears browser storage, or misses delivery, parents must re-send manually. Rejected for fragile multi-device UX.

### Approach C: Single Encrypted Circle Room with UI-Only Gating
- Simplest, **but ruled out**: any Circle member using Element/Cinny or raw API could decrypt all families' PII and non-riding families could decrypt driver GPS.

---

## 5. Architecture & Detailed Design

### 5.1 Matrix Space & Room Topology

> **Important Matrix constraints:**
> 1. Spaces (`m.space`) do **not** cascade `m.room.power_levels` or encryption keys to child rooms. Each room sets its own `m.room.encryption` (`m.megolm.v1.aes-sha2`), `m.room.join_rules`, and `m.room.power_levels`.
> 2. Standard Matrix Megolm does **not** encrypt state events. All PII (`org.carpool.family.profile`, `org.carpool.pii_grant`) MUST be **encrypted non-state timeline events**.

```text
Family Space (m.space, org.carpool.family_space, invite-only; parents PL 100, kids PL 0)
└── Family Room (E2EE, invite-only, org.carpool.family_room)
    ├── Encrypted Timeline: org.carpool.family.profile (members, custody schedules, home addr/coords, medical notes)
    ├── Encrypted Timeline: m.room.message (family chat)
    └── Encrypted Timeline: org.carpool.family_location (direct location from kids' own logins)

Parent-Only Grants Subspace (m.space, org.carpool.family_grants_space, invite-only; parents ONLY — kids excluded)
└── Outgoing PII Grant Rooms (E2EE, verified-devices-only, invite-only, org.carpool.pii_grant)
    └── [1 per (familyRoomId, circleRoomId, driverUserId); parents PL 100 + that 1 driver PL 0]
        ├── Encrypted Timeline: org.carpool.pii_grant (per-child consented fields only)
        └── Encrypted Timeline: org.carpool.pii_revoke (revocation signal before kick/leave)

Organization / Carpool Space (m.space, org.carpool.organization, join_rules: knock — supports invite & knock)
├── State (non-PII): org.carpool.organization (name, primary & additional ical_feed_url, metadata)
├── State (non-PII): org.carpool.schedules (state_key = schedule_id; synced iCal occurrences & destination; PL ≥ 50)
├── State (non-PII): org.carpool.ical_lock (state_key = schedule_id; mobile background sync lock; PL 0)
└── Carpool Circle Room(s) (m.space.child, E2EE, join_rules: restricted -> Org Space)
    ├── State (non-PII): org.carpool.circle.drivers (potential driver pool metadata)
    ├── State (non-PII): org.carpool.org_participants (non-PII refs: member_id, display name, booster flag)
    ├── Events: org.carpool.signup, org.carpool.claim_ride, org.carpool.transfer_route, org.carpool.route
    ├── Events: org.carpool.checkin, org.carpool.alert, org.carpool.schedule_announcement, org.carpool.urgent_alert
    └── Events: m.room.message (circle group chat)

Active Route GPS Room (E2EE, verified-devices-only, invite-only, org.carpool.route_gps_room)
└── [1 per active (circleRoomId, scheduleId, eventTimestamp, driverUserId); driver + confirmed riders' parents ONLY]
    └── Encrypted Timeline: org.carpool.location (driver GPS + dynamic ETAs)
```

**Design calls made (for builder check items):**
- **Parent-only Grants Subspace** keeps outgoing PII Grant room IDs/metadata hidden from kids who have their own logins inside the Family Space.
- **No PII leakage via Org/Circle Space:** PII Grant rooms and Active Route GPS rooms are **never** linked as `m.space.child` of the Organization Space or Circle room.
- **`org.carpool.organization` uses `join_rules: knock`**: Supports both direct coordinator invites and `matrix.to`/QR join requests (with coordinator approval UI in `CirclesScreen`).
- **`org.carpool.schedules` writable by PL ≥ 50; `org.carpool.ical_lock` writable by PL 0** *(our call)*: prevents random members from overwriting shared Org schedules while letting any mobile member coordinate refresh locks; non-coordinator clients skip schedule-write if they lack PL ≥ 50.
- **Existing Circle events preserved** (`org.carpool.claim_ride`, `org.carpool.transfer_route`, `org.carpool.signup`, `org.carpool.route`, `org.carpool.checkin`, `org.carpool.alert`, `org.carpool.schedule_announcement`, `org.carpool.urgent_alert`) — all live inside the **Circle room** and carry both `circle_room_id` and `schedule_id` *(our call)*.
- **Drop fake `org.carpool.location_encrypted` and redundant `org.carpool.location_policy` toggle** *(our call)*: real Megolm E2EE + consent grant rooms + route-scoped GPS rooms are always enforced unconditionally.
- **Element / Cinny coexistence**: On a driver's Element/Cinny account, accepted grant/route rooms are labeled clearly (e.g., `Carpool Consent: <Family> (<Circle>)`, `Carpool Route: <Schedule> (<Date>)`) and hidden from Carpool Coordinator's chat UI. Optionally, the driver's client can group accepted grant rooms inside a driver-owned private Space *(builder's call)*.

### 5.2 Consent-Gated PII Sharing Lifecycle (Per-Child)

1. **Driver volunteering (no moderator bottleneck)**:
   - Any Circle member may volunteer to drive a schedule occurrence (`org.carpool.signup` with `role: 'driver'`).
   - Driver metadata appears in the Circle's potential driver pool (`org.carpool.circle.drivers`) so parents can grant consent proactively before claiming/joining routes.
2. **Per-child parental consent grant**:
   - A parent selects a Circle, picks a driver, and toggles fields **per child**:
     - `address_coords` (pickup street address, lat/lng, custody-day pickup address)
     - `medical_notes` (allergies / medical instructions)
     - `emergency_contact` (emergency contact name & phone)
   - Granting creates/reuses an active hidden E2EE PII Grant room for `(familyRoomId, circleRoomId, driverUserId)` with `m.room.encryption`, `join_rules: invite`, **verified-devices-only key sharing**, and power levels: family parents = `100`, driver = `0`.
   - **Invite-first delivery** *(our call)*: The app sends the encrypted `org.carpool.pii_grant` timeline event **only after the driver accepts the invite and joins** the grant room (and displays `"Waiting for driver to accept consent room / verify device"` until then).
   - Payload (`org.carpool.pii_grant`, encrypted timeline event) carries `circle_room_id`, `family_room_id`, `updated_at`, `granted_by`, and a `children` map keyed by `member_id` containing **only** the approved fields for each child (`granted_fields` + values).
   - Editing the Family Room profile automatically publishes an updated encrypted `org.carpool.pii_grant` event to every active grant room whose consented fields changed.
3. **Consent gate on joining a carpool route**:
   - A parent cannot confirm/join a child onto a driver's route (and a driver cannot claim a pending rider request) until an active PII Grant for `(circleRoomId, childMemberId, driverUserId)` exists with at least `address_coords` consented. Until then, the UI shows `"Parental consent required before joining this driver's route"` with a direct button to review/grant consent.
4. **Revocation & leaving a group**:
   - **Partial revocation** (removing a field or one child): publish a new encrypted `org.carpool.pii_grant` event with the reduced payload and **redact** all prior `org.carpool.pii_grant` events containing the removed field(s)/child.
   - **Full revocation**: **redact** all `org.carpool.pii_grant` events, send encrypted `org.carpool.pii_revoke`, **kick** the driver, and leave the room. On later re-grant, **always create a fresh PII Grant room** *(our call)* for clean key rotation.
   - **Driver leaves Circle / Family leaves Circle**: driver's client immediately purges local `consented_pii_cache` rows for that Circle and leaves accepted grant rooms; family parents' clients detect the membership change and automatically redact, revoke, kick, and leave outgoing grant rooms for that Circle/driver.
   - **Inherent E2EE caveat (disclosed in UI/privacy docs)**: Once a driver's verified device has decrypted PII while consent was active, Carpool Coordinator can redact server state, stop future updates, and purge its own local cache, but no E2EE system can erase past screenshots or copies saved by a modified client.

### 5.3 Active Route Scoped GPS Room

- When a driver initiates Active Drive mode for `(circleRoomId, scheduleId, eventTimestamp)`:
  - Creates (or opens) a hidden E2EE **Active Route GPS room** (`invite`-only, **verified-devices-only key sharing**).
  - Invites **only** the parents of confirmed riders on that route (plus kids with their own logins if included by parents).
  - Streams encrypted `org.carpool.location` events (GPS + dynamic ETAs) solely to that room—never to the Circle room.
  - On Active Drive dead-zone connectivity loss (**US-207**), `active_drive_outbox.dart` queues `org.carpool.location` (to the route room), `org.carpool.checkin`, and `org.carpool.alert` (to the Circle room) in `cached_pending_events` and flushes with idempotent `txnId` on reconnect.
  - When the route finishes (or a rider is removed), non-active participants are removed / driver stops streaming; room can be left once ride history/attendance is saved in the Circle room.

### 5.4 Storage Split & Platform Initialization (Android, Web, Apple-Ready)

| Store | Engine | Owns |
| :--- | :--- | :--- |
| **`MatrixSdkDatabase`** (`package:matrix`) | `sqflite` (`getApplicationSupportDirectory()`) on Android/iOS/desktop; `IndexedDB` on Web | Matrix session, Spaces, rooms, timelines, account data (`org.carpool.user_settings`), Olm/Megolm keys, cross-signing trust, Key Backup state, verification state, standard room outbox |
| **`DatabaseService`** (app SQLite) | `sqflite` (native) / `sqflite_common_ffi` (desktop/tests) / `sqflite_common_ffi_web` (web) | Derived app caches (`local_ical_events`, computed `cached_routes`, `local_settings`), **Active Drive dead-zone outbox** (`cached_pending_events`), and isolated **`consented_pii_cache`** table keyed by `(family_room_id, circle_room_id, member_id)` *(our call)* |

- **Model change** *(our call)*: `Family.matrixId` becomes **`familyRoomId`** (and `cached_family_members.family_room_id` FK) so multiple parents share and edit the same household cleanly.
- **No `dart:io` in shared code**: Database opening uses conditional imports (`native` vs `web`).
- **Web WASM setup**: Bundle `flutter_vodozemac` compiled WASM/JS assets in `web/pkg/` and call `await vod.init()` at startup before constructing `matrix.Client`.
- **Apple readiness**: `flutter_vodozemac` supports iOS/macOS via Swift Package Manager; no Android-specific APIs live inside Matrix services or screens; SSO redirect URI handling is injected via a small platform helper.
- **Logout (US-406)**: Calls SDK `client.logout()` (`POST /_matrix/client/v3/logout` + clears SDK store/crypto DB), calls `DatabaseService.purgeAllData()` (including `consented_pii_cache` and `cached_pending_events`), and clears local prefs/state.

### 5.5 Service Decomposition (Replacing 2,300-line `MatrixService`)

- **`matrix_client_factory.dart`** — Conditional platform init (`vod.init()`, `MatrixSdkDatabase`, `matrix.Client`, verified-devices-only encryption config).
- **`matrix_session_service.dart`** — `ChangeNotifier` for auth (discovery, flows, password, SSO token, logout), `org.carpool.user_settings` account data, and sync status.
- **`matrix_verification_service.dart`** — Wraps `client.encryption`:
  - Recovery Key / Passphrase unlocking + **server-side Key Backup (`m.megolm_backup.v1`)** bootstrap/unlock/restore.
  - Interactive emoji (SAS) verification (`onKeyVerificationRequest`, `startVerification()`).
  - Server-backed device list & trust state (`Verified`, `Unverified`, `Blocked` via SDK crypto state), rename, and sign-out (`deleteDevice`).
- **`carpool_matrix_service.dart`** — Family Space/Room, Org Space (`knock`/`invite` + knock approval queue), Circle rooms (`restricted`), driver pool, schedules, `ical_lock`, signups/claims/transfers, announcements/alerts, check-ins, group chat, and live sync event listeners updating UI/streams on both Web and Mobile.
- **`pii_consent_service.dart`** — Parent-only Grants Subspace, per-child hidden E2EE PII Grant rooms (invite-first delivery, latest encrypted timeline event resolution, profile-edit sync, partial/full revocation + redaction + kick/leave, re-grant creates new room, driver-side `consented_pii_cache` isolation & purge).
- **`active_route_room_service.dart`** — Creates/manages scoped E2EE Active Route GPS rooms and integrates with **`active_drive_outbox.dart`** (**US-207** dead-zone queueing with idempotent `txnId` flush).

### 5.6 iCal Sync (Mobile Background + Web Upload / On-Demand)

- **Mobile (Android now, iOS later)**: Uses `org.carpool.ical_lock` protocol so one mobile device refreshes a feed per interval; coordinators (PL ≥ 50) publish updates to `org.carpool.schedules` in the Org Space. *(Actual OS background scheduler hook like `workmanager` remains follow-up scope.)*
- **Web**:
  - **Manual `.ics` file upload** (file picker → `IcalParserService.parseIcalContent` → publish updated `org.carpool.schedules` state to Org Space). Works regardless of browser CORS headers.
  - **On-demand URL sync**: Attempts HTTP GET; on CORS/network failure, shows clear guidance offering `.ics` upload or mobile sync.
- **Live propagation**: Updates published to `org.carpool.schedules` sync to all Web and Mobile Org members via Matrix `/sync`.

### 5.7 Files to Remove
- `lib/services/matrix_ssss.dart`
- `lib/services/matrix_device_keys.dart`
- `lib/services/matrix_rust_sdk_binding.dart`
- `lib/services/matrix_rust_sdk_ffi_native.dart`
- `lib/services/matrix_rust_sdk_ffi_stub.dart`
- `test/matrix_ssss_test.dart`
- `test/matrix_device_keys_test.dart`
- `test/matrix_rust_sdk_test.dart`
- `test/support/in_memory_device_key_store.dart`
- `_isOffline`, `toggleOfflineMode`, and `OFFLINE_DEVICE_*` paths across `lib/` and `test/`.

### 5.8 Documentation Cleanup
- Update `docs/MATRIX_CONNECTION.md` to describe how the app configures/wraps `matrix` + `flutter_vodozemac` (including Key Backup and verified-device-only policy).
- Update `docs/architecture.md` & `docs/database.md` for Family Space/Room, Parent-Only Grants Subspace, Org Space (`knock`), encrypted timeline PII events, Active Route GPS rooms, `consented_pii_cache`, `family_room_id`, and `MatrixSdkDatabase` vs. `DatabaseService` split (removing inaccurate SQLCipher / full-offline-mirror claims).
- Update `docs/ROADMAP.md` & `docs/USER_STORIES.md` to reflect actual statuses, consent-gated PII, scoped route GPS, and deferred OS push gateway.
- Update `docs/CONFIGURATION.md` to match Light/Dark-only themes and `org.carpool.user_settings` sync.

---

## 6. What's Left to the Builder

- **Exact `matrix ^21.0.0` / `flutter_vodozemac ^0.10.0` API names** when running `flutter pub get` (e.g., exact constructor/method names for `MatrixSdkDatabase.init`, verified-only key sharing flags, `keyBackup` bootstrap/unlock, `KeyVerificationState`, `Room.redactEvent`, and knock approval via `invite`/`kick`).
- **Optional driver-owned `Carpool Grants` Space** to group accepted grant/route rooms on drivers' Element/Cinny sidebars.
- **Exact UI layout** for the per-child PII consent screen/sheet, Org Space knock-approval queue, `.ics` file-upload button on Web, and Active Route consent-pending banner (following existing Material 3 theme/components).
- **Test double interfaces** (thin abstract wrappers over SDK `Client`/`Room` so unit and widget tests run fast without network calls or the removed `_isOffline` flag).
- **Handling `org.carpool.pii_grant` / `org.carpool.family.profile` timeline pagination** when locating the latest non-redacted encrypted event on initial load after a fresh login / Key Backup restore.

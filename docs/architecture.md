# Technical Architecture & Design - Carpool Coordinator

This document defines the core architecture, Matrix Space & Room topology, cryptographic privacy model, storage split, and platform constraints of **Carpool Coordinator**.

---

## 1. Decentralization Philosophy: Why Matrix?

To achieve **zero cloud hosting or central database maintenance costs** and strong cryptographic privacy for families, **Carpool Coordinator** uses **Matrix** as its decentralized coordination and encrypted transport layer, powered by the Dart Matrix SDK (`matrix ^21.0.0`) and Vodozemac (`flutter_vodozemac ^0.10.0` / `vodozemac ^0.10.0`).

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    Flutter Client (Android & Web; Apple-Ready)              │
│                                                                             │
│  ┌───────────────────────────────────┐ ┌─────────────────────────────────┐  │
│  │        MatrixSessionService       │ │    MatrixVerificationService    │  │
│  │  (Auth, SSO, org.carpool.user_    │ │ (SSSS, Key Backup m.megolm_     │  │
│  │   settings, Logout Purge)         │ │  backup.v1, SAS Emoji, Devices) │  │
│  └─────────────────┬─────────────────┘ └────────────────┬────────────────┘  │
│                    │                                    │                   │
│  ┌─────────────────┴─────────────────┐ ┌────────────────┴────────────────┐  │
│  │       CarpoolMatrixService        │ │        PiiConsentService        │  │
│  │ (Family Space/Room, Org Space,    │ │ (Parent Grants Subspace, E2EE   │  │
│  │  Circles, iCal, Signups, Chat)    │ │  Per-Child Grant Rooms, Revoke) │  │
│  └─────────────────┬─────────────────┘ └────────────────┬────────────────┘  │
│                    │                                    │                   │
│  ┌─────────────────┴─────────────────┐ ┌────────────────┴────────────────┐  │
│  │    ActiveRouteRoomService +       │ │    IcalParserService &          │  │
│  │  ActiveDriveOutbox / Background   │ │    RouteOptimizerService        │  │
│  │  Streaming (Scoped GPS Rooms)     │ │    (In-App TSP & Dynamic ETAs)  │  │
│  └─────────────────┬─────────────────┘ └────────────────┬────────────────┘  │
│                    │                                    │                   │
│  ┌─────────────────┴────────────────────────────────────┴────────────────┐  │
│  │         MatrixGateway / SdkMatrixGateway        │   DatabaseService   │  │
│  │    (matrix ^21.0.0 + flutter_vodozemac / WASM)  │  (Derived SQLite &  │  │
│  │           -> MatrixSdkDatabase                  │   consented_pii /   │  │
│  │         (sqflite / IndexedDB)                   │   ActiveDriveOutbox)│  │
│  └─────────────────────────────────┬─────────────────────────────────────┘  │
└────────────────────────────────────┼────────────────────────────────────────┘
                                     │ Matrix Client-Server HTTP API v3
                                     ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                    Decentralized Federated Matrix Homeservers               │
│                         (matrix.org, self-hosted, etc.)                     │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Key Architectural Invariants
1. **Spaces do not cascade permissions or encryption**: Every Space (`m.space`) and child room explicitly sets its own `m.room.encryption` (`m.megolm.v1.aes-sha2`), `m.room.join_rules`, and `m.room.power_levels`.
2. **State events are never encrypted in Megolm**: Standard Matrix (`m.megolm.v1.aes-sha2`) stores/federates state events in plaintext on homeservers. Therefore, all household and per-child PII (`org.carpool.family.profile`, `org.carpool.family_location`, `org.carpool.pii_grant`, `org.carpool.pii_revoke`) and live driver GPS (`org.carpool.location`) are sent strictly as **encrypted non-state timeline events**.
3. **No legacy location toggles**: Legacy non-cryptographic flags (`org.carpool.location_encrypted` and `org.carpool.location_policy` / `location_privacy_enforced`) have been removed. Real Megolm E2EE, consent-gated PII grant rooms, and route-scoped GPS rooms are enforced unconditionally.

---

## 2. Matrix Space & Room Topology

All Carpool Coordinator rooms are organized cleanly inside Matrix Spaces so accounts shared with Element or Cinny stay tidy and private data never leaks into shared spaces:

```text
Family Space (m.space, org.carpool.family_space, invite-only; parents PL 100, kids PL 0)
└── Family Room (E2EE, invite-only, org.carpool.family_room)
    ├── Encrypted Timeline: org.carpool.family.profile (members, custody schedules, addr/coords, medical notes)
    ├── Encrypted Timeline: org.carpool.family_location (direct location from kids' own logins)
    └── Encrypted Timeline: m.room.message (family chat)

Parent-Only Grants Subspace (m.space, org.carpool.family_grants_space, invite-only; parents ONLY — kids excluded)
├── State (non-PII): org.carpool.family_grants_space.meta (family_room_id)
└── Outgoing PII Grant Rooms (E2EE, verified-devices-only, invite-only, org.carpool.pii_grant)
    └── [1 per (familyRoomId, circleRoomId, driverUserId); parents PL 100 + 1 driver PL 0]
        ├── State (non-PII): org.carpool.pii_grant.meta (family_room_id, circle_room_id, driver_user_id)
        ├── Encrypted Timeline: org.carpool.pii_grant (per-child consented fields only)
        └── Encrypted Timeline: org.carpool.pii_revoke (revocation signal before kick/leave)

Organization / Carpool Space (m.space, org.carpool.organization, join_rules: knock — supports invite & knock)
├── State (non-PII): org.carpool.organization (name, ical_feed_url, is_carpool_org)
├── State (non-PII): org.carpool.schedules (state_key = schedule_id; PL >= 50)
├── State (non-PII): org.carpool.ical_lock (state_key = schedule_id; PL 0)
└── Carpool Circle Room(s) (m.space.child, E2EE, org.carpool.circle, join_rules: restricted -> Org Space)
    ├── State (non-PII): org.carpool.circle.drivers (potential driver pool; PL 0)
    ├── State (non-PII): org.carpool.org_participants (non-PII participant refs; PL 0)
    ├── Events: org.carpool.signup, org.carpool.claim_ride, org.carpool.transfer_route, org.carpool.route
    ├── Events: org.carpool.checkin, org.carpool.alert, org.carpool.schedule_announcement, org.carpool.urgent_alert
    └── Events: m.room.message (circle group chat)

Active Route GPS Room (E2EE, verified-devices-only, invite-only, org.carpool.route_gps_room)
└── [1 per active (circleRoomId, scheduleId, eventTimestamp, driverUserId); driver + riding parents ONLY]
    ├── State (non-PII): org.carpool.route_gps_room.meta
    └── Encrypted Timeline: org.carpool.location (driver GPS + dynamic ETAs)
```

### Topology Rules & Isolation
- **Parent-Only Grants Subspace**: Children with their own Matrix logins are invited strictly to `org.carpool.family_space` and `org.carpool.family_room` at PL 0; `CarpoolMatrixService.inviteFamilyMember()` rejects inviting non-parents to `org.carpool.family_grants_space`, `org.carpool.pii_grant`, or `org.carpool.route_gps_room`.
- **No Space Leakage**: Outgoing `org.carpool.pii_grant` rooms and `org.carpool.route_gps_room` rooms are **never** linked as `m.space.child` of any Organization Space or Circle room.
- **Hidden Sensitive Rooms**: `CarpoolMatrixService.isSensitiveHiddenRoom()` filters `org.carpool.pii_grant` and `org.carpool.route_gps_room` out of Circle/chat room lists and refuses chat writes/ingestion in them.
- **Organization `knock` & `restricted` Circles**: Organization Spaces use `join_rules: knock` (supporting both direct invitations and `matrix.to` knock requests with moderator approval/rejection UI in `CirclesScreen`), while Circle child rooms use `join_rules: restricted` (`allow` pointing to the parent Organization Space).
- **Group Chat Only**: Encrypted `m.room.message` chat is supported for Organization Spaces, Circle rooms, and Family Rooms; 1-on-1 cross-family DMs are omitted from the Carpool Coordinator UI.

---

## 3. Consent-Gated PII Sharing Lifecycle (Per-Child)

Managed by `PiiConsentService` (`lib/services/pii_consent_service.dart`) and `PiiConsentSheet` (`lib/widgets/pii_consent_sheet.dart`):

1. **Driver Volunteering Without Moderator Bottleneck**:
   - Any Circle member may volunteer to drive (`org.carpool.signup` with `role: 'driver'`) and register in `org.carpool.circle.drivers` (writable at PL 0).
2. **Per-Child Consent Grants**:
   - Parents toggle disclosure **per child** and **per driver** inside a Circle for three field groups (`PiiField`):
     - `address_coords`: `address_text`, `latitude`, `longitude`, and `custody_schedule_json`
     - `medical_notes`: child medical/allergy instructions
     - `emergency_contact`: emergency contact name & phone
   - Granting creates/reuses an `invite`-only E2EE `org.carpool.pii_grant` room (`verifiedDevicesOnly: true`, `m.room.history_visibility: joined`, parents PL 100, driver PL 0).
3. **Invite-First + Verified-Devices-Only Delivery (`GrantDeliveryState`)**:
   - The app withholds sending `org.carpool.pii_grant` until the driver accepts the invite (`awaitingDriverJoin`) and has at least one verified unblocked device (`awaitingDriverVerification`). Once both hold, it sends the encrypted `org.carpool.pii_grant` timeline event (`active`).
   - Editing the Family Room profile automatically triggers `syncProfileEditsToActiveGrants()` to update all active grant rooms whose consented fields changed.
4. **Route Entry Consent Gate**:
   - Parents cannot confirm a child onto another driver's route — and drivers cannot claim a rider request from another family — until `PiiConsentService.hasRequiredConsent()` confirms an active grant containing `address_coords` (`PiiField.addressCoords`). Otherwise, `ScheduleScreen` displays `"Parental consent required before joining this driver's route"` with a direct button to open `PiiConsentSheet`.
5. **Driver-Side Cache Isolation (`consented_pii_cache`)**:
   - Incoming `org.carpool.pii_grant` events received by a driver are decrypted and stored solely in `consented_pii_cache` (keyed by `(family_room_id, circle_room_id, member_id, driver_user_id)`), strictly isolated from `cached_families` and `cached_family_members`.
6. **Revocation, Redaction & Membership Cleanup**:
   - **Partial revocation** (removing a field or child): publishes a reduced encrypted `org.carpool.pii_grant` event and redacts all prior `org.carpool.pii_grant` events in that room.
   - **Full revocation**: redacts all prior `org.carpool.pii_grant` events, sends encrypted `org.carpool.pii_revoke` (best-effort when verified), kicks the driver, and leaves the grant room. Subsequent re-grants always create a **fresh** grant room for clean key rotation.
   - **Circle departure**: when a driver or family leaves/is banned from a Circle room, `CarpoolMatrixService` triggers `PiiConsentService.handleDriverLeftCircle()` / `handleFamilyLeftCircle()` to purge `consented_pii_cache` for that Circle, leave accepted grant rooms, and revoke/kick/leave outgoing grant rooms.
   - **E2EE Caveat**: Once a driver's verified device has decrypted PII while consent was active, Carpool Coordinator can redact server events, stop future updates, and purge its own local cache, but no E2EE system can erase screenshots or copies saved by a modified client.

---

## 4. Scoped Active Route GPS Rooms & Dynamic ETAs

Managed by `ActiveRouteRoomService` (`lib/services/active_route_room_service.dart`), `ActiveDriveOutbox` (`lib/services/active_drive_outbox.dart`), `BackgroundStreamingService` (`lib/services/background_streaming_service.dart`), and `RouteOptimizerService` (`lib/services/route_optimizer_service.dart`):

1. **Client-Side TSP Route & Dynamic ETAs**:
   - `RouteOptimizerService` solves pickup order via a greedy nearest-neighbor Traveling Salesperson Problem (TSP) heuristic using Haversine distances, resolving per-weekday custody addresses (`custody_schedule_json`) in UTC from own-family data or `consented_pii_cache`.
2. **Scoped GPS Room (`org.carpool.route_gps_room`)**:
   - Starting Active Drive mode (`startRouteRoom`) creates an `invite`-only, E2EE, `verifiedDevicesOnly: true` room inviting **only** the parents of confirmed riders on that `(circleRoomId, scheduleId, eventTimestamp)` route.
   - Encrypted `org.carpool.location` events (coordinates + dynamic `eta_updates`) are sent solely to that route room — never to the Circle room.
   - Departing riders' parents can be removed (`removeRiderFromRoute` kicks them), and `completeRoute()` deactivates the route room, clears its outbox entries, and leaves the room.
3. **Active Drive Dead-Zone Outbox (US-207)**:
   - On connectivity loss during Active Drive, `ActiveDriveOutbox` queues `org.carpool.location` (for the route room) and `org.carpool.checkin` / `org.carpool.alert` (for the Circle room) in `cached_pending_events` (`room_id`, `schedule_id`, `event_type`, `payload_json`) and flushes FIFO on `gateway.syncCompleted` using each row's `id` as its idempotent `txnId`.
4. **GPS Sensor Status *(Deferred)***:
   - `BackgroundStreamingService` currently simulates coordinate drift on a `Timer`; integration of a real device GPS plugin (e.g., `geolocator`) is deferred.

---

## 5. Storage Split & Platform Initialization

Carpool Coordinator separates Matrix protocol/crypto persistence from derived UI caches:

| Store | Engine | Owns |
| :--- | :--- | :--- |
| **`MatrixSdkDatabase`** (`package:matrix`) | `sqflite` (`<ApplicationSupportDirectory>/matrix_sdk.db`) on native; `IndexedDB` on Web | Matrix session, Spaces, rooms, timelines, account data (`org.carpool.user_settings`), Olm/Megolm keys, cross-signing trust, Key Backup state, SAS verification state |
| **`DatabaseService`** (`lib/services/database_service.dart`) | `sqflite` (native) / `sqflite_common_ffi` (desktop/tests) / `sqflite_common_ffi_web` (Web) | Derived caches (`cached_families`, `cached_family_members`, `cached_organizations`, `cached_carpool_circles`, `cached_org_participants`, `cached_schedules`, `local_ical_events`, `cached_signups`, `cached_attendance_records`, `cached_announcements`, `cached_routes`, `cached_chat_messages`, `local_settings`), Active Drive outbox (`cached_pending_events`), and driver-isolated **`consented_pii_cache`** |

- **Not Encrypted at Rest / Not a Full Mirror**: `DatabaseService` stores unencrypted SQLite caches for UI queries, `consented_pii_cache`, and Active Drive dead-zone queueing (SQLCipher is **not** implemented). Authoritative Matrix rooms, timelines, and E2EE keys reside in `MatrixSdkDatabase` and on the homeserver.
- **No `dart:io` in Shared Code**: `MatrixClientFactory` uses conditional imports (`matrix_client_factory_native.dart` vs `matrix_client_factory_web.dart`), and `SsoRedirectHelper` abstracts SSO callbacks so shared code remains compatible with Android, Web, and future Apple targets.

---

## 6. iCal Sync (Mobile & Web)

1. **Web `.ics` File Upload & On-Demand URL Sync**:
   - `CirclesScreen` supports picking a local `.ics` file (`file_picker ^13.6.3`) and importing it via `CarpoolMatrixService.importIcsContent()`, avoiding browser CORS limitations.
   - `syncIcalUrlOnDemand()` attempts an HTTP GET and throws `IcalCorsBlockedException` on CORS/HTTP failure, prompting Web users with a dialog to upload a downloaded `.ics` file or sync from mobile.
   - When the user has Org Space power level ≥ 50, imported events are published to `org.carpool.schedules` (`state_key = schedule_id`) and propagate live to all Org members via `/sync`.
2. **Distributed iCal Lock (`org.carpool.ical_lock`) & Deferred Scheduler**:
   - `shouldSyncIcalFeed` and `recordIcalFeedSynced` implement the `org.carpool.ical_lock` state protocol (`PL 0`) to avoid redundant fetches across devices.
   - `IcalParserService` parses `VEVENT` blocks (`UID`, `SUMMARY`, `DTSTART`, `DTEND`) and expands `RRULE:FREQ=WEEKLY` (honoring `COUNT=` or capping unbounded series at 4 occurrences). General `RRULE` rules (`DAILY`, `MONTHLY`, `BYDAY`, `EXDATE`) and native OS background scheduling (`workmanager` / `BGTaskScheduler`) remain deferred.

---

## 7. Matrix E2EE, SSSS, Key Backup & Verification

Managed by `MatrixVerificationService` and `SdkMatrixGateway` over `matrix ^21.0.0` + `flutter_vodozemac` / `vodozemac`:

```text
Login / Session Restore (MatrixSessionService)
  └─> MatrixClientFactory (createMatrixClient: ShareKeysWith.crossVerifiedIfEnabled)
        ├─> Unverified Session Warning Banner in SettingsScreen
        ├─> Security Key Modal (48-char Base58 Recovery Key or Passphrase)
        │     └─> unlockSsssAndRestoreBackup()
        │           ├─> Handles SSSS keys with or without optional iv/mac
        │           ├─> Restores m.megolm_backup.v1 via encryption.keyManager.loadAllKeys()
        │           └─> Refreshes SDK cross-signing trust
        ├─> Interactive Emoji (SAS) Verification
        │     └─> startEmojiVerification / confirmEmojiMatch / cancelVerification
        └─> Device Management (SettingsScreen)
              ├─> Trust state derived strictly from SDK DeviceKeys (Verified / Unverified / Blocked)
              ├─> Block Device -> DeviceKeys.setBlocked(true) (stops Megolm key sharing)
              └─> Sign Out Device -> client.deleteDevice (current device triggers full purge & logout)
```

---

## 8. Target Platforms & Runtime Specifications

* **Phase 1 Supported Platforms**: **Android** (`android/`) and **Web** (`web/`, with `sqlite3.wasm`/`sqflite_sw.js` and CI-packaged Vodozemac WASM in `web/pkg/`).
* **Deferred Platforms**: Apple platform scaffolding (`ios/`, `macos/`) is not yet generated; shared Dart services contain zero `dart:io` imports and use `flutter_vodozemac` (SPM-ready) and `SsoRedirectHelper` to stay Apple-ready.
* **UI & State Management**: Material Design 3 (`useMaterial3: true`) with Light and Dark themes only, reactive via `provider` (`MultiProvider`).
* **Deferred Infrastructure**: Background OS push notifications (FCM/APNs push gateway such as Sygnal or UnifiedPush) are deferred out of Phase 1.

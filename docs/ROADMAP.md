# Carpool Coordinator - Feature Roadmap & Technical Tracking

This document serves as the living roadmap and technical tracking guide for **Carpool Coordinator**, reconciled against the implemented Matrix SDK (`matrix ^21.0.0` + `flutter_vodozemac ^0.10.0`) codebase.

---

## 📌 Status Legend & Evaluation Criteria
- `[x]` **Completed**: Implemented in `lib/` with corresponding automated tests in `test/`.
- `[ ]` **Pending / Partial / Deferred**: Planned, partially implemented, simulated, or deferred out of Phase 1.

---

## 🗺️ Master Phase Breakdown

### Phase 1: Local-First Core & Database Architecture
*Focus: Derived SQLite persistence (`DatabaseService`), RFC 5545 calendar parsing, core data models, and primary schedule views.*

- [x] **Project Initialization & Dependency Setup**
  - **Details**: Flutter Material Design 3 (`useMaterial3: true`), `provider`, `matrix ^21.0.0`, `flutter_vodozemac ^0.10.0`, `vodozemac ^0.10.0`, `sqflite`, `sqflite_common_ffi`, `sqflite_common_ffi_web`, `file_picker ^13.6.3`, `flutter_map`, `latlong2`, `http`.
  - **User Stories**: US-403, US-404
  - **Implementation**: `pubspec.yaml`, `lib/main.dart`
  - **Test**: `test/widgets_test.dart`

- [x] **Derived SQLite Cache, `consented_pii_cache` & Active Drive Outbox (`DatabaseService`)**
  - **Details**: SQLite schema (`PRAGMA foreign_keys = ON`) for `local_settings`, `cached_families` (keyed by `family_room_id`), `cached_family_members`, `cached_organizations`, `cached_carpool_circles`, `cached_org_participants`, `cached_chat_messages`, `cached_schedules`, `local_ical_events`, `cached_signups`, `cached_attendance_records`, `cached_announcements`, `cached_routes`, `cached_pending_events` (with `room_id`), and `consented_pii_cache`. Supports full logout purge (`purgeAllData()`). *(Unencrypted SQLite; SQLCipher is not implemented. Authoritative Matrix protocol/crypto state lives in `MatrixSdkDatabase`.)*
  - **User Stories**: US-101, US-102, US-104, US-109, US-207, US-403, US-406
  - **Implementation**: `lib/services/database_service.dart`
  - **Test**: `test/database_service_test.dart`

- [x] **Core Data Models**
  - **Details**: Immutable Dart models with Map/JSON serialization (`PiiField`, `ConsentedPiiRecord`, `Family`, `FamilyMember`, `Organization`, `CarpoolCircle`, `OrganizationParticipant`, `ChatMessage`, `Schedule`, `LocalIcalEvent`, `Signup`, `AttendanceRecord`, `Announcement`, `RouteWaypoint`, `MatrixDevice`).
  - **User Stories**: US-101, US-102, US-106, US-107, US-109, US-206
  - **Implementation**: `lib/models/models.dart`
  - **Test**: `test/database_service_test.dart`, `test/user_stories_test.dart`

- [ ] **Client-Side RFC 5545 iCal Parser (`IcalParserService`)** *(Partial)*
  - **Details**: Parses `VEVENT` blocks (`UID`, `SUMMARY`, `DTSTART`, `DTEND`), detects schedule overlaps (`detectScheduleConflicts`), and expands `RRULE:FREQ=WEEKLY` (honoring `COUNT=` or capping unbounded series at 4 occurrences; never fabricates repeats without `RRULE`). General `RRULE` support (`DAILY`, `MONTHLY`, `BYDAY`, `UNTIL`, `EXDATE`) remains deferred.
  - **User Stories**: US-301, US-303
  - **Implementation**: `lib/services/ical_parser_service.dart`
  - **Test**: `test/ical_parser_service_test.dart`

- [x] **Schedule & Calendar Timeline Interface (`ScheduleScreen`)**
  - **Details**: Displays upcoming iCal occurrences, multi-child/activity filters, schedule conflict banners, rider signups, driver registrations, seat capacity & booster checks, detour previews, and parental consent gating (`PiiConsentSheet`).
  - **User Stories**: US-105, US-109, US-201, US-205, US-206, US-307
  - **Implementation**: `lib/screens/schedule_screen.dart`
  - **Test**: `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

---

### Phase 2: Matrix SDK Integration, Spaces & Group Coordination
*Focus: `matrix ^21.0.0` + `flutter_vodozemac` gateway, Family/Org/Circle Space hierarchy, live `/sync` ingestion, and encrypted group chat.*

- [x] **Matrix SDK Client Factory, Gateway & Session Service (`MatrixSessionService`)**
  - **Details**: `createMatrixClient` (`MatrixSdkDatabase` on `sqflite` native / `IndexedDB` Web, zero `dart:io` in shared code), `SdkMatrixGateway`, `SsoRedirectHelper`, homeserver well-known discovery, password & SSO token login, `org.carpool.user_settings` account data sync, and full logout purge.
  - **User Stories**: US-401, US-404, US-406
  - **Implementation**: `lib/services/matrix_client_factory.dart`, `lib/services/matrix_gateway.dart`, `lib/services/matrix_session_service.dart`, `lib/services/sso_redirect_helper.dart`, `lib/screens/login_screen.dart`
  - **Test**: `test/matrix_session_service_test.dart`, `test/sso_redirect_helper_test.dart`, `test/login_screen_test.dart`

- [x] **Matrix Space Hierarchy (`CarpoolMatrixService`)**
  - **Details**: Family Space (`org.carpool.family_space`) + encrypted Family Room (`org.carpool.family_room` with encrypted timeline `org.carpool.family.profile` & `org.carpool.family_location`), Organization Space (`org.carpool.organization`, `join_rules: knock` supporting both knock & invite + knock approval UI), and `restricted` E2EE Carpool Circle child rooms (`org.carpool.circle`). Supports `matrix.to` share URIs and `mailto:` invite links.
  - **User Stories**: US-103, US-301, US-302, Scenarios C-2, C-3
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/circles_screen.dart`, `lib/screens/settings_screen.dart`
  - **Test**: `test/carpool_matrix_service_test.dart`, `test/circles_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Circle Coordination Events & Live Sync Ingestion (`org.carpool.*`)**
  - **Details**: Publishes and ingests `org.carpool.circle.drivers` (PL 0), `org.carpool.org_participants`, `org.carpool.signup`, `org.carpool.claim_ride`, `org.carpool.transfer_route`, `org.carpool.checkin`, `org.carpool.alert`, `org.carpool.schedule_announcement`, and `org.carpool.urgent_alert` inside Circle rooms via live `/sync`.
  - **User Stories**: US-105, US-201, US-205, US-311, US-312
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/carpool_matrix_service_test.dart`, `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Encrypted Matrix Group Chat (`m.room.message`)**
  - **Details**: Sends and ingests encrypted `m.room.message` (`m.text`) across Organization, Circle, and Family rooms while blocking/excluding hidden `org.carpool.pii_grant` and `org.carpool.route_gps_room` rooms. Direct 1-on-1 DMs are omitted from the app UI.
  - **User Stories**: US-402
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test**: `test/carpool_matrix_service_test.dart`, `test/circles_screen_test.dart`

- [ ] **Driver Replacement & Ride Opt-Out Workflow** *(Partial)*
  - **Details**: Drivers and parents can cancel signups locally/in `ScheduleScreen`; `transferRouteSegment` exists in `CarpoolMatrixService`, while a dedicated UI workflow for driver replacement requests remains partial.
  - **User Stories**: US-105, US-205, US-213
  - **Implementation**: `lib/screens/schedule_screen.dart`, `lib/services/carpool_matrix_service.dart`
  - **Test**: `test/user_stories_test.dart`

---

### Phase 3: Route Optimizer, Scoped Active Route GPS Rooms & Dead-Zone Outbox
*Focus: Client-side TSP route optimization, vehicle seat capacity enforcement, scoped E2EE route GPS rooms, and Active Drive dead-zone queueing.*

- [x] **Client-Side TSP Route Optimizer (`RouteOptimizerService`)**
  - **Details**: Greedy nearest-neighbor TSP solver using Haversine distance and UTC weekday custody resolution (`custody_schedule_json`) from own-family data or `consented_pii_cache`.
  - **User Stories**: US-202, US-108
  - **Implementation**: `lib/services/route_optimizer_service.dart`
  - **Test**: `test/route_optimizer_service_test.dart`

- [x] **Vehicle Seat Capacity Enforcement**
  - **Details**: Enforces driver `seat_capacity` on ride signups and claims in `ScheduleScreen`.
  - **User Stories**: US-206
  - **Implementation**: `lib/models/models.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Scoped Active Route GPS Rooms (`ActiveRouteRoomService`)**
  - **Details**: Creates `invite`-only, E2EE, `verifiedDevicesOnly: true` `org.carpool.route_gps_room` rooms inviting strictly the driver and confirmed riders' parents, streaming encrypted `org.carpool.location` events solely to that room (never the Circle room).
  - **User Stories**: US-109, US-203
  - **Implementation**: `lib/services/active_route_room_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test**: `test/active_route_room_service_test.dart`, `test/active_route_screen_test.dart`

- [x] **Delay Alerts & Active Drive Dead-Zone Outbox (`ActiveDriveOutbox`)**
  - **Details**: Dispatches `org.carpool.alert` to Circle rooms and queues `org.carpool.location`, `org.carpool.checkin`, and `org.carpool.alert` in `cached_pending_events` during cellular dead zones, flushing FIFO on `syncCompleted` with idempotent `txnId` and dropping permanent rejections.
  - **User Stories**: US-204, US-207
  - **Implementation**: `lib/services/active_drive_outbox.dart`, `lib/services/active_route_room_service.dart`, `lib/services/database_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test**: `test/active_drive_outbox_test.dart`, `test/active_route_room_service_test.dart`

---

### Phase 4: iCal Sync, SDK Device Verification & User Preferences
*Focus: Web/mobile iCal synchronization, `org.carpool.ical_lock`, SDK device verification, and Light/Dark account-data preferences.*

- [x] **Web `.ics` File Upload, On-Demand URL Sync & `org.carpool.ical_lock`**
  - **Details**: `CirclesScreen` supports manual `.ics` file upload (`file_picker ^13.6.3`) and on-demand HTTP URL sync with CORS fallback dialog (`IcalCorsBlockedException`); coordinators (PL ≥ 50) publish `org.carpool.schedules` live via `/sync`. `shouldSyncIcalFeed` and `recordIcalFeedSynced` implement `org.carpool.ical_lock` (PL 0). *(Native OS background scheduler deferred.)*
  - **User Stories**: US-301, US-304
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test**: `test/carpool_matrix_service_test.dart`, `test/circles_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Matrix SDK Device Management, Key Backup & SAS Verification (`MatrixVerificationService`)**
  - **Details**: SSSS Recovery Key / Passphrase unlock (with or without optional `iv`/`mac`), server-side Key Backup (`m.megolm_backup.v1`) restoration, interactive SAS emoji verification, SDK-backed trust states (`Verified`, `Unverified`, `Blocked`), device blocking, rename, and deletion.
  - **User Stories**: US-405
  - **Implementation**: `lib/services/matrix_verification_service.dart`, `lib/services/matrix_gateway.dart`, `lib/screens/settings_screen.dart`
  - **Test**: `test/matrix_verification_service_test.dart`, `test/settings_device_verification_test.dart`

- [x] **Light/Dark Theme Switcher, Notification Sound & Logout Purge**
  - **Details**: Light and Dark themes only (System theme removed), synced with `notification_sound` via Matrix account data `org.carpool.user_settings` and cached in `local_settings`. Logout confirmation dialog triggers `MatrixSessionService.logout()` (`gateway.logout()` + `DatabaseService.purgeAllData()`).
  - **User Stories**: US-404, US-406
  - **Implementation**: `lib/main.dart`, `lib/services/matrix_session_service.dart`, `lib/screens/settings_screen.dart`, `lib/config/app_info.dart`, `lib/widgets/about_app_dialog.dart`
  - **Test**: `test/app_info_test.dart`, `test/matrix_session_service_test.dart`, `test/settings_device_verification_test.dart`

---

### Phase 5: Consent-Gated PII Sharing, Co-Parenting & Child Safety
*Focus: Parent-only Grants Subspace, per-child consent grants/revocations, custody schedules, child safety attributes, and hand-off check-ins.*

- [x] **Consent-Gated Per-Child PII Sharing & Revocation (`PiiConsentService`)**
  - **Details**: Parent-only `org.carpool.family_grants_space` (kids excluded), hidden `verifiedDevicesOnly` E2EE `org.carpool.pii_grant` rooms, per-child toggles (`address_coords`, `medical_notes`, `emergency_contact`), invite-first + verified-device delivery, route-entry consent gate in `ScheduleScreen`, profile-edit sync, partial/full revocation (redact + `org.carpool.pii_revoke` + kick + leave; fresh room on re-grant), Circle-leave cleanup, and driver-side `consented_pii_cache` isolation.
  - **User Stories**: US-109, US-307, US-310
  - **Implementation**: `lib/services/pii_consent_service.dart`, `lib/widgets/pii_consent_sheet.dart`, `lib/screens/schedule_screen.dart`, `lib/screens/active_route_screen.dart`
  - **Test**: `test/pii_consent_service_test.dart`, `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

- [ ] **Co-Parenting Multi-Household Scheduling** *(Partial)*
  - **Details**: `custody_schedule_json` persists in SQLite, encrypted `org.carpool.family.profile`, and consented `org.carpool.pii_grant` payloads; `RouteOptimizerService.resolveRiderLocation` resolves UTC weekday addresses. No UI editor for custody schedules exists in `SettingsScreen`.
  - **User Stories**: US-108, Scenario C-6
  - **Implementation**: `lib/models/models.dart`, `lib/services/database_service.dart`, `lib/services/route_optimizer_service.dart`
  - **Test**: `test/user_stories_test.dart`

- [ ] **Child Safety, Booster Seat & Medical Notes** *(Partial)*
  - **Details**: `requires_booster_seat` and `medical_notes` display on `ActiveRouteScreen` when consented (`consented_pii_cache` / own family); `SettingsScreen` child form lacks editors for `requires_booster_seat` and `medical_notes`.
  - **User Stories**: US-110
  - **Implementation**: `lib/models/models.dart`, `lib/services/database_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Pickup & Drop-off Hand-off Verification**
  - **Details**: Check-in buttons on `ActiveRouteScreen` persist `AttendanceRecord` locally and dispatch `org.carpool.checkin` events to the Circle room.
  - **User Stories**: US-111, US-312
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/services/carpool_matrix_service.dart`
  - **Test**: `test/active_route_screen_test.dart`, `test/user_stories_test.dart`

- [ ] **Delegated Helper / Babysitter Permissions** *(Model Only)*
  - **Details**: `is_delegated_helper` flag persists in `FamilyMember` and SQLite; scoped permission UI and enforcement are not implemented.
  - **User Stories**: US-112, Scenario C-7
  - **Implementation**: `lib/models/models.dart`, `lib/services/database_service.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Schedule Conflict & Overlap Detection**
  - **Details**: `IcalParserService.detectScheduleConflicts` highlights overlapping activities across selected schedules in `ScheduleScreen`.
  - **User Stories**: US-113
  - **Implementation**: `lib/services/ical_parser_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

---

### Phase 6: Organization Coordinator Tools & Leadership Delegation
*Focus: Knock/link onboarding, equipment logistics, urgent alerts, attendance tracking, and power-level delegation.*

- [ ] **Self-Service Onboarding & Profile Offboarding** *(Partial)*
  - **Details**: Org Space `join_rules: knock` + moderator approval queue (`CirclesScreen`), `matrix.to` share URIs, and logout `purgeAllData()` work; QR dialog shows a static `Icons.qr_code_2` icon rather than a scannable QR code.
  - **User Stories**: US-306
  - **Implementation**: `lib/screens/circles_screen.dart`, `lib/services/carpool_matrix_service.dart`, `lib/services/database_service.dart`
  - **Test**: `test/circles_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Consent-Gated PII & Location Disclosure (Replaces Legacy `location_policy`)**
  - **Details**: Enforced cryptographically via `PiiConsentService` (`org.carpool.pii_grant` rooms) and `ActiveRouteRoomService` (`org.carpool.route_gps_room`).
  - **User Stories**: US-307
  - **Implementation**: `lib/services/pii_consent_service.dart`, `lib/widgets/pii_consent_sheet.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/pii_consent_service_test.dart`, `test/schedule_screen_test.dart`

- [ ] **Equipment & Cargo Logistics Requirements** *(Partial)*
  - **Details**: `equipment_tags` and `booster_count` persist on signups and render in `ScheduleScreen`; automatic cargo limit enforcement is not implemented.
  - **User Stories**: US-308
  - **Implementation**: `lib/models/models.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/user_stories_test.dart`

- [ ] **Multi-Calendar Feeds & Direct Matrix Announcements** *(Partial)*
  - **Details**: `org.carpool.schedule_announcement` and `org.carpool.urgent_alert` work in `ScheduleScreen` and live `/sync`; `additionalIcalFeedsJson` UI/sync is unused.
  - **User Stories**: US-309, US-311
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/schedule_screen_test.dart`, `test/user_stories_test.dart`

- [x] **Consented Emergency Contact & Medical Notes Access**
  - **Details**: Emergency contacts and child medical notes are shared strictly per-child, per-driver via `org.carpool.pii_grant` (`PiiField.emergencyContact`, `PiiField.medicalNotes`) and displayed on `ActiveRouteScreen` from `consented_pii_cache`. *(Persistent until revoked or Circle leave; optional time-bounded active-window expiry is future enhancement.)*
  - **User Stories**: US-310
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/services/pii_consent_service.dart`
  - **Test**: `test/pii_consent_service_test.dart`, `test/user_stories_test.dart`

- [x] **Attendance Tracking & Commute Headcount Verification**
  - **Details**: Pickup/drop-off check-ins (`org.carpool.checkin`) persist in `cached_attendance_records`.
  - **User Stories**: US-312
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/services/database_service.dart`, `lib/services/carpool_matrix_service.dart`
  - **Test**: `test/active_route_screen_test.dart`, `test/user_stories_test.dart`

- [ ] **Zero-Backend Leadership Handoff & Delegated Moderation** *(Partial)*
  - **Details**: `CarpoolMatrixService.updateRoomPowerLevels` promotes co-coordinators (`powerLevel: 50`); full ownership transfer (`100`) is not exposed in UI.
  - **User Stories**: US-313
  - **Implementation**: `lib/services/carpool_matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test**: `test/user_stories_test.dart`

---

### Phase 7: Web WASM Deployment & Deferred Native Platform Integrations
*Focus: Production Vodozemac WASM on Web, Apple-readiness, and deferred native OS background/GPS/push integrations.*

- [x] **Web WASM Crypto & CI Deployment Pipeline**
  - **Details**: `matrix_client_factory_web.dart` initializes `vodozemac` WASM (`./pkg/`) with `if (!vod.isInitialized())`; `.github/workflows/deploy_web.yml` downloads and SHA-256-verifies `vodozemac-web.zip` into `web/pkg/` and sets up `sqflite_common_ffi_web` before `flutter build web --release`.
  - **Implementation**: `lib/services/matrix_client_factory_web.dart`, `.github/workflows/deploy_web.yml`

- [ ] **Real Device GPS Sensor Plugin (`geolocator`)** *(Deferred / Simulated)*
  - **Details**: `BackgroundStreamingService` simulates periodic GPS drift on a `Timer` and sends encrypted `org.carpool.location` via `ActiveRouteRoomService`. Real device GPS integration is deferred.
  - **Target Files**: `lib/services/background_streaming_service.dart`
  - **Test**: `test/background_streaming_test.dart`

- [ ] **Background OS Push Notifications (FCM / APNs Push Gateway)** *(Deferred)*
  - **Details**: Requires a Matrix Push Gateway (e.g., Sygnal or UnifiedPush) and platform push registration; deferred out of Phase 1.

- [ ] **Native OS Background Scheduler (`workmanager` / `BGTaskScheduler`)** *(Deferred)*
  - **Details**: Periodic background iCal sync worker hooking into `shouldSyncIcalFeed` / `recordIcalFeedSynced` is deferred.

- [ ] **Apple Platform Scaffolding (`ios/`, `macos/`)** *(Deferred)*
  - **Details**: `ios/` and `macos/` project directories are not generated yet; shared services keep zero `dart:io` imports, use `flutter_vodozemac` (SPM-ready), and abstract SSO redirects via `SsoRedirectHelper`.

---

### Phase 8: Advanced Driver Safety, Liability & Social Dynamics
*Focus: Detour thresholds, seat allocation, driver attestation, booster equipment checks, and route transfers.*

- [x] **Route Impact Preview & Detour Thresholds**
  - **Details**: Pre-calculates detour delta against `max_detour_minutes` in `ScheduleScreen` using own family or `consented_pii_cache` coordinates.
  - **User Stories**: US-208
  - **Implementation**: `lib/services/route_optimizer_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/route_optimizer_service_test.dart`

- [ ] **Automated Seat Allocation Rules & Objective Capping** *(Partial)*
  - **Details**: Passenger request/claim (`org.carpool.claim_ride`) and capacity cap work; proximity/family-preference allocation rules and waitlists are not implemented.
  - **User Stories**: US-209
  - **Implementation**: `lib/screens/schedule_screen.dart`, `lib/services/carpool_matrix_service.dart`
  - **Test**: `test/user_stories_test.dart`

- [ ] **Driver License, Insurance & Liability Attestation** *(Partial)*
  - **Details**: Optional fields persist in `cached_family_members`; no compliance gating or encrypted-at-rest storage.
  - **User Stories**: US-210
  - **Implementation**: `lib/models/models.dart`, `lib/screens/settings_screen.dart`
  - **Test**: `test/user_stories_test.dart`

- [ ] **Booster Seat & Safety Equipment Verification** *(Partial)*
  - **Details**: Checks `supportsBoosterSeats` and `boosterCapacity`; no per-seat rear-facing vs booster distinction.
  - **User Stories**: US-211
  - **Implementation**: `lib/screens/schedule_screen.dart`, `lib/models/models.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Pickup & Drop-off PIN Verification**
  - **Details**: Optional local handoff PIN entry in `ScheduleScreen` (never broadcast on Matrix timeline) verified on `ActiveRouteScreen`.
  - **User Stories**: US-212
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/active_route_screen_test.dart`, `test/schedule_screen_test.dart`

- [ ] **Emergency Route Handoff & Segment Transfer Protocol** *(Partial)*
  - **Details**: `CarpoolMatrixService.transferRouteSegment` dispatches `org.carpool.transfer_route`; no UI trigger exists on `ActiveRouteScreen`.
  - **User Stories**: US-213
  - **Implementation**: `lib/services/carpool_matrix_service.dart`
  - **Test**: `test/carpool_matrix_service_test.dart`, `test/user_stories_test.dart`

---

## 🧪 Automated Test Suite Inventory (`test/`)

| Test File | Covered Functionality |
| :--- | :--- |
| `test/active_drive_outbox_test.dart` | FIFO outbox enqueueing, `room_id` routing, idempotent `txnId` flush, deactivation cleanup, permanent rejection pruning |
| `test/active_route_room_service_test.dart` | Scoped `org.carpool.route_gps_room` creation, verified-devices-only enforcement, dead-zone queueing, rider kick, route completion |
| `test/active_route_screen_test.dart` | Active route UI, consented PII lookups, missing coordinates banner, TSP waypoints, PIN handoff check-ins |
| `test/app_info_test.dart` | Compile-time `--dart-define` metadata & `AboutAppDialog` |
| `test/background_streaming_test.dart` | Simulated GPS timer streaming over `ActiveRouteRoomService` |
| `test/carpool_matrix_service_test.dart` | Family Space/Room, Org Space `knock`, `restricted` Circles, iCal upload/sync/CORS, signups, claims, transfers, chat, live `/sync` ingestion |
| `test/circles_screen_test.dart` | Org/Circle UI, pending knock approval/rejection, `.ics` upload / CORS fallback, PII consent trigger, group chat |
| `test/database_service_test.dart` | SQLite schema (`family_room_id`, `consented_pii_cache`, `cached_pending_events`), CRUD, cascading deletes, `purgeAllData()` |
| `test/ical_parser_service_test.dart` | RFC 5545 `VEVENT` parsing, explicit `RRULE:FREQ=WEEKLY` expansion, overlap detection |
| `test/login_screen_test.dart` | Matrix ID `host:port` parsing, discovery, custom homeserver toggle, password & SSO login UI |
| `test/matrix_session_service_test.dart` | Discovery, login flows, `org.carpool.user_settings` account data sync, `SyncStatus`, full logout purge |
| `test/matrix_verification_service_test.dart` | SSSS unlock & `m.megolm_backup.v1` Key Backup restore, SAS emoji verification, device blocking, rename, deletion |
| `test/pii_consent_service_test.dart` | Parent-only Grants Subspace, invite-first & verified-only delivery, per-child consent grants, profile-edit sync, partial/full revocation, Circle-leave cleanup |
| `test/route_optimizer_service_test.dart` | Haversine distance, greedy TSP solver, UTC weekday custody resolution, departure ETA offset |
| `test/schedule_screen_test.dart` | Seat capacity caps, parental consent gate before route join/claim, detour preview, PIN dialog, urgent alerts |
| `test/settings_device_verification_test.dart` | Settings unverified banner, Key Backup status, Security Key & SAS modals, device shields, block/unblock, logout confirmation |
| `test/sso_redirect_helper_test.dart` | Platform-neutral SSO redirect URL building & `loginToken` extraction |
| `test/user_stories_test.dart` | End-to-end coverage across user stories and multi-role scenarios |
| `test/widgets_test.dart` | Material 3 widgets (`EmptyStateWidget`, `OnboardingScreen`) |

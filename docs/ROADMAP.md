# Carpool Coordinator - Feature Roadmap & Technical Tracking

This document serves as the official, living roadmap and technical tracking guide for developers and AI agents working on the **Carpool Coordinator** repository. It breaks down each phase from the Master Implementation Plan, Architecture Specification, and User Stories into specific deliverable and testable features.

---

## 📌 Status Legend & Evaluation Criteria
- `[x]` **Completed**: Feature logic exists in `lib/` AND is verified by passing automated unit/widget tests in `test/`.
- `[ ]` **Pending / In Progress**: Feature is planned, partially implemented, or lacks comprehensive automated unit test coverage.

---

## 🗺️ Master Phase Breakdown

### Phase 1: Local-First Core & Database Architecture
*Focus: Offline SQLite persistence, RFC 5545 calendar parsing, core data models, and primary schedule views.*

- [x] **Project Initialization & Dependency Setup**
  - **Details**: Configure Flutter project with Material Design 3 (`useMaterial3: true`), `provider`, `sqflite`, `sqflite_common_ffi`, `sqflite_common_ffi_web`, `shared_preferences`, and `http`.
  - **User Stories**: US-403, US-404
  - **Implementation**: `pubspec.yaml`, `lib/main.dart`
  - **Test**: `test/widgets_test.dart`

- [x] **Local SQLite Persistence Layer (`DatabaseService`)**
  - **Details**: SQLite schema creation (`PRAGMA foreign_keys = ON`) and CRUD operations for `local_settings`, `cached_families`, `cached_family_members`, `cached_organizations`, `cached_carpool_circles`, `cached_org_participants`, `cached_chat_messages`, `cached_schedules`, `local_ical_events`, `cached_signups`, `cached_attendance_records`, `cached_announcements`, `cached_routes`, and `cached_pending_events`. Supports data purging. *(At-rest SQLite encryption is not yet implemented.)*
  - **User Stories**: US-101, US-102, US-104, US-403, US-406
  - **Implementation**: `lib/services/database_service.dart`
  - **Test**: `test/database_service_test.dart`

- [x] **Core Data Models**
  - **Details**: Immutable Dart models with JSON/Map serialization and deserialization for all application domain entities (`Family`, `FamilyMember`, `Organization`, `CarpoolCircle`, `OrganizationParticipant`, `Schedule`, `Signup`, `LocalIcalEvent`, `RouteWaypoint`, `ChatMessage`).
  - **User Stories**: US-101, US-102, US-106, US-107, US-206
  - **Implementation**: `lib/models/models.dart`
  - **Test**: `test/database_service_test.dart`, `test/user_stories_test.dart`

- [ ] **Client-Side RFC 5545 iCal Parser (`IcalParserService`)** *(Partial)*
  - **Details**: Parses `VEVENT` blocks (`UID`, `SUMMARY`, `DTSTART`, `DTEND`) locally into `LocalIcalEvent` objects. `RRULE` parsing and HTTP feed fetching/diffing are **not yet implemented** (current code repeats each event weekly for 3 extra weeks).
  - **User Stories**: US-301, US-303
  - **Implementation**: `lib/services/ical_parser_service.dart`
  - **Test**: `test/ical_parser_service_test.dart`

- [x] **Schedule & Calendar Timeline Interface (`ScheduleScreen`)**
  - **Details**: Interactive UI displaying upcoming iCal occurrences, rider signups, driver registrations, seat capacity indicators, and trigger buttons for active driving.
  - **User Stories**: US-105, US-201, US-205, US-206
  - **Implementation**: `lib/screens/schedule_screen.dart`
  - **Test**: `test/user_stories_test.dart`

---

### Phase 2: Matrix HTTP Sync Engine & Group Coordination
*Focus: Direct REST client wrapper over Matrix v3 API, space hierarchies, room chat, and signup event synchronization.*

- [x] **Matrix REST Service & Authentication (`MatrixService`)**
  - **Details**: Client-server API (`/_matrix/client/v3/`) integration supporting homeserver well-known auto-discovery (`/.well-known/matrix/client`), SSO/OIDC redirects, password authentication, 401 session invalidation, long-polling sync loop with exponential backoff, rate limit handling (429), and offline event queueing.
  - **User Stories**: US-401, US-403
  - **Implementation**: `lib/services/matrix_service.dart`, `lib/screens/login_screen.dart`
  - **Test**: `test/matrix_service_test.dart`

- [x] **Matrix Space Hierarchy (Organizations & Circles)**
  - **Details**: Represent Organizations as Matrix Spaces (`m.space`) tagged with `org.carpool.organization` metadata, and Carpool Circles as child rooms (`m.space.child`). Support client-side `mailto:` invitation generation containing `matrix.to` links.
  - **User Stories**: US-103, US-301, US-302, Scenarios C-2, C-3
  - **Implementation**: `lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Signup Matrix Custom Events (`org.carpool.signup`)**
  - **Details**: Publish and sync ride signups and driver registrations as custom Matrix room message events (`/send/org.carpool.signup/{txnId}`). Support optimistic local updates and background sync.
  - **User Stories**: US-105, US-201, US-205
  - **Implementation**: `lib/services/matrix_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/user_stories_test.dart`, `test/matrix_service_test.dart`

- [x] **In-App Matrix Group Chat (`m.room.message`)**
  - **Details**: Send and display text messages inside Family, Organization, and Circle rooms. Store messages in local SQLite for offline access.
  - **User Stories**: US-402
  - **Implementation**: `lib/screens/circles_screen.dart`, `lib/services/database_service.dart`
  - **Test**: `test/database_service_test.dart`

- [x] **Driver Replacement & Ride Opt-Out Workflow**
  - **Details**: Drivers can unassign themselves from a scheduled drive; parents can opt out child ride signups. Local database updates immediately and dispatches custom state events to Matrix.
  - **User Stories**: US-105, US-205
  - **Implementation**: `lib/screens/schedule_screen.dart`, `lib/services/database_service.dart`
  - **Test**: `test/user_stories_test.dart`

---

### Phase 3: Route Optimizer, Seat Capacities, and Active Route Interface
*Focus: Client-side TSP route optimization, vehicle seat capacity enforcement, active driving mode, location streaming, and delay alerts.*

- [x] **Client-Side TSP Route Optimizer (`RouteOptimizerService`)**
  - **Details**: Greedy Traveling Salesperson Problem (TSP) solver using Haversine distance formula to calculate optimal pickup order and departure ETA offset back-calculations based on passenger home coordinates and target activity destination.
  - **User Stories**: US-202
  - **Implementation**: `lib/services/route_optimizer_service.dart`
  - **Test**: `test/route_optimizer_service_test.dart`

- [x] **Vehicle Seat Capacity Enforcement**
  - **Details**: Include `seat_capacity` attribute in driver signup registrations; automatically cap passenger ride signups on the UI when the vehicle capacity is reached.
  - **User Stories**: US-206
  - **Implementation**: `lib/models/models.dart`, `lib/screens/schedule_screen.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Active Route Screen & Live GPS Location Streaming**
  - **Details**: Interface displaying TSP pickup order, dynamic ETAs, waypoint check-in buttons, and high-frequency GPS position streaming (`org.carpool.location`) to the Matrix room.
  - **User Stories**: US-203
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`
  - **Test**: `test/matrix_service_test.dart`

- [x] **Delay Alerts & Offline Location Event Queueing**
  - **Details**: Driver delay trigger dispatches `org.carpool.alert` room messages (e.g. +5/10 min delay). When offline, alerts and location events queue in SQLite (`pending_offline_events`) and flush automatically upon network restoration.
  - **User Stories**: US-204, US-207
  - **Implementation**: `lib/screens/active_route_screen.dart`, `lib/services/database_service.dart`, `lib/services/matrix_service.dart`
  - **Test**: `test/user_stories_test.dart`, `test/matrix_service_test.dart`

---

### Phase 4: Distributed iCal Lock Protocol & Matrix Device Key Verification
*Focus: Multi-device background sync coordination, E2EE key inspection, and user preference controls.*

- [x] **Distributed iCal Lock Protocol (`org.carpool.ical_lock`)**
  - **Details**: State event protocol ensuring only one device fetches external `.ics` feeds per time interval, avoiding redundant network requests and duplicate sync processing.
  - **User Stories**: US-304
  - **Implementation**: `lib/services/matrix_service.dart`
  - **Test**: `test/user_stories_test.dart`

- [x] **Matrix Device Management & Key Verification Controls**
  - **Details**: Fetch device listings (`/_matrix/client/v3/devices`), upload device keys (`/keys/upload`), query remote device keys (`/keys/query`), and toggle device verification status in Settings.
  - **User Stories**: US-405
  - **Implementation**: `lib/services/matrix_service.dart`, `lib/screens/settings_screen.dart`
  - **Test**: `test/matrix_service_test.dart`

- [x] **Theme Switcher & App Settings (`SettingsScreen`)**
  - **Details**: Light and Dark mode toggle wired to `MaterialApp.themeMode` via `MatrixService`, notification sound selector, and both synced per-user in Matrix account data (`org.carpool.user_settings`) with local SQLite cache. Logout shows a confirmation dialog and invokes `DatabaseService.purgeAllData()` before `matrix.logout()`.
  - **User Stories**: US-404, US-406
  - **Implementation**: `lib/main.dart`, `lib/services/matrix_service.dart`, `lib/screens/settings_screen.dart`, `lib/config/app_info.dart`, `lib/widgets/about_app_dialog.dart`
  - **Test**: `test/app_info_test.dart`, `test/matrix_service_test.dart`, `test/settings_device_verification_test.dart`

---

### Phase 5: Advanced Family Administration, Co-Parenting & Safety Capabilities
*Focus: Co-parenting multi-household support, location privacy controls, child safety attributes, and hand-off confirmations.*

- [x] **Co-Parenting Multi-Household Scheduling (US-108, Scenario C-6)**
  - **Details**: Extend `FamilyMember` data model and SQLite schema to support day-of-week home pickup addresses/coordinates (e.g. Household A on Mon/Wed, Household B on Tue/Thu). Integrate custody schedule logic into `RouteOptimizerService` to dynamically select the active pickup location based on the event date.
  - **User Stories**: US-108, Scenario C-6
  - **Target Files**: `lib/models/models.dart`, `lib/services/database_service.dart`, `lib/services/route_optimizer_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [ ] **Location Data Minimization & Scoped E2EE Sharing (US-109)** *(Stubbed)*
  - **Details**: `sendEncryptedLocation` currently sends plaintext coordinates under `encrypted_latitude`/`encrypted_longitude` keys without real E2EE or driver-only key scoping.
  - **User Stories**: US-109, US-307
  - **Target Files**: `lib/services/matrix_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Child Safety, Booster Seat & Medical Notes (US-110)**
  - **Details**: Add `requires_booster_seat` (boolean) and `medical_notes` (text) fields to `FamilyMember` model and SQLite schema. Display prominent safety badges and medical alert indicators on `ActiveRouteScreen` for assigned drivers.
  - **User Stories**: US-110
  - **Target Files**: `lib/models/models.dart`, `lib/services/database_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Pickup & Drop-off Hand-off Verification (US-111)**
  - **Details**: Real-time hand-off check-in buttons on `ActiveRouteScreen` dispatching `org.carpool.checkin` state events (e.g. "Child Boarded", "Child Delivered") to notify parents instantly via Matrix room updates.
  - **User Stories**: US-111
  - **Target Files**: `lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Delegated Helper / Babysitter Permissions (US-112, Scenario C-7)**
  - **Details**: Support scoped temporary helper profiles (`is_delegated_helper`, role `'helper'`) allowing trusted non-family adults (grandparents, babysitters) to drive or perform pickups without granting full family administration rights.
  - **User Stories**: US-112, Scenario C-7
  - **Target Files**: `lib/models/models.dart`, `lib/services/database_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Schedule Conflict & Overlap Detection (US-113)**
  - **Details**: Multi-child schedule overlap analysis in `IcalParserService` and `ScheduleScreen` to highlight conflicting event commitments visually and prompt parents to organize carpooling early.
  - **User Stories**: US-113
  - **Target Files**: `lib/services/ical_parser_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

---

### Phase 6: Organization Coordinator Tools & Leadership Delegation
*Focus: QR/link onboarding, selective location privacy policies, multi-calendar feeds, emergency broadcasts, and zero-backend leadership handoff.*

- [ ] **Self-Service Onboarding & Profile Offboarding (US-306)** *(Partial)*
  - **Details**: Shareable `matrix.to` link generation and `purgeAllData()` exist. QR dialog currently shows a static `Icons.qr_code_2` icon instead of rendering a scannable QR code, and logout does not invoke `purgeAllData()`.
  - **User Stories**: US-306
  - **Target Files**: `lib/screens/circles_screen.dart`, `lib/services/database_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Space-Wide Selective Location Disclosure Policies (US-307)**
  - **Details**: Organization-level settings to enforce space-wide address privacy, preventing non-driver circle members from accessing family street addresses.
  - **User Stories**: US-307
  - **Target Files**: `lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test Target**: `test/matrix_service_test.dart`, `test/user_stories_test.dart`

- [x] **Equipment & Cargo Logistics Requirements (US-308)**
  - **Details**: Attach equipment tags (sports gear, musical instruments) and booster seat counts to ride signups; check driver vehicle cargo capacity before confirming passenger signups.
  - **User Stories**: US-308
  - **Target Files**: `lib/models/models.dart`, `lib/screens/schedule_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Multi-Calendar Feeds & Direct Matrix Announcements (US-309, US-311)**
  - **Details**: Support multiple `.ics` feed URLs per Organization. Implement `org.carpool.schedule_announcement` and `org.carpool.urgent_alert` high-priority event dispatching for ad-hoc schedule changes or weather cancellations.
  - **User Stories**: US-309, US-311
  - **Target Files**: `lib/services/matrix_service.dart`, `lib/services/ical_parser_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Dynamic Emergency Contact & Medical Access Control (US-310)**
  - **Details**: Restrict emergency contacts and child medical notes so they are visible exclusively to the assigned driver during active route execution window.
  - **User Stories**: US-310
  - **Target Files**: `lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Attendance Tracking & Commute Headcount Verification (US-312)**
  - **Details**: Record driver pickup and drop-off timestamps per participant (`org.carpool.checkin`) to maintain verifiable attendance logs for coordinators and parents.
  - **User Stories**: US-312
  - **Target Files**: `lib/screens/active_route_screen.dart`, `lib/services/database_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Zero-Backend Leadership Handoff & Delegated Moderation (US-313)**
  - **Details**: Manage Matrix room power levels (`m.room.power_levels`) to promote co-coordinators or transfer Organization space ownership seamlessly without central servers.
  - **User Stories**: US-313
  - **Target Files**: `lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

---

### Phase 7: Native Matrix Rust SDK Integration & Background Streaming
*Focus: Zero-trust end-to-end Megolm encryption via matrix-rust-sdk FFI bindings, native background location streaming, and Matrix Push Gateway integration.*

- [ ] **Native `matrix-rust-sdk` FFI Bindings** *(Stubbed)*
  - **Details**: `MatrixRustSdkBinding` defines a Dart abstraction interface with conditional FFI loading, but native Rust symbols are not bound and the Dart fallback uses plain Base64 encoding (not real Olm/Megolm E2EE).
  - **Target Files**: `lib/services/matrix_rust_sdk_binding.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/matrix_rust_sdk_test.dart`

- [ ] **Background Location Streaming & Matrix Push Gateway** *(Simulated)*
  - **Details**: `BackgroundStreamingService` simulates periodic GPS drift on a `Timer` (no real device GPS plugin integrated) and registers a Matrix Push Gateway pusher (`/_matrix/client/v3/pushers/set`).
  - **Target Files**: `lib/services/background_streaming_service.dart`, `android/app/src/main/AndroidManifest.xml`
  - **Test Target**: `test/background_streaming_test.dart`

---

### Phase 8: Advanced Driver Safety, Liability & Social Dynamics
*Focus: Detour thresholds, objective seat capping rules, driver credential attestation, child equipment verification, and emergency route transfers.*

- [x] **Route Impact Preview & Detour Thresholds (US-208)**
  - **Details**: Pre-calculate pickup route time/distance delta before driver confirmation; enforce driver-configured maximum detour threshold (e.g. max +15 min detour).
  - **User Stories**: US-208
  - **Target Files**: `lib/services/route_optimizer_service.dart`, `lib/screens/schedule_screen.dart`
  - **Test Target**: `test/route_optimizer_service_test.dart`

- [x] **Automated Seat Allocation Rules & Objective Capping (US-209)**
  - **Details**: Support passenger ride requests and driver claiming workflow; close passenger signups automatically when vehicle capacity limits are reached.
  - **User Stories**: US-209
  - **Target Files**: `lib/screens/schedule_screen.dart`, `lib/models/models.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Driver License, Insurance & Liability Attestation (US-210)**
  - **Details**: Optional profile storage for driver license, active insurance attestation, and annual organization liability confirmation.
  - **User Stories**: US-210
  - **Target Files**: `lib/models/models.dart`, `lib/screens/settings_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Booster Seat & Safety Equipment Verification (US-211)**
  - **Details**: Match child safety seat requirements (booster/rear-facing) against vehicle equipment capabilities specified by the driver before approving signups.
  - **User Stories**: US-211
  - **Target Files**: `lib/screens/schedule_screen.dart`, `lib/models/models.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Pickup & Drop-off Handoff Verification (US-212)**
  - **Details**: Optional PIN verification for child handoffs at pickup and destination delivery acknowledgment upon parent request.
  - **User Stories**: US-212
  - **Target Files**: `lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/user_stories_test.dart`

- [x] **Emergency Route Handoff & Segment Transfer Protocol (US-213)**
  - **Details**: Transfer active or upcoming route segments between verified circle drivers during vehicle breakdown or emergency re-routing.
  - **User Stories**: US-213
  - **Target Files**: `lib/services/matrix_service.dart`, `lib/screens/active_route_screen.dart`
  - **Test Target**: `test/user_stories_test.dart`

---

### Phase 9: Matrix Login & Security Key Verification
*Focus: Modernized Element/Cinny login, homeserver auto-discovery, Matrix Secret Storage (SSSS / MSC1946 / MSC2366), cross-signing device verification, and session trust management.*

- [x] **Cinny/Element-Aligned Login & Homeserver Discovery**
  - **Details**: Pure Matrix ID host and port preservation (`@alice:domain:port` -> `https://domain:port`), homeserver well-known auto-discovery, custom homeserver toggle, debounced dynamic login flow detection (`m.login.password`, `m.login.sso`), clean inputs without prefilled credentials, and SSO identity provider buttons.
  - **User Stories**: US-401
  - **Target Files**: `lib/screens/login_screen.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/login_screen_test.dart`, `test/matrix_service_test.dart`

- [x] **Matrix Secret Storage (SSSS) Cryptographic Primitives (`MatrixSecretStorage`)**
  - **Details**: Matrix Cryptographic Key Representation Base58 recovery key encoding/decoding (35 bytes = `0x8B 0x01` + 32-byte key + XOR parity = 48 chars in 12 groups of 4), whitespace stripping, PBKDF2-HMAC-SHA512 passphrase key derivation (UTF-8 salt, offloaded via Flutter `compute`), AES-256-CTR and HMAC-SHA256 MAC verification in constant time, and MSC1946 secret payload decryption.
  - **User Stories**: US-405
  - **Target Files**: `lib/services/matrix_ssss.dart`
  - **Test Target**: `test/matrix_ssss_test.dart`

- [x] **Device Key Generation, Canonical JSON & Cross-Signing Upload**
  - **Details**: Ed25519 and Curve25519 device key generation, secure persistence in `flutter_secure_storage` (`DeviceKeyStore`), canonical JSON normalization, real device keys publishing to `/_matrix/client/v3/keys/upload`, cross-signing self-signing key decryption, and dual signature upload to `/_matrix/client/v3/keys/signatures/upload`.
  - **User Stories**: US-405
  - **Target Files**: `lib/services/matrix_device_keys.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/matrix_device_keys_test.dart`, `test/matrix_service_test.dart`

- [x] **Element-Style Device Verification & Session Management UI**
  - **Details**: Unverified session warning banner, single "Security Key" modal supporting both 48-character recovery keys and passphrases with inline error guidance, visual trust shields (verified green, unverified amber, blocked red), formatted 4-character Ed25519 key fingerprints, session renaming, confirmation dialogs for device logout/signout, and persistent device blocking with prior state restoration upon unblock.
  - **User Stories**: US-405
  - **Target Files**: `lib/screens/settings_screen.dart`, `lib/services/matrix_service.dart`
  - **Test Target**: `test/settings_device_verification_test.dart`, `test/matrix_service_test.dart`

---

## 🧪 Summary of Automated Test Suite

| Test File | Covered Functionality | Test Count / Status |
| :--- | :--- | :--- |
| `test/database_service_test.dart` | SQLite schema, tables, CRUD, cascading deletes, offline queueing, logout cleanup | **Passed** |
| `test/ical_parser_service_test.dart` | RFC 5545 feed parsing, VEVENT extraction, recurrence expansion | **Passed** |
| `test/route_optimizer_service_test.dart` | Haversine distance, greedy TSP solver, departure ETA offset calculation | **Passed** |
| `test/matrix_service_test.dart` | Discovery, authentication, sync loop, device keys upload, SSSS verification, cross-signing signature upload, delay alerts, custom events | **Passed** |
| `test/user_stories_test.dart` | Comprehensive coverage for US-101 through US-404, dual-role scenarios C-1–C-5 | **Passed** |
| `test/widgets_test.dart` | Material 3 widgets (`EmptyStateWidget`, `OnboardingScreen`) | **Passed** |
| `test/app_info_test.dart` | Compile-time `--dart-define` metadata & `AboutAppDialog` rendering | **Passed** |
| `test/matrix_rust_sdk_test.dart` | Native matrix-rust-sdk FFI binding initialization, session, & key encryption | **Passed** |
| `test/background_streaming_test.dart` | Background location streaming, Push Gateway pusher setup & high priority alerts | **Passed** |
| `test/active_route_screen_test.dart` | Active route empty state, missing coordinates banner, TSP waypoint rendering, PIN verification handoff check-ins | **Passed** |
| `test/matrix_ssss_test.dart` | SSSS Base58 recovery key codec (48-char), PBKDF2 passphrase derivation, key MAC check, AES-CTR/HMAC secret decryption | **Passed** |
| `test/matrix_device_keys_test.dart` | Ed25519/X25519 key derivation, canonical JSON normalization, signing, `DeviceKeyStore` secure persistence | **Passed** |
| `test/settings_device_verification_test.dart` | Settings unverified banner, Element-style Security Key dialog, trust shields, device block/unblock, logout confirmation | **Passed** |
| `test/login_screen_test.dart` | Clean inputs, Matrix ID host:port detection, custom homeserver toggle, SSO provider list, debounced flow status | **Passed** |
| `test/schedule_screen_test.dart` | Seat capacity blocking (US-206), custom handoff PIN validation (US-212), driver Matrix signup dispatch (US-201), urgent alert banner (US-311) | **Passed** |

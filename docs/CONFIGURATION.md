# Application Configuration Architecture & Material Design 3 System

This document describes the application configuration settings, user preferences, profile management, family group configuration, carpool group administration, and the Material Design 3 architecture in **Carpool Coordinator**.

---

## Material Design 3 Architecture

The application UI utilizes Flutter **Material Design 3** (`useMaterial3: true`) targeting **Android** and **Web** in Phase 1 (with platform-neutral shared code ready for future Apple iOS/macOS targets).

* **Root Configuration (`lib/main.dart`)**: Wraps the app in `MultiProvider` and renders `CarpoolApp` with `MaterialApp` configured with Light and Dark `ThemeData` (`useMaterial3: true`, `ColorScheme.fromSeed(seedColor: Color(0xFF1D4ED8))`) and reactive Light/Dark theme switching powered by `MatrixSessionService`.
* **Material 3 Components**:
  * `NavigationBar` for bottom tab navigation across Schedule, Circles, Active Route, and Settings screens.
  * `Card` & `ListTile` for structured presentation in schedules, circles, device lists, and settings.
  * `TextField` with Material outlined borders and prefix icons (`dns`, `person`, `lock`, `email`, `home`, `phone`, etc.).
  * `ElevatedButton`, `OutlinedButton`, `TextButton`, `FilledButton`, and `IconButton.filled` with vector icons.
  * `Chip`, `ChoiceChip`, and `FilterChip` for interactive filters, role selections, and signup toggles.
  * `SegmentedButton` for single-choice system toggles (Light/Dark theme, Notification Sounds, Parent/Child family invite role).
  * `EmptyStateWidget` for clear placeholders when lists are empty.

---

## 1. System Configuration

System preferences and Matrix session state are split between `MatrixSdkDatabase` (managed by `matrix.Client` / `MatrixSessionService`) and `DatabaseService` (`local_settings` SQLite table).

### Matrix Login & Session State
- **Managed By**: `MatrixSessionService` (`lib/services/matrix_session_service.dart`) and `MatrixVerificationService` (`lib/services/matrix_verification_service.dart`), backed by `MatrixSdkDatabase` (`sqflite` on native, `IndexedDB` on Web).
- **Behavior**:
  - Supports homeserver auto-discovery (`/.well-known/matrix/client`), password login (`m.login.password`), and federated SSO (`m.login.sso` via `SsoRedirectHelper`).
  - Logging out shows a confirmation dialog and calls `MatrixSessionService.logout()`, which invokes `gateway.logout()` (`POST /_matrix/client/v3/logout` + SDK store/crypto wipe) and `DatabaseService.purgeAllData()` (clearing all cached tables, `consented_pii_cache`, `cached_pending_events`, and `local_settings`).
  - On next login, `MatrixSessionService` restores `org.carpool.user_settings`, while `MatrixSdkDatabase`, Key Backup (`m.megolm_backup.v1` when unlocked), and live `/sync` restore Spaces, Family profiles, Circles, schedules, signups, and chat.

### Notification Sound
- **Settings Key**: `notification_sound` (cached locally in `local_settings`, synced per-user in Matrix account data `org.carpool.user_settings`)
- **Values**: `'Default'`, `'Chime'`, or `'Mute'`
- **Behavior**: Persisted in Matrix account data so it follows the user across devices and is restored after logout/re-login.

### Theme Mode (Light / Dark Only)
- **Settings Key**: `theme_mode` (cached locally in `local_settings`, synced per-user in Matrix account data `org.carpool.user_settings`)
- **Values**: `'light' | 'dark'`
- **Behavior**: Switches `MaterialApp.themeMode` between `ThemeMode.light` and `ThemeMode.dark` reactively via `MatrixSessionService` (`SettingsScreen` uses a 2-segment `SegmentedButton<String>`). System-following and additional theme modes are not implemented.

---

## 2. Profile Configuration

Profile settings configure user roles and household identity within the user's private Family Room.

### Multi-Select Roles
- **Available Roles** (selectable in `SettingsScreen`):
  - `Parent`: Enables creation and management of Family Spaces/Rooms, household member profiles, and outgoing PII consent grants.
  - `Driver`: Marks an adult family member as eligible for driving signups and route generation.
  - `Participant`: Indicates participation in carpool pickup/dropoff schedules.
- **Encrypted Family Profile Synchronization**:
  - Profile updates are saved to `cached_families` / `cached_family_members` and emitted via `CarpoolMatrixService.saveFamilyProfile()` as an **encrypted non-state timeline event** (`org.carpool.family.profile`) inside the private E2EE **Family Room** (`org.carpool.family_room`).
  - PII is **never** written to Matrix state events or broadcast to Organization Spaces or Circle rooms. When a family profile changes, `PiiConsentService.syncProfileEditsToActiveGrants()` pushes updated consented fields to active per-driver `org.carpool.pii_grant` rooms.

---

## 3. Family Group Configuration

Family group configuration allows parents to organize household details, invite co-parents or children, and manage household members.

### Family Space, Family Room & Members
- **Family Space & Room**: Parents create or sync an `invite`-only **Family Space** (`org.carpool.family_space`) and E2EE **Family Room** (`org.carpool.family_room`) from `SettingsScreen` (`CarpoolMatrixService.createOrGetFamilySpace`).
- **Co-Parents & Children**: Parents are invited at power level `100`; children with their own Matrix logins are invited at power level `0` strictly to the Family Space and Family Room — children are **never** invited to the parent-only Grants Subspace (`org.carpool.family_grants_space`).
- **Family Name & Members**:
  - Parents edit the family name, home address, and household members (`adults`, `children`, `can_drive`, `email`, `phone`, `emergency_contact`, optional `member_matrix_id`).
  - Single-adult households are fully supported as a minimum valid family unit.
  - Member changes are stored locally in `cached_families` / `cached_family_members` (keyed by `family_room_id`) and synced to co-parents via encrypted `org.carpool.family.profile` timeline events.

---

## 4. Carpool Group Configuration

Carpool Groups (**Organizations** and **Carpool Circles**) facilitate shared transportation coordination across families without exposing household PII.

### Group Creation & Space Hierarchy
- **Organizations (Spaces)**: Activity coordinators or parents create `m.space` rooms tagged with `org.carpool.room_type: org.carpool.organization` and `join_rules: knock` (supporting both direct invitations and `matrix.to`/QR knock requests with a moderator approval queue in `CirclesScreen`).
- **Carpool Circles (Child Rooms)**: E2EE child rooms (`m.space.child`, `org.carpool.circle`) with `join_rules: restricted` (membership gated on the parent Organization Space).

### iCal Event Sources (Mobile & Web)
- **Event Sources**: Organizations attach a primary `.ics` feed URL (`ical_feed_url`, stored in `org.carpool.organization` and `org.carpool.schedules`).
- **Web & On-Demand Sync**:
  - **Manual `.ics` File Upload**: `CirclesScreen` supports picking a local `.ics` file (`file_picker ^13.6.3`) and parsing it via `IcalParserService.parseIcalContent()`, bypassing browser CORS restrictions.
  - **On-Demand URL Sync**: Fetches the configured `.ics` URL directly; if CORS or HTTP fails (`IcalCorsBlockedException`), the UI prompts the user to upload a downloaded `.ics` file instead.
  - Coordinators (PL ≥ 50) publish updated schedules to `org.carpool.schedules` in the Org Space, propagating in real time via `/sync`.

### Family Participants, Driver Pool & Per-Child PII Consent
- **Family Invitations & Knock Approvals**: Coordinators can invite families directly (`matrix.to` links, `mailto:` links, or direct Matrix ID invite) or approve/reject pending `knock` requests in `CirclesScreen`.
- **Participant Assignment**: Parents assign specific children (`org.carpool.org_participants`) to specific Circles.
- **Driver Volunteering & Consent**: Any Circle member can volunteer to drive (`org.carpool.circle.drivers` at PL 0). Parents control per-child disclosure of `address_coords`, `medical_notes`, and `emergency_contact` per `(circle, driver)` via `PiiConsentSheet`.

---

## Summary Table

| Category | Option | Stored In | Matrix Sync Mechanism | Permission Requirement |
| :--- | :--- | :--- | :--- | :--- |
| **System** | Matrix Session & Discovery | `MatrixSdkDatabase` | SDK Login & `/sync` | Any logged-in user |
| **System** | Notification Sound | `local_settings`, Account Data | `org.carpool.user_settings` | Any logged-in user |
| **System** | Theme Mode (`light` / `dark`) | `local_settings`, Account Data | `org.carpool.user_settings` | Any logged-in user |
| **Profile** | Multi-Select Roles | `cached_family_members` | Encrypted `org.carpool.family.profile` (Family Room) | Family Parent (PL 100) |
| **Family Group** | Family Space, Name & Members | `cached_families`, `cached_family_members` | `org.carpool.family_space`, `org.carpool.family_room`, `org.carpool.family.profile` | Family Parent (PL 100) |
| **Privacy** | Per-Child PII Consent | `consented_pii_cache` (driver), Matrix Room | `org.carpool.family_grants_space`, encrypted `org.carpool.pii_grant` / `pii_revoke` | Family Parent (PL 100) |
| **Carpool Group** | Org Space & Circle Creation | `cached_organizations`, `cached_carpool_circles` | `m.space` (`knock`), `m.space.child` (`restricted`) | Org / Circle Creator or Moderator |
| **Carpool Group** | iCal Event Sources & Upload | `cached_schedules`, `local_ical_events` | `org.carpool.schedules` (PL ≥ 50), `org.carpool.ical_lock` (PL 0) | Coordinator (PL ≥ 50) to publish |
| **Carpool Group** | Participant Management | `cached_org_participants`, `cached_signups` | `org.carpool.org_participants`, `org.carpool.signup` | Any joined Circle member |

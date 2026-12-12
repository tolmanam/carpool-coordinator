# Carpool Coordinator - Matrix Edition

An elegant, **fully decentralized, zero-cloud-cost**, offline-first mobile app built with **Flutter** for self-organized families, teams, and schools to coordinate carpooling, tracking, and schedules with absolute privacy using **Matrix**.

---

## 📸 Application Screenshots

| **Matrix Authentication & SSO** | **Schedule & Local Signups** |
| :---: | :---: |
| ![Login Screen](docs/screenshots/01_login.png) | ![Schedule Screen](docs/screenshots/02_schedule.png) |
| *Sign in with Matrix homeserver credentials or OIDC SSO* | *View synced iCal commutes, register to ride or drive* |

| **E2EE Family Circles** | **Active TSP Route & Dynamic Tracking** |
| :---: | :---: |
| ![Circles Screen](docs/screenshots/03_circles.png) | ![Active Route Screen](docs/screenshots/04_active_route.png) |
| *Manage Megolm v1 E2EE encrypted rooms & iCal feeds* | *TSP optimized waypoint pickup routes & delay alerts* |

---

## ⚡ Quick Start Guide

### Prerequisites
* **Flutter SDK**: v3.41+ (channel stable)
* **Dart SDK**: v3.11+
* **Java Development Kit (JDK)**: JDK 17 (for local Android builds)
* **Android SDK / Android Studio**: (required for running on Android emulator or native device builds)

---

### 🚀 Getting Started in 3 Steps

#### 1. Clone the Repository & Get Flutter Dependencies
```bash
git clone https://github.com/carpool-coordinator/carpool-coordinator.git
cd carpool-coordinator
flutter pub get
```

#### 2. Run Quality Checks & Unit Tests
Run Flutter unit and widget tests:
```bash
flutter test
```

#### 3. Launch the Application
Run the app on a connected Android device, emulator, or Linux desktop:
```bash
# Run on connected mobile device or emulator
flutter run

# Run on Linux desktop
flutter run -d linux
```

---

## 🚀 Key Advantages of the Matrix Paradigm

* **Zero Hosting Costs**: Eliminates backends, servers, and central databases. The application runs entirely on your phone (client-side), storing decentralized states and messages directly inside **Matrix rooms**.
* **Absolute Privacy**: Relies on Matrix's native **End-to-End Encryption (E2EE)** (Olm/Megolm) to encrypt children's names, home addresses, coordinates, and schedules, keeping them entirely invisible to homeserver admins.
* **No Separate Identity Provider**: Uses standard Matrix accounts (e.g., from matrix.org or self-hosted servers) for instant secure authentication.
* **Local-First & Offline Tolerant**: Clients function offline seamlessly using a local `sqflite` SQLite database, updating coordinates and schedules automatically when a network connection is resumed.

---

## 🛠️ Main Features

1. **Decentralized Matrix Authentication**
   * Instant sign-in using any standard Matrix homeserver credential or federated SSO / OIDC login.
2. **Local-First iCal Parser**
   * Client-side iCalendar (`.ics`) loader fetches school or activity calendars, parsing them directly into your local offline index.
3. **Decentralized Hierarchy & Group Management**
   * Support for Family groups (adults, kids, drivers; as small as 1 adult), Organizations (Matrix Spaces tagged with shared schedules/iCal feeds), and overlapping Carpool Circles as subdivisions under Organizations.
   * Built-in group chat for Families, Organizations, and Carpool Circles directly over Matrix rooms (`m.room.message`).
4. **Client-Side Route Calculations**
   * Runs local Traveling Salesperson Problem (TSP) algorithms directly on the driver's phone to plan the fastest pickup route and generate scheduled pickup ETAs.
5. **Real-Time Tracking & Delay Warnings**
   * Streams ephemeral GPS positions directly into Matrix rooms during active carpools, calculating dynamic arrival times and dispatching immediate room alerts (`org.carpool.alert`) if running behind schedule (>5 minutes).
6. **Driver Replacement & Participant Cancellation**
   * Allows drivers to request replacements or unassign themselves in emergencies and enables parents to cancel/opt out child rides dynamically.

---

## 📁 Project Structure

* `/lib/` - Flutter application source code.
  * `main.dart` - App entry point with Material Design 3 theme configuration and Provider setup.
  * `models/` - Data models (`Family`, `FamilyMember`, `Schedule`, `Signup`, `LocalIcalEvent`, `RouteWaypoint`).
  * `screens/` - UI screens (`LoginScreen`, `MainTabScreen`, `ScheduleScreen`, `CirclesScreen`, `ActiveRouteScreen`, `SettingsScreen`, `OnboardingScreen`).
  * `services/` - Core logic services (`DatabaseService` for SQLite, `MatrixService` for Matrix state, `MatrixSecretStorage` / `MatrixRecoveryKey` for SSSS / MSC1946 recovery & decryption, `MatrixDeviceKeys` for Ed25519/X25519 keys & signing, `IcalParserService`, `RouteOptimizerService`).
  * `widgets/` - Reusable UI components (`EmptyStateWidget`, `AboutAppDialog`).
* `/test/` - Flutter unit and widget tests (`database_service_test.dart`, `ical_parser_service_test.dart`, `route_optimizer_service_test.dart`, `widgets_test.dart`, `user_stories_test.dart`, `matrix_service_test.dart`, `matrix_ssss_test.dart`, `matrix_device_keys_test.dart`, `settings_device_verification_test.dart`, `login_screen_test.dart`, `active_route_screen_test.dart`).
* `/docs/` - Architecture documentation, roadmap (`docs/ROADMAP.md`), user stories (`docs/USER_STORIES.md`), and application screenshots (`docs/screenshots/`).

---

## 📱 Building & Testing the Android APK

### Automated GitLab CI & GitHub Actions CD
1. **GitLab CI Pipeline**: Automated build pipeline configured in `.gitlab-ci.yml` runs `flutter test` and compiles `app-release.apk` build artifacts on push.
2. **Trigger Manual Build**: Navigate to **Actions** -> **CD - Build Android APK** -> **Run workflow** in GitHub.
3. **Release Tag Build**: Push a git release tag starting with `v` (e.g. `git tag v1.0.0 && git push origin v1.0.0`).
4. **Download APK**: Download `app-release.apk` directly from published release assets or workflow artifacts.

### Local Release APK Build
```bash
flutter build apk --release
```
The generated APK will be located at `build/app/outputs/flutter-apk/app-release.apk`.

---

## 🗺️ Roadmap & Future Enhancements

For a detailed technical breakdown of deliverable features, user story mappings, and test status across all project phases, see the [Detailed Technical Roadmap (`docs/ROADMAP.md`)](docs/ROADMAP.md).

- [x] **Phase 1: Flutter Rework & Local Storage**
  - Migrated core application architecture to Flutter and Dart using Provider and `sqflite`.
- [x] **Phase 2: Local iCal Parser & TSP Route Optimizer**
  - RFC 5545 iCal feed parser and greedy Traveling Salesperson Problem (TSP) route optimizer with Haversine distance.
- [x] **Phase 3: User Stories & Test Coverage**
  - Added unit/widget tests for all user stories including driver replacements and participant cancellations.
- [x] **Phase 4: Native Matrix SDK Bindings (E2EE Megolm)**
  - Implemented `MatrixRustSdkBinding` architecture with graceful REST fallback and Web FFI conditional loading.
- [x] **Phase 5: Background Location Streaming & Push Notifications**
  - Implemented `BackgroundStreamingService` with simulated GPS progression and Matrix Push Gateway pusher registration.
- [x] **Phase 6: Advanced Family Administration & Privacy Enhancements**
  - **Co-Parenting Support**: Multi-household schedule-dependent pickup addresses and custody schedule route integration (US-108).
  - **Location Privacy Controls**: Data minimization restricting exact child coordinate exposure exclusively to assigned drivers during active commutes (US-109).
  - **Child Safety & Medical Attributes**: Booster/car seat indicators and emergency medical/allergy notes visible on driver route interface (US-110).
  - **Hand-off Verification**: Real-time arrival/pickup check-in confirmations and status broadcasts (US-111).
  - **Delegated Helpers**: Scoped temporary driver access for babysitters and grandparents without family admin permissions (US-112).
  - **Schedule Conflict Detection**: Automatic conflict highlighting across overlapping multi-child circles (US-113).
- [x] **Phase 7: Advanced Driver Safety, Liability & Social Dynamics**
  - Pre-drive route impact preview and max detour threshold calculation (US-208).
  - Priority seat allocation rules and objective capacity capping (US-209).
  - Driver credential storage (license & insurance attestation) and organization liability agreement (US-210).
  - Child safety seat / equipment verification matching (US-211).
  - Secure pickup and drop-off child handoff verification with parent PIN (US-212).
  - Emergency route handoff and passenger segment transfer protocol (US-213).
- [x] **Phase 8: Organization Coordinator Tools & Zero-Backend Delegation**
  - Self-service onboarding via QR / `matrix.to` invite links and complete data offboarding (US-306).
  - Space-wide selective address disclosure policy enforcement (US-307).
  - Special equipment and booster seat tracking per ride signup (US-308).
  - Multi-calendar feeds and urgent alert / schedule announcements (US-309, US-311).
  - Driver-scoped emergency contact and medical allergy notes access (US-310).
  - Verifiable commute attendance and check-in headcount tracking (US-312).
  - Matrix room power level leadership handoff and co-coordinator delegation (US-313).
- [x] **Phase 9: Matrix Login & Security Key Verification**
  - **Cinny & Element Aligned Login**: Automatic homeserver discovery preserving host and port (`@alice:synapse.local:8448` -> `https://synapse.local:8448`), custom homeserver toggle, debounced dynamic login flow discovery (`m.login.password`, `m.login.sso`), and SSO identity provider buttons.
  - **Cryptographic Device Verification**: Real Matrix Secret Storage (SSSS, MSC1946 / MSC2366) supporting standard 48-character Base58 recovery keys and PBKDF2-HMAC-SHA512 passphrase derivation via `compute`.
  - **Cross-Signing & Signature Upload**: Decryption of `m.cross_signing.self_signing`, Ed25519 self-signing and master key signatures uploaded to `/_matrix/client/v3/keys/signatures/upload`.
  - **Device & Session Management**: Element-style session list with visual trust shields (verified green, unverified amber, blocked red), formatted Ed25519 fingerprints, rename/logout device dialogs, and persistent device blocking with state restoration.


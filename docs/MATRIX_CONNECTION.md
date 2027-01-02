# Matrix Connection & Lifecycle Specification - Carpool Coordinator

This document defines how **Carpool Coordinator** connects to, synchronizes with, secures, and recovers state from federated Matrix homeservers using the Dart/Flutter Matrix SDK.

---

## 1. Matrix SDK & Cryptographic Stack

Carpool Coordinator uses the official Dart Matrix SDK and Vodozemac cryptographic bindings rather than custom HTTP/crypto implementations:

- **`matrix ^21.0.0`**: Homeserver discovery, login/logout, `/sync` loop, exponential backoff, `429`/`401` handling, room/Space management, account data, SSSS, cross-signing, SAS verification, and Megolm Key Backup (`m.megolm_backup.v1`).
- **`flutter_vodozemac ^0.10.0`** (native) & **`vodozemac ^0.10.0`** (Web WASM / shared bindings): Rust-backed Olm and Megolm cryptographic operations.
- **Platform-Neutral Gateway (`MatrixGateway` / `SdkMatrixGateway`)**: `lib/services/matrix_gateway.dart` wraps `matrix.Client` behind an abstract interface so domain services (`MatrixSessionService`, `MatrixVerificationService`, `CarpoolMatrixService`, `PiiConsentService`, `ActiveRouteRoomService`) remain platform-neutral and testable without live network calls.

---

## 2. Platform Initialization, `MatrixSdkDatabase` & Web WASM

Platform startup is handled by `lib/services/matrix_client_factory.dart` using conditional imports with **zero `dart:io` imports in shared code** (keeping Apple iOS/macOS readiness intact alongside Android and Web):

1. **Guarded Vodozemac Initialization (`if (!vod.isInitialized())`)**:
   - **Native (`matrix_client_factory_native.dart`)**: Calls `fvod.init()` via `flutter_vodozemac` (Android now; iOS/macOS SPM-ready).
   - **Web (`matrix_client_factory_web.dart`)**: Calls `vod.init(wasmPath: './pkg/')` directly via `package:vodozemac` (avoiding `dart:io`), loading the compiled Vodozemac WASM/JS bundle from `web/pkg/`.
   - **CI Web WASM Packaging**: `.github/workflows/deploy_web.yml` reads the locked `vodozemac` version from `pubspec.lock`, downloads `vodozemac-web.zip` from `famedly/dart-vodozemac` releases, verifies its `SHA256SUMS` checksum, and extracts it into `web/pkg/` before running `flutter build web --release`.
2. **`MatrixSdkDatabase` (`carpool_matrix`)**:
   - **Native**: Opens SQLite at `<ApplicationSupportDirectory>/matrix_sdk.db` via `sqflite` and passes it to `MatrixSdkDatabase.init('carpool_matrix', database: db)`.
   - **Web**: Calls `MatrixSdkDatabase.init('carpool_matrix')`, backed by browser `IndexedDB`.
   - Stores Matrix session credentials, Spaces, rooms, timelines, account data, Olm/Megolm sessions, cross-signing trust, Key Backup state, and verification state.
3. **Client Construction**:
   - `createMatrixClient` creates `matrix.Client('CarpoolCoordinator', database: database, shareKeysWith: ShareKeysWith.crossVerifiedIfEnabled)`.

---

## 3. Homeserver Discovery, Authentication & Session Lifecycle

Managed by `MatrixSessionService` (`lib/services/matrix_session_service.dart`) and `SsoRedirectHelper` (`lib/services/sso_redirect_helper.dart`):

1. **Homeserver Discovery (`parseHomeserverDomain` & `discoverHomeserver`)**:
   - Extracts the domain (preserving `:port` when present, e.g., `@alice:example.org:8448`) and delegates `.well-known/matrix/client` resolution and `/_matrix/client/versions` validation to `matrix.Client.checkHomeserver()`.
2. **Authentication Flows (`getLoginFlows`, `login`, `loginWithToken`)**:
   - Queries `/_matrix/client/v3/login` flows (`m.login.password`, `m.login.sso`, and SSO identity providers).
   - **Password Login**: Authenticates via `client.login(LoginType.mLoginPassword, ...)` with device display name `'Carpool Coordinator App'`.
   - **SSO / OIDC Login**: Builds the `/_matrix/client/v3/login/sso/redirect` URL using `UriSsoRedirectHelper` (`Uri.base` on Web, `https://carpool.app/sso/callback` on mobile) and extracts `loginToken` for `LoginType.mLoginToken`.
3. **Sync Loop, Backoff & Token Invalidation**:
   - The SDK continuously runs `/_matrix/client/v3/sync`, handles exponential backoff on transient failures, honors `429 M_LIMIT_EXCEEDED` (`retry_after_ms`), and emits `SyncStatus` updates observed by `MatrixSessionService`.
   - On `401 M_UNKNOWN_TOKEN` or explicit logout, session credentials are cleared.
4. **Cross-Device Preferences (`org.carpool.user_settings`)**:
   - `theme_mode` (`'light' | 'dark'`) and `notification_sound` (`'Default' | 'Chime' | 'Mute'`) are cached in `DatabaseService` (`local_settings`) and synced per-user via Matrix account data (`org.carpool.user_settings`).
5. **Logout (`MatrixSessionService.logout`)**:
   - Calls `gateway.logout()` (`POST /_matrix/client/v3/logout` and SDK database/crypto cleanup), then calls `dbService.purgeAllData()` (clearing all cached tables, `consented_pii_cache`, `cached_pending_events`, and `local_settings`) and resets in-memory session state.

---

## 4. Device Verification, Key Backup & Verified-Device-Only Policy

Managed by `MatrixVerificationService` (`lib/services/matrix_verification_service.dart`) and `SdkMatrixGateway`:

1. **SSSS Unlock & Server-Side Key Backup (`m.megolm_backup.v1`)**:
   - `unlockSsssAndRestoreBackup(keyOrPassphrase)` unlocks Matrix Secret Storage (`encryption.ssss`) using a 48-character Base58 Security Key or recovery passphrase.
   - Handles SSSS keys that omit optional `iv`/`mac` metadata fields by deriving the raw key (Base58 decode or `client.nativeImplementations.keyFromPassphrase`) and verifying decryption/MAC against stored SSSS secrets before caching keys.
   - Restores Megolm room keys from server-side Key Backup (`encryption.keyManager.loadAllKeys()`) so new logins and cleared Web `IndexedDB` stores recover encrypted Family profiles, PII grants, and chat history.
2. **Interactive Emoji Verification (SAS)**:
   - Supports initiating (`startEmojiVerification`), accepting/confirming (`confirmEmojiMatch`), and canceling (`cancelVerification`) interactive SAS emoji sessions across devices, plus listening to incoming verification requests.
3. **SDK-Backed Device Trust & Lifecycle**:
   - Device trust (`Verified`, `Unverified`, `Blocked`) is derived strictly from SDK cross-signing and crypto state (`deviceKey.verified`, `deviceKey.blocked`) — never from local `SharedPreferences` flags.
   - `setDeviceBlocked(deviceId, blocked)` sets the real SDK `blocked` flag on `DeviceKeys` so blocked devices stop receiving Megolm keys.
   - Supports renaming devices (`updateDevice`) and signing out/deleting devices (`deleteDevice`); deleting the current device triggers full local data purge and logout.
4. **Verified-Devices-Only Encryption Policy**:
   - Sensitive rooms (**PII Grant rooms** `org.carpool.pii_grant` and **Active Route GPS rooms** `org.carpool.route_gps_room`) are created with `enableEncryption: true`, `verifiedDevicesOnly: true`, `org.carpool.encryption_policy: { "verified_devices_only": true }`, and `m.room.history_visibility: "joined"`.
   - `SdkMatrixGateway.sendTimelineEvent(..., requireVerifiedDevicesOnly: true)` serializes all outgoing sends (`_sendChain`), verifies every joined recipient has at least one verified unblocked device (`hasVerifiedDevice`), temporarily switches `client.shareKeysWith = ShareKeysWith.verifiedOnly`, and calls `room.sendEvent(..., displayPendingEvent: false)` so encryption/trust errors throw loudly rather than creating unencrypted placeholders or falling back to plaintext.

---

## 5. Active Drive Dead-Zone Queueing (`ActiveDriveOutbox`)

Legacy `_isOffline` demo/test mode has been removed. General Matrix state and chat rely on the SDK's `/sync` loop and `MatrixSdkDatabase`. Focused offline resilience (**US-207**) is implemented for Active Drive telemetry via `ActiveDriveOutbox` (`lib/services/active_drive_outbox.dart`):

1. **Scoped Queueing (`cached_pending_events`)**:
   - During cellular dead zones, `ActiveRouteRoomService` enqueues failed `org.carpool.location` events (targeting the scoped `org.carpool.route_gps_room`) and Active Drive `org.carpool.checkin` / `org.carpool.alert` events (targeting the Circle room) into `cached_pending_events` with `id`, `event_type`, `room_id`, `schedule_id`, `payload_json`, and `created_at`.
   - Note: `ActiveRouteRoomService.sendRouteLocation()` refuses to queue if the room is not `org.carpool.route_gps_room`, is unencrypted, is already completed (`deactivateRoom`), or if a joined recipient's cached trust status shows no verified device.
2. **Idempotent FIFO Flush on Reconnect**:
   - On `gateway.syncCompleted` (or explicit `flush()`), `ActiveDriveOutbox` replays queued rows in strict `created_at ASC` order, passing each row's unique `id` as the Matrix `txnId` (`PUT /_matrix/client/v3/rooms/{roomId}/send/{eventType}/{txnId}`) so retries are idempotent.
   - Permanent rejections (`M_FORBIDDEN`, unverified recipient, unencrypted room, unknown or deactivated room) delete the row; transient network errors stop the loop to preserve FIFO ordering until the next sync.

---

## 6. Deferred Platform & Push Features

The following capabilities are **deferred / not yet implemented**:
- **Background OS Push Notifications**: Matrix Push Gateway integration (FCM/APNs via Sygnal or UnifiedPush) is not implemented in Phase 1; updates arrive in real time while the app's SDK `/sync` loop is active.
- **Native OS Background Scheduler**: Periodic background iCal sync (`workmanager` / `BGTaskScheduler`) is deferred; `org.carpool.ical_lock` coordinates on-demand syncs in the foreground.

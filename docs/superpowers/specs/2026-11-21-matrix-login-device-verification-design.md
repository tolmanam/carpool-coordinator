# Design Document: Matrix Login & Security Key Device Verification

## 1. Intent & Context
The Carpool Coordinator app uses Matrix for decentralized, end-to-end encrypted communication and trip coordination. Currently:
- The login screen presents hardcoded mock credentials (`@alice:matrix.org` / `password123`), lacks homeserver auto-discovery, and offers a clunky SSO token dialog.
- Device verification and trust is non-functional: it simply toggles a string in local `SharedPreferences` without implementing Matrix cryptographic verification, leaving sessions without true end-to-end trust or session management.

This feature modernizes the login flow and implements authentic **Matrix Security Key / Recovery Passphrase** verification and session management matching patterns in **Cinny** and **Element**.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Cinny/Element-Aligned Login**:
  - Auto-discover homeserver base URL from full Matrix IDs (`@alice:matrix.org` -> `matrix.org` -> `.well-known/matrix/client`).
  - Allow toggling between default homeserver (`matrix.org`) and custom homeservers.
  - Dynamically query and display supported `/_matrix/client/v3/login` flows:
    - Password login with clean inputs, validation, and password visibility toggle.
    - SSO identity provider buttons (Google, GitHub, GitLab, etc.) with a streamlined in-app authentication & token exchange modal.
  - Allow setting a custom initial device display name (defaults to platform name, e.g., "Carpool Coordinator").
  - Remove all pre-filled mock credentials from user-facing inputs.
- **Security Key / Passphrase Device Verification**:
  - Implement Matrix Secret Storage (SSSS / MSC1946 / MSC2366) and Cross-Signing trust model.
  - Prompt users with an **Unverified Session** banner when their current device is unverified.
  - Enable verifying the active session via Matrix standard Base58 Security Key (48 characters formatted in 12 groups of 4: Base58 of 35 bytes = `0x8B 0x01` + 32-byte key + XOR parity byte) or Recovery Passphrase.
  - Verify and cross-sign the current device, updating its cryptographic trust status.
- **Element/Cinny Session & Device Management**:
  - In Settings, display active sessions with device ID, name, last active IP/timestamp, and visual trust shields (verified green shield, unverified warning shield, blocked red shield).
  - Show formatted ed25519 cryptographic key fingerprints (e.g. `ABCD EFGH 1234 ...`).
  - Provide session actions: Verify Device (current device), View Fingerprint, Rename Device, Block/Unblock Device, and Revoke/Log Out Device.
- **Backward & Offline Compatibility**:
  - Maintain offline mode support for testing, air-gapped environments, and local demos.

### Non-Goals
- Full interactive SAS emoji verification (deferred to a follow-up phase per user request prioritizing Security Key/Passphrase).
- External OS deep-link registration (avoids platform-specific breakage; uses streamlined in-app token exchange).

### Anti-Goals
- Do not hardcode test accounts or passwords in production UI fields.
- Do not store unencrypted security keys or passphrases in persistent storage.
- Do not break existing SQLite database schemas or carpool circle events.

---

## 3. Approaches Considered

### Approach A: Integrated Matrix Cross-Signing & SSSS Secret Storage (Selected)
- Implement SSSS key derivation, secret storage account data resolution, and cross-signing device verification in `MatrixService`.
- Build an Element/Cinny-style login screen with dynamic flow detection and auto-discovery.
- Provide interactive dialogs for Security Key entry, formatted fingerprint inspection, session renaming, and revocation.
- *Pros*: Full fidelity with Matrix spec, matches Cinny/Element UX, robust offline and online behavior.
- *Cons*: Requires careful handling of key formatting and cryptographic verification states.

### Approach B: Minimal Local Passphrase Check
- Implement local passphrase hashing without Matrix SSSS account data or cross-signing signatures.
- *Pros*: Simpler code footprint.
- *Cons*: Does not comply with Matrix specs or match Cinny/Element functionality; fails against real Matrix homeservers.

### Approach C: Embedded External Webview Bridge
- Host Cinny/Element in a webview for login and verification.
- *Pros*: Reuses existing web code.
- *Cons*: Clunky mobile/desktop UX, breaks offline mode, high memory overhead, detached from Flutter theme.

**Decision**: Approach A was chosen by user confirmation.

---

## 4. Architectural & Implementation Details

### 4.1 Modernized Login Screen (`lib/screens/login_screen.dart`)
- **Homeserver Input & Auto-Discovery**:
  - Segmented toggle / selector: `Matrix.org` vs `Custom Server`.
  - When a user enters `@username:domain.tld`, the domain is parsed and verified via `MatrixService.discoverHomeserver`.
- **Dynamic Flows**:
  - Loads flows via `getLoginFlows`.
  - If `m.login.password` is available, shows clean username and password fields with empty initial values, proper label/hint text, and password show/hide toggle.
  - If `m.login.sso` is available, displays clean SSO provider buttons (e.g. "Continue with Google / GitHub / SSO") opening a streamlined dialog to complete authentication and submit the login token.
  - Device Display Name input (defaults to "Carpool Coordinator App").
  - Form validation with descriptive error dialogs/snackbars for network or credential failures.

### 4.2 Matrix Service, SSSS & Device Keys Architecture
- **Matrix Secret Storage (`lib/services/matrix_ssss.dart`)**:
  - Implements `MatrixRecoveryKey`: encodes and decodes the canonical Matrix Base58 recovery key representation (35 bytes: `0x8B 0x01` prefix + 32-byte key + XOR parity byte = 48 characters grouped in 12 blocks of 4), stripping all spaces and newlines.
  - Implements `MatrixSecretStorage`:
    - Derives 256-bit secret storage key from passphrase using PBKDF2-HMAC-SHA512 with UTF-8 encoded salt offloaded via Flutter's `compute` for web and native compatibility.
    - Validates key descriptions (`m.secret_storage.v1.aes-hmac-sha2`) against `iv` and `mac` using constant-time MAC comparison.
    - Decrypts MSC1946 account data (`m.cross_signing.self_signing` ciphertext inside `encrypted[keyId]`) using AES-256-CTR (128-bit counter) and HMAC-SHA256, returning the unpadded base64 Ed25519 self-signing seed.
    - Provides typed `MatrixSsssNotConfiguredException` when account data lacks default key metadata.
- **Matrix Device Keys & Canonical Signing (`lib/services/matrix_device_keys.dart`)**:
  - Implements `MatrixDeviceKeys`: generates and manages Ed25519 signing keys and Curve25519 identity keys.
  - Pluggable `DeviceKeyStore` interface with `FlutterSecureDeviceKeyStore` (backed by `flutter_secure_storage`) for production and `InMemoryDeviceKeyStore` for testing.
  - Normalizes payloads via Matrix canonical JSON (sorting keys and stripping `signatures` and `unsigned`), signing payloads asynchronously (`Future<Map<String, dynamic>> sign`).
- **Matrix Service Integration (`lib/services/matrix_service.dart`)**:
  - `uploadKeys()`: Loads or generates real Ed25519 and Curve25519 device keys from secure storage, signs device keys with Ed25519, and publishes to `/_matrix/client/v3/keys/upload`.
  - `verifyCurrentDeviceWithSecurityKey(String keyOrPassphrase)`:
    - Fetches `m.secret_storage.default_key` and key description from account data.
    - Resolves key (decodes 48-char Base58 recovery key, or derives key from passphrase).
    - Decrypts `m.cross_signing.self_signing` seed, derives self-signing key pair, and performs dual signing:
      - Self-signing key signs current device Ed25519 public key.
      - Device Ed25519 key signs user's master cross-signing key.
    - Submits signatures to `POST /_matrix/client/v3/keys/signatures/upload` with outer key `<masterPubKey>`.
    - Persists `Verified` status in `SharedPreferences`, updates in-memory devices list, and notifies listeners.
    - Maintains offline simulated verification path when offline mode is toggled.
- **Device Management & Lifecycle**:
  - `renameDevice(String targetDeviceId, String newDisplayName)`: Calls `PUT /_matrix/client/v3/devices/{deviceId}`.
  - `deleteDevice(String targetDeviceId)`: Calls `DELETE /_matrix/client/v3/devices/{deviceId}`.
  - `blockDevice(String targetDeviceId, bool blocked)`: Updates device status to/from `'Blocked'`, preserving previous status (`Unverified` or `Verified`) and restoring it upon unblock.
  - `logout()`: Clears access tokens, wipes verification state, resets current device fingerprints, and empties cached device lists.
  - `fetchDevices()`: Populates full `MatrixDevice` metadata including real queried Ed25519 fingerprints formatted into 4-character chunks (`AAAA BBBB CCCC DDDD`), showing "Not published" when omitted.

### 4.3 Models (`lib/models/models.dart`)
- Update `MatrixDevice` with:
  - `fingerprint`: Formatted ed25519 key fingerprint string.
  - `isCurrent`: Boolean flag indicating if this is the active local session.
  - `lastSeenIp`: Remote IP address string.
  - `lastSeenTs`: Timestamp of last activity.
  - `verificationStatus`: `'Verified'` | `'Unverified'` | `'Blocked'`.

### 4.4 Settings & Verification UI (`lib/screens/settings_screen.dart`)
- **Unverified Session Warning Banner**:
  - Displays at top of Settings (and post-login) if current device is unverified:
    - Amber shield icon + *"This session is not verified. Messages and location data may be unencrypted until verified with your Security Key."*
    - **[Verify with Security Key]** button.
- **Verification Modal**:
  - Dialog prompting for Matrix Recovery Key (Base58) or Recovery Passphrase.
  - Helper instructions on finding recovery key from Element or Cinny ("Settings -> Security & Privacy -> Recovery Key").
  - Verification feedback with success confirmation and green verified shield.
- **Device List Redesign**:
  - Element-styled session list cards:
    - Left: Shield icon (Green verified, Amber unverified, Red blocked).
    - Middle: Display Name (`This Device` badge if current), Device ID, Last active IP & date, Cryptographic Fingerprint.
    - Right: Actions menu:
      - "Verify with Security Key" (rendered for current unverified device).
      - "View Fingerprint Details".
      - "Rename Device".
      - "Block Device" / "Unblock Device".
      - "Log Out Device" (for remote devices) or "Sign Out" (for current device).

---

## 5. Verification & Testing Strategy
- **SSSS Crypto Tests (`test/matrix_ssss_test.dart`)**:
  - Test canonical Base58 recovery key vector encoding and decoding.
  - Test recovery key decoding with arbitrary whitespace and newlines.
  - Test rejection of bad parity, prefix, length, and malformed strings.
  - Test `looksLike` distinguishing recovery keys from passphrases.
  - Test MAC verification with known key/MAC pairs.
  - Test PBKDF2-HMAC-SHA512 key derivation with UTF-8 salt and default 256 bits.
  - Test MSC1946 secret decryption and bad MAC rejection.
- **Device Keys Tests (`test/matrix_device_keys_test.dart`)**:
  - Test known Ed25519 and Curve25519 key derivation from seeds.
  - Test deterministic canonical JSON normalization and signing.
  - Test `DeviceKeyStore` persistence and reloading with `InMemoryDeviceKeyStore`.
  - Test key regeneration upon corrupted stored values.
- **Matrix Service Tests (`test/matrix_service_test.dart`)**:
  - Test homeserver auto-discovery and pure host:port domain parsing (`parseHomeserverDomain`).
  - Test real base64 Ed25519 and Curve25519 key publishing to `/keys/upload`.
  - Test SSSS verification with valid recovery key and passphrase.
  - Test rejection of malformed or invalid keys without uploading signatures or persisting `Verified`.
  - Test missing default SSSS key exception handling.
  - Test signature upload failure preventing `Verified` state transition.
  - Test device renaming, deletion, blocking with prior state restoration, and clean state purge on logout.
- **Login Screen Widget Tests (`test/login_screen_test.dart`)**:
  - Verify `LoginScreen` renders clean inputs without prefilled credentials.
  - Verify entering Matrix ID auto-detects custom homeserver host and port (`@alice:synapse.local:8448` -> `https://synapse.local:8448`).
  - Verify debounced login flow status queries ("Password login available", "SSO available", "Server unreachable").
  - Verify SSO button lists identity providers (Google, GitHub) and reveals token input on selection.
- **Settings Device Verification Widget Tests (`test/settings_device_verification_test.dart`)**:
  - Verify unverified session banner displays when current device is unverified.
  - Verify verified session hides banner and displays green shield icon.
  - Verify entering wrong security key displays inline error and preserves banner.
  - Verify missing SSSS default key displays friendly inline error guidance.
  - Verify blocking a device displays red blocked state and unblocking restores prior state.
  - Verify signing out / logging out a device displays confirmation dialog.
  - Verify device cards render "Not published" when Ed25519 fingerprint is omitted.

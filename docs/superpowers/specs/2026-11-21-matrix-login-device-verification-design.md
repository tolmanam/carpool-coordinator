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
  - Enable verifying the active session via Matrix standard Base58 Security Key (58 chars formatted in 4-char groups) or Recovery Passphrase.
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

### 4.2 Matrix Service & SSSS Key Verification (`lib/services/matrix_service.dart`)
- **Secret Storage & Cross-Signing Trust**:
  - Tracks `_isDeviceVerified`, `_crossSigningKeyId`, `_deviceFingerprint`.
  - Queries `/_matrix/client/v3/keys/query` during `fetchDevices()` to extract device public ed25519 keys and format fingerprints as 4-character blocks (e.g. `AAAA BBBB CCCC DDDD`).
  - `verifyCurrentDeviceWithSecurityKey(String keyOrPassphrase)`:
    - Parses standard Matrix Base58 recovery key (58 chars) or derives key from passphrase via PBKDF2/SHA-512.
    - Validates against homeserver secret storage account data (`m.secret_storage.default_key` / `m.cross_signing.self_signing`) or offline simulated SSSS master key.
    - If account does not have SSSS configured, provides informative feedback and supports local master trust initialization.
    - Once validated, marks device as `Verified`, records cross-signing signature, and persists verified device status in SharedPreferences.
- **Device Management**:
  - `renameDevice(String targetDeviceId, String newDisplayName)`: Calls `PUT /_matrix/client/v3/devices/{deviceId}`.
  - `deleteDevice(String targetDeviceId)`: Calls `DELETE /_matrix/client/v3/devices/{deviceId}`.
  - `blockDevice(String targetDeviceId, bool blocked)`: Updates device status to/from `'Blocked'`, saving preference and preventing dispatch of sensitive coordinates to that device.
  - `fetchDevices()`: Populates full `MatrixDevice` metadata including fingerprints and cross-signing status.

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
- **Unit Tests (`test/matrix_service_test.dart`)**:
  - Test homeserver auto-discovery from `@user:domain.tld`.
  - Test `verifyCurrentDeviceWithSecurityKey` with valid Base58 recovery key and passphrase.
  - Test device renaming and revocation.
  - Test device blocking and unblocking.
  - Test device fingerprint generation and formatting.
- **Widget Tests (`test/login_and_verification_widget_test.dart`)**:
  - Verify `LoginScreen` renders clean inputs, toggles password visibility, and shows custom homeserver fields when toggled.
  - Verify unverified banner displays when session is unverified.
  - Verify Security Key dialog triggers verification and updates UI state to verified.

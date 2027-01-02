# Matrix Events & Client SQLite Schemas - Carpool Coordinator

This document specifies the Matrix Spaces, custom Matrix events (`org.carpool.*`), account data, and client-side SQLite schemas implemented in `CarpoolMatrixService`, `PiiConsentService`, `ActiveRouteRoomService`, `MatrixSessionService`, and `DatabaseService` (`lib/services/database_service.dart`).

> **Storage Split:** `MatrixSdkDatabase` (`sqflite` native / `IndexedDB` web via `matrix ^21.0.0`) owns Matrix rooms, Spaces, timelines, account data (`org.carpool.user_settings`), Olm/Megolm keys, cross-signing trust, and Key Backup state. `DatabaseService` owns derived UI caches, the driver-isolated `consented_pii_cache`, and the Active Drive dead-zone outbox (`cached_pending_events`). `DatabaseService` is unencrypted local SQLite (SQLCipher is not implemented) and is **not** a full offline mirror of all Matrix protocol state.

---

## 1. Matrix Spaces & Room Subtypes

Room and Space subtypes are stored via the `org.carpool.room_type` state event on Spaces (keeping `m.room.create.type = "m.space"`) and `m.room.create.type` on non-Space rooms:

| Role | `m.room.create.type` / `org.carpool.room_type` | `join_rules` | E2EE | Key Sharing Policy |
| :--- | :--- | :--- | :--- | :--- |
| **Family Space** | `m.space` / `org.carpool.family_space` | `invite` | No (Space) | — |
| **Family Room** | `org.carpool.family_room` | `invite` | Yes (`m.megolm.v1.aes-sha2`) | `crossVerifiedIfEnabled` |
| **Parent-Only Grants Subspace** | `m.space` / `org.carpool.family_grants_space` | `invite` | No (Space) | — |
| **PII Grant Room** | `org.carpool.pii_grant` | `invite` | Yes (`m.megolm.v1.aes-sha2`) | `verified_devices_only: true` |
| **Organization Space** | `m.space` / `org.carpool.organization` | `knock` | No (Space) | — |
| **Carpool Circle Room** | `org.carpool.circle` | `restricted` (`allow` Org Space) | Yes (`m.megolm.v1.aes-sha2`) | `crossVerifiedIfEnabled` |
| **Active Route GPS Room** | `org.carpool.route_gps_room` | `invite` | Yes (`m.megolm.v1.aes-sha2`) | `verified_devices_only: true` |

Rooms requiring verified-devices-only key sharing also set `org.carpool.encryption_policy: { "verified_devices_only": true }` and `m.room.history_visibility: "joined"`.

---

## 2. Custom Matrix Events (Namespace: `org.carpool`)

### 2.1 Family Room Events (`org.carpool.family_room`, E2EE)

#### `org.carpool.family.profile` (**Encrypted Timeline Event — NEVER a State Event**)
Stores household profile and member details inside the private E2EE Family Room. Because Megolm does not encrypt state events, `CarpoolMatrixService` rejects any `org.carpool.family.profile` with a non-null `state_key` or from a non-Family / unencrypted room.

```json
{
  "type": "org.carpool.family.profile",
  "content": {
    "family_room_id": "!familyRoom:matrix.org",
    "family_name": "The Connor Family",
    "last_updated": 1735776000000,
    "home_location": {
      "latitude": 34.0194,
      "longitude": -118.4912,
      "address_text": "734 Ocean Avenue, Santa Monica, CA"
    },
    "members": [
      {
        "member_id": "member_connor_1",
        "family_room_id": "!familyRoom:matrix.org",
        "name": "John Connor",
        "role": "child",
        "is_adult": 0,
        "can_drive": 0,
        "member_matrix_id": "",
        "email": "john@example.com",
        "phone": "555-0199",
        "emergency_contact": "Sarah Connor (555-0100)",
        "requires_booster_seat": 0,
        "medical_notes": "Peanut allergy",
        "custody_schedule_json": ""
      }
    ]
  }
}
```

#### `org.carpool.family_location` (Encrypted Timeline Event)
Direct location update from a child's own Family Room login (`family_room_id`, `latitude`, `longitude`, `timestamp`).

---

### 2.2 Parent-Only Grants Subspace & PII Grant Room Events

#### `org.carpool.family_grants_space.meta` (Non-PII State Event on `org.carpool.family_grants_space`)
Anchors the parent-only Grants Subspace to its household (`{ "family_room_id": "!familyRoom:matrix.org" }`).

#### `org.carpool.pii_grant.meta` (Non-PII State Event on `org.carpool.pii_grant`)
Anchors a hidden PII Grant room's scope without storing any PII:

```json
{
  "type": "org.carpool.pii_grant.meta",
  "state_key": "",
  "content": {
    "family_room_id": "!familyRoom:matrix.org",
    "circle_room_id": "!circleRoom:matrix.org",
    "driver_user_id": "@driver:matrix.org"
  }
}
```

#### `org.carpool.pii_grant` (**Encrypted Timeline Event — NEVER a State Event**)
Sent inside the `verified_devices_only` `org.carpool.pii_grant` room only after the driver has joined and has a verified device. Contains strictly the consented fields (`address_coords`, `medical_notes`, `emergency_contact`) per child:

```json
{
  "type": "org.carpool.pii_grant",
  "content": {
    "schema_version": 1,
    "grant_room_id": "!grantRoom:matrix.org",
    "family_room_id": "!familyRoom:matrix.org",
    "circle_room_id": "!circleRoom:matrix.org",
    "driver_user_id": "@driver:matrix.org",
    "updated_at": 1735776100000,
    "children": {
      "member_connor_1": {
        "granted_fields": ["address_coords", "medical_notes"],
        "address_text": "734 Ocean Avenue, Santa Monica, CA",
        "latitude": 34.0194,
        "longitude": -118.4912,
        "custody_schedule_json": "",
        "medical_notes": "Peanut allergy"
      }
    }
  }
}
```

#### `org.carpool.pii_revoke` (Encrypted Timeline Event)
Sent best-effort during full revocation before redacting prior `org.carpool.pii_grant` events, kicking the driver, and leaving the grant room (`schema_version`, `grant_room_id`, `family_room_id`, `circle_room_id`, `driver_user_id`, `revoked_at`, `reason`).

---

### 2.3 Organization Space State Events (`org.carpool.organization`)

#### `org.carpool.organization` (State Event, `state_key: ""`)
```json
{
  "type": "org.carpool.organization",
  "state_key": "",
  "content": {
    "name": "Westside Soccer Club",
    "ical_feed_url": "https://sports-club.org/calendars/u10.ics",
    "is_carpool_org": true
  }
}
```

#### `org.carpool.schedules` (State Event, `state_key: <schedule_id>`, PL ≥ 50)
Publishes schedule metadata and parsed `.ics` occurrences (`LocalIcalEvent` list) so all Org members receive updates via `/sync`:

```json
{
  "type": "org.carpool.schedules",
  "state_key": "!orgSpace:matrix.org",
  "content": {
    "schedule_id": "!orgSpace:matrix.org",
    "title": "Westside Soccer Practice",
    "ical_feed_url": "https://sports-club.org/calendars/u10.ics",
    "destination": {
      "latitude": 34.0415,
      "longitude": -118.4520,
      "address_text": "Clover Park Field 2"
    },
    "updated_at": 1735776200000,
    "events": []
  }
}
```

#### `org.carpool.ical_lock` (State Event, `state_key: <schedule_id>`, PL 0)
Coordinates external iCal feed refreshes (`schedule_id`, `last_sync_ts`, `device_id`, `synced_by`).

---

### 2.4 Carpool Circle Room Events (`org.carpool.circle`, E2EE)

All Circle events live inside the encrypted `restricted` Circle room and carry `circle_room_id` and `schedule_id`:

- **`org.carpool.circle.drivers`** (State Event, `state_key: ""`, PL 0): `{ "circle_room_id", "drivers": ["@driver:matrix.org"], "updated_at" }`.
- **`org.carpool.org_participants`** (State Event, `state_key: <user_id>`, PL 0): `{ "circle_room_id", "schedule_id", "participants": [...] }` (non-PII participant refs).
- **`org.carpool.signup`** (Timeline Event): `{ "circle_room_id", "schedule_id", "member_id", "role", "status", "event_timestamp", "seat_capacity", "equipment_tags", "booster_count", "claimed_by_driver_id", "handoff_pin_required", "transferred_from_driver_id" }` *(raw `handoff_pin` stays local only and is never broadcast)*.
- **`org.carpool.claim_ride`** (Timeline Event): `{ "circle_room_id", "schedule_id", "passenger_member_id", "driver_member_id", "event_timestamp" }`.
- **`org.carpool.transfer_route`** (Timeline Event): `{ "circle_room_id", "schedule_id", "from_driver_id", "to_driver_id", "event_timestamp", "passenger_ids" }`.
- **`org.carpool.checkin`** (Timeline Event): `{ "circle_room_id", "schedule_id", "schedule_event_timestamp", "event_timestamp", "member_id", "checkin_type", "driver_id", "notes" }`.
- **`org.carpool.alert`** (Timeline Event): `{ "circle_room_id", "schedule_id", "event_timestamp", "alert_type", "message" }`.
- **`org.carpool.schedule_announcement`** (alias `org.carpool.announcement`) & **`org.carpool.urgent_alert`** (Timeline Events): `{ "circle_room_id", "schedule_id", "title", "message", "is_urgent", "timestamp" }`.
- **`org.carpool.route`** (Timeline Event): Planned route waypoints and departure ETA.
- **`m.room.message`** (Encrypted Timeline Event): Circle/Org/Family group chat (`msgtype: "m.text"`, `body`, `sender_name`, `circle_room_id`, optional `schedule_id`).

---

### 2.5 Active Route GPS Room Events (`org.carpool.route_gps_room`, E2EE)

#### `org.carpool.route_gps_room.meta` (Non-PII State Event, `state_key: ""`)
```json
{
  "type": "org.carpool.route_gps_room.meta",
  "state_key": "",
  "content": {
    "circle_room_id": "!circleRoom:matrix.org",
    "schedule_id": "!orgSpace:matrix.org",
    "event_timestamp": 1735779600000,
    "driver_user_id": "@driver:matrix.org"
  }
}
```

#### `org.carpool.location` (Encrypted Timeline Event — `verified_devices_only: true`)
Sent exclusively inside the scoped `org.carpool.route_gps_room` (driver + confirmed riders' parents only):

```json
{
  "type": "org.carpool.location",
  "content": {
    "route_room_id": "!routeRoom:matrix.org",
    "schedule_id": "!orgSpace:matrix.org",
    "event_timestamp": 1735779600000,
    "latitude": 34.0210,
    "longitude": -118.4800,
    "eta_updates": [
      {
        "waypoint_id": "waypoint_next",
        "eta_timestamp": 1735780500000
      }
    ]
  }
}
```

---

### 2.6 User Account Data & Removed Legacy Events

- **`org.carpool.user_settings`** (Matrix User Account Data): `{ "theme_mode": "light" | "dark", "notification_sound": "Default" | "Chime" | "Mute" }`.
- **Removed Legacy Events**: `org.carpool.location_encrypted` and `org.carpool.location_policy` (and `cached_organizations.location_privacy_enforced`) were removed in favor of unconditional Megolm E2EE + consent grant rooms + scoped route GPS rooms.

---

## 3. Client-Side SQLite Database Schema (`DatabaseService`)

Managed in `lib/services/database_service.dart` using `sqflite` (native), `sqflite_common_ffi` (desktop/tests), and `sqflite_common_ffi_web` (Web) with `PRAGMA foreign_keys = ON`.

```sql
-- App settings and local preferences
CREATE TABLE local_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

-- Family profiles (keyed by Matrix Family Room ID)
CREATE TABLE cached_families (
  family_room_id TEXT PRIMARY KEY,
  family_name TEXT NOT NULL,
  latitude REAL NOT NULL,
  longitude REAL NOT NULL,
  address_text TEXT,
  last_updated INTEGER NOT NULL
);

-- Family members
CREATE TABLE cached_family_members (
  member_id TEXT PRIMARY KEY,
  family_room_id TEXT NOT NULL,
  name TEXT NOT NULL,
  role TEXT NOT NULL,
  is_adult INTEGER DEFAULT 1,
  can_drive INTEGER DEFAULT 0,
  member_matrix_id TEXT,
  email TEXT,
  avatar_url TEXT,
  phone TEXT,
  emergency_contact TEXT,
  requires_booster_seat INTEGER DEFAULT 0,
  medical_notes TEXT,
  custody_schedule_json TEXT,
  is_delegated_helper INTEGER DEFAULT 0,
  license_number TEXT,
  insurance_attestation INTEGER DEFAULT 0,
  liability_confirmed INTEGER DEFAULT 0,
  max_detour_minutes INTEGER DEFAULT 15,
  supports_booster_seats INTEGER DEFAULT 1,
  booster_capacity INTEGER DEFAULT 2,
  FOREIGN KEY (family_room_id) REFERENCES cached_families (family_room_id) ON DELETE CASCADE
);

-- Organizations (Matrix Spaces)
CREATE TABLE cached_organizations (
  org_id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  ical_feed_url TEXT,
  matrix_space_id TEXT,
  homeserver_url TEXT DEFAULT 'https://matrix.org',
  additional_ical_feeds_json TEXT
);

-- Carpool Circles (Child Rooms)
CREATE TABLE cached_carpool_circles (
  circle_id TEXT PRIMARY KEY,
  org_id TEXT NOT NULL,
  name TEXT NOT NULL,
  matrix_room_id TEXT,
  pickup_address TEXT,
  FOREIGN KEY (org_id) REFERENCES cached_organizations (org_id) ON DELETE CASCADE
);

-- Organization Participants
CREATE TABLE cached_org_participants (
  id TEXT PRIMARY KEY,
  org_id TEXT NOT NULL,
  member_id TEXT NOT NULL,
  circle_id TEXT,
  circle_room_id TEXT
);

-- Chat Messages
CREATE TABLE cached_chat_messages (
  id TEXT PRIMARY KEY,
  room_id TEXT NOT NULL,
  sender_id TEXT NOT NULL,
  sender_name TEXT NOT NULL,
  content TEXT NOT NULL,
  timestamp INTEGER NOT NULL
);

-- Schedules
CREATE TABLE cached_schedules (
  schedule_id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  ical_feed_url TEXT,
  latitude REAL NOT NULL,
  longitude REAL NOT NULL,
  address_text TEXT,
  homeserver_url TEXT DEFAULT 'https://matrix.org'
);

-- Local iCal parsed events
CREATE TABLE local_ical_events (
  id TEXT PRIMARY KEY,
  schedule_id TEXT NOT NULL,
  title TEXT NOT NULL,
  start_time INTEGER NOT NULL,
  end_time INTEGER NOT NULL,
  FOREIGN KEY (schedule_id) REFERENCES cached_schedules (schedule_id) ON DELETE CASCADE
);

-- Signups (Ride / Driver)
CREATE TABLE cached_signups (
  id TEXT PRIMARY KEY,
  schedule_id TEXT NOT NULL,
  circle_room_id TEXT,
  event_timestamp INTEGER NOT NULL,
  member_id TEXT NOT NULL,
  owner_user_id TEXT,
  role TEXT NOT NULL,
  status TEXT NOT NULL,
  seat_capacity INTEGER DEFAULT 4,
  equipment_tags TEXT,
  booster_count INTEGER DEFAULT 0,
  claimed_by_driver_id TEXT,
  handoff_pin_required INTEGER DEFAULT 0,
  handoff_pin TEXT,
  transferred_from_driver_id TEXT
);

-- Attendance records (pickup / dropoff check-ins)
CREATE TABLE cached_attendance_records (
  id TEXT PRIMARY KEY,
  schedule_id TEXT NOT NULL,
  circle_room_id TEXT,
  event_timestamp INTEGER NOT NULL,
  member_id TEXT NOT NULL,
  check_in_type TEXT NOT NULL,
  timestamp INTEGER NOT NULL,
  driver_id TEXT
);

-- Schedule announcements & urgent alerts
CREATE TABLE cached_announcements (
  id TEXT PRIMARY KEY,
  schedule_id TEXT NOT NULL,
  circle_room_id TEXT,
  title TEXT NOT NULL,
  message TEXT NOT NULL,
  is_urgent INTEGER DEFAULT 0,
  timestamp INTEGER NOT NULL
);

-- Cached computed routes
CREATE TABLE cached_routes (
  id TEXT PRIMARY KEY,
  schedule_id TEXT NOT NULL,
  event_timestamp INTEGER NOT NULL,
  driver_id TEXT NOT NULL,
  estimated_departure INTEGER NOT NULL,
  waypoints_json TEXT NOT NULL,
  route_polyline TEXT
);

-- Active Drive dead-zone outbox queue (US-207)
CREATE TABLE cached_pending_events (
  id TEXT PRIMARY KEY,
  event_type TEXT NOT NULL,
  room_id TEXT NOT NULL,
  schedule_id TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

-- Driver-side isolated cache for consented per-child PII
CREATE TABLE consented_pii_cache (
  family_room_id TEXT NOT NULL,
  circle_room_id TEXT NOT NULL,
  member_id TEXT NOT NULL,
  driver_user_id TEXT NOT NULL,
  granted_fields TEXT NOT NULL,
  address_text TEXT,
  latitude REAL,
  longitude REAL,
  custody_schedule_json TEXT,
  medical_notes TEXT,
  emergency_contact TEXT,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (family_room_id, circle_room_id, member_id, driver_user_id)
);
```

### Schema Synchronization Flow

1. On launch (`lib/main.dart`), `DatabaseService.initDatabase()` opens the derived SQLite store and `createMatrixClient()` opens `MatrixSdkDatabase` (`sqflite` on native, `IndexedDB` on Web).
2. `CarpoolMatrixService.startSyncIngestion()` and `PiiConsentService.startGrantSyncIngestion()` subscribe to `MatrixGateway.roomEvents`, `memberEvents`, and `syncCompleted`.
3. Decrypted Family profiles, Org/Circle state, signups, check-ins, announcements, and chat messages update `DatabaseService` caches; decrypted `org.carpool.pii_grant` / `org.carpool.pii_revoke` events update or purge `consented_pii_cache`.
4. During Active Drive dead zones, `ActiveDriveOutbox` persists failed `org.carpool.location`, `org.carpool.checkin`, and `org.carpool.alert` events in `cached_pending_events` and replays them FIFO on `syncCompleted` with idempotent `txnId`.
5. On logout (`MatrixSessionService.logout()`), `gateway.logout()` clears `MatrixSdkDatabase` and `DatabaseService.purgeAllData()` clears every table including `consented_pii_cache` and `cached_pending_events`.

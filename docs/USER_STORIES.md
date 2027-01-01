# User Stories & Application Requirements

This document captures the complete set of user stories, personas, combination role scenarios, gap analysis, and the system traceability matrix for the **Carpool Coordinator** application.

---

## 👥 Personas & Primary Roles

1. **Parent / Family Admin**: Manages family profile (supports single-adult households as well as multi-parent households), member profiles, home coordinates, and connects family members to organizations and carpool circles.
2. **Individual / Family Member**: An individual household member with customizable profile attributes (adult status, driving capability, optional Matrix ID, email, phone, avatar, emergency contact).
3. **Driver**: Adult family member who registers to drive specific activity commute occurrences, views optimized pickup routes, streams live location and status updates during active drives.
4. **Organization / Activity Coordinator**: Coach, teacher, or community leader who creates Organizations with shared schedules (iCal feeds) and manages Matrix Spaces tagged with Carpool Coordinator metadata.
5. **Generic Mobile User**: A first-time or returning app user managing authentication, notification settings, theme preferences, device verification keys, group chat, and offline data sync.

---

## 🔀 Dual-Role Combinations & Cross-Functional Scenarios

Real-world usage frequently requires users to act in multiple capacities simultaneously. The application supports the following key dual-role combination scenarios:

- **Scenario C-1: Parent Admin + Driver**
  - *Context*: A parent managing their family who also volunteers to drive for team practices.
  - *Behavior*: Accesses family profile management while having driver controls enabled on the Schedule tab. Can view generated TSP pickup routes and initiate Active Drive mode for their own registered child and other circle participants.
- **Scenario C-2: Activity Coordinator + Parent Admin**
  - *Context*: A soccer coach who is also a parent of one of the players on the team.
  - *Behavior*: Manages Organization Matrix Space setup and iCal feeds as Coordinator while registering their own child as a rider or themselves as a driver on specific occurrences.
- **Scenario C-3: Parent Admin Managing Multiple Children in Overlapping Circles**
  - *Context*: A parent with children in different age-group sports or school circles.
  - *Behavior*: Assigns specific children to different organizations/circles. The daily schedule aggregates events across all assigned circles without data leakage between unrelated carpool circles.
- **Scenario C-4: Single-Adult Household Admin**
  - *Context*: A single parent or adult living independently with a child.
  - *Behavior*: The family structure functions with a minimum of 1 adult. The single parent performs all family admin, driver volunteer, and ride registration actions.
- **Scenario C-5: Activity Coordinator + Driver**
  - *Context*: A league organizer or coach who steps in as driver when regular parent drivers are unavailable.
  - *Behavior*: Can edit schedule/iCal feeds as coordinator and switch seamlessly to drive activation and route optimization mode as driver.
- **Scenario C-6: Co-Parenting Multi-Household Scheduling**
  - *Context*: Separated parents sharing custody of a child in sports or school activities.
  - *Behavior*: Family Admin configures schedule-dependent pickup addresses (e.g. Household A on Mon/Wed, Household B on Tue/Thu), enabling TSP route generation to calculate waypoint coordinates dynamically based on the active custody schedule.
- **Scenario C-7: Delegated Helper / Babysitter Driver**
  - *Context*: A parent delegating ride driving or pickup duty to a grandparent or babysitter.
  - *Behavior*: Assigns temporary driver access to a trusted adult profile without exposing full family administration settings or financial/private data.

---

## 📖 User Stories

### Persona: Parent / Family Admin & Individual Profiles
- **US-101 (Profile Management)**: As a Family Admin, I want to create and customize my family profile (family name, home address, geographic coordinates) so that my household can participate in local carpool routes.
- **US-102 (Family Members & Profiles)**: As a Family Admin, I want to manage individual family members (adults, children, driving capability, optional email, phone, avatar, emergency contact, and private Matrix ID) so that members can be assigned to organizations and drives.
- **US-103 (Organization & Circle Joining)**: As a Family Admin, I want to join an Organization and create or join Carpool Circles (as subdivisions under an Organization) using email invites or space links.
- **US-104 (Organization Participant Assignment)**: As a Family Admin, I want to designate specific individual family members as Participants for an Organization (e.g., assigning a specific child to gymnastics or an adult to a bowling club).
- **US-105 (Ride Registration & Cancellation)**: As a Family Admin, I want to register or cancel a participant for an upcoming activity drive so that assigned drivers know who needs a ride.
- **US-106 (Child Without Matrix Account Handling)** *(Gap Story)*: As a Family Admin, I want my children without independent Matrix user accounts to be fully representable and scheduleable under my family umbrella account without requiring child credentials.
- **US-107 (Multi-Circle Participant Management)** *(Gap Story)*: As a Family Admin managing multiple children, I want to seamlessly map different family members to different organizations and circles without cross-circle participant clutter.
- **US-108 (Co-Parenting & Alternate Pickup Locations)** *(New Story)*: As a Family Admin in a joint custody arrangement, I want to specify alternating home addresses/coordinates per weekday or schedule occurrence so drivers pick up my child from the correct home location.
- **US-109 (Location Data Minimization & Privacy Controls)** *(New Story)*: As a Family Admin, I want my family's exact home address and coordinates shared only with the driver assigned to an active ride (and encrypted end-to-end), rather than exposed broadly to all room members.
- **US-110 (Child Safety, Booster Seat & Medical Notes)** *(New Story)*: As a Family Admin, I want to attach booster seat requirements and emergency medical/allergy notes to my child's profile so assigned drivers are automatically informed before starting a ride.
- **US-111 (Pickup & Drop-off Hand-off Verification)** *(New Story)*: As a Family Admin, I want real-time hand-off check-in confirmations (e.g. "Child Unloaded at Soccer Practice") so I know my child safely arrived at the destination.
- **US-112 (Delegated Driver & Temporary Helper Permissions)** *(New Story)*: As a Family Admin, I want to delegate driver or pickup privileges to a trusted helper (e.g. babysitter or grandparent) for specific rides without giving them full family admin rights.
- **US-113 (Schedule Conflict & Overlap Detection)** *(New Story)*: As a Family Admin, I want the application to highlight schedule overlaps across my children's assigned circles so I can proactively arrange rides for conflicting events.

### Persona: Driver
- **US-201 (Drive Sign-up)**: As a Driver, I want to volunteer to drive a specific event occurrence on the schedule so that the group has an assigned driver.
- **US-202 (Route Optimization)**: As a Driver, I want to view a Traveling Salesperson Problem (TSP) optimized pickup route and departure schedule based on registered passenger homes and the target destination.
- **US-203 (Active Drive & Live Tracking)**: As a Driver, I want to initiate an "Active Drive" mode that streams my real-time GPS position to passenger families at scheduled intervals.
- **US-204 (Delay Alerts)**: As a Driver, I want to trigger a delay alert (e.g. 5–10 min delay) that immediately notifies passenger parents via Matrix alerts.
- **US-205 (Driver Replacement / Drive Change)**: As a Driver, I want to unassign or replace myself from a scheduled drive if an emergency arises, allowing another parent to step in and take over driving duties.
- **US-206 (Driver Capacity & Vehicle Seat Limits)** *(Gap Story)*: As a Driver, I want to specify my vehicle's seat capacity when volunteering so that sign-ups cap automatically when the vehicle is full.
- **US-207 (Offline Driver Delay Queueing)** *(Gap Story)*: As a Driver, I want my delay alerts and route location updates to queue locally when cellular connectivity is lost and broadcast immediately upon reconnecting.
- **US-208 (Route Impact Preview & Maximum Detour Thresholds)** *(Gap Story)*: As a Driver, I want to preview the additional detour time/distance for potential passenger pickups against a configurable maximum detour threshold (e.g., max +15 mins detour) before committing to drive, so I can gracefully manage my schedule and set clear social boundaries without awkward manual refusals.
- **US-209 (Seat Allocation Rules & Graceful Capping)** *(Gap Story)*: As a Driver, I want automated seat allocation rules (e.g., first-come-first-served, proximity order, or family preference) that automatically close passenger signups when seat/booster limits are reached, providing objective system-level feedback to parents when a car is full.
- **US-210 (Driver License, Insurance & Liability Attestation)** *(Gap Story)*: As a Driver, I want to log my driving credentials (valid license, active vehicle insurance attestation) within my private profile and confirm annual liability terms before volunteering, ensuring compliance with league/organization safety policies.
- **US-211 (Booster Seat & Child Safety Equipment Verification)** *(Gap Story)*: As a Driver, I want rider signups to explicitly indicate required child safety equipment (e.g., booster seat, rear-facing seat) so I can verify equipment compatibility and availability before accepting passenger assignments.
- **US-212 (Pickup & Drop-off Handoff Verification)** *(Gap Story)*: As a Driver, I want a secure handoff confirmation mechanism (e.g., adult check-in at pickup and destination adult handoff acknowledgment) to ensure child safety, prevent accidental drop-off errors, and provide real-time peace of mind to parents.
- **US-213 (Emergency Route Handoff & Segment Transfer)** *(Gap Story)*: As a Driver, I want to transfer an active or upcoming drive route (or specific pickup segments) to another verified circle driver in the event of a vehicle breakdown or personal emergency, seamlessly re-routing remaining passenger pickups.

### Persona: Organization / Activity Coordinator
- **US-301 (Organization & Schedule Setup)**: As an Activity Coordinator, I want to create an Organization with a Matrix Space (`m.space` tagged with Carpool Coordinator properties) and attach an iCalendar (`.ics`) feed URL so all member circles share the team schedule.
- **US-302 (Subdivision into Carpool Circles)**: As an Activity Coordinator or Parent, I want to subdivide an Organization into smaller, overlapping Carpool Circles where families coordinate specific pickup/dropoff responsibilities.
- **US-303 (Schedule Overrides)**: As an Activity Coordinator, I want to push schedule changes or event cancelations via calendar updates so that all member devices update their local offline schedules automatically.
- **US-304 (iCal Feed Sync Conflict Resolution)** *(Gap Story)*: As an Activity Coordinator, I want a distributed lock protocol (`org.carpool.ical_lock`) to prevent redundant or conflicting Matrix iCal synchronization requests across devices.
- **US-305 (Organization Room Moderation & Admin Delegation)** *(Gap Story)*: As an Activity Coordinator, I want to delegate circle moderation or admin roles to other parents in the Matrix Space.
- **US-306 (Member Self-Service Onboarding & Offboarding)** *(New Coordinator Story)*: As an Activity Coordinator, I want members to join via QR codes or invite links and manage/delete their own family profiles, eliminating manual entry burden on the organizer.
- **US-307 (Dynamic Privacy & Selective Location Disclosure)** *(New Coordinator Story)*: As an Activity Coordinator, I want home addresses and GPS coordinates to be visible strictly to designated drivers during active commute windows, ensuring sensitive family location data remains private from general group members.
- **US-308 (Equipment & Seat Logistics Requirements)** *(New Coordinator Story)*: As an Activity Coordinator, I want parents to specify special equipment needs (e.g. sports gear, musical instruments) or seating equipment (e.g. booster seats) so drivers can ensure adequate vehicle space.
- **US-309 (Multi-Calendar Feed & Custom Event Announcements)** *(New Coordinator Story)*: As an Activity Coordinator, I want to attach multiple iCal feeds per Organization and broadcast direct custom Matrix schedule announcements, keeping all member circles synchronized.
- **US-310 (Dynamic Emergency Contact & Medical Notes Access)** *(New Coordinator Story)*: As an Activity Coordinator, I want emergency contacts and medical/allergy notes to be accessible exclusively to assigned drivers during active drives, balancing emergency safety with strict privacy.
- **US-311 (Urgent Cancellation & Weather Delay Broadcast)** *(New Coordinator Story)*: As an Activity Coordinator, I want to broadcast urgent alert events across the Matrix space for sudden schedule cancellations or weather delays, immediately updating all member views.
- **US-312 (Attendance Tracking & Commute Headcount Verification)** *(New Coordinator Story)*: As an Activity Coordinator or Driver, I want drivers to record participant pickup and drop-off check-ins during active routes so that parents and coordinators have real-time headcount verification.
- **US-313 (Organization Role Transfer & Delegated Moderation)** *(New Coordinator Story)*: As an Activity Coordinator, I want to delegate co-coordinator permissions or transfer organization space ownership using Matrix room power levels, enabling smooth leadership transitions without cloud backend intervention.

### Persona: Generic Mobile User & Group Messaging
- **US-401 (Matrix Authentication & SSO)**: As a generic user, I want to log in using my Matrix homeserver credentials so that I don't need a separate app-specific backend account.
- **US-402 (Group Chat & Messaging)**: As a generic user, I want to participate in basic group chat rooms for my Family, Organizations, and Carpool Circles without enabling direct 1-on-1 messaging between individuals.
- **US-403 (Offline First Operation)**: As a generic user, I want full offline access to view schedules, routes, organization circles, and family details even when I have no active internet connection.
- **US-404 (Theme & Notification Customization)**: As a generic user, I want to customize application theme settings (Light Mode, Dark Mode, System Default) and notification alert sounds.
- **US-405 (Matrix Device Key Verification & SSSS Cross-Signing)** *(Gap Story)*: As a generic user, I want to inspect and verify my Matrix device using a standard 48-character Base58 Security Key or recovery passphrase, decrypting my cross-signing keys and uploading signatures so that my sessions achieve verified cryptographic trust across devices.
- **US-406 (Local Cached Data Cleanup & Reset)** *(Gap Story)*: As a generic user, I want to clear cached SQLite database contents or reset my local profile on logout.

---

## 📊 Comprehensive Traceability, Coverage & Gap Matrix

The table below reflects an **audited** status of every User Story and Dual-Role Scenario against the actual code in `lib/` and automated tests in `test/`.

| Story / Scenario ID | User Role / Persona | Summary / Feature Focus | Implementation Status | Automated Test Coverage | Documentation Status | Gap Analysis & Next Steps |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **US-101** | Parent Admin | Family profile creation & address coordinates | **Partial** (`lib/services/database_service.dart`, `lib/screens/settings_screen.dart`) | **Partial** (`test/user_stories_test.dart`, `test/database_service_test.dart`) | **Documented** | SQLite persistence works; Settings UI previously hardcoded Santa Monica coords/address (updated to preserve/edit address). Geocoding not yet added. |
| **US-102** | Parent Admin | Family member creation, adult/child role, driving flag, Matrix ID | **Partial** (`lib/models/models.dart`, `lib/services/database_service.dart`, `lib/screens/settings_screen.dart`) | **Partial** (`test/user_stories_test.dart`, `test/database_service_test.dart`) | **Documented** | Model/SQLite schema supports all fields; Settings UI lacks fields for `avatar_url`, `requires_booster_seat`, `medical_notes`, `custody_schedule_json`, and `is_delegated_helper`. |
| **US-103** | Parent Admin | Join Organization and create/join Carpool Circles | **Partial** (`lib/screens/circles_screen.dart`, `lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Creating orgs/circles and generating `mailto:` links work; joining via invite link/space ID is not wired in UI, and `inviteMember` lacked online HTTP tests. |
| **US-104** | Parent Admin | Assign specific family members as Organization participants | **Implemented** (`lib/services/database_service.dart`, `lib/screens/circles_screen.dart`) | **Partial** (`test/database_service_test.dart`) | **Documented** | Works via `cached_org_participants`; UI assigns all checked members to whichever circle is currently selected. |
| **US-105** | Parent Admin | Register/cancel participant rides for schedule occurrences | **Implemented** (`lib/screens/schedule_screen.dart`, `lib/services/database_service.dart`) | **Passed** (`test/schedule_screen_test.dart`, `test/user_stories_test.dart`) | **Documented** | Supports per-participant ride signup/cancel across all schedules with a child picker when multiple children exist. |
| **US-106** | Parent Admin | Handle children without Matrix IDs under family umbrella | **Implemented** (`lib/models/models.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | `FamilyMember` allows empty `memberMatrixId`; child linked by family `matrix_id`. |
| **US-107** | Parent Admin | Multi-circle participant filtering per child | **Partial** (`lib/screens/schedule_screen.dart`, `lib/services/database_service.dart`) | **Passed** (`test/schedule_screen_test.dart`) | **Documented** | `ScheduleScreen` filter pane toggles activities and individual participants (riders & drivers) separately. Circle-level filtering in `getOrgParticipants` remains pending. |
| **US-108** | Parent Admin | Co-Parenting alternate pickup locations & schedules | **Partial** (`lib/models/models.dart`, `lib/services/route_optimizer_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | `resolveRiderLocation` works (updated to UTC weekday); no UI editor exists for `custody_schedule_json`. |
| **US-109** | Parent Admin | Location data minimization & driver-only E2EE sharing | **Stubbed** (`lib/services/matrix_service.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | `sendEncryptedLocation` sends plaintext coordinates in `encrypted_latitude`/`encrypted_longitude` keys without E2EE or driver-only key scoping. |
| **US-110** | Parent Admin | Child booster seat & medical safety notes | **Partial** (`lib/models/models.dart`, `lib/screens/active_route_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Badges render on `ActiveRouteScreen`; Settings UI has no editor for booster seat flag or medical notes on children. |
| **US-111** | Parent Admin | Pickup & drop-off hand-off check-in verification | **Implemented** (`lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`) | **Partial** (`test/active_route_screen_test.dart`, `test/user_stories_test.dart`) | **Documented** | Check-ins persist locally and dispatch `org.carpool.checkin` (offline flush bug fixed to preserve event type). |
| **US-112** | Parent Admin | Delegated helper & temporary driver permissions | **Model Only** (`lib/models/models.dart`, `lib/services/database_service.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | `isDelegatedHelper` flag persists in SQLite; no permission restrictions or scoped helper UI exist. |
| **US-113** | Parent Admin | Schedule overlap & conflict detection | **Implemented** (`lib/services/ical_parser_service.dart`, `lib/screens/schedule_screen.dart`) | **Passed** (`test/schedule_screen_test.dart`, `test/user_stories_test.dart`) | **Documented** | `detectScheduleConflicts` runs across all visible schedules/activities selected in the filter pane. |
| **US-201** | Driver | Volunteer to drive specific event occurrence | **Implemented** (`lib/screens/schedule_screen.dart`, `lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Driver signup now dispatches via `matrix.sendSignup` as well as SQLite. |
| **US-202** | Driver | TSP optimized pickup route calculation & ETAs | **Implemented** (`lib/services/route_optimizer_service.dart`, `lib/screens/active_route_screen.dart`) | **Improved** (`test/route_optimizer_service_test.dart`) | **Documented** | Greedy nearest-neighbor TSP with Haversine distance; stop ordering and ETAs now explicitly tested. |
| **US-203** | Driver | Active drive mode & GPS position streaming | **Simulated** (`lib/screens/active_route_screen.dart`, `lib/services/background_streaming_service.dart`) | **Partial** (`test/background_streaming_test.dart`) | **Documented** | `BackgroundStreamingService` simulates coordinate drift on a `Timer`; no real device GPS plugin (`geolocator`) is integrated. |
| **US-204** | Driver | Trigger delay alerts (5-10 min) to Matrix room | **Implemented** (`lib/screens/active_route_screen.dart`, `lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Dispatches `org.carpool.alert` and queues offline. |
| **US-205** | Driver | Driver replacement & drive unassignment | **Partial** (`lib/screens/schedule_screen.dart`, `lib/services/database_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Driver can cancel locally in UI; no replacement request broadcast event yet. |
| **US-206** | Driver | Vehicle seat capacity limits on drive signups | **Implemented** (`lib/models/models.dart`, `lib/screens/schedule_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Seat capacity enforced on ride signup in `ScheduleScreen` (previously only rendered as an orange badge). |
| **US-207** | Driver | Offline queueing of driver delay alerts | **Implemented** (`lib/services/matrix_service.dart`, `lib/services/database_service.dart`) | **Improved** (`test/user_stories_test.dart`) | **Documented** | `flushPendingEvents` fixed to preserve `checkin` and `location_encrypted` event types and reuse queued `id` as idempotent `txnId`. |
| **US-208** | Driver | Route impact preview & max detour thresholds | **Partial** (`lib/services/route_optimizer_service.dart`, `lib/screens/schedule_screen.dart`) | **Improved** (`test/route_optimizer_service_test.dart`) | **Documented** | Detour math works; `ScheduleScreen` updated to look up actual rider location instead of a hardcoded `+0.01` offset. |
| **US-209** | Driver | Automated seat allocation rules & capping | **Partial** (`lib/screens/schedule_screen.dart`, `lib/services/matrix_service.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | Basic request/claim and capacity cap exist; proximity/family-preference allocation rules and waitlists are not implemented. |
| **US-210** | Driver | Driver license, insurance & liability attestation | **Partial** (`lib/models/models.dart`, `lib/screens/settings_screen.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | Optional fields persist in SQLite; no compliance gating or encryption at rest. |
| **US-211** | Driver | Booster seat & safety equipment verification | **Partial** (`lib/screens/schedule_screen.dart`, `lib/models/models.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | Checks `supportsBoosterSeats` and `boosterCapacity` when driver is assigned; no per-seat rear-facing vs booster distinction. |
| **US-212** | Driver | Pickup & drop-off child handoff verification | **Partial** (`lib/screens/active_route_screen.dart`, `lib/screens/schedule_screen.dart`) | **Partial** (`test/active_route_screen_test.dart`) | **Documented** | `ActiveRouteScreen` verifies `signup.handoffPin` (driver bypass allowed); `ScheduleScreen` updated to accept user-entered PIN instead of hardcoded `'1234'`. |
| **US-213** | Driver | Emergency route handoff & segment transfer | **Partial** (`lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | `transferRouteSegment` exists in `MatrixService`; **no UI trigger** exists on `ActiveRouteScreen`. |
| **US-301** | Activity Coordinator | Organization creation with Matrix Space & iCal feed | **Partial** (`lib/services/matrix_service.dart`, `lib/services/ical_parser_service.dart`) | **Partial** (`test/user_stories_test.dart`, `test/ical_parser_service_test.dart`) | **Documented** | Space creation works; `IcalParserService` does not parse `RRULE` (hardcodes +3 weekly repeats) and has no HTTP fetch/sync caller. |
| **US-302** | Activity Coordinator | Subdivide Organization into Carpool Circles | **Implemented** (`lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Creates child rooms (`m.space.child`) under Organization space. |
| **US-303** | Activity Coordinator | Schedule overrides & offline calendar updates | **Gap** (`lib/services/ical_parser_service.dart`) | **Gap** | **Documented** | No re-fetch/diff/cancellation handling for updated `.ics` feeds exists yet. |
| **US-304** | Activity Coordinator | iCal sync distributed lock protocol | **Partial** (`lib/services/matrix_service.dart`) | **Improved** (`test/user_stories_test.dart`) | **Documented** | `shouldSyncIcalFeed` and `recordIcalFeedSynced` implement online `org.carpool.ical_lock` GET/PUT; no background scheduler invokes them. |
| **US-305** | Activity Coordinator | Matrix Space moderation & admin delegation | **Partial** (`lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | `updateRoomPowerLevels` calls `/state/m.room.power_levels/`. |
| **US-306** | Activity Coordinator | Self-service onboarding (QR/link) & data offboarding | **Partial** (`lib/screens/circles_screen.dart`, `lib/services/database_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Generates `matrix.to` link text and `purgeAllData()` exists; QR dialog shows a static `Icons.qr_code_2` icon instead of a real QR code. |
| **US-307** | Activity Coordinator | Selective location disclosure to active drivers | **Partial** (`lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`) | **Weak** (`test/user_stories_test.dart`) | **Documented** | Org-level toggle writes `org.carpool.location_policy`, but nothing enforces hiding addresses from non-drivers. |
| **US-308** | Activity Coordinator | Equipment (gear bags/instruments) & booster seat tagging | **Implemented** (`lib/models/models.dart`, `lib/screens/schedule_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Tags and booster counts save on signups and display in `ScheduleScreen`; no cargo capacity limit enforcement. |
| **US-309** | Activity Coordinator | Multi-iCal feeds & direct Matrix event announcements | **Partial** (`lib/services/matrix_service.dart`, `lib/screens/schedule_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Announcements work; `additionalIcalFeedsJson` is unused across the app. |
| **US-310** | Activity Coordinator | Dynamic emergency contact & medical note access | **Partial** (`lib/screens/active_route_screen.dart`) | **Gap** | **Documented** | Modal renders medical notes on `ActiveRouteScreen`; no enforcement restricts access to active-drive window only. |
| **US-311** | Activity Coordinator | High-priority urgent cancellation & weather broadcast | **Implemented** (`lib/services/matrix_service.dart`, `lib/screens/schedule_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Dispatches `org.carpool.urgent_alert` and renders urgent banners in `ScheduleScreen`. |
| **US-312** | Activity Coordinator | Attendance tracking & participant pickup verification | **Implemented** (`lib/screens/active_route_screen.dart`, `lib/services/database_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Persists attendance records in `cached_attendance_records` and dispatches `org.carpool.checkin`. |
| **US-313** | Activity Coordinator | Organization role transfer & delegated moderation | **Partial** (`lib/services/matrix_service.dart`, `lib/screens/circles_screen.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Promotes co-coordinator (`powerLevel: 50`) via `m.room.power_levels`; full ownership transfer (`100`) not exposed in UI. |
| **US-401** | Generic Mobile User | Matrix authentication & federated SSO login | **Implemented** (`lib/screens/login_screen.dart`, `lib/services/matrix_service.dart`) | **Passed** (`test/login_screen_test.dart`, `test/matrix_service_test.dart`) | **Documented** | Well-known discovery, host:port preservation, dynamic flows, password & SSO token login. |
| **US-402** | Generic Mobile User | Group chat in Family, Org, and Circle rooms | **Partial** (`lib/screens/circles_screen.dart`, `lib/services/matrix_service.dart`) | **Partial** (`test/user_stories_test.dart`) | **Documented** | Sends/caches `m.room.message` in org/circle rooms; no incoming `/sync` chat ingestion and no Family room chat. |
| **US-403** | Generic Mobile User | Offline-first schedule, route, & profile viewing | **Partial** (`lib/services/database_service.dart`) | **Partial** (`test/database_service_test.dart`) | **Documented** | Local SQLite reads work offline; DB is unencrypted. |
| **US-404** | Generic Mobile User | Application theme (Light/Dark) & notifications | **Implemented** (`lib/screens/settings_screen.dart`, `lib/main.dart`, `lib/services/matrix_service.dart`) | **Passed** (`test/matrix_service_test.dart`, `test/settings_device_verification_test.dart`) | **Documented** | Light/Dark theme and notification sound sync per-user via Matrix account data (`org.carpool.user_settings`) with local SQLite cache. |
| **US-405** | Generic Mobile User | Matrix device verification key management & SSSS cross-signing | **Implemented** (`lib/screens/settings_screen.dart`, `lib/services/matrix_service.dart`, `lib/services/matrix_ssss.dart`, `lib/services/matrix_device_keys.dart`) | **Passed** (`test/matrix_service_test.dart`, `test/matrix_ssss_test.dart`, `test/matrix_device_keys_test.dart`, `test/settings_device_verification_test.dart`) | **Documented** | Real SSSS Base58/PBKDF2 key derivation, AES-CTR/HMAC decryption, Ed25519/Curve25519 device keys, cross-signing signature upload, trust shields, and session lifecycle management. |
| **US-406** | Generic Mobile User | Local cached database cleanup on logout | **Implemented** (`lib/services/database_service.dart`, `lib/screens/settings_screen.dart`, `lib/services/matrix_service.dart`) | **Passed** (`test/database_service_test.dart`, `test/matrix_service_test.dart`, `test/settings_device_verification_test.dart`) | **Documented** | Logout confirmation dialog calls `purgeAllData()` before `matrix.logout()`. `syncJoinedRooms()`, `fetchUserPreferences()`, and `fetchFamilyProfile()` restore preferences, families/members, orgs, privacy policies, circles, schedules, org participants, signups/claims/transfers, announcements, attendance, and chat on next login. *(Note: external `.ics` occurrences are re-fetched from `ical_feed_url`, not stored as Matrix events.)* |
| **Scenario C-1** | Parent + Driver | Single user managing family & driving carpool | **Partial** | **Gap** | **Documented** | Tabs allow switching, but no end-to-end test covers the combined flow. |
| **Scenario C-2** | Coordinator + Parent | Coach organizing space & registering own child | **Partial** | **Gap** | **Documented** | Possible via Circles + Schedule screens; untested end-to-end. |
| **Scenario C-3** | Parent w/ Multi-Kids | Managing children in separate overlapping circles | **Implemented** (`lib/screens/schedule_screen.dart`) | **Passed** (`test/schedule_screen_test.dart`) | **Documented** | Separate schedules/signups per participant & activity with unified view, checkbox filter pane, and cross-activity conflict banner. |
| **Scenario C-4** | Single-Adult Household | Single parent admin managing family unit | **Partial** | **Gap** | **Documented** | Allowed by schema; not explicitly tested. |
| **Scenario C-5** | Coordinator + Driver | Activity coordinator taking over drive | **Partial** | **Gap** | **Documented** | Possible via Circles + Schedule screens; untested end-to-end. |
| **Scenario C-6** | Co-Parenting Admin | Dual household custody schedule & location handling | **Partial** | **Partial** (`test/user_stories_test.dart`) | **Documented** | Route resolution works in UTC; no UI editor for custody schedules. |
| **Scenario C-7** | Parent + Helper | Delegated babysitter / grandparent driver permissions | **Model Only** | **Weak** (`test/user_stories_test.dart`) | **Documented** | Only a flag on `FamilyMember`; no scoped permissions UI or enforcement. |

---

## ❓ Open Product & Design Decisions

Resolved:
- **Multi-child & multi-schedule UX (US-107, US-113, C-3)**: Separate schedules per activity and per participant (including drivers committed to a route), displayed in a unified timeline with a collapsible checkbox filter pane.
- **Themes (US-404)**: Light and dark modes only (no additional themes at this time), stored per-user in Matrix account data (`org.carpool.user_settings`) alongside `notification_sound`.
- **Logout data purge (US-406)**: Logout clears the local SQLite cache via `purgeAllData()` after confirmation; user preferences, family profile, organizations, circles, schedules, participants, signups/claims/transfers, announcements, attendance, and chat restore from Matrix on next login.

Still open:
1. **Seat allocation & waitlist policy (US-209)**: Should allocation be strictly first-come-first-served, or support driver-chosen priority/proximity rules and waitlists?
2. **Active-window privacy model (US-109, US-307, US-310)**: How is the "active commute window" bounded (e.g., 60 min before departure until drop-off), and should coordinates/medical notes be encrypted per-event to the driver's Olm/Megolm device keys once native E2EE is integrated?
3. **1-on-1 DM prevention (US-402)**: Simply omitting DM UI in this app is straightforward, but Matrix accounts can still DM each other in external clients like Element. Confirm whether UI-only omission is sufficient.

---

## 🛠️ Architectural & System Requirements

1. **Decentralized Matrix Paradigm**: Zero custom cloud backend servers. Shared group states, profiles, and sign-ups are stored in encrypted Matrix rooms (`m.room.state` and custom `org.carpool.*` payload messages).
2. **Local Persistence**: Uses local SQLite database (`sqflite`) for instant, offline-first data caching and optimistic UI updates.
3. **Client-Side Route Engine**: Runs Haversine distance-based Traveling Salesperson Problem (TSP) waypoint optimization directly on the driver's device.
4. **End-to-End Encryption (E2EE)**: End-to-end Megolm room encryption for child names, family addresses, coordinates, and schedules.
5. **Responsive Mobile Interface**: Responsive UI targeting Android mobile devices with Material Design 3 components, clear empty states, and intuitive navigation.

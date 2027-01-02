import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'package:path/path.dart' as p;

import '../models/models.dart';

class DatabaseService extends ChangeNotifier {
  Database? _db;

  Database get db {
    if (_db == null) {
      throw Exception('Database not initialized. Call initDatabase() first.');
    }
    return _db!;
  }

  Future<void> initDatabase({String? inMemoryPath}) async {
    if (_db != null) return;

    if (kIsWeb) {
      databaseFactory = databaseFactoryFfiWeb;
    }

    final String path = inMemoryPath ?? (kIsWeb ? 'carpool_coordinator.db' : p.join(await getDatabasesPath(), 'carpool_coordinator.db'));

    _db = await openDatabase(
      path,
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE local_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_families (
            family_room_id TEXT PRIMARY KEY,
            family_name TEXT NOT NULL,
            latitude REAL NOT NULL,
            longitude REAL NOT NULL,
            address_text TEXT,
            last_updated INTEGER NOT NULL
          )
        ''');

        await db.execute('''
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
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_organizations (
            org_id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            ical_feed_url TEXT,
            matrix_space_id TEXT,
            homeserver_url TEXT DEFAULT 'https://matrix.org',
            additional_ical_feeds_json TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_carpool_circles (
            circle_id TEXT PRIMARY KEY,
            org_id TEXT NOT NULL,
            name TEXT NOT NULL,
            matrix_room_id TEXT,
            pickup_address TEXT,
            FOREIGN KEY (org_id) REFERENCES cached_organizations (org_id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_org_participants (
            id TEXT PRIMARY KEY,
            org_id TEXT NOT NULL,
            member_id TEXT NOT NULL,
            circle_id TEXT,
            circle_room_id TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_chat_messages (
            id TEXT PRIMARY KEY,
            room_id TEXT NOT NULL,
            sender_id TEXT NOT NULL,
            sender_name TEXT NOT NULL,
            content TEXT NOT NULL,
            timestamp INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_schedules (
            schedule_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            ical_feed_url TEXT,
            latitude REAL NOT NULL,
            longitude REAL NOT NULL,
            address_text TEXT,
            homeserver_url TEXT DEFAULT 'https://matrix.org'
          )
        ''');

        await db.execute('''
          CREATE TABLE local_ical_events (
            id TEXT PRIMARY KEY,
            schedule_id TEXT NOT NULL,
            title TEXT NOT NULL,
            start_time INTEGER NOT NULL,
            end_time INTEGER NOT NULL,
            FOREIGN KEY (schedule_id) REFERENCES cached_schedules (schedule_id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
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
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_attendance_records (
            id TEXT PRIMARY KEY,
            schedule_id TEXT NOT NULL,
            circle_room_id TEXT,
            event_timestamp INTEGER NOT NULL,
            member_id TEXT NOT NULL,
            check_in_type TEXT NOT NULL,
            timestamp INTEGER NOT NULL,
            driver_id TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_announcements (
            id TEXT PRIMARY KEY,
            schedule_id TEXT NOT NULL,
            circle_room_id TEXT,
            title TEXT NOT NULL,
            message TEXT NOT NULL,
            is_urgent INTEGER DEFAULT 0,
            timestamp INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_routes (
            id TEXT PRIMARY KEY,
            schedule_id TEXT NOT NULL,
            event_timestamp INTEGER NOT NULL,
            driver_id TEXT NOT NULL,
            estimated_departure INTEGER NOT NULL,
            waypoints_json TEXT NOT NULL,
            route_polyline TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE cached_pending_events (
            id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            room_id TEXT NOT NULL,
            schedule_id TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE consented_pii_cache (
            family_room_id TEXT NOT NULL,
            circle_room_id TEXT NOT NULL,
            member_id TEXT NOT NULL,
            driver_user_id TEXT NOT NULL,
            grant_room_id TEXT NOT NULL DEFAULT '',
            sender_id TEXT NOT NULL DEFAULT '',
            granted_fields TEXT NOT NULL,
            address_text TEXT,
            latitude REAL,
            longitude REAL,
            custody_schedule_json TEXT,
            medical_notes TEXT,
            emergency_contact TEXT,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (family_room_id, circle_room_id, member_id, driver_user_id)
          )
        ''');
      },
    );
    notifyListeners();
  }

  // --- Settings CRUD ---
  Future<void> setSetting(String key, String value) async {
    await db.insert(
      'local_settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<String?> getSetting(String key) async {
    final res = await db.query(
      'local_settings',
      where: 'key = ?',
      whereArgs: [key],
    );
    if (res.isNotEmpty) {
      return res.first['value'] as String?;
    }
    return null;
  }

  // --- Schedules CRUD ---
  Future<List<Schedule>> getSchedules() async {
    final res = await db.query('cached_schedules');
    return res.map((m) => Schedule.fromMap(m)).toList();
  }

  Future<void> insertSchedule(Schedule schedule) async {
    await db.insert(
      'cached_schedules',
      schedule.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  // --- Local iCal Events CRUD ---
  Future<List<LocalIcalEvent>> getIcalEvents(String scheduleId) async {
    final res = await db.query(
      'local_ical_events',
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
      orderBy: 'start_time ASC',
    );
    return res.map((m) => LocalIcalEvent.fromMap(m)).toList();
  }

  Future<List<LocalIcalEvent>> getAllIcalEvents() async {
    final res = await db.query(
      'local_ical_events',
      orderBy: 'start_time ASC',
    );
    return res.map((m) => LocalIcalEvent.fromMap(m)).toList();
  }

  Future<void> insertIcalEvents(List<LocalIcalEvent> events) async {
    final batch = db.batch();
    for (final e in events) {
      batch.insert('local_ical_events', e.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    notifyListeners();
  }

  // --- Signups CRUD ---
  Future<List<Signup>> getSignups(String scheduleId) async {
    final res = await db.query(
      'cached_signups',
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
    );
    return res.map((m) => Signup.fromMap(m)).toList();
  }

  Future<List<Signup>> getAllSignups() async {
    final res = await db.query('cached_signups');
    return res.map((m) => Signup.fromMap(m)).toList();
  }

  Future<List<Signup>> getSignupsByEvent(String scheduleId, int eventTimestamp) async {
    final res = await db.query(
      'cached_signups',
      where: 'schedule_id = ? AND event_timestamp = ?',
      whereArgs: [scheduleId, eventTimestamp],
      orderBy: 'role DESC',
    );
    return res.map((m) => Signup.fromMap(m)).toList();
  }

  Future<void> insertSignup(Signup signup) async {
    await db.insert(
      'cached_signups',
      signup.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<void> deleteSignup(String scheduleId, int eventTimestamp, String memberId) async {
    await db.delete(
      'cached_signups',
      where: 'schedule_id = ? AND event_timestamp = ? AND member_id = ?',
      whereArgs: [scheduleId, eventTimestamp, memberId],
    );
    notifyListeners();
  }

  // --- Families & Members CRUD ---
  Future<List<Family>> getAllFamilies() async {
    final res = await db.query('cached_families');
    return res.map((m) => Family.fromMap(m)).toList();
  }

  Future<Family?> getFamily(String familyRoomId) async {
    final res = await db.query(
      'cached_families',
      where: 'family_room_id = ?',
      whereArgs: [familyRoomId],
    );
    if (res.isNotEmpty) {
      return Family.fromMap(res.first);
    }
    return null;
  }

  Future<void> insertFamily(Family family) async {
    await db.insert(
      'cached_families',
      family.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<List<FamilyMember>> getFamilyMembers(String familyRoomId) async {
    final res = await db.query(
      'cached_family_members',
      where: 'family_room_id = ?',
      whereArgs: [familyRoomId],
    );
    return res.map((m) => FamilyMember.fromMap(m)).toList();
  }

  Future<List<FamilyMember>> getAllFamilyMembers() async {
    final res = await db.query('cached_family_members');
    return res.map((m) => FamilyMember.fromMap(m)).toList();
  }

  Future<void> insertFamilyMember(FamilyMember member) async {
    await db.insert(
      'cached_family_members',
      member.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<void> deleteFamilyMember(String memberId) async {
    await db.delete(
      'cached_family_members',
      where: 'member_id = ?',
      whereArgs: [memberId],
    );
    notifyListeners();
  }

  // --- Organizations CRUD ---
  Future<List<Organization>> getOrganizations() async {
    final res = await db.query('cached_organizations');
    return res.map((m) => Organization.fromMap(m)).toList();
  }

  Future<Organization?> getOrganization(String orgId) async {
    final res = await db.query(
      'cached_organizations',
      where: 'org_id = ?',
      whereArgs: [orgId],
    );
    if (res.isNotEmpty) return Organization.fromMap(res.first);
    return null;
  }

  Future<void> insertOrganization(Organization org) async {
    await db.insert(
      'cached_organizations',
      org.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<void> deleteOrganization(String orgId) async {
    await db.delete('cached_organizations', where: 'org_id = ?', whereArgs: [orgId]);
    notifyListeners();
  }

  // --- Carpool Circles CRUD ---
  Future<List<CarpoolCircle>> getCarpoolCircles(String orgId) async {
    final res = await db.query(
      'cached_carpool_circles',
      where: 'org_id = ?',
      whereArgs: [orgId],
    );
    return res.map((m) => CarpoolCircle.fromMap(m)).toList();
  }

  Future<List<CarpoolCircle>> getAllCarpoolCircles() async {
    final res = await db.query('cached_carpool_circles');
    return res.map((m) => CarpoolCircle.fromMap(m)).toList();
  }

  Future<void> insertCarpoolCircle(CarpoolCircle circle) async {
    await db.insert(
      'cached_carpool_circles',
      circle.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<void> deleteCarpoolCircle(String circleId) async {
    await db.delete('cached_carpool_circles', where: 'circle_id = ?', whereArgs: [circleId]);
    notifyListeners();
  }

  // --- Organization Participants CRUD ---
  Future<List<OrganizationParticipant>> getOrgParticipants(String orgId) async {
    final res = await db.query(
      'cached_org_participants',
      where: 'org_id = ?',
      whereArgs: [orgId],
    );
    return res.map((m) => OrganizationParticipant.fromMap(m)).toList();
  }

  Future<List<OrganizationParticipant>> getAllOrgParticipants() async {
    final res = await db.query('cached_org_participants');
    return res.map((m) => OrganizationParticipant.fromMap(m)).toList();
  }

  Future<void> insertOrgParticipant(OrganizationParticipant participant) async {
    await db.insert(
      'cached_org_participants',
      participant.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<void> deleteOrgParticipant(String orgId, String memberId) async {
    await db.delete(
      'cached_org_participants',
      where: 'org_id = ? AND member_id = ?',
      whereArgs: [orgId, memberId],
    );
    notifyListeners();
  }

  // --- Chat Messages CRUD ---
  Future<List<ChatMessage>> getChatMessages(String roomId) async {
    final res = await db.query(
      'cached_chat_messages',
      where: 'room_id = ?',
      whereArgs: [roomId],
      orderBy: 'timestamp ASC',
    );
    return res.map((m) => ChatMessage.fromMap(m)).toList();
  }

  Future<void> insertChatMessage(ChatMessage msg) async {
    await db.insert(
      'cached_chat_messages',
      msg.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  // --- Consented PII Cache CRUD (Driver-Side Isolated Cache) ---
  Future<void> upsertConsentedPii(ConsentedPiiRecord record) async {
    await db.insert(
      'consented_pii_cache',
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<List<ConsentedPiiRecord>> getConsentedPiiForCircle(String circleRoomId) async {
    final res = await db.query(
      'consented_pii_cache',
      where: 'circle_room_id = ?',
      whereArgs: [circleRoomId],
    );
    return res.map((m) => ConsentedPiiRecord.fromMap(m)).toList();
  }

  Future<ConsentedPiiRecord?> getConsentedPii({
    required String circleRoomId,
    required String memberId,
    required String driverUserId,
  }) async {
    final res = await db.query(
      'consented_pii_cache',
      where: 'circle_room_id = ? AND member_id = ? AND driver_user_id = ?',
      whereArgs: [circleRoomId, memberId, driverUserId],
      orderBy: 'updated_at DESC',
    );
    if (res.isNotEmpty) {
      return ConsentedPiiRecord.fromMap(res.first);
    }
    return null;
  }

  Future<List<ConsentedPiiRecord>> getConsentedPiiForGrant({
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
  }) async {
    final res = await db.query(
      'consented_pii_cache',
      where: 'family_room_id = ? AND circle_room_id = ? AND driver_user_id = ?',
      whereArgs: [familyRoomId, circleRoomId, driverUserId],
    );
    return res.map((m) => ConsentedPiiRecord.fromMap(m)).toList();
  }

  Future<void> deleteConsentedPiiForCircle(String circleRoomId) async {
    await db.delete(
      'consented_pii_cache',
      where: 'circle_room_id = ?',
      whereArgs: [circleRoomId],
    );
    notifyListeners();
  }

  Future<void> deleteConsentedPiiForGrant({
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
    String? grantRoomId,
    String? senderId,
  }) async {
    final whereClauses = <String>[
      'family_room_id = ?',
      'circle_room_id = ?',
      'driver_user_id = ?',
    ];
    final whereArgs = <Object?>[familyRoomId, circleRoomId, driverUserId];

    if (grantRoomId != null && grantRoomId.isNotEmpty) {
      whereClauses.add("(grant_room_id = '' OR grant_room_id = ?)");
      whereArgs.add(grantRoomId);
    }
    if (senderId != null && senderId.isNotEmpty) {
      whereClauses.add("(sender_id = '' OR sender_id = ?)");
      whereArgs.add(senderId);
    }

    await db.delete(
      'consented_pii_cache',
      where: whereClauses.join(' AND '),
      whereArgs: whereArgs,
    );
    notifyListeners();
  }

  Future<bool> replaceConsentedPiiForGrant({
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
    String? grantRoomId,
    String? senderId,
    required List<ConsentedPiiRecord> records,
  }) async {
    for (final record in records) {
      if (record.familyRoomId != familyRoomId ||
          record.circleRoomId != circleRoomId ||
          record.driverUserId != driverUserId) {
        throw ArgumentError(
          'ConsentedPiiRecord scope mismatch for grant ($familyRoomId, $circleRoomId, $driverUserId)',
        );
      }
    }

    final cleanGrantRoomId = grantRoomId?.trim() ?? '';
    final cleanSenderId = senderId?.trim() ?? '';
    var applied = false;

    await db.transaction((txn) async {
      final existingRows = await txn.query(
        'consented_pii_cache',
        where:
            'family_room_id = ? AND circle_room_id = ? AND driver_user_id = ?',
        whereArgs: [familyRoomId, circleRoomId, driverUserId],
      );

      final hasForeignOwner = cleanGrantRoomId.isNotEmpty &&
          cleanSenderId.isNotEmpty &&
          existingRows.any((row) {
            final existingRoom = row['grant_room_id'] as String? ?? '';
            final existingSender = row['sender_id'] as String? ?? '';
            return existingRoom.isNotEmpty &&
                existingRoom != cleanGrantRoomId &&
                existingSender.isNotEmpty &&
                existingSender != cleanSenderId;
          });
      if (hasForeignOwner) {
        // Never allow a grant room owned by a different room & sender to
        // overwrite or wipe an existing family's cached PII rows.
        return;
      }

      await txn.delete(
        'consented_pii_cache',
        where:
            'family_room_id = ? AND circle_room_id = ? AND driver_user_id = ?',
        whereArgs: [familyRoomId, circleRoomId, driverUserId],
      );
      for (final record in records) {
        if (record.grantedFields.isEmpty) continue;
        final row = record.toMap();
        if (cleanGrantRoomId.isNotEmpty &&
            (row['grant_room_id'] as String? ?? '').isEmpty) {
          row['grant_room_id'] = cleanGrantRoomId;
        }
        if (cleanSenderId.isNotEmpty &&
            (row['sender_id'] as String? ?? '').isEmpty) {
          row['sender_id'] = cleanSenderId;
        }
        await txn.insert(
          'consented_pii_cache',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      applied = true;
    });
    if (applied) {
      notifyListeners();
    }
    return applied;
  }

  // --- Pending Events CRUD (Active Drive Dead-Zone Queueing) ---
  Future<void> insertPendingEvent(
    String id,
    String eventType,
    String roomId,
    String scheduleId,
    String payloadJson,
  ) async {
    await db.insert(
      'cached_pending_events',
      {
        'id': id,
        'event_type': eventType,
        'room_id': roomId,
        'schedule_id': scheduleId,
        'payload_json': payloadJson,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> getPendingEvents() async {
    final res = await db.query('cached_pending_events', orderBy: 'created_at ASC');
    return res;
  }

  Future<void> deletePendingEvent(String id) async {
    await db.delete('cached_pending_events', where: 'id = ?', whereArgs: [id]);
    notifyListeners();
  }

  // --- Attendance Records CRUD (US-312) ---
  Future<List<AttendanceRecord>> getAttendanceRecords(String scheduleId, int eventTimestamp) async {
    final res = await db.query(
      'cached_attendance_records',
      where: 'schedule_id = ? AND event_timestamp = ?',
      whereArgs: [scheduleId, eventTimestamp],
      orderBy: 'timestamp ASC',
    );
    return res.map((m) => AttendanceRecord.fromMap(m)).toList();
  }

  Future<void> insertAttendanceRecord(AttendanceRecord record) async {
    await db.insert(
      'cached_attendance_records',
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  // --- Announcements CRUD (US-309, US-311) ---
  Future<List<Announcement>> getAnnouncements(String scheduleId) async {
    final res = await db.query(
      'cached_announcements',
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
      orderBy: 'timestamp DESC',
    );
    return res.map((m) => Announcement.fromMap(m)).toList();
  }

  Future<List<Announcement>> getAllAnnouncements() async {
    final res = await db.query(
      'cached_announcements',
      orderBy: 'timestamp DESC',
    );
    return res.map((m) => Announcement.fromMap(m)).toList();
  }

  Future<void> insertAnnouncement(Announcement announcement) async {
    await db.insert(
      'cached_announcements',
      announcement.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    notifyListeners();
  }

  // --- Data Purging / Offboarding (US-306, US-406) ---
  Future<void> purgeAllData() async {
    await db.delete('cached_families');
    await db.delete('cached_family_members');
    await db.delete('cached_organizations');
    await db.delete('cached_carpool_circles');
    await db.delete('cached_org_participants');
    await db.delete('cached_chat_messages');
    await db.delete('cached_schedules');
    await db.delete('local_ical_events');
    await db.delete('cached_signups');
    await db.delete('cached_routes');
    await db.delete('cached_pending_events');
    await db.delete('cached_attendance_records');
    await db.delete('cached_announcements');
    await db.delete('consented_pii_cache');
    await db.delete('local_settings');
    notifyListeners();
  }
}

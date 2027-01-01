import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/screens/schedule_screen.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_service.dart';

class _RecordingMatrixService extends MatrixService {
  final List<Map<String, dynamic>> sentSignups = [];

  _RecordingMatrixService({required super.dbService})
      : super(client: MockClient((_) async => http.Response('{}', 200)));

  @override
  String get username => '@parent:matrix.org';

  @override
  bool get isLoggedIn => true;

  @override
  bool get isOffline => true;

  @override
  Future<void> sendSignup(
    String scheduleId,
    String memberId,
    String role,
    String status,
    int eventTimestamp, {
    String equipmentTags = '',
    int boosterCount = 0,
    int seatCapacity = 4,
    String claimedByDriverId = '',
    bool handoffPinRequired = false,
    String handoffPin = '',
    String transferredFromDriverId = '',
  }) async {
    sentSignups.add({
      'scheduleId': scheduleId,
      'memberId': memberId,
      'role': role,
      'status': status,
      'eventTimestamp': eventTimestamp,
      'seatCapacity': seatCapacity,
      'handoffPinRequired': handoffPinRequired,
      'handoffPin': handoffPin,
    });
    await super.sendSignup(
      scheduleId,
      memberId,
      role,
      status,
      eventTimestamp,
      equipmentTags: equipmentTags,
      boosterCount: boosterCount,
      seatCapacity: seatCapacity,
      claimedByDriverId: claimedByDriverId,
      handoffPinRequired: handoffPinRequired,
      handoffPin: handoffPin,
      transferredFromDriverId: transferredFromDriverId,
    );
  }
}

Future<DatabaseService> _seedDb({
  bool withFullDriver = false,
  bool withUrgentAlert = false,
}) async {
  final db = DatabaseService();
  await db.initDatabase(inMemoryPath: inMemoryDatabasePath);

  await db.insertSchedule(Schedule(
    scheduleId: 'sched_1',
    title: 'U10 Soccer',
    icalFeedUrl: '',
    latitude: 34.0415,
    longitude: -118.4520,
    addressText: 'Clover Park',
  ));

  final eventTs = DateTime.utc(2026, 11, 20, 17, 0).millisecondsSinceEpoch;
  await db.insertIcalEvents([
    LocalIcalEvent(
      id: 'ev_1',
      scheduleId: 'sched_1',
      title: 'Friday Soccer Practice',
      startTime: eventTs,
      endTime: eventTs + 3600000,
    ),
  ]);

  await db.insertFamily(Family(
    matrixId: '@parent:matrix.org',
    familyName: 'Parent Family',
    latitude: 34.0200,
    longitude: -118.4800,
    addressText: '100 Home St',
    lastUpdated: 0,
  ));
  await db.insertFamilyMember(FamilyMember(
    memberId: 'parent_1',
    matrixId: '@parent:matrix.org',
    name: 'Pat Parent',
    role: 'parent',
    isAdult: true,
    canDrive: true,
  ));
  await db.insertFamilyMember(FamilyMember(
    memberId: 'child_1',
    matrixId: '@parent:matrix.org',
    name: 'Sam Child',
    role: 'child',
    isAdult: false,
  ));

  if (withFullDriver) {
    await db.insertSignup(Signup(
      id: 'drv_full',
      scheduleId: 'sched_1',
      eventTimestamp: eventTs,
      memberId: 'other_driver',
      role: 'driver',
      status: 'scheduled',
      seatCapacity: 1,
    ));
    await db.insertSignup(Signup(
      id: 'rider_existing',
      scheduleId: 'sched_1',
      eventTimestamp: eventTs,
      memberId: 'other_child',
      role: 'rider',
      status: 'claimed',
      claimedByDriverId: 'other_driver',
    ));
  }

  if (withUrgentAlert) {
    await db.insertAnnouncement(Announcement(
      id: 'ann_urgent',
      scheduleId: 'sched_1',
      title: 'Weather Cancellation',
      message: 'Practice cancelled due to lightning.',
      isUrgent: true,
      timestamp: eventTs,
    ));
  }

  addTearDown(() async {
    await db.db.close();
  });
  return db;
}

Widget _wrap(DatabaseService db, _RecordingMatrixService matrix) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<DatabaseService>.value(value: db),
      ChangeNotifierProvider<MatrixService>.value(value: matrix),
    ],
    child: const MaterialApp(home: ScheduleScreen()),
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() {
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  group('ScheduleScreen Widget Tests', () {
    testWidgets('blocks rider signup when vehicle seat capacity is full (US-206)', (tester) async {
      final db = await _seedDb(withFullDriver: true);
      final matrix = _RecordingMatrixService(dbService: db);

      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Vehicle is full (1/1 seats taken)'), findsOneWidget);
      expect(matrix.sentSignups, isEmpty);
    });

    testWidgets('requires custom numeric handoff PIN instead of hardcoded 1234 (US-212)', (tester) async {
      final db = await _seedDb();
      final matrix = _RecordingMatrixService(dbService: db);

      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Request PIN Verification for Handoff'));
      await tester.pumpAndSettle();

      // Try confirming with empty PIN
      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a 4–6 digit numeric PIN'), findsOneWidget);

      // Enter user-chosen PIN and confirm
      await tester.enterText(find.widgetWithText(TextField, 'Handoff PIN (4–6 digits)'), '7391');
      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();

      expect(matrix.sentSignups.length, equals(1));
      expect(matrix.sentSignups.first['handoffPinRequired'], isTrue);
      expect(matrix.sentSignups.first['handoffPin'], equals('7391'));
    });

    testWidgets('volunteering as driver dispatches via MatrixService.sendSignup (US-201)', (tester) async {
      final db = await _seedDb();
      final matrix = _RecordingMatrixService(dbService: db);

      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Drive'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(matrix.sentSignups.length, equals(1));
      expect(matrix.sentSignups.first['role'], equals('driver'));
      expect(matrix.sentSignups.first['memberId'], equals('parent_1'));
      expect(matrix.sentSignups.first['seatCapacity'], equals(4));
    });

    testWidgets('renders urgent announcement banner (US-311)', (tester) async {
      final db = await _seedDb(withUrgentAlert: true);
      final matrix = _RecordingMatrixService(dbService: db);

      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      expect(find.text('Weather Cancellation'), findsOneWidget);
      expect(find.text('Practice cancelled due to lightning.'), findsOneWidget);
    });

    testWidgets('filter window pane toggles activities and participants including committed drivers (US-107, US-113, C-3)', (tester) async {
      final db = DatabaseService();
      await db.initDatabase(inMemoryPath: inMemoryDatabasePath);
      addTearDown(() async => db.db.close());

      final eventTs = DateTime.utc(2026, 11, 20, 17, 0).millisecondsSinceEpoch;
      await db.insertFamily(Family(
        matrixId: '@parent:matrix.org',
        familyName: 'Smith Family',
        latitude: 34.02,
        longitude: -118.48,
        addressText: '100 Home St',
        lastUpdated: 0,
      ));
      await db.insertFamilyMember(FamilyMember(
        memberId: 'child_maya',
        matrixId: '@parent:matrix.org',
        name: 'Maya',
        role: 'child',
        isAdult: false,
      ));
      await db.insertFamilyMember(FamilyMember(
        memberId: 'child_leo',
        matrixId: '@parent:matrix.org',
        name: 'Leo',
        role: 'child',
        isAdult: false,
      ));
      await db.insertFamilyMember(FamilyMember(
        memberId: 'driver_pat',
        matrixId: '@parent:matrix.org',
        name: 'Pat',
        role: 'parent',
        isAdult: true,
        canDrive: true,
      ));

      await db.insertSchedule(Schedule(
        scheduleId: 'sched_soccer',
        title: 'Soccer',
        icalFeedUrl: '',
        latitude: 34.04,
        longitude: -118.45,
        addressText: 'Field 1',
      ));
      await db.insertSchedule(Schedule(
        scheduleId: 'sched_piano',
        title: 'Piano',
        icalFeedUrl: '',
        latitude: 34.05,
        longitude: -118.46,
        addressText: 'Studio A',
      ));

      // Overlapping events across two separate schedules
      await db.insertIcalEvents([
        LocalIcalEvent(
          id: 'ev_soccer',
          scheduleId: 'sched_soccer',
          title: 'Soccer Practice',
          startTime: eventTs,
          endTime: eventTs + 3600000,
        ),
        LocalIcalEvent(
          id: 'ev_piano',
          scheduleId: 'sched_piano',
          title: 'Piano Lesson',
          startTime: eventTs + 1800000,
          endTime: eventTs + 5400000,
        ),
      ]);

      // Maya in Soccer, Leo in Piano, Pat committed to drive Soccer
      await db.insertOrgParticipant(OrganizationParticipant(id: 'op1', orgId: 'sched_soccer', memberId: 'child_maya'));
      await db.insertOrgParticipant(OrganizationParticipant(id: 'op2', orgId: 'sched_piano', memberId: 'child_leo'));
      await db.insertSignup(Signup(
        id: 'drv_pat_soccer',
        scheduleId: 'sched_soccer',
        eventTimestamp: eventTs,
        memberId: 'driver_pat',
        role: 'driver',
        status: 'scheduled',
        seatCapacity: 4,
      ));

      final matrix = _RecordingMatrixService(dbService: db);
      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      // Default full-family view shows both events and detects the cross-schedule conflict.
      expect(find.text('Soccer Practice'), findsOneWidget);
      expect(find.text('Piano Lesson'), findsOneWidget);
      expect(find.text('Schedule Conflict Detected!'), findsOneWidget);

      // Open the filter window pane.
      await tester.tap(find.text('Filters'));
      await tester.pumpAndSettle();

      // Uncheck Leo -> Piano Lesson hides, Soccer remains, conflict disappears.
      await tester.tap(find.byKey(const ValueKey('filter_member_child_leo')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsOneWidget);
      expect(find.text('Piano Lesson'), findsNothing);
      expect(find.text('Schedule Conflict Detected!'), findsNothing);

      // Uncheck Maya -> Soccer still visible because driver Pat is still checked and committed to drive it!
      await tester.tap(find.byKey(const ValueKey('filter_member_child_maya')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsOneWidget);

      // Uncheck Soccer activity -> Soccer hides.
      await tester.tap(find.byKey(const ValueKey('filter_schedule_sched_soccer')));
      await tester.pumpAndSettle();
      expect(find.text('Soccer Practice'), findsNothing);
      expect(find.text('No events match the selected filters.'), findsOneWidget);
    });

    testWidgets('shows child picker when multiple children exist for per-participant Ride signup (US-105)', (tester) async {
      final db = DatabaseService();
      await db.initDatabase(inMemoryPath: inMemoryDatabasePath);
      addTearDown(() async => db.db.close());

      final eventTs = DateTime.utc(2026, 11, 20, 17, 0).millisecondsSinceEpoch;
      await db.insertFamily(Family(
        matrixId: '@parent:matrix.org',
        familyName: 'Smith Family',
        latitude: 34.02,
        longitude: -118.48,
        addressText: '100 Home St',
        lastUpdated: 0,
      ));
      await db.insertFamilyMember(FamilyMember(
        memberId: 'child_maya',
        matrixId: '@parent:matrix.org',
        name: 'Maya',
        role: 'child',
        isAdult: false,
      ));
      await db.insertFamilyMember(FamilyMember(
        memberId: 'child_leo',
        matrixId: '@parent:matrix.org',
        name: 'Leo',
        role: 'child',
        isAdult: false,
      ));
      await db.insertSchedule(Schedule(
        scheduleId: 'sched_soccer',
        title: 'Soccer',
        icalFeedUrl: '',
        latitude: 34.04,
        longitude: -118.45,
        addressText: 'Field 1',
      ));
      await db.insertIcalEvents([
        LocalIcalEvent(
          id: 'ev_soccer',
          scheduleId: 'sched_soccer',
          title: 'Soccer Practice',
          startTime: eventTs,
          endTime: eventTs + 3600000,
        ),
      ]);

      final matrix = _RecordingMatrixService(dbService: db);
      await tester.pumpWidget(_wrap(db, matrix));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ride'));
      await tester.pumpAndSettle();
      expect(find.text('Select Child for Ride'), findsOneWidget);

      await tester.tap(find.text('Leo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm Ride Request'));
      await tester.pumpAndSettle();

      expect(matrix.sentSignups.length, equals(1));
      expect(matrix.sentSignups.first['memberId'], equals('child_leo'));
    });
  });
}

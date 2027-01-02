import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/active_drive_outbox.dart';
import 'package:carpool_coordinator/services/active_route_room_service.dart';
import 'package:carpool_coordinator/services/background_streaming_service.dart';
import 'package:carpool_coordinator/services/carpool_matrix_service.dart';
import 'package:carpool_coordinator/services/database_service.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:carpool_coordinator/services/matrix_session_service.dart';
import 'package:carpool_coordinator/services/matrix_verification_service.dart';
import 'package:carpool_coordinator/services/pii_consent_service.dart';
import 'package:carpool_coordinator/services/sso_redirect_helper.dart';

import 'support/fake_matrix_gateway.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('MatrixSessionService', () {
    late DatabaseService dbService;
    late FakeMatrixGateway gateway;
    late SsoRedirectHelper ssoRedirectHelper;
    late MatrixSessionService sessionService;

    setUp(() async {
      dbService = DatabaseService();
      await dbService.initDatabase(inMemoryPath: inMemoryDatabasePath);
      gateway = FakeMatrixGateway();
      ssoRedirectHelper = UriSsoRedirectHelper(
        Uri.parse('https://app.carpool.example/callback'),
      );
      sessionService = MatrixSessionService(
        gateway: gateway,
        dbService: dbService,
        ssoRedirectHelper: ssoRedirectHelper,
      );
    });

    tearDown(() async {
      sessionService.dispose();
      gateway.dispose();
      await dbService.purgeAllData();
      await dbService.db.close();
    });

    test('starts logged out with default preferences and sync status', () {
      expect(sessionService.isLoggedIn, isFalse);
      expect(sessionService.userId, isEmpty);
      expect(sessionService.homeserver, equals('https://matrix.org'));
      expect(sessionService.deviceId, isEmpty);
      expect(sessionService.themeMode, equals('light'));
      expect(sessionService.notificationSound, equals('Default'));
      expect(sessionService.syncStatus, equals(SyncStatus.waitingForResponse));
    });

    test('parseHomeserverDomain preserves host:port and rejects invalid inputs', () {
      expect(
        sessionService.parseHomeserverDomain('@alice:example.org:8448'),
        equals('example.org:8448'),
      );
      expect(
        sessionService.parseHomeserverDomain('@alice:matrix.org'),
        equals('matrix.org'),
      );
      expect(
        sessionService.parseHomeserverDomain('https://example.org:8448/path'),
        equals('example.org:8448'),
      );
      expect(
        sessionService.parseHomeserverDomain('http://localhost:8008'),
        equals('localhost:8008'),
      );
      expect(
        sessionService.parseHomeserverDomain('example.org:8448'),
        equals('example.org:8448'),
      );
      expect(
        sessionService.parseHomeserverDomain('example.org/'),
        equals('example.org'),
      );
      expect(
        sessionService.parseHomeserverDomain('alice:example.org'),
        equals('example.org'),
      );
      expect(sessionService.parseHomeserverDomain(''), isNull);
      expect(sessionService.parseHomeserverDomain('   '), isNull);
      expect(sessionService.parseHomeserverDomain('alice'), isNull);
      expect(sessionService.parseHomeserverDomain('@alice:'), isNull);
    });

    test('discoverHomeserver and getLoginFlows delegate to gateway', () async {
      gateway.wellKnownMap['example.org'] = 'https://matrix.example.org:8448';
      gateway.configuredLoginFlows = [
        {'type': 'm.login.password'},
        {
          'type': 'm.login.sso',
          'identity_providers': [
            {'id': 'oidc', 'name': 'Community SSO'},
          ],
        },
      ];

      final discovered = await sessionService.discoverHomeserver('example.org');
      expect(discovered, equals('https://matrix.example.org:8448'));

      final flows = await sessionService.getLoginFlows(
        homeserverUrl: 'example.org',
      );
      expect(flows['flows'], hasLength(2));
      expect(flows['flows'][0]['type'], equals('m.login.password'));
    });

    test('getSsoRedirectUrl builds redirect URL via SsoRedirectHelper', () {
      final baseUrl = sessionService.getSsoRedirectUrl(
        homeserverUrl: 'https://matrix.example.org:8448/',
      );
      expect(
        baseUrl,
        equals(
          'https://matrix.example.org:8448/_matrix/client/v3/login/sso/redirect'
          '?redirectUrl=${Uri.encodeComponent('https://app.carpool.example/callback')}',
        ),
      );

      final idpUrl = sessionService.getSsoRedirectUrl(
        homeserverUrl: 'matrix.example.org',
        idpId: 'oidc',
      );
      expect(
        idpUrl,
        equals(
          'https://matrix.example.org/_matrix/client/v3/login/sso/redirect/oidc'
          '?redirectUrl=${Uri.encodeComponent('https://app.carpool.example/callback')}',
        ),
      );
    });

    test('login stores session via gateway, restores org.carpool.user_settings, notifies listeners', () async {
      gateway.seedAccountData(
        '@alice:example.org',
        'org.carpool.user_settings',
        {
          'theme_mode': 'dark',
          'notification_sound': 'Chime',
        },
      );

      var notifications = 0;
      sessionService.addListener(() => notifications++);

      await sessionService.login(
        '@alice:example.org',
        's3cr3t',
        homeserverUrl: 'https://matrix.example.org',
        initialDeviceDisplayName: 'Alice Pixel',
      );

      expect(sessionService.isLoggedIn, isTrue);
      expect(sessionService.userId, equals('@alice:example.org'));
      expect(sessionService.homeserver, equals('https://matrix.example.org'));
      expect(sessionService.deviceId, isNotEmpty);
      expect(sessionService.deviceId, matches(RegExp(r'^DEV_\d+$')));
      expect(sessionService.themeMode, equals('dark'));
      expect(sessionService.notificationSound, equals('Chime'));
      expect(await dbService.getSetting('theme_mode'), equals('dark'));
      expect(await dbService.getSetting('notification_sound'), equals('Chime'));
      expect(notifications, greaterThan(0));
    });

    test('loginWithToken establishes session and restores user preferences', () async {
      gateway.nextTokenUserId = '@bob:example.org';
      gateway.seedAccountData(
        '@bob:example.org',
        'org.carpool.user_settings',
        {
          'theme_mode': 'dark',
          'notification_sound': 'Mute',
        },
      );

      await sessionService.loginWithToken(
        'tok_12345',
        homeserverUrl: 'https://matrix.example.org',
        initialDeviceDisplayName: 'Bob Web',
      );

      expect(sessionService.isLoggedIn, isTrue);
      expect(sessionService.userId, equals('@bob:example.org'));
      expect(sessionService.deviceId, matches(RegExp(r'^DEV_\d+$')));
      expect(sessionService.themeMode, equals('dark'));
      expect(sessionService.notificationSound, equals('Mute'));
    });

    test('loadSession restores persisted gateway session and account data', () async {
      gateway.seedRestorableSession(
        userId: '@alice:example.org',
        homeserver: 'https://matrix.example.org',
        deviceId: 'DEV_RESTORED',
      );
      gateway.seedAccountData(
        '@alice:example.org',
        'org.carpool.user_settings',
        {
          'theme_mode': 'dark',
          'notification_sound': 'Chime',
        },
      );

      await sessionService.loadSession();

      expect(sessionService.isLoggedIn, isTrue);
      expect(sessionService.userId, equals('@alice:example.org'));
      expect(sessionService.homeserver, equals('https://matrix.example.org'));
      expect(sessionService.deviceId, equals('DEV_RESTORED'));
      expect(sessionService.themeMode, equals('dark'));
      expect(sessionService.notificationSound, equals('Chime'));
    });

    test('saveUserPreferences updates local cache and Matrix account data', () async {
      await sessionService.login(
        '@alice:example.org',
        's3cr3t',
        homeserverUrl: 'https://matrix.example.org',
      );

      await sessionService.saveUserPreferences(
        themeMode: 'dark',
        notificationSound: 'Mute',
      );
      // Invalid theme mode must be ignored (only light | dark supported).
      await sessionService.saveUserPreferences(themeMode: 'system');

      expect(sessionService.themeMode, equals('dark'));
      expect(sessionService.notificationSound, equals('Mute'));
      expect(await dbService.getSetting('theme_mode'), equals('dark'));
      expect(await dbService.getSetting('notification_sound'), equals('Mute'));

      final stored = await gateway.getAccountData('org.carpool.user_settings');
      expect(stored, equals({
        'theme_mode': 'dark',
        'notification_sound': 'Mute',
      }));
    });

    test('logout calls gateway logout, wipes DB caches including PII & outbox, and resets state', () async {
      await sessionService.login(
        '@alice:example.org',
        's3cr3t',
        homeserverUrl: 'https://matrix.example.org',
      );
      await sessionService.saveUserPreferences(
        themeMode: 'dark',
        notificationSound: 'Chime',
      );

      await dbService.upsertConsentedPii(ConsentedPiiRecord(
        familyRoomId: '!fam:example.org',
        circleRoomId: '!circle:example.org',
        memberId: 'child_1',
        driverUserId: '@alice:example.org',
        grantedFields: {PiiField.addressCoords, PiiField.medicalNotes},
        addressText: '123 Maple St',
        latitude: 37.7749,
        longitude: -122.4194,
        medicalNotes: 'Peanut allergy',
        updatedAt: 1000,
      ));
      await dbService.insertPendingEvent(
        'txn_1',
        'org.carpool.location',
        '!route:example.org',
        'sched_1',
        '{"lat":37.77,"lng":-122.41}',
      );

      var notifications = 0;
      sessionService.addListener(() => notifications++);

      await sessionService.logout();

      expect(gateway.logoutCallCount, equals(1));
      expect(gateway.isLoggedIn, isFalse);
      expect(sessionService.isLoggedIn, isFalse);
      expect(sessionService.userId, isEmpty);
      expect(sessionService.deviceId, isEmpty);
      expect(sessionService.homeserver, equals('https://matrix.org'));
      expect(sessionService.themeMode, equals('light'));
      expect(sessionService.notificationSound, equals('Default'));
      expect(notifications, greaterThan(0));

      expect(
        await dbService.getConsentedPiiForCircle('!circle:example.org'),
        isEmpty,
      );
      expect(await dbService.getPendingEvents(), isEmpty);
      expect(await dbService.getSetting('theme_mode'), isNull);
      expect(await dbService.getSetting('notification_sound'), isNull);
    });

    test('logout still purges DB and resets state when gateway logout throws', () async {
      await sessionService.login(
        '@alice:example.org',
        's3cr3t',
        homeserverUrl: 'https://matrix.example.org',
      );
      await sessionService.saveUserPreferences(
        themeMode: 'dark',
        notificationSound: 'Mute',
      );
      await dbService.insertPendingEvent(
        'txn_2',
        'org.carpool.location',
        '!route:example.org',
        'sched_1',
        '{"lat":37.77,"lng":-122.41}',
      );

      gateway.nextLogoutError = Exception('homeserver unreachable');

      await expectLater(
        sessionService.logout(),
        throwsA(isA<Exception>()),
      );

      expect(gateway.logoutCallCount, equals(1));
      expect(sessionService.isLoggedIn, isFalse);
      expect(sessionService.themeMode, equals('light'));
      expect(sessionService.notificationSound, equals('Default'));
      expect(await dbService.getPendingEvents(), isEmpty);
    });

    test('syncStatus forwards gateway sync status updates and notifies listeners', () async {
      var notifications = 0;
      sessionService.addListener(() => notifications++);

      gateway.emitSyncStatus(SyncStatus.processing);
      await pumpEventQueue();
      expect(sessionService.syncStatus, equals(SyncStatus.processing));

      gateway.emitSyncStatus(SyncStatus.finished);
      await pumpEventQueue();
      expect(sessionService.syncStatus, equals(SyncStatus.finished));
      expect(notifications, greaterThanOrEqualTo(2));
    });

    test('logout resets sibling services and stops active GPS streaming timer across re-login', () async {
      final carpool = CarpoolMatrixService(
        gateway: gateway,
        dbService: dbService,
      );
      final piiConsent = PiiConsentService(
        gateway: gateway,
        dbService: dbService,
      );
      final verification = MatrixVerificationService(gateway: gateway);
      final outbox = ActiveDriveOutbox(gateway: gateway, dbService: dbService);
      final routeService = ActiveRouteRoomService(
        gateway: gateway,
        dbService: dbService,
        outbox: outbox,
      );
      final streaming = BackgroundStreamingService(
        activeRouteRoomService: routeService,
      );
      sessionService.onLoggedOut = () {
        streaming.resetSession();
        routeService.resetSession();
        outbox.resetSession();
        piiConsent.resetSession();
        carpool.resetSession();
        verification.resetSession();
      };

      try {
        await sessionService.login(
          '@alice:example.org',
          'pw',
          homeserverUrl: 'https://matrix.example.org',
        );
        gateway.setUserDeviceVerified(
          '@alice:example.org',
          sessionService.deviceId,
          true,
        );
        await verification.refreshDevices();
        expect(verification.devices, isNotEmpty);

        final aliceFamily = await carpool.createOrGetFamilySpace('Alice');
        await dbService.insertFamilyMember(FamilyMember(
          memberId: 'alice_kid',
          familyRoomId: aliceFamily.familyRoomId,
          name: 'Alice Kid',
          role: 'child',
          isAdult: false,
        ));
        final org = await carpool.createOrganization('Soccer', '');
        final circle = await carpool.createCircleForOrg(org.orgId, 'U10', '');

        gateway.addUserDevice('@bobdriver:example.org', 'BOB_DEV', verified: true);
        final grant = await piiConsent.grantOrUpdateChildConsent(
          familyRoomId: aliceFamily.familyRoomId,
          circleRoomId: circle.matrixRoomId,
          memberId: 'alice_kid',
          driverUserId: '@bobdriver:example.org',
          fields: const {PiiField.addressCoords},
        );
        expect(grant.grantRoomId, isNotEmpty);
        expect(carpool.activeFamilyRoomId, equals(aliceFamily.familyRoomId));

        final routeRoomId = await routeService.startRouteRoom(
          circleRoomId: circle.matrixRoomId,
          scheduleId: org.orgId,
          eventTimestamp: 1700000000000,
          ridingParentUserIds: const [],
        );
        await streaming.startBackgroundLocationStreaming(
          routeRoomId: routeRoomId,
          scheduleId: org.orgId,
          updateIntervalSeconds: 1,
          initialLat: 34.0,
          initialLng: -118.0,
        );
        expect(streaming.isBackgroundStreamingActive, isTrue);
        expect(routeService.isRouteActive(routeRoomId), isTrue);

        await sessionService.logout();

        expect(carpool.activeFamilyRoomId, isNull);
        expect(carpool.activeFamilySpaceId, isNull);
        expect(verification.devices, isEmpty);
        expect(verification.isCurrentDeviceVerified, isFalse);
        expect(routeService.activeRouteRoomIds, isEmpty);
        expect(streaming.isBackgroundStreamingActive, isFalse);
        expect(streaming.activeRouteRoomId, isNull);

        // Verify streaming timer stopped emitting after logout.
        final eventsAfterLogout =
            (await gateway.readTimelineEvents(routeRoomId)).length;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        expect(
          (await gateway.readTimelineEvents(routeRoomId)).length,
          equals(eventsAfterLogout),
        );

        // Re-login as User B: must NOT inherit User A's familyRoomId, grants, or route rooms.
        await sessionService.login(
          '@charlie:example.org',
          'pw',
          homeserverUrl: 'https://matrix.example.org',
        );
        expect(await carpool.hydrateActiveFamilyRoom(), isNull);
        expect(carpool.activeFamilyRoomId, isNull);
        expect(routeService.activeRouteRoomIds, isEmpty);
        expect(
          await piiConsent.listGrantsForCircle(
            familyRoomId: aliceFamily.familyRoomId,
            circleRoomId: circle.matrixRoomId,
          ),
          isEmpty,
        );
      } finally {
        streaming.dispose();
        routeService.dispose();
        outbox.dispose();
        verification.dispose();
        piiConsent.dispose();
        carpool.dispose();
      }
    });
  });

  group('FakeMatrixGateway seam contracts', () {
    late FakeMatrixGateway gateway;

    setUp(() {
      gateway = FakeMatrixGateway();
    });

    tearDown(() {
      gateway.dispose();
    });

    test('enforces verifiedDevicesOnly check, redactions, CORS hook, and offline send failures', () async {
      await gateway.loginPassword(
        username: '@parent:example.org',
        password: 'pw',
        homeserverUrl: 'https://matrix.example.org',
      );
      gateway.addUserDevice(
        '@parent:example.org',
        'PARENT_DEV',
        verified: true,
      );
      gateway.addUserDevice(
        '@driver:example.org',
        'DRIVER_UNVERIFIED',
        verified: false,
      );

      final roomId = await gateway.createRoom(
        name: 'Grant Room',
        roomType: 'org.carpool.pii_grant',
        enableEncryption: true,
        verifiedDevicesOnly: true,
      );
      await gateway.joinRoomAs('@driver:example.org', roomId);

      expect(await gateway.hasVerifiedDevice('@driver:example.org'), isFalse);

      await expectLater(
        gateway.sendTimelineEvent(
          roomId,
          'org.carpool.pii_grant',
          {'address_text': '123 Maple St'},
          requireVerifiedDevicesOnly: true,
        ),
        throwsStateError,
      );

      gateway.setUserDeviceVerified(
        '@driver:example.org',
        'DRIVER_UNVERIFIED',
        true,
      );
      expect(await gateway.hasVerifiedDevice('@driver:example.org'), isTrue);

      final eventId = await gateway.sendTimelineEvent(
        roomId,
        'org.carpool.pii_grant',
        {'address_text': '123 Maple St'},
        requireVerifiedDevicesOnly: true,
      );
      await gateway.redactEvent(roomId, eventId, reason: 'revoked');

      final active = await gateway.readTimelineEvents(roomId);
      expect(active, isEmpty);

      final withRedacted = await gateway.readTimelineEvents(
        roomId,
        includeRedacted: true,
      );
      expect(withRedacted, hasLength(1));
      expect(withRedacted.first.redacted, isTrue);
      expect(withRedacted.first.content, isEmpty);

      gateway.failNextSend = true;
      await expectLater(
        gateway.sendTimelineEvent(roomId, 'org.carpool.location', {'lat': 1}),
        throwsException,
      );

      gateway.throwCorsOnNextRequest = true;
      await expectLater(
        gateway.discoverHomeserver('blocked.example.org'),
        throwsException,
      );
    });

    test('rejects unencrypted room on verified-devices-only send (explicit and policy)', () async {
      await gateway.loginPassword(
        username: '@parent:example.org',
        password: 'pw',
        homeserverUrl: 'https://matrix.example.org',
      );
      gateway.addUserDevice(
        '@parent:example.org',
        'PARENT_DEV',
        verified: true,
      );
      gateway.addUserDevice(
        '@driver:example.org',
        'DRIVER_DEV',
        verified: true,
      );

      final plainRoom = await gateway.createRoom(
        name: 'Plain Room',
        enableEncryption: false,
      );
      await gateway.joinRoomAs('@driver:example.org', plainRoom);

      await expectLater(
        gateway.sendTimelineEvent(
          plainRoom,
          'org.carpool.pii_grant',
          {'address_text': '123 Maple St'},
          requireVerifiedDevicesOnly: true,
        ),
        throwsStateError,
      );

      final badPolicyRoom = await gateway.createRoom(
        name: 'Bad Policy Room',
        enableEncryption: false,
        verifiedDevicesOnly: true,
      );
      await gateway.joinRoomAs('@driver:example.org', badPolicyRoom);

      await expectLater(
        gateway.sendTimelineEvent(
          badPolicyRoom,
          'org.carpool.location',
          {'lat': 37.77},
        ),
        throwsStateError,
      );
    });

    test('streams SAS emoji verification transitions, rejects invalid confirm states, and handles cancel/error', () async {
      await gateway.loginPassword(
        username: '@alice:example.org',
        password: 'pw',
        homeserverUrl: 'https://matrix.example.org',
      );
      final updates = <SasVerificationSession>[];
      final sub = gateway.verificationUpdates.listen(updates.add);

      final started = await gateway.startEmojiVerification(
        targetDeviceId: gateway.deviceId,
      );
      expect(started.state, equals(SasVerificationState.waitingAccept));
      expect(started.emojis, isEmpty);

      // Must not accept while still waiting for peer accept.
      await expectLater(
        gateway.confirmEmojiMatch(started),
        throwsStateError,
      );

      gateway.advanceVerification(
        started.sessionId,
        SasVerificationState.askAccept,
      );
      await gateway.confirmEmojiMatch(started);
      await gateway.confirmEmojiMatch(started);
      await pumpEventQueue();

      expect(gateway.isCurrentDeviceVerified, isTrue);
      expect(
        updates.map((u) => u.state).toList(),
        equals([
          SasVerificationState.waitingAccept,
          SasVerificationState.askAccept,
          SasVerificationState.askSas,
          SasVerificationState.done,
        ]),
      );
      expect(updates[2].emojis, isNotEmpty);

      // Cannot confirm again once done.
      await expectLater(
        gateway.confirmEmojiMatch(started),
        throwsStateError,
      );

      // Cancel emits canceled state; error transition emits error state.
      final second = await gateway.startEmojiVerification(
        targetDeviceId: gateway.deviceId,
      );
      await gateway.cancelVerification(second);
      await pumpEventQueue();
      expect(updates.last.state, equals(SasVerificationState.canceled));

      final third = await gateway.startEmojiVerification(
        targetDeviceId: gateway.deviceId,
      );
      gateway.advanceVerification(
        third.sessionId,
        SasVerificationState.error,
        errorReason: 'mismatched',
      );
      await pumpEventQueue();
      expect(updates.last.state, equals(SasVerificationState.error));
      expect(updates.last.errorReason, equals('mismatched'));

      await sub.cancel();
    });

    test('forces device-key refresh on verified-only send and preserves Verified across block/unblock', () async {
      await gateway.loginPassword(
        username: '@parent:example.org',
        password: 'pw',
        homeserverUrl: 'https://matrix.example.org',
      );
      final currentId = gateway.deviceId;
      gateway.setUserDeviceVerified('@parent:example.org', currentId, true);
      gateway.addUserDevice(
        '@parent:example.org',
        'UNVERIFIED_DEV',
        verified: false,
      );

      await gateway.setDeviceBlocked(currentId, true);
      var devices = await gateway.listDevices();
      expect(
        devices.firstWhere((d) => d.deviceId == currentId).verificationStatus,
        equals('Blocked'),
      );
      await gateway.setDeviceBlocked(currentId, false);
      devices = await gateway.listDevices();
      expect(
        devices.firstWhere((d) => d.deviceId == currentId).verificationStatus,
        equals('Verified'),
      );

      await gateway.setDeviceBlocked('UNVERIFIED_DEV', true);
      await gateway.setDeviceBlocked('UNVERIFIED_DEV', false);
      devices = await gateway.listDevices();
      expect(
        devices
            .firstWhere((d) => d.deviceId == 'UNVERIFIED_DEV')
            .verificationStatus,
        equals('Unverified'),
      );

      gateway.addUserDevice(
        '@driver:example.org',
        'DRIVER_DEV',
        verified: true,
      );
      final roomId = await gateway.createRoom(
        name: 'Route GPS',
        enableEncryption: true,
        verifiedDevicesOnly: true,
      );
      await gateway.joinRoomAs('@driver:example.org', roomId);

      final before = gateway.hasVerifiedDeviceRefreshCount;
      await gateway.sendTimelineEvent(
        roomId,
        'org.carpool.location',
        {'lat': 37.77},
      );
      expect(gateway.hasVerifiedDeviceRefreshCount, equals(before + 1));
    });

    test('createRoom rejects reserved initialState keys, sets history_visibility, and mirrors name/power_levels', () async {
      await gateway.loginPassword(
        username: '@parent:example.org',
        password: 'pw',
        homeserverUrl: 'https://matrix.example.org',
      );

      for (final reserved in [
        'm.room.join_rules',
        'm.room.encryption',
        'm.room.history_visibility',
        carpoolRoomTypeStateEvent,
        carpoolEncryptionPolicyStateEvent,
      ]) {
        await expectLater(
          gateway.createRoom(
            initialState: {reserved: {'bad': true}},
          ),
          throwsArgumentError,
        );
      }

      final secureRoom = await gateway.createRoom(
        enableEncryption: true,
        verifiedDevicesOnly: true,
        initialState: {
          'm.room.name': {'name': 'Mirrored Name'},
          'm.room.power_levels': {
            'users': {'@helper:example.org': 50},
          },
        },
      );

      expect(await gateway.roomName(secureRoom), equals('Mirrored Name'));
      expect(
        await gateway.getPowerLevel(secureRoom, '@helper:example.org'),
        equals(50),
      );
      expect(
        await gateway.getRoomState(secureRoom, 'm.room.history_visibility'),
        equals({'history_visibility': 'joined'}),
      );
    });

    test('getLoginFlows propagates CORS/network errors instead of returning empty flows', () async {
      final db = DatabaseService();
      await db.initDatabase(inMemoryPath: inMemoryDatabasePath);
      final service = MatrixSessionService(
        gateway: gateway,
        dbService: db,
        ssoRedirectHelper: UriSsoRedirectHelper(
          Uri.parse('https://app.carpool.example/callback'),
        ),
      );
      try {
        gateway.throwCorsOnNextRequest = true;
        await expectLater(
          service.getLoginFlows(homeserverUrl: 'https://blocked.example.org'),
          throwsException,
        );
      } finally {
        service.dispose();
        await db.db.close();
      }
    });
  });
}

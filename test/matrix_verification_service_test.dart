import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:carpool_coordinator/services/matrix_gateway.dart';
import 'package:carpool_coordinator/services/matrix_verification_service.dart';

import 'support/fake_matrix_gateway.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  group('MatrixVerificationService', () {
    late FakeMatrixGateway gateway;
    late MatrixVerificationService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      gateway = FakeMatrixGateway();
      await gateway.loginPassword(
        username: '@alice:example.org',
        password: 'secret',
        homeserverUrl: 'https://matrix.example.org',
        initialDeviceDisplayName: 'Alice Phone',
      );
      service = MatrixVerificationService(gateway: gateway);
    });

    tearDown(() {
      service.dispose();
      gateway.dispose();
    });

    test(
      'unlocks SSSS without optional iv/mac, enables/restores Key Backup, and flips isCurrentDeviceVerified with zero SharedPreferences',
      () async {
        gateway.seedAccountData(
          '@alice:example.org',
          'm.secret_storage.default_key',
          {'key': 'key_no_mac'},
        );
        gateway.seedAccountData(
          '@alice:example.org',
          'm.secret_storage.key.key_no_mac',
          {'algorithm': 'm.secret_storage.v1.aes-hmac-sha2'},
        );

        expect(service.isCurrentDeviceVerified, isFalse);
        expect(service.isKeyBackupEnabled, isFalse);

        var notifications = 0;
        service.addListener(() => notifications++);

        await service.verifyWithRecoveryKeyOrPassphrase('TEST-RECOVERY-KEY');

        expect(service.isCurrentDeviceVerified, isTrue);
        expect(service.isKeyBackupEnabled, isTrue);
        expect(gateway.keyBackupRestored, isTrue);
        expect(notifications, greaterThan(0));

        final current = service.devices.firstWhere((d) => d.isCurrent);
        expect(current.verificationStatus, equals('Verified'));

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), isEmpty);
      },
    );

    test(
      'wrong or empty recovery key/passphrase throws and leaves isCurrentDeviceVerified false',
      () async {
        await expectLater(
          service.verifyWithRecoveryKeyOrPassphrase('WRONG-RECOVERY-KEY'),
          throwsException,
        );
        expect(service.isCurrentDeviceVerified, isFalse);
        expect(service.isKeyBackupEnabled, isFalse);
        expect(gateway.keyBackupRestored, isFalse);

        await expectLater(
          service.verifyWithRecoveryKeyOrPassphrase('   '),
          throwsArgumentError,
        );
        expect(service.isCurrentDeviceVerified, isFalse);
      },
    );

    test(
      'SAS emoji verification flows through incoming request -> accept -> confirm -> device marked Verified',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'ELEMENT_WEB',
          displayName: 'Element Web',
          verified: false,
        );
        await service.refreshDevices();

        final incomingEvents = <SasVerificationSession>[];
        final updateEvents = <SasVerificationSession>[];
        final incomingSub =
            service.incomingVerifications.listen(incomingEvents.add);
        final updatesSub =
            service.verificationUpdates.listen(updateEvents.add);

        gateway.emitIncomingVerification(
          const SasVerificationSession(
            sessionId: 'sas_in_1',
            userId: '@alice:example.org',
            deviceId: 'ELEMENT_WEB',
            state: SasVerificationState.askAccept,
            isIncoming: true,
          ),
        );
        await pumpEventQueue();

        expect(incomingEvents, hasLength(1));
        expect(incomingEvents.first.state, equals(SasVerificationState.askAccept));
        expect(service.activeVerification?.sessionId, equals('sas_in_1'));

        // Accept incoming request -> askSas with emojis.
        await service.confirmEmojiMatch(incomingEvents.first);
        await pumpEventQueue();

        final askSasSession = updateEvents.last;
        expect(askSasSession.state, equals(SasVerificationState.askSas));
        expect(askSasSession.emojis, isNotEmpty);

        // Confirm emoji match -> done and both devices marked Verified.
        await service.confirmEmojiMatch(askSasSession);
        await pumpEventQueue();

        expect(updateEvents.last.state, equals(SasVerificationState.done));
        expect(service.isCurrentDeviceVerified, isTrue);

        final other = service.devices.firstWhere(
          (d) => d.deviceId == 'ELEMENT_WEB',
        );
        expect(other.verificationStatus, equals('Verified'));

        final current = service.devices.firstWhere((d) => d.isCurrent);
        expect(current.verificationStatus, equals('Verified'));

        await incomingSub.cancel();
        await updatesSub.cancel();
      },
    );

    test(
      'outgoing SAS emoji verification completes when peer advances to askSas and user confirms',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'DESKTOP_DEV',
          displayName: 'Desktop',
        );
        await service.refreshDevices();

        final started = await service.startEmojiVerification(
          targetDeviceId: 'DESKTOP_DEV',
        );
        expect(started.state, equals(SasVerificationState.waitingAccept));

        gateway.advanceVerification(
          started.sessionId,
          SasVerificationState.askSas,
          emojis: const [SasEmoji(emoji: '🦊', name: 'Fox')],
        );
        await pumpEventQueue();

        final askSas = service.activeVerification!;
        expect(askSas.state, equals(SasVerificationState.askSas));
        expect(askSas.emojis.single.name, equals('Fox'));

        await service.confirmEmojiMatch(askSas);
        await pumpEventQueue();

        expect(service.activeVerification?.state, equals(SasVerificationState.done));
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'DESKTOP_DEV')
              .verificationStatus,
          equals('Verified'),
        );
      },
    );

    test(
      'startEmojiVerification, cancelVerification, and invalid state errors propagate',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'OTHER_DEV',
          displayName: 'Tablet',
        );

        final started = await service.startEmojiVerification(
          targetDeviceId: 'OTHER_DEV',
        );
        expect(started.state, equals(SasVerificationState.waitingAccept));
        expect(service.activeVerification?.sessionId, equals(started.sessionId));

        await expectLater(
          service.confirmEmojiMatch(started),
          throwsStateError,
        );

        await service.cancelVerification(started);
        await pumpEventQueue();
        expect(
          service.activeVerification?.state,
          equals(SasVerificationState.canceled),
        );
      },
    );

    test(
      'blockDevice updates SDK crypto blocked state and unblocking restores SDK verification state without SharedPreferences',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'VERIFIED_DEV',
          displayName: 'Verified Laptop',
          verified: true,
        );
        gateway.addUserDevice(
          '@alice:example.org',
          'UNVERIFIED_DEV',
          displayName: 'Unverified Phone',
          verified: false,
        );
        await service.refreshDevices();

        await service.blockDevice('VERIFIED_DEV', true);
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'VERIFIED_DEV')
              .verificationStatus,
          equals('Blocked'),
        );

        await service.blockDevice('VERIFIED_DEV', false);
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'VERIFIED_DEV')
              .verificationStatus,
          equals('Verified'),
        );

        await service.blockDevice('UNVERIFIED_DEV', true);
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'UNVERIFIED_DEV')
              .verificationStatus,
          equals('Blocked'),
        );
        await service.blockDevice('UNVERIFIED_DEV', false);
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'UNVERIFIED_DEV')
              .verificationStatus,
          equals('Unverified'),
        );

        await expectLater(
          service.blockDevice('MISSING_DEV', true),
          throwsStateError,
        );

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), isEmpty);
      },
    );

    test(
      'server-verified device from another session appears Verified immediately on refreshDevices with no local prefs',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'CINNY_WEB',
          displayName: 'Cinny Web',
          verified: false,
        );
        await service.refreshDevices();
        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'CINNY_WEB')
              .verificationStatus,
          equals('Unverified'),
        );

        // Simulate cross-signing / server verification performed by another session.
        gateway.setUserDeviceVerified('@alice:example.org', 'CINNY_WEB', true);
        gateway.setUserDeviceVerified(
          '@alice:example.org',
          gateway.deviceId,
          true,
        );

        await service.refreshDevices();

        expect(
          service.devices
              .firstWhere((d) => d.deviceId == 'CINNY_WEB')
              .verificationStatus,
          equals('Verified'),
        );
        expect(service.isCurrentDeviceVerified, isTrue);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), isEmpty);
      },
    );

    test('renameDevice updates display name and rejects blank names', () async {
      gateway.addUserDevice(
        '@alice:example.org',
        'RENAME_DEV',
        displayName: 'Old Name',
      );
      await service.refreshDevices();

      await service.renameDevice('RENAME_DEV', '  Family iPad  ');
      expect(
        service.devices
            .firstWhere((d) => d.deviceId == 'RENAME_DEV')
            .displayName,
        equals('Family iPad'),
      );

      await expectLater(
        service.renameDevice('RENAME_DEV', '   '),
        throwsArgumentError,
      );
    });

    test(
      'deleteDevice removes other devices without logout, and triggers logout/callback when deleting current device',
      () async {
        gateway.addUserDevice(
          '@alice:example.org',
          'OTHER_DEV',
          displayName: 'Old Phone',
        );
        await service.refreshDevices();

        await service.deleteDevice('OTHER_DEV');
        expect(
          service.devices.any((d) => d.deviceId == 'OTHER_DEV'),
          isFalse,
        );
        expect(gateway.logoutCallCount, equals(0));

        // Deleting current device triggers fallback gateway.logout() when no callback is provided.
        final currentId = gateway.deviceId;
        await service.deleteDevice(currentId);
        expect(gateway.logoutCallCount, equals(1));
        expect(gateway.isLoggedIn, isFalse);
        expect(service.devices, isEmpty);
      },
    );

    test(
      'deleteDevice invokes onCurrentDeviceDeleted callback when provided',
      () async {
        var callbackCount = 0;
        final customService = MatrixVerificationService(
          gateway: gateway,
          onCurrentDeviceDeleted: () async {
            callbackCount++;
          },
        );
        try {
          await customService.refreshDevices();
          await customService.deleteDevice(gateway.deviceId);
          expect(callbackCount, equals(1));
          expect(gateway.logoutCallCount, equals(0));
          expect(customService.devices, isEmpty);
        } finally {
          customService.dispose();
        }
      },
    );

    test('dispose cancels stream subscriptions cleanly', () async {
      final disposable = MatrixVerificationService(gateway: gateway);
      var notifications = 0;
      disposable.addListener(() => notifications++);

      disposable.dispose();

      gateway.emitIncomingVerification(
        const SasVerificationSession(
          sessionId: 'sas_after_dispose',
          userId: '@alice:example.org',
          deviceId: 'OTHER',
          state: SasVerificationState.askAccept,
          isIncoming: true,
        ),
      );
      gateway.advanceVerification(
        'sas_after_dispose',
        SasVerificationState.done,
      );
      await pumpEventQueue();

      expect(notifications, equals(0));
    });
  });
}

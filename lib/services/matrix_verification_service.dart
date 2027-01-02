import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'matrix_gateway.dart';

/// Manages Matrix device trust, SSSS recovery-key verification, server-side
/// Megolm Key Backup restoration, interactive SAS emoji verification, and
/// device lifecycle operations via [MatrixGateway].
class MatrixVerificationService extends ChangeNotifier {
  final MatrixGateway gateway;

  /// Optional callback invoked when the current device is deleted so the
  /// session layer can perform a full local data purge and logout.
  final Future<void> Function()? onCurrentDeviceDeleted;

  List<MatrixDevice> _devices = const [];
  SasVerificationSession? _activeVerification;
  bool _disposed = false;

  StreamSubscription<SasVerificationSession>? _incomingSubscription;
  StreamSubscription<SasVerificationSession>? _updatesSubscription;

  bool get isCurrentDeviceVerified =>
      gateway.isLoggedIn && gateway.isCurrentDeviceVerified;
  bool get isKeyBackupEnabled =>
      gateway.isLoggedIn && gateway.isKeyBackupEnabled;

  /// Unmodifiable list of known devices whose `verificationStatus` is derived
  /// strictly from SDK `verified` / `blocked` flags.
  List<MatrixDevice> get devices => _devices;

  Stream<SasVerificationSession> get incomingVerifications =>
      gateway.incomingVerificationRequests;

  Stream<SasVerificationSession> get verificationUpdates =>
      gateway.verificationUpdates;

  SasVerificationSession? get activeVerification => _activeVerification;

  MatrixVerificationService({
    required this.gateway,
    this.onCurrentDeviceDeleted,
  }) {
    _incomingSubscription =
        gateway.incomingVerificationRequests.listen((session) {
      if (_disposed) return;
      _activeVerification = session;
      _notifyIfAlive();
    });

    _updatesSubscription = gateway.verificationUpdates.listen((session) {
      if (_disposed) return;
      _activeVerification = session;
      _notifyIfAlive();
      if (session.state == SasVerificationState.done) {
        unawaited(_refreshDevicesSafely());
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _incomingSubscription?.cancel();
    _updatesSubscription?.cancel();
    _incomingSubscription = null;
    _updatesSubscription = null;
    super.dispose();
  }

  /// Clears cached device list and active verification state across logout.
  void resetSession() {
    _devices = const [];
    _activeVerification = null;
    _notifyIfAlive();
  }

  Future<void> refreshDevices() async {
    final fetched = await gateway.listDevices();
    if (_disposed) return;
    _devices = List<MatrixDevice>.unmodifiable(fetched);
    _notifyIfAlive();
  }

  Future<void> verifyWithRecoveryKeyOrPassphrase(String keyOrPassphrase) async {
    final cleaned = keyOrPassphrase.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError.value(
        keyOrPassphrase,
        'keyOrPassphrase',
        'Recovery key or passphrase cannot be empty.',
      );
    }
    await gateway.unlockSsssAndRestoreBackup(cleaned);
    await refreshDevices();
  }

  Future<SasVerificationSession> startEmojiVerification({
    String? targetDeviceId,
  }) async {
    final session = await gateway.startEmojiVerification(
      targetDeviceId: targetDeviceId,
    );
    if (_disposed) return session;
    _activeVerification = session;
    _notifyIfAlive();
    return session;
  }

  Future<void> confirmEmojiMatch(SasVerificationSession session) async {
    await gateway.confirmEmojiMatch(session);
    if (_disposed) return;
    if (session.state == SasVerificationState.askSas ||
        _activeVerification?.state == SasVerificationState.done) {
      await refreshDevices();
    } else {
      _notifyIfAlive();
    }
  }

  Future<void> cancelVerification(SasVerificationSession session) async {
    await gateway.cancelVerification(session);
    if (_disposed) return;
    if (_activeVerification?.sessionId == session.sessionId) {
      _activeVerification = session.copyWith(
        state: SasVerificationState.canceled,
      );
    }
    _notifyIfAlive();
  }

  Future<void> blockDevice(String deviceId, bool blocked) async {
    _requireNonEmptyDeviceId(deviceId);
    await gateway.setDeviceBlocked(deviceId, blocked);
    await refreshDevices();
  }

  Future<void> renameDevice(String deviceId, String displayName) async {
    _requireNonEmptyDeviceId(deviceId);
    final trimmedName = displayName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(
        displayName,
        'displayName',
        'Device display name cannot be empty.',
      );
    }
    await gateway.renameDevice(deviceId, trimmedName);
    await refreshDevices();
  }

  Future<void> deleteDevice(String deviceId) async {
    _requireNonEmptyDeviceId(deviceId);
    final isCurrentDevice = deviceId == gateway.deviceId;
    await gateway.deleteDevice(deviceId);
    if (_disposed) return;
    if (isCurrentDevice) {
      _devices = const [];
      _activeVerification = null;
      try {
        if (onCurrentDeviceDeleted != null) {
          await onCurrentDeviceDeleted!();
        } else {
          await gateway.logout();
        }
      } finally {
        _notifyIfAlive();
      }
    } else {
      await refreshDevices();
    }
  }

  Future<void> _refreshDevicesSafely() async {
    try {
      await refreshDevices();
    } catch (e) {
      debugPrint('Error refreshing devices after SAS completion: $e');
    }
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static void _requireNonEmptyDeviceId(String deviceId) {
    if (deviceId.trim().isEmpty) {
      throw ArgumentError.value(
        deviceId,
        'deviceId',
        'Device ID cannot be empty.',
      );
    }
  }
}

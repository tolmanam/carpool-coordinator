import 'dart:async';

import 'package:flutter/foundation.dart';

import 'active_drive_outbox.dart';
import 'carpool_matrix_service.dart' show carpoolRouteGpsRoomType;
import 'database_service.dart';
import 'matrix_gateway.dart';

export 'active_drive_outbox.dart' show carpoolLocationEventType;

/// Non-PII room state event anchoring an Active Route GPS room's scope.
const String carpoolRouteMetaStateEvent = 'org.carpool.route_gps_room.meta';

class _RouteScopeKey {
  final String circleRoomId;
  final String scheduleId;
  final int eventTimestamp;
  final String driverUserId;

  const _RouteScopeKey({
    required this.circleRoomId,
    required this.scheduleId,
    required this.eventTimestamp,
    required this.driverUserId,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RouteScopeKey &&
          other.circleRoomId == circleRoomId &&
          other.scheduleId == scheduleId &&
          other.eventTimestamp == eventTimestamp &&
          other.driverUserId == driverUserId;

  @override
  int get hashCode =>
      Object.hash(circleRoomId, scheduleId, eventTimestamp, driverUserId);
}

/// Manages scoped `invite`-only, E2EE, verified-devices-only Active Route GPS
/// rooms (`org.carpool.route_gps_room`) and integrates dead-zone queueing via
/// [ActiveDriveOutbox].
class ActiveRouteRoomService extends ChangeNotifier {
  final MatrixGateway gateway;
  final DatabaseService dbService;
  final ActiveDriveOutbox outbox;
  final bool _ownsOutbox;

  final Map<_RouteScopeKey, String> _activeRouteRooms = {};
  final Set<String> _completedRouteRoomIds = {};
  bool _disposed = false;

  Set<String> get activeRouteRoomIds =>
      Set<String>.unmodifiable(_activeRouteRooms.values);

  bool isRouteActive(String routeRoomId) =>
      !_completedRouteRoomIds.contains(routeRoomId) &&
      _activeRouteRooms.values.contains(routeRoomId);

  ActiveRouteRoomService({
    required this.gateway,
    required this.dbService,
    ActiveDriveOutbox? outbox,
  })  : outbox = outbox ??
            ActiveDriveOutbox(gateway: gateway, dbService: dbService),
        _ownsOutbox = outbox == null;

  @override
  void dispose() {
    _disposed = true;
    if (_ownsOutbox) {
      outbox.dispose();
    }
    super.dispose();
  }

  /// Clears tracked active and completed route rooms across logout.
  void resetSession() {
    _activeRouteRooms.clear();
    _completedRouteRoomIds.clear();
    _notifyIfAlive();
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _requireNonEmpty(String value, String name) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(value, name, '$name cannot be empty.');
    }
    return trimmed;
  }

  Map<String, dynamic> _routePowerLevels() {
    return {
      'users': {
        if (gateway.userId.isNotEmpty) gateway.userId: 100,
      },
      'users_default': 0,
      'events_default': 100,
      'state_default': 100,
      'invite': 100,
      'kick': 100,
      'ban': 100,
      'redact': 100,
    };
  }

  /// Creates or reuses an `invite`-only, E2EE, verified-devices-only Active
  /// Route GPS room for `(circleRoomId, scheduleId, eventTimestamp)` inviting
  /// only [ridingParentUserIds]. Never links the room under any Space.
  Future<String> startRouteRoom({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required List<String> ridingParentUserIds,
  }) async {
    final cleanCircleId = _requireNonEmpty(circleRoomId, 'circleRoomId');
    final cleanScheduleId = _requireNonEmpty(scheduleId, 'scheduleId');
    if (!gateway.isLoggedIn) {
      throw StateError('Cannot start route room while logged out.');
    }

    final selfId = gateway.userId;
    final targetParents = ridingParentUserIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty && id != selfId)
        .toSet()
        .toList();

    final scope = _RouteScopeKey(
      circleRoomId: cleanCircleId,
      scheduleId: cleanScheduleId,
      eventTimestamp: eventTimestamp,
      driverUserId: selfId,
    );

    final existingRoomId = _activeRouteRooms[scope];
    if (existingRoomId != null &&
        !_completedRouteRoomIds.contains(existingRoomId)) {
      final joinedRooms = await gateway.listRooms(memberships: const ['join']);
      final stillJoined = joinedRooms.any(
        (r) =>
            r.roomId == existingRoomId &&
            !r.isSpace &&
            r.roomType == carpoolRouteGpsRoomType,
      );
      if (stillJoined) {
        await _inviteMissingParents(existingRoomId, targetParents);
        _notifyIfAlive();
        return existingRoomId;
      }
      _activeRouteRooms.remove(scope);
    }

    final routeRoomId = await gateway.createRoom(
      name: 'Carpool Route: $cleanScheduleId',
      isSpace: false,
      roomType: carpoolRouteGpsRoomType,
      joinRule: 'invite',
      enableEncryption: true,
      verifiedDevicesOnly: true,
      inviteUserIds: targetParents,
      initialPowerLevels: _routePowerLevels(),
      initialState: {
        carpoolRouteMetaStateEvent: {
          'circle_room_id': cleanCircleId,
          'schedule_id': cleanScheduleId,
          'event_timestamp': eventTimestamp,
          'driver_user_id': selfId,
        },
      },
    );

    _activeRouteRooms[scope] = routeRoomId;
    _notifyIfAlive();
    return routeRoomId;
  }

  Future<void> _inviteMissingParents(
    String routeRoomId,
    List<String> targetParents,
  ) async {
    if (targetParents.isEmpty) return;
    final joined = (await gateway.getJoinedMembers(routeRoomId)).toSet();
    final invited = (await gateway.getInvitedMembers(routeRoomId)).toSet();
    for (final parentId in targetParents) {
      if (joined.contains(parentId) || invited.contains(parentId)) continue;
      await gateway.invite(routeRoomId, parentId);
    }
  }

  /// Sends an encrypted `org.carpool.location` event solely to [routeRoomId]
  /// with verified-devices-only enforcement. Rejects without queueing if the
  /// target room is invalid/unencrypted or any joined recipient has no verified
  /// device; queues into [ActiveDriveOutbox] on transient connectivity failure.
  Future<void> sendRouteLocation({
    required String routeRoomId,
    required String scheduleId,
    required double lat,
    required double lng,
    required List<Map<String, dynamic>> etaUpdates,
  }) async {
    final cleanRouteRoomId = _requireNonEmpty(routeRoomId, 'routeRoomId');
    final cleanScheduleId = _requireNonEmpty(scheduleId, 'scheduleId');

    if (!gateway.isLoggedIn) {
      throw StateError('Cannot send route location while logged out.');
    }
    if (_completedRouteRoomIds.contains(cleanRouteRoomId)) {
      throw StateError(
        'Cannot send $carpoolLocationEventType to completed route room $cleanRouteRoomId.',
      );
    }

    final roomType = await gateway.roomType(cleanRouteRoomId);
    if (roomType != carpoolRouteGpsRoomType) {
      throw StateError(
        'Refusing to send $carpoolLocationEventType to non-route room $cleanRouteRoomId (type: $roomType).',
      );
    }
    if (!await gateway.isEncryptedRoom(cleanRouteRoomId)) {
      throw StateError(
        'Refusing to send $carpoolLocationEventType to unencrypted room $cleanRouteRoomId.',
      );
    }

    var connectivityUnavailable = false;
    final members = await gateway.getJoinedMembers(cleanRouteRoomId);
    for (final member in members) {
      if (member == gateway.userId) continue;
      bool verified;
      try {
        verified = await gateway.hasVerifiedDevice(member, forceRefresh: true);
      } catch (_) {
        // Real SDK /keys/query can throw when offline in a dead zone; check
        // cached trust so unverified recipients still reject without queueing,
        // while previously verified recipients queue for retry on reconnect.
        final cachedVerified =
            await gateway.hasVerifiedDevice(member, forceRefresh: false);
        if (!cachedVerified) {
          throw StateError(
            'Cannot send $carpoolLocationEventType in $cleanRouteRoomId: $member has no verified device.',
          );
        }
        connectivityUnavailable = true;
        verified = true;
      }
      if (!verified) {
        throw StateError(
          'Cannot send $carpoolLocationEventType in $cleanRouteRoomId: $member has no verified device.',
        );
      }
    }

    final payload = <String, dynamic>{
      'route_room_id': cleanRouteRoomId,
      'schedule_id': cleanScheduleId,
      'event_timestamp': DateTime.now().millisecondsSinceEpoch,
      'latitude': lat,
      'longitude': lng,
      'eta_updates':
          etaUpdates.map((entry) => Map<String, dynamic>.from(entry)).toList(),
    };

    if (connectivityUnavailable) {
      await outbox.enqueue(
        eventType: carpoolLocationEventType,
        roomId: cleanRouteRoomId,
        scheduleId: cleanScheduleId,
        payload: payload,
      );
      _notifyIfAlive();
      return;
    }

    try {
      await gateway.sendTimelineEvent(
        cleanRouteRoomId,
        carpoolLocationEventType,
        payload,
        requireVerifiedDevicesOnly: true,
      );
    } catch (error) {
      if (ActiveDriveOutbox.isPermanentSendRejection(error)) {
        rethrow;
      }
      await outbox.enqueue(
        eventType: carpoolLocationEventType,
        roomId: cleanRouteRoomId,
        scheduleId: cleanScheduleId,
        payload: payload,
      );
    }
    _notifyIfAlive();
  }

  /// Removes a departing rider's parent from [routeRoomId].
  Future<void> removeRiderFromRoute(
    String routeRoomId,
    String parentUserId,
  ) async {
    final cleanRouteRoomId = _requireNonEmpty(routeRoomId, 'routeRoomId');
    final cleanParentId = _requireNonEmpty(parentUserId, 'parentUserId');
    if (cleanParentId == gateway.userId) {
      throw ArgumentError.value(
        parentUserId,
        'parentUserId',
        'Use completeRoute() to leave your own active route room.',
      );
    }

    final roomType = await gateway.roomType(cleanRouteRoomId);
    if (roomType != carpoolRouteGpsRoomType) {
      throw StateError(
        'Refusing to kick from non-route room $cleanRouteRoomId (type: $roomType).',
      );
    }

    await gateway.kick(
      cleanRouteRoomId,
      cleanParentId,
      reason: 'Rider removed from active route',
    );
    _notifyIfAlive();
  }

  /// Deactivates [routeRoomId], clears all pending outbox entries for it, and
  /// leaves the Matrix room.
  Future<void> completeRoute(String routeRoomId) async {
    final cleanRouteRoomId = _requireNonEmpty(routeRoomId, 'routeRoomId');
    _completedRouteRoomIds.add(cleanRouteRoomId);
    _activeRouteRooms.removeWhere((_, id) => id == cleanRouteRoomId);

    await outbox.deactivateRoom(cleanRouteRoomId);

    final joined = await gateway.listRooms(memberships: const ['join']);
    if (joined.any((r) => r.roomId == cleanRouteRoomId)) {
      await gateway.leave(
        cleanRouteRoomId,
        reason: 'Active route completed',
      );
    }
    _notifyIfAlive();
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'carpool_matrix_service.dart'
    show carpoolFamilyGrantsSpaceType, carpoolPiiGrantRoomType;
import 'database_service.dart';
import 'matrix_gateway.dart';

/// Encrypted non-state timeline event carrying strictly scoped per-child PII.
const String carpoolPiiGrantEventType = 'org.carpool.pii_grant';

/// Encrypted non-state timeline event signaling full revocation of a grant room.
const String carpoolPiiRevokeEventType = 'org.carpool.pii_revoke';

/// Room state metadata anchoring a grant room's scope (no PII values stored).
const String carpoolPiiGrantMetaStateEvent = 'org.carpool.pii_grant.meta';

/// Space state metadata linking a parent-only grants subspace to its Family Room.
const String carpoolFamilyGrantsSpaceMetaStateEvent =
    'org.carpool.family_grants_space.meta';

const int _timelineReadLimit = 1000;
const int _grantSchemaVersion = 1;
const int _parentPowerLevel = 100;
const int _minSenderPowerLevel = 50;

/// Delivery lifecycle state for an outgoing per-driver PII grant room.
enum GrantDeliveryState {
  awaitingDriverJoin,
  awaitingDriverVerification,
  active,
  revoked,
}

/// Snapshot of a PII grant room's scope, field permissions, and delivery state.
class PiiGrantStatus {
  final String grantRoomId;
  final String familyRoomId;
  final String circleRoomId;
  final String driverUserId;
  final Map<String, Set<PiiField>> childrenFields;
  final GrantDeliveryState state;
  final int updatedAt;

  PiiGrantStatus({
    required this.grantRoomId,
    required this.familyRoomId,
    required this.circleRoomId,
    required this.driverUserId,
    required Map<String, Set<PiiField>> childrenFields,
    required this.state,
    required this.updatedAt,
  }) : childrenFields = Map.unmodifiable({
          for (final entry in childrenFields.entries)
            entry.key: Set<PiiField>.unmodifiable(entry.value),
        });

  PiiGrantStatus copyWith({
    Map<String, Set<PiiField>>? childrenFields,
    GrantDeliveryState? state,
    int? updatedAt,
  }) {
    return PiiGrantStatus(
      grantRoomId: grantRoomId,
      familyRoomId: familyRoomId,
      circleRoomId: circleRoomId,
      driverUserId: driverUserId,
      childrenFields: childrenFields ?? this.childrenFields,
      state: state ?? this.state,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class _GrantScopeKey {
  final String familyRoomId;
  final String circleRoomId;
  final String driverUserId;

  const _GrantScopeKey(
    this.familyRoomId,
    this.circleRoomId,
    this.driverUserId,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _GrantScopeKey &&
          other.familyRoomId == familyRoomId &&
          other.circleRoomId == circleRoomId &&
          other.driverUserId == driverUserId;

  @override
  int get hashCode => Object.hash(familyRoomId, circleRoomId, driverUserId);
}

class _GrantRoomMeta {
  final String familyRoomId;
  final String circleRoomId;
  final String driverUserId;

  const _GrantRoomMeta({
    required this.familyRoomId,
    required this.circleRoomId,
    required this.driverUserId,
  });

  static _GrantRoomMeta? tryParse(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final familyRoomId = (raw['family_room_id'] as String?)?.trim() ?? '';
    final circleRoomId = (raw['circle_room_id'] as String?)?.trim() ?? '';
    final driverUserId = (raw['driver_user_id'] as String?)?.trim() ?? '';
    if (familyRoomId.isEmpty || circleRoomId.isEmpty || driverUserId.isEmpty) {
      return null;
    }
    return _GrantRoomMeta(
      familyRoomId: familyRoomId,
      circleRoomId: circleRoomId,
      driverUserId: driverUserId,
    );
  }
}

/// Manages parent-only `org.carpool.family_grants_space` subspaces, invite-first
/// verified-devices-only `org.carpool.pii_grant` rooms, per-child consent
/// updates/revocations, and driver-side `consented_pii_cache` ingestion.
class PiiConsentService extends ChangeNotifier {
  final MatrixGateway gateway;
  final DatabaseService dbService;

  final Map<String, String> _grantsSpaceByFamily = {};
  final Map<_GrantScopeKey, PiiGrantStatus> _activeGrants = {};
  final Map<String, PiiGrantStatus> _grantStatusByRoomId = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  Future<void> _ingestionChain = Future<void>.value();
  bool _ingesting = false;
  bool _disposed = false;
  int _lastTimestampMs = 0;

  PiiConsentService({
    required this.gateway,
    required this.dbService,
  });

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _ingesting = false;
    super.dispose();
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  int _nextTimestampMs() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastTimestampMs = now > _lastTimestampMs ? now : _lastTimestampMs + 1;
    return _lastTimestampMs;
  }

  String _requireNonEmpty(String value, String name) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(value, name, '$name cannot be empty.');
    }
    return trimmed;
  }

  Map<String, dynamic> _grantPowerLevels(Iterable<String> coParentIds) {
    return {
      'users': {
        if (gateway.userId.isNotEmpty) gateway.userId: _parentPowerLevel,
        for (final parentId in coParentIds) parentId: _parentPowerLevel,
      },
      'users_default': 0,
      'events_default': _parentPowerLevel,
      'state_default': _parentPowerLevel,
      'invite': _parentPowerLevel,
      'kick': _parentPowerLevel,
      'ban': _parentPowerLevel,
      'redact': _parentPowerLevel,
    };
  }

  Future<List<String>> _findCoParentIds(
    String familyRoomId, {
    String? excludeUserId,
  }) async {
    final members = await gateway.getJoinedMembers(familyRoomId);
    final coParents = <String>[];
    for (final member in members) {
      if (member == gateway.userId || member == excludeUserId) continue;
      final pl = await gateway.getPowerLevel(familyRoomId, member);
      if (pl >= _parentPowerLevel) {
        coParents.add(member);
      }
    }
    return coParents;
  }

  Future<void> _ensureCoParentsInvited(
    String roomId,
    List<String> coParentIds,
  ) async {
    if (coParentIds.isEmpty) return;
    final joined = (await gateway.getJoinedMembers(roomId)).toSet();
    for (final parentId in coParentIds) {
      if (!joined.contains(parentId)) {
        await gateway.invite(roomId, parentId);
      }
      if (await gateway.getPowerLevel(roomId, parentId) < _parentPowerLevel) {
        await gateway.setPowerLevel(roomId, parentId, _parentPowerLevel);
      }
    }
  }

  /// Ensures an `invite`-only `m.space` tagged `org.carpool.family_grants_space`
  /// exists for [familyRoomId], inviting ONLY PL 100 parents (never PL 0 kids).
  Future<String> ensureFamilyGrantsSubspace(String familyRoomId) async {
    final cleanFamilyId = _requireNonEmpty(familyRoomId, 'familyRoomId');
    final coParents = await _findCoParentIds(cleanFamilyId);

    String? grantsSpaceId = _grantsSpaceByFamily[cleanFamilyId];
    if (grantsSpaceId != null) {
      final joined = await gateway.listRooms(memberships: const ['join']);
      final stillJoined = joined.any(
        (r) =>
            r.roomId == grantsSpaceId &&
            r.isSpace &&
            r.roomType == carpoolFamilyGrantsSpaceType,
      );
      if (!stillJoined) {
        grantsSpaceId = null;
        _grantsSpaceByFamily.remove(cleanFamilyId);
      }
    }

    if (grantsSpaceId == null) {
      final joined = await gateway.listRooms(memberships: const ['join']);
      for (final room in joined) {
        if (!room.isSpace || room.roomType != carpoolFamilyGrantsSpaceType) {
          continue;
        }
        final meta = await gateway.getRoomState(
          room.roomId,
          carpoolFamilyGrantsSpaceMetaStateEvent,
        );
        if (meta?['family_room_id'] == cleanFamilyId) {
          grantsSpaceId = room.roomId;
          break;
        }
      }
    }

    grantsSpaceId ??= await gateway.createRoom(
      name: 'Family PII Grants',
      isSpace: true,
      roomType: carpoolFamilyGrantsSpaceType,
      joinRule: 'invite',
      initialPowerLevels: _grantPowerLevels(coParents),
      initialState: {
        carpoolFamilyGrantsSpaceMetaStateEvent: {
          'family_room_id': cleanFamilyId,
        },
      },
    );

    await _ensureCoParentsInvited(grantsSpaceId, coParents);
    _grantsSpaceByFamily[cleanFamilyId] = grantsSpaceId;
    return grantsSpaceId;
  }

  /// Grants or updates the field set for [memberId] to [driverUserId] in
  /// [circleRoomId]. Enforces invite-first and verified-devices-only delivery.
  Future<PiiGrantStatus> grantOrUpdateChildConsent({
    required String familyRoomId,
    required String circleRoomId,
    required String memberId,
    required String driverUserId,
    required Set<PiiField> fields,
  }) async {
    final cleanFamilyId = _requireNonEmpty(familyRoomId, 'familyRoomId');
    final cleanCircleId = _requireNonEmpty(circleRoomId, 'circleRoomId');
    final cleanMemberId = _requireNonEmpty(memberId, 'memberId');
    final cleanDriverId = _requireNonEmpty(driverUserId, 'driverUserId');

    await _hydrateOutgoingGrants(familyRoomId: cleanFamilyId);
    final key = _GrantScopeKey(cleanFamilyId, cleanCircleId, cleanDriverId);
    final existing = _activeGrants[key];

    if (fields.isEmpty) {
      if (existing == null) {
        throw ArgumentError.value(
          fields,
          'fields',
          'At least one PiiField is required to create a grant.',
        );
      }
      await revokeConsent(
        familyRoomId: cleanFamilyId,
        circleRoomId: cleanCircleId,
        driverUserId: cleanDriverId,
        memberId: cleanMemberId,
      );
      return _grantStatusByRoomId[existing.grantRoomId] ??
          existing.copyWith(
            childrenFields: const {},
            state: GrantDeliveryState.revoked,
            updatedAt: _nextTimestampMs(),
          );
    }

    final grantsSpaceId = await ensureFamilyGrantsSubspace(cleanFamilyId);
    final String grantRoomId;
    if (existing != null) {
      grantRoomId = existing.grantRoomId;
    } else {
      final coParents = await _findCoParentIds(
        cleanFamilyId,
        excludeUserId: cleanDriverId,
      );
      grantRoomId = await gateway.createRoom(
        name: 'Carpool PII Grant',
        isSpace: false,
        roomType: carpoolPiiGrantRoomType,
        joinRule: 'invite',
        enableEncryption: true,
        verifiedDevicesOnly: true,
        inviteUserIds: [cleanDriverId],
        initialPowerLevels: _grantPowerLevels(coParents),
        initialState: {
          carpoolPiiGrantMetaStateEvent: {
            'family_room_id': cleanFamilyId,
            'circle_room_id': cleanCircleId,
            'driver_user_id': cleanDriverId,
          },
        },
      );
      await _ensureCoParentsInvited(grantRoomId, coParents);
      // Link grant rooms strictly under the parent-only grants subspace.
      await gateway.setSpaceChild(grantsSpaceId, grantRoomId, suggested: false);
    }

    final updatedChildren = <String, Set<PiiField>>{
      if (existing != null)
        for (final entry in existing.childrenFields.entries)
          entry.key: Set<PiiField>.from(entry.value),
    };
    final previousFields = existing?.childrenFields[cleanMemberId] ?? const {};
    final removedFields = previousFields.difference(fields).isNotEmpty;
    updatedChildren[cleanMemberId] = Set<PiiField>.from(fields);

    final status = await _deliverOrHoldGrant(
      grantRoomId: grantRoomId,
      familyRoomId: cleanFamilyId,
      circleRoomId: cleanCircleId,
      driverUserId: cleanDriverId,
      childrenFields: updatedChildren,
      redactPriorEventsOnSend: existing != null,
      redactPriorEventsIfHeld: removedFields,
    );

    _activeGrants[key] = status;
    _grantStatusByRoomId[grantRoomId] = status;
    _notifyIfAlive();
    return status;
  }

  /// Returns `true` iff an active grant includes [PiiField.addressCoords] for
  /// ([circleRoomId], [memberId], [driverUserId]).
  Future<bool> hasRequiredConsent({
    required String circleRoomId,
    required String memberId,
    required String driverUserId,
  }) async {
    for (final grant in _activeGrants.values) {
      if (grant.circleRoomId == circleRoomId &&
          grant.driverUserId == driverUserId) {
        if (grant.state != GrantDeliveryState.active) return false;
        return grant.childrenFields[memberId]
                ?.contains(PiiField.addressCoords) ??
            false;
      }
    }

    final cached = await dbService.getConsentedPii(
      circleRoomId: circleRoomId,
      memberId: memberId,
      driverUserId: driverUserId,
    );
    return cached?.grantedFields.contains(PiiField.addressCoords) ?? false;
  }

  /// Pushes updated field-scoped payloads from [family] and [members] to all
  /// active outgoing grants for [familyRoomId], withholding sends from any
  /// unjoined or unverified grant room.
  Future<void> syncProfileEditsToActiveGrants({
    required String familyRoomId,
    required Family family,
    required List<FamilyMember> members,
  }) async {
    final cleanFamilyId = _requireNonEmpty(familyRoomId, 'familyRoomId');
    await _hydrateOutgoingGrants(familyRoomId: cleanFamilyId);

    final grants = _activeGrants.values
        .where((g) => g.familyRoomId == cleanFamilyId)
        .toList();
    if (grants.isEmpty) return;

    final membersById = {for (final m in members) m.memberId: m};
    var changed = false;

    for (final grant in grants) {
      final filteredChildren = <String, Set<PiiField>>{};
      for (final entry in grant.childrenFields.entries) {
        if (membersById.containsKey(entry.key) && entry.value.isNotEmpty) {
          filteredChildren[entry.key] = Set<PiiField>.from(entry.value);
        }
      }
      final removedAnyMember =
          filteredChildren.length < grant.childrenFields.length;

      if (filteredChildren.isEmpty) {
        await _executeFullRevocation(grant);
        changed = true;
        continue;
      }

      final updated = await _deliverOrHoldGrant(
        grantRoomId: grant.grantRoomId,
        familyRoomId: grant.familyRoomId,
        circleRoomId: grant.circleRoomId,
        driverUserId: grant.driverUserId,
        childrenFields: filteredChildren,
        familyOverride: family,
        membersOverride: members,
        redactPriorEventsOnSend: true,
        redactPriorEventsIfHeld: removedAnyMember,
      );
      final key = _GrantScopeKey(
        grant.familyRoomId,
        grant.circleRoomId,
        grant.driverUserId,
      );
      _activeGrants[key] = updated;
      _grantStatusByRoomId[grant.grantRoomId] = updated;
      changed = true;
    }

    if (changed) {
      _notifyIfAlive();
    }
  }

  /// Partially or fully revokes consent for ([familyRoomId], [circleRoomId],
  /// [driverUserId]). Partial revocation publishes a reduced encrypted event
  /// and redacts all prior grant events. Full revocation redacts all grant
  /// events, sends `org.carpool.pii_revoke` best-effort when verified, kicks
  /// the driver, and leaves the grant room so future re-grants use a fresh room.
  Future<void> revokeConsent({
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
    String? memberId,
    Set<PiiField>? fieldsToRemove,
  }) async {
    final cleanFamilyId = _requireNonEmpty(familyRoomId, 'familyRoomId');
    final cleanCircleId = _requireNonEmpty(circleRoomId, 'circleRoomId');
    final cleanDriverId = _requireNonEmpty(driverUserId, 'driverUserId');

    await _hydrateOutgoingGrants(familyRoomId: cleanFamilyId);
    final key = _GrantScopeKey(cleanFamilyId, cleanCircleId, cleanDriverId);
    final existing = _activeGrants[key];
    if (existing == null) return;

    final removeAllFields = fieldsToRemove == null || fieldsToRemove.isEmpty;
    if (memberId == null && removeAllFields) {
      await _executeFullRevocation(existing);
      _notifyIfAlive();
      return;
    }

    final remaining = <String, Set<PiiField>>{
      for (final entry in existing.childrenFields.entries)
        entry.key: Set<PiiField>.from(entry.value),
    };

    if (memberId == null) {
      for (final childId in remaining.keys.toList()) {
        remaining[childId]!.removeAll(fieldsToRemove!);
        if (remaining[childId]!.isEmpty) {
          remaining.remove(childId);
        }
      }
    } else {
      final cleanMemberId = _requireNonEmpty(memberId, 'memberId');
      final current = remaining[cleanMemberId];
      if (current == null) return;
      if (removeAllFields) {
        remaining.remove(cleanMemberId);
      } else {
        current.removeAll(fieldsToRemove);
        if (current.isEmpty) {
          remaining.remove(cleanMemberId);
        }
      }
    }

    if (remaining.isEmpty) {
      await _executeFullRevocation(existing);
      _notifyIfAlive();
      return;
    }

    final updated = await _deliverOrHoldGrant(
      grantRoomId: existing.grantRoomId,
      familyRoomId: existing.familyRoomId,
      circleRoomId: existing.circleRoomId,
      driverUserId: existing.driverUserId,
      childrenFields: remaining,
      redactPriorEventsOnSend: true,
      redactPriorEventsIfHeld: true,
      redactionReason: 'Consent partially revoked',
    );
    _activeGrants[key] = updated;
    _grantStatusByRoomId[existing.grantRoomId] = updated;
    _notifyIfAlive();
  }

  /// Cleans up PII grants when [driverUserId] leaves [circleRoomId]:
  /// - Driver side: purges `consented_pii_cache` for [circleRoomId] and leaves
  ///   accepted/invited grant rooms for that Circle.
  /// - Family side: redacts, revokes (best-effort), kicks, and leaves outgoing
  ///   grant rooms for ([circleRoomId], [driverUserId]).
  Future<void> handleDriverLeftCircle(
    String circleRoomId,
    String driverUserId,
  ) async {
    final cleanCircleId = _requireNonEmpty(circleRoomId, 'circleRoomId');
    final cleanDriverId = _requireNonEmpty(driverUserId, 'driverUserId');

    if (gateway.userId.isEmpty || cleanDriverId == gateway.userId) {
      await dbService.deleteConsentedPiiForCircle(cleanCircleId);
      final rooms = await gateway.listRooms(memberships: const ['join', 'invite']);
      for (final room in rooms) {
        if (room.roomType != carpoolPiiGrantRoomType) continue;
        final meta = _GrantRoomMeta.tryParse(
          await gateway.getRoomState(room.roomId, carpoolPiiGrantMetaStateEvent),
        );
        if (meta != null &&
            meta.circleRoomId == cleanCircleId &&
            meta.driverUserId == cleanDriverId) {
          await gateway.leave(room.roomId, reason: 'Driver left circle');
        }
      }
    }

    await _hydrateOutgoingGrants();
    final matches = _activeGrants.values
        .where(
          (g) =>
              g.circleRoomId == cleanCircleId &&
              g.driverUserId == cleanDriverId,
        )
        .toList();
    for (final grant in matches) {
      await _executeFullRevocation(grant);
    }

    _notifyIfAlive();
  }

  /// Revokes, redacts, kicks drivers, and leaves all outgoing grant rooms owned
  /// by [familyRoomId] for [circleRoomId].
  Future<void> handleFamilyLeftCircle(
    String familyRoomId,
    String circleRoomId,
  ) async {
    final cleanFamilyId = _requireNonEmpty(familyRoomId, 'familyRoomId');
    final cleanCircleId = _requireNonEmpty(circleRoomId, 'circleRoomId');

    await _hydrateOutgoingGrants(familyRoomId: cleanFamilyId);
    final matches = _activeGrants.values
        .where(
          (g) =>
              g.familyRoomId == cleanFamilyId &&
              g.circleRoomId == cleanCircleId,
        )
        .toList();
    for (final grant in matches) {
      await _executeFullRevocation(grant);
    }

    _notifyIfAlive();
  }

  /// Starts idempotent sync ingestion for incoming encrypted `org.carpool.pii_grant`
  /// and `org.carpool.pii_revoke` timeline events and redactions, plus pending
  /// outgoing grant join transitions.
  void startGrantSyncIngestion() {
    if (_ingesting || _disposed) return;
    _ingesting = true;

    _subscriptions.add(
      gateway.roomEvents.listen((event) {
        _enqueueIngestion(() => _handleRoomEvent(event));
      }),
    );
    _subscriptions.add(
      gateway.memberEvents.listen((event) {
        _enqueueIngestion(() => _handleMemberEvent(event));
      }),
    );

    _enqueueIngestion(_reconcileIncomingGrants);
  }

  void _enqueueIngestion(Future<void> Function() task) {
    _ingestionChain = _ingestionChain.then((_) async {
      if (_disposed) return;
      try {
        await task();
      } catch (e, st) {
        debugPrint('PiiConsentService sync ingestion error: $e\n$st');
      }
    });
  }

  Future<void> _handleRoomEvent(GatewayRoomEvent event) async {
    if (event.isUndecrypted || event.redacted) return;

    if (event.type == carpoolPiiGrantEventType ||
        event.type == carpoolPiiRevokeEventType) {
      // Never ingest state events masquerading as grant/revoke events.
      if (event.stateKey != null) return;
      await _reconcileIncomingGrantRoom(event.roomId);
      return;
    }

    if (event.type == 'm.room.redaction') {
      await _reconcileIncomingGrantRoom(event.roomId);
    }
  }

  Future<void> _handleMemberEvent(GatewayMemberEvent event) async {
    if (event.userId == gateway.userId) {
      if (event.membership == 'join') {
        await _reconcileIncomingGrantRoom(event.roomId);
      } else if (event.membership == 'leave' || event.membership == 'ban') {
        if (await _isGrantRoomSafe(event.roomId)) {
          await _reconcileIncomingGrants();
        }
      }
      return;
    }

    if (event.membership != 'join') return;

    final tracked = _grantStatusByRoomId[event.roomId];
    if (tracked == null ||
        tracked.driverUserId != event.userId ||
        (tracked.state != GrantDeliveryState.awaitingDriverJoin &&
            tracked.state != GrantDeliveryState.awaitingDriverVerification)) {
      return;
    }

    final updated = await _deliverOrHoldGrant(
      grantRoomId: tracked.grantRoomId,
      familyRoomId: tracked.familyRoomId,
      circleRoomId: tracked.circleRoomId,
      driverUserId: tracked.driverUserId,
      childrenFields: tracked.childrenFields,
      redactPriorEventsOnSend: true,
      redactPriorEventsIfHeld: false,
    );
    final key = _GrantScopeKey(
      tracked.familyRoomId,
      tracked.circleRoomId,
      tracked.driverUserId,
    );
    _activeGrants[key] = updated;
    _grantStatusByRoomId[tracked.grantRoomId] = updated;
    _notifyIfAlive();
  }

  Future<bool> _isGrantRoomSafe(String roomId) async {
    try {
      return await gateway.roomType(roomId) == carpoolPiiGrantRoomType;
    } on StateError {
      return false;
    }
  }

  Future<void> _reconcileIncomingGrants() async {
    final joinedRooms = await gateway.listRooms(memberships: const ['join']);
    final activeScopes = <_GrantScopeKey>{};
    for (final room in joinedRooms) {
      if (room.roomType != carpoolPiiGrantRoomType) continue;
      final meta = await _reconcileIncomingGrantRoom(room.roomId);
      if (meta != null) {
        activeScopes.add(
          _GrantScopeKey(meta.familyRoomId, meta.circleRoomId, meta.driverUserId),
        );
      }
    }

    final leftRooms =
        await gateway.listRooms(memberships: const ['leave', 'ban']);
    for (final room in leftRooms) {
      if (room.roomType != carpoolPiiGrantRoomType) continue;
      final meta = _GrantRoomMeta.tryParse(
        await gateway.getRoomState(room.roomId, carpoolPiiGrantMetaStateEvent),
      );
      if (meta == null) continue;
      if (gateway.userId.isNotEmpty && meta.driverUserId != gateway.userId) {
        continue;
      }
      final scope = _GrantScopeKey(
        meta.familyRoomId,
        meta.circleRoomId,
        meta.driverUserId,
      );
      if (!activeScopes.contains(scope)) {
        await dbService.deleteConsentedPiiForGrant(
          familyRoomId: meta.familyRoomId,
          circleRoomId: meta.circleRoomId,
          driverUserId: meta.driverUserId,
        );
        _notifyIfAlive();
      }
    }
  }

  Future<_GrantRoomMeta?> _reconcileIncomingGrantRoom(String roomId) async {
    final String? roomType;
    try {
      roomType = await gateway.roomType(roomId);
    } on StateError {
      return null;
    }
    if (roomType != carpoolPiiGrantRoomType) return null;

    final bool encrypted;
    try {
      encrypted = await gateway.isEncryptedRoom(roomId);
    } on StateError {
      return null;
    }
    if (!encrypted) return null;

    final meta = _GrantRoomMeta.tryParse(
      await gateway.getRoomState(roomId, carpoolPiiGrantMetaStateEvent),
    );
    if (meta == null) return null;

    // Co-parents and senders must never ingest outgoing grants into driver cache.
    if (gateway.userId.isNotEmpty && meta.driverUserId != gateway.userId) {
      return null;
    }

    final events = await gateway.readTimelineEvents(
      roomId,
      limit: _timelineReadLimit,
      eventTypes: const [carpoolPiiGrantEventType, carpoolPiiRevokeEventType],
      includeRedacted: false,
    );

    GatewayRoomEvent? latestValid;
    for (final event in events) {
      if (!await _isValidGrantTimelineEvent(roomId, meta, event)) continue;
      latestValid = event;
    }

    if (latestValid == null || latestValid.type == carpoolPiiRevokeEventType) {
      await dbService.deleteConsentedPiiForGrant(
        familyRoomId: meta.familyRoomId,
        circleRoomId: meta.circleRoomId,
        driverUserId: meta.driverUserId,
      );
      _notifyIfAlive();
      return meta;
    }

    final rawChildren = latestValid.content['children'];
    if (rawChildren is! Map) {
      await dbService.deleteConsentedPiiForGrant(
        familyRoomId: meta.familyRoomId,
        circleRoomId: meta.circleRoomId,
        driverUserId: meta.driverUserId,
      );
      _notifyIfAlive();
      return meta;
    }

    final updatedAt =
        (latestValid.content['updated_at'] as num?)?.toInt() ??
            latestValid.timestampMs;
    final records = <ConsentedPiiRecord>[];
    for (final entry in rawChildren.entries) {
      final childId = entry.key.toString().trim();
      if (childId.isEmpty || entry.value is! Map) continue;
      final childMap = Map<String, dynamic>.from(entry.value as Map);
      final grantedFields = _parseGrantedFields(childMap['granted_fields']);
      if (grantedFields.isEmpty) continue;

      final hasAddress = grantedFields.contains(PiiField.addressCoords);
      final hasMedical = grantedFields.contains(PiiField.medicalNotes);
      final hasEmergency = grantedFields.contains(PiiField.emergencyContact);

      records.add(ConsentedPiiRecord(
        familyRoomId: meta.familyRoomId,
        circleRoomId: meta.circleRoomId,
        memberId: childId,
        driverUserId: meta.driverUserId,
        grantedFields: grantedFields,
        addressText: hasAddress ? (childMap['address_text'] as String? ?? '') : '',
        latitude: hasAddress ? (childMap['latitude'] as num?)?.toDouble() : null,
        longitude:
            hasAddress ? (childMap['longitude'] as num?)?.toDouble() : null,
        custodyScheduleJson: hasAddress
            ? (childMap['custody_schedule_json'] as String? ?? '')
            : '',
        medicalNotes:
            hasMedical ? (childMap['medical_notes'] as String? ?? '') : '',
        emergencyContact: hasEmergency
            ? (childMap['emergency_contact'] as String? ?? '')
            : '',
        updatedAt: updatedAt,
      ));
    }

    await dbService.replaceConsentedPiiForGrant(
      familyRoomId: meta.familyRoomId,
      circleRoomId: meta.circleRoomId,
      driverUserId: meta.driverUserId,
      records: records,
    );
    _notifyIfAlive();
    return meta;
  }

  Future<bool> _isValidGrantTimelineEvent(
    String roomId,
    _GrantRoomMeta meta,
    GatewayRoomEvent event,
  ) async {
    if (event.isUndecrypted || event.redacted || event.stateKey != null) {
      return false;
    }
    if (event.senderId == meta.driverUserId) {
      return false;
    }
    if (event.senderId.isNotEmpty) {
      final senderPl = await gateway.getPowerLevel(roomId, event.senderId);
      if (senderPl < _minSenderPowerLevel) return false;
    }

    final claimedFamily = event.content['family_room_id'];
    if (claimedFamily is String &&
        claimedFamily.trim().isNotEmpty &&
        claimedFamily.trim() != meta.familyRoomId) {
      return false;
    }
    final claimedCircle = event.content['circle_room_id'];
    if (claimedCircle is String &&
        claimedCircle.trim().isNotEmpty &&
        claimedCircle.trim() != meta.circleRoomId) {
      return false;
    }
    final claimedDriver = event.content['driver_user_id'];
    if (claimedDriver is String &&
        claimedDriver.trim().isNotEmpty &&
        claimedDriver.trim() != meta.driverUserId) {
      return false;
    }
    return true;
  }

  Set<PiiField> _parseGrantedFields(dynamic raw) {
    if (raw is! Iterable) return const {};
    return raw
        .map((item) => PiiField.tryParse(item.toString()))
        .whereType<PiiField>()
        .toSet();
  }

  Future<void> _hydrateOutgoingGrants({String? familyRoomId}) async {
    final rooms = await gateway.listRooms(memberships: const ['join']);
    for (final room in rooms) {
      if (room.roomType != carpoolPiiGrantRoomType) continue;
      if (_grantStatusByRoomId.containsKey(room.roomId)) continue;

      final meta = _GrantRoomMeta.tryParse(
        await gateway.getRoomState(room.roomId, carpoolPiiGrantMetaStateEvent),
      );
      if (meta == null) continue;
      if (meta.driverUserId == gateway.userId) continue;
      if (familyRoomId != null && meta.familyRoomId != familyRoomId) continue;

      final events = await gateway.readTimelineEvents(
        room.roomId,
        limit: _timelineReadLimit,
        eventTypes: const [carpoolPiiGrantEventType, carpoolPiiRevokeEventType],
        includeRedacted: false,
      );

      GatewayRoomEvent? latestValid;
      for (final event in events) {
        if (!await _isValidGrantTimelineEvent(room.roomId, meta, event)) {
          continue;
        }
        latestValid = event;
      }

      if (latestValid == null || latestValid.type == carpoolPiiRevokeEventType) {
        continue;
      }

      final rawChildren = latestValid.content['children'];
      if (rawChildren is! Map) continue;

      final childrenFields = <String, Set<PiiField>>{};
      for (final entry in rawChildren.entries) {
        final childId = entry.key.toString().trim();
        if (childId.isEmpty || entry.value is! Map) continue;
        final fields = _parseGrantedFields(
          (entry.value as Map)['granted_fields'],
        );
        if (fields.isNotEmpty) {
          childrenFields[childId] = fields;
        }
      }
      if (childrenFields.isEmpty) continue;

      final readiness = await _checkDeliveryReadiness(
        room.roomId,
        meta.driverUserId,
      );
      final status = PiiGrantStatus(
        grantRoomId: room.roomId,
        familyRoomId: meta.familyRoomId,
        circleRoomId: meta.circleRoomId,
        driverUserId: meta.driverUserId,
        childrenFields: childrenFields,
        state: readiness ?? GrantDeliveryState.active,
        updatedAt: (latestValid.content['updated_at'] as num?)?.toInt() ??
            latestValid.timestampMs,
      );
      final key = _GrantScopeKey(
        meta.familyRoomId,
        meta.circleRoomId,
        meta.driverUserId,
      );
      _activeGrants[key] = status;
      _grantStatusByRoomId[room.roomId] = status;
    }
  }

  /// Returns `null` when the driver and all other joined members are verified
  /// and ready to receive encrypted grant payloads, or the blocking state.
  Future<GrantDeliveryState?> _checkDeliveryReadiness(
    String grantRoomId,
    String driverUserId,
  ) async {
    final joinedMembers = await gateway.getJoinedMembers(grantRoomId);
    if (!joinedMembers.contains(driverUserId)) {
      return GrantDeliveryState.awaitingDriverJoin;
    }

    if (!await gateway.hasVerifiedDevice(driverUserId, forceRefresh: true)) {
      return GrantDeliveryState.awaitingDriverVerification;
    }

    for (final member in joinedMembers) {
      if (member == gateway.userId || member == driverUserId) continue;
      if (!await gateway.hasVerifiedDevice(member, forceRefresh: true)) {
        return GrantDeliveryState.awaitingDriverVerification;
      }
    }
    return null;
  }

  Future<PiiGrantStatus> _deliverOrHoldGrant({
    required String grantRoomId,
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
    required Map<String, Set<PiiField>> childrenFields,
    Family? familyOverride,
    List<FamilyMember>? membersOverride,
    required bool redactPriorEventsOnSend,
    required bool redactPriorEventsIfHeld,
    String redactionReason = 'Superseded by updated consent grant',
  }) async {
    final priorEventIds =
        (redactPriorEventsOnSend || redactPriorEventsIfHeld)
            ? await _readActiveGrantEventIds(grantRoomId)
            : const <String>[];

    final blockingState = await _checkDeliveryReadiness(
      grantRoomId,
      driverUserId,
    );
    if (blockingState != null) {
      if (redactPriorEventsIfHeld) {
        await _redactEventsBestEffort(
          grantRoomId,
          priorEventIds,
          reason: redactionReason,
        );
      }
      return PiiGrantStatus(
        grantRoomId: grantRoomId,
        familyRoomId: familyRoomId,
        circleRoomId: circleRoomId,
        driverUserId: driverUserId,
        childrenFields: childrenFields,
        state: blockingState,
        updatedAt: _nextTimestampMs(),
      );
    }

    final family = familyOverride ?? await dbService.getFamily(familyRoomId);
    if (family == null) {
      throw StateError(
        'Cannot deliver PII grant: family $familyRoomId not found in local database.',
      );
    }
    final members =
        membersOverride ?? await dbService.getFamilyMembers(familyRoomId);
    final updatedAt = _nextTimestampMs();
    final payload = _buildGrantPayload(
      grantRoomId: grantRoomId,
      familyRoomId: familyRoomId,
      circleRoomId: circleRoomId,
      driverUserId: driverUserId,
      family: family,
      members: members,
      childrenFields: childrenFields,
      updatedAt: updatedAt,
    );

    try {
      await gateway.sendTimelineEvent(
        grantRoomId,
        carpoolPiiGrantEventType,
        payload,
        requireVerifiedDevicesOnly: true,
      );
    } on StateError catch (e) {
      if (e.message.contains('no verified device')) {
        if (redactPriorEventsIfHeld) {
          await _redactEventsBestEffort(
            grantRoomId,
            priorEventIds,
            reason: redactionReason,
          );
        }
        return PiiGrantStatus(
          grantRoomId: grantRoomId,
          familyRoomId: familyRoomId,
          circleRoomId: circleRoomId,
          driverUserId: driverUserId,
          childrenFields: childrenFields,
          state: GrantDeliveryState.awaitingDriverVerification,
          updatedAt: updatedAt,
        );
      }
      rethrow;
    }

    if (redactPriorEventsOnSend) {
      await _redactEventsBestEffort(
        grantRoomId,
        priorEventIds,
        reason: redactionReason,
      );
    }

    return PiiGrantStatus(
      grantRoomId: grantRoomId,
      familyRoomId: familyRoomId,
      circleRoomId: circleRoomId,
      driverUserId: driverUserId,
      childrenFields: childrenFields,
      state: GrantDeliveryState.active,
      updatedAt: updatedAt,
    );
  }

  Map<String, dynamic> _buildGrantPayload({
    required String grantRoomId,
    required String familyRoomId,
    required String circleRoomId,
    required String driverUserId,
    required Family family,
    required List<FamilyMember> members,
    required Map<String, Set<PiiField>> childrenFields,
    required int updatedAt,
  }) {
    final membersById = {for (final m in members) m.memberId: m};
    final childrenJson = <String, dynamic>{};

    final sortedChildIds = childrenFields.keys.toList()..sort();
    for (final childId in sortedChildIds) {
      final fields = childrenFields[childId]!;
      if (fields.isEmpty) continue;
      final member = membersById[childId];
      if (member == null) {
        throw StateError(
          'Cannot deliver PII grant: member $childId not found for family $familyRoomId.',
        );
      }

      final sortedWireNames = fields.map((f) => f.wireName).toList()..sort();
      final childEntry = <String, dynamic>{
        'granted_fields': sortedWireNames,
      };
      if (fields.contains(PiiField.addressCoords)) {
        childEntry['address_text'] = family.addressText;
        childEntry['latitude'] = family.latitude;
        childEntry['longitude'] = family.longitude;
        childEntry['custody_schedule_json'] = member.custodyScheduleJson;
      }
      if (fields.contains(PiiField.medicalNotes)) {
        childEntry['medical_notes'] = member.medicalNotes;
      }
      if (fields.contains(PiiField.emergencyContact)) {
        childEntry['emergency_contact'] = member.emergencyContact;
      }
      childrenJson[childId] = childEntry;
    }

    return {
      'schema_version': _grantSchemaVersion,
      'grant_room_id': grantRoomId,
      'family_room_id': familyRoomId,
      'circle_room_id': circleRoomId,
      'driver_user_id': driverUserId,
      'updated_at': updatedAt,
      'children': childrenJson,
    };
  }

  Future<List<String>> _readActiveGrantEventIds(String grantRoomId) async {
    final events = await gateway.readTimelineEvents(
      grantRoomId,
      limit: _timelineReadLimit,
      eventTypes: const [carpoolPiiGrantEventType],
      includeRedacted: false,
    );
    return events.map((e) => e.eventId).where((id) => id.isNotEmpty).toList();
  }

  Future<void> _redactEventsBestEffort(
    String grantRoomId,
    List<String> eventIds, {
    required String reason,
  }) async {
    for (final eventId in eventIds) {
      try {
        await gateway.redactEvent(grantRoomId, eventId, reason: reason);
      } catch (e) {
        debugPrint(
          'PiiConsentService failed to redact $eventId in $grantRoomId: $e',
        );
      }
    }
  }

  Future<void> _executeFullRevocation(PiiGrantStatus grant) async {
    final priorEventIds = await _readActiveGrantEventIds(grant.grantRoomId);
    await _redactEventsBestEffort(
      grant.grantRoomId,
      priorEventIds,
      reason: 'Consent revoked',
    );

    final revokedAt = _nextTimestampMs();
    await _sendRevokeBestEffort(grant, revokedAt);

    try {
      await gateway.kick(
        grant.grantRoomId,
        grant.driverUserId,
        reason: 'Consent revoked',
      );
    } catch (e) {
      debugPrint(
        'PiiConsentService failed to kick ${grant.driverUserId} from ${grant.grantRoomId}: $e',
      );
    }

    await gateway.leave(grant.grantRoomId, reason: 'Consent revoked');

    final key = _GrantScopeKey(
      grant.familyRoomId,
      grant.circleRoomId,
      grant.driverUserId,
    );
    _activeGrants.remove(key);
    _grantStatusByRoomId[grant.grantRoomId] = grant.copyWith(
      childrenFields: const {},
      state: GrantDeliveryState.revoked,
      updatedAt: revokedAt,
    );
  }

  Future<void> _sendRevokeBestEffort(
    PiiGrantStatus grant,
    int revokedAt,
  ) async {
    try {
      final joinedMembers = await gateway.getJoinedMembers(grant.grantRoomId);
      for (final member in joinedMembers) {
        if (member == gateway.userId) continue;
        if (!await gateway.hasVerifiedDevice(member, forceRefresh: true)) {
          return;
        }
      }
      await gateway.sendTimelineEvent(
        grant.grantRoomId,
        carpoolPiiRevokeEventType,
        {
          'schema_version': _grantSchemaVersion,
          'grant_room_id': grant.grantRoomId,
          'family_room_id': grant.familyRoomId,
          'circle_room_id': grant.circleRoomId,
          'driver_user_id': grant.driverUserId,
          'revoked_at': revokedAt,
          'reason': 'Consent revoked',
        },
        requireVerifiedDevicesOnly: true,
      );
    } catch (e) {
      debugPrint(
        'PiiConsentService best-effort pii_revoke skipped for ${grant.grantRoomId}: $e',
      );
    }
  }
}

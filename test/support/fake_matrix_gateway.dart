import 'dart:async';

import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/matrix_gateway.dart';

/// In-memory [MatrixGateway] supporting multi-user/multi-device simulation,
/// unverified devices, redactions, CORS failure hooks, and offline send errors.
class FakeMatrixGateway implements MatrixGateway {
  final Map<String, String> wellKnownMap = {};
  List<Map<String, dynamic>> configuredLoginFlows = [
    {'type': 'm.login.password'},
  ];

  /// Account data keyed by `userId -> type -> content`.
  final Map<String, Map<String, Map<String, dynamic>>> accountDataStore = {};

  /// Devices keyed by `userId -> deviceId -> MatrixDevice`.
  final Map<String, Map<String, MatrixDevice>> userDevices = {};

  /// Valid recovery keys / passphrases accepted by [unlockSsssAndRestoreBackup].
  final Set<String> validRecoveryKeys = {'TEST-RECOVERY-KEY'};

  /// When true, the next homeserver discovery / flow lookup throws a CORS-style error.
  bool throwCorsOnNextRequest = false;

  /// When true, the next [sendTimelineEvent] throws an offline/network error.
  bool failNextSend = false;

  /// When true, all [sendTimelineEvent] calls throw until set back to false.
  bool failSendsOffline = false;

  /// Optional custom error thrown when send fails.
  Object? nextSendError;

  /// Optional error thrown by [logout].
  Object? nextLogoutError;

  /// Optional error thrown by the next [kick] call.
  Object? nextKickError;

  /// Optional error thrown by the next [redactEvent] call.
  Object? nextRedactError;

  /// When true, [getRoomState] throws `M_FORBIDDEN` for non-joined rooms,
  /// matching Synapse `/rooms/{roomId}/state/...` semantics.
  bool forbidStateOnNonJoinedRooms = false;

  /// When true, [invite] throws `M_FORBIDDEN` if the user is already invited
  /// or joined in the room.
  bool failInviteIfAlreadyInvited = false;

  /// Optional user ID returned by [loginToken].
  String nextTokenUserId = '@sso_user:example.org';

  /// Optional flag controlling key backup enabled status.
  bool keyBackupEnabled = false;

  /// Whether [unlockSsssAndRestoreBackup] was called and succeeded.
  bool keyBackupRestored = false;

  /// Tracks how many times [logout] was invoked.
  int logoutCallCount = 0;

  /// Tracks how many times [hasVerifiedDevice] was called with `forceRefresh: true`.
  int hasVerifiedDeviceRefreshCount = 0;

  bool _loggedIn = false;
  String _userId = '';
  String _homeserver = 'https://matrix.org';
  String _deviceId = '';
  SyncStatus _syncStatus = SyncStatus.waitingForResponse;
  GatewayAuthSession? _restorableSession;

  int _idSeq = 0;

  /// Underlying trust state keyed by `userId -> deviceId -> _FakeDeviceTrust`
  /// so unblocking restores the prior `verified` flag.
  final Map<String, Map<String, _FakeDeviceTrust>> _deviceTrust = {};
  final Map<String, _FakeRoom> _rooms = {};
  final Map<String, SasVerificationSession> _verifications = {};

  final StreamController<GatewayRoomEvent> _roomEventsController =
      StreamController<GatewayRoomEvent>.broadcast();
  final StreamController<GatewayMemberEvent> _memberEventsController =
      StreamController<GatewayMemberEvent>.broadcast();
  final StreamController<void> _syncCompletedController =
      StreamController<void>.broadcast();
  final StreamController<SyncStatus> _syncStatusController =
      StreamController<SyncStatus>.broadcast();
  final StreamController<SasVerificationSession> _incomingVerificationController =
      StreamController<SasVerificationSession>.broadcast();
  final StreamController<SasVerificationSession> _verificationUpdatesController =
      StreamController<SasVerificationSession>.broadcast();

  static const Set<String> _reservedInitialStateTypes = {
    'm.room.join_rules',
    'm.room.encryption',
    'm.room.history_visibility',
    carpoolRoomTypeStateEvent,
    carpoolEncryptionPolicyStateEvent,
  };

  static const List<SasEmoji> _defaultSasEmojis = [
    SasEmoji(emoji: '🚀', name: 'Rocket'),
    SasEmoji(emoji: '🔔', name: 'Bell'),
  ];

  String _nextId(String prefix) => '$prefix${_idSeq++}';

  static String _cleanUrl(String url) {
    var cleaned = url.trim();
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'https://$cleaned';
    }
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    return cleaned;
  }

  void dispose() {
    _roomEventsController.close();
    _memberEventsController.close();
    _syncCompletedController.close();
    _syncStatusController.close();
    _incomingVerificationController.close();
    _verificationUpdatesController.close();
  }

  // --- Test seeding & inspection helpers ---

  void seedRestorableSession({
    required String userId,
    required String homeserver,
    required String deviceId,
  }) {
    _restorableSession = GatewayAuthSession(
      userId: userId,
      homeserver: _cleanUrl(homeserver),
      deviceId: deviceId,
    );
  }

  void seedAccountData(
    String userId,
    String type,
    Map<String, dynamic> content,
  ) {
    accountDataStore.putIfAbsent(userId, () => {})[type] =
        Map<String, dynamic>.from(content);
  }

  void addUserDevice(
    String userId,
    String deviceId, {
    String? displayName,
    bool verified = false,
    bool blocked = false,
    String fingerprint = 'ABCD EFGH',
  }) {
    _deviceTrust.putIfAbsent(userId, () => {})[deviceId] = _FakeDeviceTrust(
      verified: verified,
      blocked: blocked,
    );
    final status = blocked
        ? 'Blocked'
        : (verified ? 'Verified' : 'Unverified');
    userDevices.putIfAbsent(userId, () => {})[deviceId] = MatrixDevice(
      deviceId: deviceId,
      displayName: displayName ?? deviceId,
      verificationStatus: status,
      fingerprint: fingerprint,
      isCurrent: userId == _userId && deviceId == _deviceId,
      lastSeenTs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  void setUserDeviceVerified(String userId, String deviceId, bool verified) {
    final trust = _deviceTrust
        .putIfAbsent(userId, () => {})
        .putIfAbsent(deviceId, () => _FakeDeviceTrust());
    trust.verified = verified;

    final devices = userDevices.putIfAbsent(userId, () => {});
    final existing = devices[deviceId] ??
        MatrixDevice(deviceId: deviceId, displayName: deviceId);
    devices[deviceId] = existing.copyWith(
      verificationStatus: _statusFromTrust(trust),
    );
  }

  static String _statusFromTrust(_FakeDeviceTrust trust) {
    if (trust.blocked) return 'Blocked';
    return trust.verified ? 'Verified' : 'Unverified';
  }

  Future<void> joinRoomAs(String userId, String roomId) async {
    final room = _requireRoom(roomId);
    final prev = room.memberships[userId];
    room.memberships[userId] = 'join';
    room.pendingKnocks.remove(userId);
    _memberEventsController.add(GatewayMemberEvent(
      roomId: roomId,
      userId: userId,
      membership: 'join',
      previousMembership: prev,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  void seedPendingKnock(
    String roomId,
    String userId, {
    String? displayName,
    String? reason,
  }) {
    final room = _requireRoom(roomId);
    room.memberships[userId] = 'knock';
    room.pendingKnocks[userId] = KnockRequest(
      roomId: roomId,
      userId: userId,
      displayName: displayName,
      reason: reason,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    _memberEventsController.add(GatewayMemberEvent(
      roomId: roomId,
      userId: userId,
      membership: 'knock',
      displayName: displayName,
      reason: reason,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  void emitRoomEvent(GatewayRoomEvent event) {
    _roomEventsController.add(event);
  }

  void emitSyncCompleted() {
    _syncCompletedController.add(null);
  }

  void emitSyncStatus(SyncStatus status) {
    _syncStatus = status;
    _syncStatusController.add(status);
  }

  void emitIncomingVerification(SasVerificationSession session) {
    _verifications[session.sessionId] = session;
    _incomingVerificationController.add(session);
    _verificationUpdatesController.add(session);
  }

  void advanceVerification(
    String sessionId,
    SasVerificationState state, {
    List<SasEmoji>? emojis,
    String? errorReason,
  }) {
    final existing = _verifications[sessionId];
    if (existing == null) {
      throw StateError('Unknown fake verification session: $sessionId');
    }
    final updated = existing.copyWith(
      state: state,
      emojis: emojis ?? existing.emojis,
      errorReason: errorReason ?? existing.errorReason,
    );
    _verifications[sessionId] = updated;
    _verificationUpdatesController.add(updated);
  }

  List<String> spaceChildrenOf(String spaceId) {
    return List.unmodifiable(_requireRoom(spaceId).spaceChildren);
  }

  bool isRoomVerifiedDevicesOnly(String roomId) {
    return _requireRoom(roomId).verifiedDevicesOnly;
  }

  void _consumeCorsHook() {
    if (throwCorsOnNextRequest) {
      throwCorsOnNextRequest = false;
      throw Exception('CORS policy blocked cross-origin request');
    }
  }

  _FakeRoom _requireRoom(String roomId) {
    final room = _rooms[roomId];
    if (room == null) {
      throw StateError('Unknown fake Matrix room: $roomId');
    }
    return room;
  }

  // --- Auth / session / homeserver discovery ---

  @override
  bool get isLoggedIn => _loggedIn;

  @override
  String get userId => _userId;

  @override
  String get homeserver => _homeserver;

  @override
  String get deviceId => _deviceId;

  @override
  SyncStatus get syncStatus => _syncStatus;

  @override
  Future<String> discoverHomeserver(String domainOrUrl) async {
    _consumeCorsHook();
    final key = domainOrUrl.trim();
    if (wellKnownMap.containsKey(key)) {
      return _cleanUrl(wellKnownMap[key]!);
    }
    return _cleanUrl(domainOrUrl);
  }

  @override
  Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl}) async {
    _consumeCorsHook();
    return {
      'flows': configuredLoginFlows
          .map((f) => Map<String, dynamic>.from(f))
          .toList(),
    };
  }

  @override
  Future<GatewayAuthSession> loginPassword({
    required String username,
    required String password,
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    final hs = await discoverHomeserver(homeserverUrl ?? _homeserver);
    final raw = username.trim();
    final host = Uri.parse(hs).host;
    final resolvedUserId = raw.startsWith('@') ? raw : '@$raw:$host';
    final deviceId = _nextId('DEV_');

    _loggedIn = true;
    _userId = resolvedUserId;
    _homeserver = hs;
    _deviceId = deviceId;
    _syncStatus = SyncStatus.finished;
    addUserDevice(
      resolvedUserId,
      deviceId,
      displayName: initialDeviceDisplayName ?? 'Fake Device',
      verified: false,
    );

    final session = GatewayAuthSession(
      userId: _userId,
      homeserver: _homeserver,
      deviceId: _deviceId,
    );
    _restorableSession = session;
    return session;
  }

  @override
  Future<GatewayAuthSession> loginToken({
    required String token,
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    final hs = await discoverHomeserver(homeserverUrl ?? _homeserver);
    final deviceId = _nextId('DEV_');

    _loggedIn = true;
    _userId = nextTokenUserId;
    _homeserver = hs;
    _deviceId = deviceId;
    _syncStatus = SyncStatus.finished;
    addUserDevice(
      _userId,
      deviceId,
      displayName: initialDeviceDisplayName ?? 'Fake SSO Device',
      verified: false,
    );

    final session = GatewayAuthSession(
      userId: _userId,
      homeserver: _homeserver,
      deviceId: _deviceId,
    );
    _restorableSession = session;
    return session;
  }

  @override
  Future<GatewayAuthSession?> restoreSession() async {
    final session = _restorableSession;
    if (session == null) return null;
    _loggedIn = true;
    _userId = session.userId;
    _homeserver = session.homeserver;
    _deviceId = session.deviceId;
    _syncStatus = SyncStatus.finished;
    return session;
  }

  @override
  Future<void> logout() async {
    logoutCallCount++;
    final error = nextLogoutError;
    nextLogoutError = null;

    _loggedIn = false;
    _userId = '';
    _deviceId = '';
    _homeserver = 'https://matrix.org';
    _syncStatus = SyncStatus.waitingForResponse;
    _restorableSession = null;

    if (error != null) throw error;
  }

  // --- Account data ---

  @override
  Future<Map<String, dynamic>?> getAccountData(String type) async {
    if (!_loggedIn) return null;
    final entry = accountDataStore[_userId]?[type];
    return entry == null ? null : Map<String, dynamic>.from(entry);
  }

  @override
  Future<void> setAccountData(String type, Map<String, dynamic> content) async {
    if (!_loggedIn) {
      throw StateError('Cannot set account data while logged out.');
    }
    accountDataStore.putIfAbsent(_userId, () => {})[type] =
        Map<String, dynamic>.from(content);
  }

  // --- Rooms & Spaces ---

  @override
  Future<String> createRoom({
    String? name,
    String? topic,
    bool isSpace = false,
    String? roomType,
    String joinRule = 'invite',
    List<String> allowRoomIds = const [],
    bool enableEncryption = false,
    bool verifiedDevicesOnly = false,
    List<String> inviteUserIds = const [],
    Map<String, dynamic>? initialPowerLevels,
    Map<String, Map<String, dynamic>> initialState = const {},
    bool isPublic = false,
  }) async {
    for (final key in initialState.keys) {
      if (_reservedInitialStateTypes.contains(key)) {
        throw ArgumentError.value(
          key,
          'initialState',
          'State type "$key" is managed by createRoom parameters.',
        );
      }
    }

    final host = Uri.tryParse(_homeserver)?.host ?? 'example.org';
    final roomId = '${_nextId('!room_')}:$host';
    final room = _FakeRoom(
      roomId: roomId,
      name: name ?? '',
      topic: topic ?? '',
      isSpace: isSpace,
      roomType: roomType ?? (isSpace ? 'm.space' : null),
      isEncrypted: enableEncryption,
      verifiedDevicesOnly: verifiedDevicesOnly,
    );

    room.stateEvents['m.room.create'] = {
      '': {
        if (isSpace)
          'type': 'm.space'
        else if (roomType != null && roomType.isNotEmpty)
          'type': roomType,
        'creator': _userId,
      },
    };
    room.stateEvents['m.room.join_rules'] = {
      '': {
        'join_rule': joinRule,
        if (allowRoomIds.isNotEmpty)
          'allow': allowRoomIds
              .map((id) => {'room_id': id, 'type': 'm.room_membership'})
              .toList(),
      },
    };
    if (isSpace && roomType != null && roomType.isNotEmpty && roomType != 'm.space') {
      room.stateEvents[carpoolRoomTypeStateEvent] = {
        '': {'type': roomType},
      };
    }
    if (enableEncryption) {
      room.stateEvents['m.room.encryption'] = {
        '': {'algorithm': 'm.megolm.v1.aes-sha2'},
      };
    }
    if (verifiedDevicesOnly) {
      room.stateEvents[carpoolEncryptionPolicyStateEvent] = {
        '': {'verified_devices_only': true},
      };
      room.stateEvents['m.room.history_visibility'] = {
        '': {'history_visibility': 'joined'},
      };
    }
    if (initialPowerLevels != null) {
      room.stateEvents['m.room.power_levels'] = {
        '': Map<String, dynamic>.from(initialPowerLevels),
      };
      final users = initialPowerLevels['users'];
      if (users is Map) {
        users.forEach((k, v) {
          if (v is int) room.powerLevels[k.toString()] = v;
        });
      }
    }
    for (final entry in initialState.entries) {
      room.stateEvents[entry.key] = {
        '': Map<String, dynamic>.from(entry.value),
      };
      if (entry.key == 'm.room.name') {
        room.name = entry.value['name'] as String? ?? room.name;
      }
      if (entry.key == 'm.room.power_levels') {
        final users = entry.value['users'];
        if (users is Map) {
          users.forEach((k, v) {
            if (v is int) room.powerLevels[k.toString()] = v;
          });
        }
      }
    }

    if (_userId.isNotEmpty) {
      room.memberships[_userId] = 'join';
      room.powerLevels.putIfAbsent(_userId, () => 100);
    }
    for (final invitee in inviteUserIds) {
      room.memberships[invitee] = 'invite';
    }

    _rooms[roomId] = room;
    return roomId;
  }

  @override
  Future<List<GatewayRoomSummary>> listRooms({
    List<String> memberships = const ['join', 'invite'],
  }) async {
    final allowed = memberships.toSet();
    final result = <GatewayRoomSummary>[];
    for (final room in _rooms.values) {
      final membership = room.memberships[_userId];
      if (membership == null || !allowed.contains(membership)) continue;
      result.add(GatewayRoomSummary(
        roomId: room.roomId,
        name: room.name,
        membership: membership,
        isSpace: room.isSpace,
        roomType: room.roomType,
        isEncrypted: room.isEncrypted,
      ));
    }
    return result;
  }

  @override
  Future<bool> isEncryptedRoom(String roomId) async =>
      _requireRoom(roomId).isEncrypted;

  @override
  Future<String> roomName(String roomId) async => _requireRoom(roomId).name;

  @override
  Future<String?> roomType(String roomId) async =>
      _requireRoom(roomId).roomType;

  @override
  Future<Map<String, dynamic>?> getRoomState(
    String roomId,
    String eventType, {
    String stateKey = '',
  }) async {
    final room = _requireRoom(roomId);
    if (forbidStateOnNonJoinedRooms && room.memberships[_userId] != 'join') {
      throw Exception('M_FORBIDDEN: User $_userId is not joined to room $roomId');
    }
    final content = room.stateEvents[eventType]?[stateKey];
    return content == null ? null : Map<String, dynamic>.from(content);
  }

  @override
  Future<String> setRoomState(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String stateKey = '',
  }) async {
    final room = _requireRoom(roomId);
    room.stateEvents.putIfAbsent(eventType, () => {})[stateKey] =
        Map<String, dynamic>.from(content);
    if (eventType == 'm.room.name' && stateKey.isEmpty) {
      room.name = content['name'] as String? ?? room.name;
    }
    if (eventType == 'm.room.encryption' && stateKey.isEmpty) {
      room.isEncrypted = true;
    }
    if (eventType == carpoolEncryptionPolicyStateEvent && stateKey.isEmpty) {
      room.verifiedDevicesOnly = content['verified_devices_only'] == true;
    }
    if (eventType == 'm.room.power_levels' && stateKey.isEmpty) {
      final users = content['users'];
      if (users is Map) {
        users.forEach((k, v) {
          if (v is int) room.powerLevels[k.toString()] = v;
        });
      }
    }

    final eventId = _nextId(r'$state_');
    _roomEventsController.add(GatewayRoomEvent(
      eventId: eventId,
      roomId: roomId,
      senderId: _userId,
      type: eventType,
      stateKey: stateKey,
      content: Map<String, dynamic>.from(content),
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
    return eventId;
  }

  @override
  Future<String> sendTimelineEvent(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String? txnId,
    bool requireVerifiedDevicesOnly = false,
  }) async {
    if (failSendsOffline || failNextSend) {
      failNextSend = false;
      throw nextSendError ?? Exception('Network offline: send failed');
    }

    final room = _requireRoom(roomId);
    if (requireVerifiedDevicesOnly || room.verifiedDevicesOnly) {
      if (!room.isEncrypted) {
        throw StateError(
          'Cannot send $eventType in $roomId: room is not encrypted.',
        );
      }
      for (final entry in room.memberships.entries) {
        if (entry.value != 'join' || entry.key == _userId) continue;
        if (!await hasVerifiedDevice(entry.key, forceRefresh: true)) {
          throw StateError(
            'Cannot send $eventType in $roomId: ${entry.key} has no verified device.',
          );
        }
      }
    }

    if (txnId != null && room.txnToEventId.containsKey(txnId)) {
      return room.txnToEventId[txnId]!;
    }

    final eventId = _nextId(r'$evt_');
    final event = GatewayRoomEvent(
      eventId: eventId,
      roomId: roomId,
      senderId: _userId,
      type: eventType,
      stateKey: null,
      content: Map<String, dynamic>.from(content),
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    room.timeline.add(event);
    if (txnId != null) {
      room.txnToEventId[txnId] = eventId;
    }
    _roomEventsController.add(event);
    return eventId;
  }

  @override
  Future<String> redactEvent(
    String roomId,
    String eventId, {
    String? reason,
  }) async {
    final error = nextRedactError;
    if (error != null) {
      nextRedactError = null;
      throw error;
    }
    final room = _requireRoom(roomId);
    final idx = room.timeline.indexWhere((e) => e.eventId == eventId);
    if (idx != -1) {
      final original = room.timeline[idx];
      room.timeline[idx] = GatewayRoomEvent(
        eventId: original.eventId,
        roomId: original.roomId,
        senderId: original.senderId,
        type: original.type,
        stateKey: original.stateKey,
        content: const {},
        timestampMs: original.timestampMs,
        redacted: true,
      );
    }

    final redactionId = _nextId(r'$redact_');
    _roomEventsController.add(GatewayRoomEvent(
      eventId: redactionId,
      roomId: roomId,
      senderId: _userId,
      type: 'm.room.redaction',
      content: {'reason': ?reason},
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      redactsEventId: eventId,
    ));
    return redactionId;
  }

  @override
  Future<List<GatewayRoomEvent>> readTimelineEvents(
    String roomId, {
    int limit = 100,
    List<String>? eventTypes,
    bool includeRedacted = false,
  }) async {
    final room = _requireRoom(roomId);
    final filter = eventTypes?.toSet();
    final filtered = room.timeline.where((event) {
      if (!includeRedacted && event.redacted) return false;
      if (filter != null && !filter.contains(event.type)) return false;
      return true;
    }).toList();
    if (filtered.length <= limit) return filtered;
    return filtered.sublist(filtered.length - limit);
  }

  @override
  Future<int> getPowerLevel(String roomId, String userId) async {
    final room = _requireRoom(roomId);
    return room.powerLevels[userId] ?? 0;
  }

  @override
  Future<void> setPowerLevel(
    String roomId,
    String userId,
    int powerLevel,
  ) async {
    final room = _requireRoom(roomId);
    room.powerLevels[userId] = powerLevel;
    final plState = Map<String, dynamic>.from(
      room.stateEvents['m.room.power_levels']?[''] ?? {},
    );
    final users = Map<String, dynamic>.from(plState['users'] as Map? ?? {});
    users[userId] = powerLevel;
    plState['users'] = users;
    room.stateEvents.putIfAbsent('m.room.power_levels', () => {})[''] = plState;
  }

  @override
  Future<void> invite(String roomId, String userId) async {
    final room = _requireRoom(roomId);
    final prev = room.memberships[userId];
    if (failInviteIfAlreadyInvited && (prev == 'invite' || prev == 'join')) {
      throw Exception('M_FORBIDDEN: $userId is already in the room ($prev).');
    }
    room.memberships[userId] = 'invite';
    room.pendingKnocks.remove(userId);
    _memberEventsController.add(GatewayMemberEvent(
      roomId: roomId,
      userId: userId,
      membership: 'invite',
      previousMembership: prev,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  @override
  Future<void> kick(String roomId, String userId, {String? reason}) async {
    final error = nextKickError;
    if (error != null) {
      nextKickError = null;
      throw error;
    }
    final room = _requireRoom(roomId);
    final prev = room.memberships[userId];
    room.memberships[userId] = 'leave';
    room.pendingKnocks.remove(userId);
    _memberEventsController.add(GatewayMemberEvent(
      roomId: roomId,
      userId: userId,
      membership: 'leave',
      previousMembership: prev,
      reason: reason,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  @override
  Future<void> leave(String roomId, {String? reason}) async {
    await kick(roomId, _userId, reason: reason);
  }

  @override
  Future<void> join(String roomId) async {
    await joinRoomAs(_userId, roomId);
  }

  @override
  Future<List<KnockRequest>> listPendingKnocks(String roomId) async {
    return _requireRoom(roomId).pendingKnocks.values.toList();
  }

  @override
  Future<void> approveKnock(String roomId, String userId) async {
    final room = _requireRoom(roomId);
    room.pendingKnocks.remove(userId);
    await invite(roomId, userId);
  }

  @override
  Future<void> rejectKnock(
    String roomId,
    String userId, {
    String? reason,
  }) async {
    await kick(roomId, userId, reason: reason);
  }

  @override
  Future<List<String>> getJoinedMembers(String roomId) async {
    return _requireRoom(roomId)
        .memberships
        .entries
        .where((e) => e.value == 'join')
        .map((e) => e.key)
        .toList();
  }

  @override
  Future<List<String>> getInvitedMembers(String roomId) async {
    return _requireRoom(roomId)
        .memberships
        .entries
        .where((e) => e.value == 'invite')
        .map((e) => e.key)
        .toList();
  }

  @override
  Future<void> setSpaceChild(
    String spaceId,
    String childRoomId, {
    List<String>? via,
    bool suggested = false,
  }) async {
    final space = _requireRoom(spaceId);
    if (!space.isSpace) {
      throw StateError('Room $spaceId is not a Space.');
    }
    if (!space.spaceChildren.contains(childRoomId)) {
      space.spaceChildren.add(childRoomId);
    }
    final resolvedVia = via ?? [Uri.tryParse(_homeserver)?.host ?? 'example.org'];
    space.stateEvents.putIfAbsent('m.space.child', () => {})[childRoomId] = {
      'via': resolvedVia,
      'suggested': suggested,
    };
    if (_rooms.containsKey(childRoomId)) {
      _rooms[childRoomId]!
          .stateEvents
          .putIfAbsent('m.space.parent', () => {})[spaceId] = {
        'via': resolvedVia,
      };
    }
  }

  // --- Crypto / verification / devices ---

  @override
  bool get isCurrentDeviceVerified {
    final dev = userDevices[_userId]?[_deviceId];
    return dev?.verificationStatus == 'Verified';
  }

  @override
  bool get isKeyBackupEnabled => keyBackupEnabled;

  @override
  Future<bool> hasVerifiedDevice(
    String userId, {
    bool forceRefresh = true,
  }) async {
    if (forceRefresh) {
      hasVerifiedDeviceRefreshCount++;
    }
    final devices = userDevices[userId]?.values;
    if (devices == null || devices.isEmpty) return false;
    return devices.any((d) => d.verificationStatus == 'Verified');
  }

  @override
  Future<List<MatrixDevice>> listDevices() async {
    final devices = userDevices[_userId]?.values ?? const <MatrixDevice>[];
    return devices
        .map((d) => d.copyWith(isCurrent: d.deviceId == _deviceId))
        .toList();
  }

  @override
  Future<void> unlockSsssAndRestoreBackup(String keyOrPassphrase) async {
    if (!validRecoveryKeys.contains(keyOrPassphrase.trim())) {
      throw Exception('Invalid recovery key or passphrase.');
    }
    keyBackupEnabled = true;
    keyBackupRestored = true;
    setUserDeviceVerified(_userId, _deviceId, true);
  }

  @override
  Future<SasVerificationSession> startEmojiVerification({
    String? targetDeviceId,
  }) async {
    final sessionId = _nextId('sas_');
    final session = SasVerificationSession(
      sessionId: sessionId,
      userId: _userId,
      deviceId: targetDeviceId,
      state: SasVerificationState.waitingAccept,
      emojis: const [],
      isIncoming: false,
    );
    _verifications[sessionId] = session;
    _verificationUpdatesController.add(session);
    return session;
  }

  @override
  Stream<SasVerificationSession> get incomingVerificationRequests =>
      _incomingVerificationController.stream;

  @override
  Stream<SasVerificationSession> get verificationUpdates =>
      _verificationUpdatesController.stream;

  @override
  Future<void> confirmEmojiMatch(SasVerificationSession session) async {
    final existing = _verifications[session.sessionId];
    if (existing == null) {
      throw StateError('Unknown verification session: ${session.sessionId}');
    }
    switch (existing.state) {
      case SasVerificationState.askAccept:
        final sasReady = existing.copyWith(
          state: SasVerificationState.askSas,
          emojis: existing.emojis.isEmpty ? _defaultSasEmojis : existing.emojis,
        );
        _verifications[session.sessionId] = sasReady;
        _verificationUpdatesController.add(sasReady);
      case SasVerificationState.askSas:
        final done = existing.copyWith(state: SasVerificationState.done);
        _verifications[session.sessionId] = done;
        if (existing.deviceId != null && existing.deviceId!.isNotEmpty) {
          setUserDeviceVerified(existing.userId, existing.deviceId!, true);
        }
        if (existing.userId == _userId && _deviceId.isNotEmpty) {
          setUserDeviceVerified(_userId, _deviceId, true);
        }
        _verificationUpdatesController.add(done);
      case SasVerificationState.waitingAccept:
      case SasVerificationState.waitingSas:
      case SasVerificationState.done:
      case SasVerificationState.error:
      case SasVerificationState.canceled:
        throw StateError(
          'Cannot confirm emoji match in verification state ${existing.state}.',
        );
    }
  }

  @override
  Future<void> cancelVerification(SasVerificationSession session) async {
    final existing = _verifications[session.sessionId];
    if (existing == null) return;
    final canceled = existing.copyWith(
      state: SasVerificationState.canceled,
      errorReason: 'Canceled by user',
    );
    _verifications[session.sessionId] = canceled;
    _verificationUpdatesController.add(canceled);
  }

  @override
  Future<void> setDeviceBlocked(String deviceId, bool blocked) async {
    final devices = userDevices[_userId];
    if (devices == null || !devices.containsKey(deviceId)) {
      throw StateError('Unknown device: $deviceId');
    }
    final trust = _deviceTrust
        .putIfAbsent(_userId, () => {})
        .putIfAbsent(deviceId, () => _FakeDeviceTrust());
    trust.blocked = blocked;
    devices[deviceId] = devices[deviceId]!.copyWith(
      verificationStatus: _statusFromTrust(trust),
    );
  }

  @override
  Future<void> renameDevice(String deviceId, String displayName) async {
    final devices = userDevices[_userId];
    if (devices == null || !devices.containsKey(deviceId)) {
      throw StateError('Unknown device: $deviceId');
    }
    devices[deviceId] = devices[deviceId]!.copyWith(displayName: displayName);
  }

  @override
  Future<void> deleteDevice(String deviceId) async {
    userDevices[_userId]?.remove(deviceId);
  }

  // --- Sync event streams ---

  @override
  Stream<GatewayRoomEvent> get roomEvents => _roomEventsController.stream;

  @override
  Stream<GatewayMemberEvent> get memberEvents => _memberEventsController.stream;

  @override
  Stream<void> get syncCompleted => _syncCompletedController.stream;

  @override
  Stream<SyncStatus> get syncStatusStream => _syncStatusController.stream;
}

class _FakeDeviceTrust {
  bool verified;
  bool blocked;

  _FakeDeviceTrust({this.verified = false, this.blocked = false});
}

class _FakeRoom {
  final String roomId;
  String name;
  final String topic;
  final bool isSpace;
  final String? roomType;
  bool isEncrypted;
  bool verifiedDevicesOnly;

  final Map<String, Map<String, Map<String, dynamic>>> stateEvents = {};
  final Map<String, String> memberships = {};
  final Map<String, int> powerLevels = {};
  final Map<String, KnockRequest> pendingKnocks = {};
  final List<GatewayRoomEvent> timeline = [];
  final Map<String, String> txnToEventId = {};
  final List<String> spaceChildren = [];

  _FakeRoom({
    required this.roomId,
    required this.name,
    required this.topic,
    required this.isSpace,
    this.roomType,
    required this.isEncrypted,
    required this.verifiedDevicesOnly,
  });
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/encryption.dart' as matrix_crypto;
import 'package:matrix/matrix.dart' as matrix;

import '../models/models.dart';

export 'package:matrix/matrix.dart' show SyncStatus;

/// State event storing the Carpool room/Space subtype without overriding
/// `m.room.create.type` on Spaces (which must remain `'m.space'`).
const String carpoolRoomTypeStateEvent = 'org.carpool.room_type';

/// State event recording that a room enforces verified-devices-only key sharing.
const String carpoolEncryptionPolicyStateEvent = 'org.carpool.encryption_policy';

const Set<String> _reservedInitialStateTypes = {
  'm.room.join_rules',
  'm.room.encryption',
  'm.room.history_visibility',
  carpoolRoomTypeStateEvent,
  carpoolEncryptionPolicyStateEvent,
};

/// Authenticated session coordinates returned by [MatrixGateway].
class GatewayAuthSession {
  final String userId;
  final String homeserver;
  final String deviceId;

  const GatewayAuthSession({
    required this.userId,
    required this.homeserver,
    required this.deviceId,
  });
}

/// Lightweight summary of a room or Space known to the Matrix client.
class GatewayRoomSummary {
  final String roomId;
  final String name;
  final String membership;
  final bool isSpace;
  final String? roomType;
  final bool isEncrypted;

  const GatewayRoomSummary({
    required this.roomId,
    required this.name,
    required this.membership,
    required this.isSpace,
    this.roomType,
    required this.isEncrypted,
  });
}

/// Normalized timeline or state event delivered through [MatrixGateway].
class GatewayRoomEvent {
  final String eventId;
  final String roomId;
  final String senderId;
  final String type;
  final String? stateKey;
  final Map<String, dynamic> content;
  final int timestampMs;
  final bool redacted;
  final String? redactsEventId;
  final bool isUndecrypted;

  const GatewayRoomEvent({
    required this.eventId,
    required this.roomId,
    required this.senderId,
    required this.type,
    this.stateKey,
    required this.content,
    required this.timestampMs,
    this.redacted = false,
    this.redactsEventId,
    this.isUndecrypted = false,
  });
}

/// Normalized room membership transition delivered through [MatrixGateway].
class GatewayMemberEvent {
  final String roomId;
  final String userId;
  final String membership;
  final String? previousMembership;
  final String? displayName;
  final String? reason;
  final int timestampMs;

  const GatewayMemberEvent({
    required this.roomId,
    required this.userId,
    required this.membership,
    this.previousMembership,
    this.displayName,
    this.reason,
    required this.timestampMs,
  });
}

/// Pending knock request awaiting moderator approval on an Org Space.
class KnockRequest {
  final String roomId;
  final String userId;
  final String? displayName;
  final String? reason;
  final int timestampMs;

  const KnockRequest({
    required this.roomId,
    required this.userId,
    this.displayName,
    this.reason,
    required this.timestampMs,
  });
}

/// Single emoji entry presented during SAS verification.
class SasEmoji {
  final String emoji;
  final String name;

  const SasEmoji({required this.emoji, required this.name});
}

/// Normalized lifecycle states for a SAS emoji verification session.
enum SasVerificationState {
  waitingAccept,
  askAccept,
  askSas,
  waitingSas,
  done,
  error,
  canceled,
}

/// Active or completed interactive SAS emoji verification session.
class SasVerificationSession {
  final String sessionId;
  final String userId;
  final String? deviceId;
  final SasVerificationState state;
  final List<SasEmoji> emojis;
  final bool isIncoming;
  final String? errorReason;

  const SasVerificationSession({
    required this.sessionId,
    required this.userId,
    this.deviceId,
    required this.state,
    this.emojis = const [],
    this.isIncoming = false,
    this.errorReason,
  });

  SasVerificationSession copyWith({
    String? sessionId,
    String? userId,
    String? deviceId,
    SasVerificationState? state,
    List<SasEmoji>? emojis,
    bool? isIncoming,
    String? errorReason,
  }) {
    return SasVerificationSession(
      sessionId: sessionId ?? this.sessionId,
      userId: userId ?? this.userId,
      deviceId: deviceId ?? this.deviceId,
      state: state ?? this.state,
      emojis: emojis ?? this.emojis,
      isIncoming: isIncoming ?? this.isIncoming,
      errorReason: errorReason ?? this.errorReason,
    );
  }
}

/// Thin seam wrapping `package:matrix` [matrix.Client] operations so services
/// and widget tests run cleanly with an in-memory fake gateway.
abstract class MatrixGateway {
  // --- Auth / session / homeserver discovery ---
  bool get isLoggedIn;
  String get userId;
  String get homeserver;
  String get deviceId;
  matrix.SyncStatus get syncStatus;

  Future<String> discoverHomeserver(String domainOrUrl);
  Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl});
  Future<GatewayAuthSession> loginPassword({
    required String username,
    required String password,
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  });
  Future<GatewayAuthSession> loginToken({
    required String token,
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  });
  Future<GatewayAuthSession?> restoreSession();
  Future<void> logout();

  // --- Account data ---
  Future<Map<String, dynamic>?> getAccountData(String type);
  Future<void> setAccountData(String type, Map<String, dynamic> content);

  // --- Rooms & Spaces ---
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
  });
  Future<List<GatewayRoomSummary>> listRooms({
    List<String> memberships = const ['join', 'invite'],
  });
  Future<bool> isEncryptedRoom(String roomId);
  Future<String> roomName(String roomId);
  Future<String?> roomType(String roomId);
  Future<Map<String, dynamic>?> getRoomState(
    String roomId,
    String eventType, {
    String stateKey = '',
  });
  Future<String> setRoomState(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String stateKey = '',
  });
  Future<String> sendTimelineEvent(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String? txnId,
    bool requireVerifiedDevicesOnly = false,
  });
  Future<String> redactEvent(
    String roomId,
    String eventId, {
    String? reason,
  });

  /// Returns timeline events in chronological order (oldest first).
  Future<List<GatewayRoomEvent>> readTimelineEvents(
    String roomId, {
    int limit = 100,
    List<String>? eventTypes,
    bool includeRedacted = false,
  });
  Future<int> getPowerLevel(String roomId, String userId);
  Future<void> setPowerLevel(String roomId, String userId, int powerLevel);
  Future<void> invite(String roomId, String userId);
  Future<void> kick(String roomId, String userId, {String? reason});
  Future<void> leave(String roomId, {String? reason});
  Future<void> join(String roomId);
  Future<List<KnockRequest>> listPendingKnocks(String roomId);
  Future<void> approveKnock(String roomId, String userId);
  Future<void> rejectKnock(String roomId, String userId, {String? reason});
  Future<List<String>> getJoinedMembers(String roomId);
  Future<List<String>> getInvitedMembers(String roomId);
  Future<void> setSpaceChild(
    String spaceId,
    String childRoomId, {
    List<String>? via,
    bool suggested = false,
  });

  // --- Crypto / verification / devices ---
  bool get isCurrentDeviceVerified;
  bool get isKeyBackupEnabled;
  Future<bool> hasVerifiedDevice(String userId, {bool forceRefresh = true});
  Future<List<MatrixDevice>> listDevices();
  Future<void> unlockSsssAndRestoreBackup(String keyOrPassphrase);
  Future<SasVerificationSession> startEmojiVerification({
    String? targetDeviceId,
  });
  Stream<SasVerificationSession> get incomingVerificationRequests;
  Stream<SasVerificationSession> get verificationUpdates;
  Future<void> confirmEmojiMatch(SasVerificationSession session);
  Future<void> cancelVerification(SasVerificationSession session);
  Future<void> setDeviceBlocked(String deviceId, bool blocked);
  Future<void> renameDevice(String deviceId, String displayName);
  Future<void> deleteDevice(String deviceId);

  // --- Sync event streams ---
  Stream<GatewayRoomEvent> get roomEvents;
  Stream<GatewayMemberEvent> get memberEvents;
  Stream<void> get syncCompleted;
  Stream<matrix.SyncStatus> get syncStatusStream;
}

/// Concrete [MatrixGateway] delegating to a `package:matrix` [matrix.Client].
class SdkMatrixGateway implements MatrixGateway {
  final matrix.Client client;
  final Map<String, matrix_crypto.KeyVerification> _activeVerifications = {};
  final StreamController<GatewayRoomEvent> _roomEventsController =
      StreamController<GatewayRoomEvent>.broadcast();
  final StreamController<GatewayMemberEvent> _memberEventsController =
      StreamController<GatewayMemberEvent>.broadcast();
  final StreamController<void> _syncCompletedController =
      StreamController<void>.broadcast();
  final StreamController<matrix.SyncStatus> _syncStatusController =
      StreamController<matrix.SyncStatus>.broadcast();
  final StreamController<SasVerificationSession> _incomingVerificationController =
      StreamController<SasVerificationSession>.broadcast();
  final StreamController<SasVerificationSession> _verificationUpdatesController =
      StreamController<SasVerificationSession>.broadcast();

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  matrix.SyncStatus _syncStatus = matrix.SyncStatus.waitingForResponse;
  Future<void> _sendChain = Future<void>.value();
  int _verificationCounter = 0;

  SdkMatrixGateway(this.client) {
    _ensureEmojiMethodEnabled();
    _subscriptions.add(
      client.onTimelineEvent.stream.listen((event) {
        _roomEventsController.add(_mapEvent(event));
      }),
    );
    _subscriptions.add(
      client.onDecryptedTimelineEvent.stream.listen((event) {
        _roomEventsController.add(_mapEvent(event));
      }),
    );
    _subscriptions.add(
      client.onRoomState.stream.listen((entry) {
        final state = entry.state;
        final ts = state is matrix.Event
            ? state.originServerTs.millisecondsSinceEpoch
            : DateTime.now().millisecondsSinceEpoch;
        if (state.type != matrix.EventTypes.RoomMember) {
          final eventId = state is matrix.Event ? state.eventId : '';
          _roomEventsController.add(GatewayRoomEvent(
            eventId: eventId,
            roomId: entry.roomId,
            senderId: state.senderId,
            type: state.type,
            stateKey: state.stateKey,
            content: Map<String, dynamic>.from(state.content),
            timestampMs: ts,
            redacted: state is matrix.Event && state.redacted,
            isUndecrypted: false,
          ));
          return;
        }
        final stateKey = state.stateKey;
        if (stateKey == null || stateKey.isEmpty) return;
        final content = state.content;
        final membership = content['membership'] as String? ?? '';
        final prevMembership = state is matrix.Event
            ? (state.prevContent?['membership'] as String?)
            : null;
        _memberEventsController.add(GatewayMemberEvent(
          roomId: entry.roomId,
          userId: stateKey,
          membership: membership,
          previousMembership: prevMembership,
          displayName: content['displayname'] as String?,
          reason: content['reason'] as String?,
          timestampMs: ts,
        ));
      }),
    );
    _subscriptions.add(
      client.onSync.stream.listen((_) {
        _syncCompletedController.add(null);
      }),
    );
    _subscriptions.add(
      client.onSyncStatus.stream.listen((update) {
        _syncStatus = update.status;
        _syncStatusController.add(update.status);
      }),
    );
    _subscriptions.add(
      client.onKeyVerificationRequest.stream.listen((request) {
        final sessionId = _registerVerification(request, isIncoming: true);
        final mapped = _mapVerification(sessionId, request, isIncoming: true);
        _incomingVerificationController.add(mapped);
        _verificationUpdatesController.add(mapped);
      }),
    );
  }

  void dispose() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _roomEventsController.close();
    _memberEventsController.close();
    _syncCompletedController.close();
    _syncStatusController.close();
    _incomingVerificationController.close();
    _verificationUpdatesController.close();
  }

  void _ensureEmojiMethodEnabled() {
    if (!client.verificationMethods.contains(
      matrix_crypto.KeyVerificationMethod.emoji,
    )) {
      client.verificationMethods = {
        ...client.verificationMethods,
        matrix_crypto.KeyVerificationMethod.emoji,
      };
    }
  }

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

  static String _formatFingerprint(String ed25519Key) {
    final cleaned = ed25519Key.replaceAll(RegExp(r'[^A-Za-z0-9+/]'), '');
    if (cleaned.isEmpty) return '';
    final chunks = <String>[];
    for (var i = 0; i < cleaned.length; i += 4) {
      final end = (i + 4 < cleaned.length) ? i + 4 : cleaned.length;
      chunks.add(cleaned.substring(i, end));
    }
    return chunks.join(' ');
  }

  matrix.Room _requireRoom(String roomId) {
    final room = client.getRoomById(matrix.RoomId(roomId));
    if (room == null) {
      throw StateError('Unknown Matrix room: $roomId');
    }
    return room;
  }

  GatewayAuthSession _currentSession() {
    return GatewayAuthSession(
      userId: client.userID?.toString() ?? '',
      homeserver: client.homeserver?.toString() ?? '',
      deviceId: client.deviceID?.toString() ?? '',
    );
  }

  // --- Auth / session / homeserver discovery ---

  @override
  bool get isLoggedIn => client.isLogged();

  @override
  String get userId => client.userID?.toString() ?? '';

  @override
  String get homeserver => client.homeserver?.toString() ?? '';

  @override
  String get deviceId => client.deviceID?.toString() ?? '';

  @override
  matrix.SyncStatus get syncStatus => _syncStatus;

  @override
  Future<String> discoverHomeserver(String domainOrUrl) async {
    final cleaned = _cleanUrl(domainOrUrl);
    final uri = Uri.parse(cleaned);
    client.homeserver = uri;

    try {
      final wellKnown = await client.getWellknown();
      final discovered = _cleanUrl(wellKnown.mHomeserver.baseUrl.toString());
      if (discovered.isNotEmpty) {
        client.homeserver = Uri.parse(discovered);
        return discovered;
      }
    } catch (e) {
      debugPrint('Well-known discovery failed for $cleaned: $e. Using fallback URL.');
    }

    client.homeserver = uri;
    return cleaned;
  }

  @override
  Future<Map<String, dynamic>> getLoginFlows({String? homeserverUrl}) async {
    if (homeserverUrl != null && homeserverUrl.isNotEmpty) {
      await discoverHomeserver(homeserverUrl);
    }
    final flows = await client.getLoginFlows();
    return {
      'flows': (flows ?? const <matrix.LoginFlow>[])
          .map((flow) => Map<String, dynamic>.from(flow.toJson()))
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
    if (homeserverUrl != null && homeserverUrl.isNotEmpty) {
      await discoverHomeserver(homeserverUrl);
    } else if (client.homeserver != null) {
      await discoverHomeserver(client.homeserver.toString());
    }

    final rawUser = username.trim();
    final userIdentifier = rawUser.startsWith('@')
        ? rawUser.split(':').first.substring(1)
        : rawUser;
    final deviceName = initialDeviceDisplayName?.trim().isNotEmpty == true
        ? initialDeviceDisplayName!.trim()
        : 'Carpool Coordinator App';

    _ensureEmojiMethodEnabled();
    await client.login(
      matrix.AuthenticationTypes.password,
      identifier: matrix.AuthenticationUserIdentifier(user: userIdentifier),
      password: password,
      initialDeviceDisplayName: deviceName,
    );
    return _currentSession();
  }

  @override
  Future<GatewayAuthSession> loginToken({
    required String token,
    String? homeserverUrl,
    String? initialDeviceDisplayName,
  }) async {
    if (homeserverUrl != null && homeserverUrl.isNotEmpty) {
      await discoverHomeserver(homeserverUrl);
    } else if (client.homeserver != null) {
      await discoverHomeserver(client.homeserver.toString());
    }

    final deviceName = initialDeviceDisplayName?.trim().isNotEmpty == true
        ? initialDeviceDisplayName!.trim()
        : 'Carpool Coordinator App';

    _ensureEmojiMethodEnabled();
    await client.login(
      matrix.AuthenticationTypes.token,
      token: token.trim(),
      initialDeviceDisplayName: deviceName,
    );
    return _currentSession();
  }

  @override
  Future<GatewayAuthSession?> restoreSession() async {
    _ensureEmojiMethodEnabled();
    if (!client.isLogged()) {
      await client.init(waitForFirstSync: false);
    }
    if (!client.isLogged()) return null;
    return _currentSession();
  }

  @override
  Future<void> logout() async {
    _activeVerifications.clear();
    try {
      await client.logout();
    } finally {
      _syncStatus = matrix.SyncStatus.waitingForResponse;
    }
  }

  // --- Account data ---

  @override
  Future<Map<String, dynamic>?> getAccountData(String type) async {
    final uid = client.userID;
    if (uid == null) return null;
    try {
      final data = await client.getAccountData(uid, type);
      return Map<String, dynamic>.from(data);
    } on matrix.MatrixException catch (e) {
      if (e.error == matrix.MatrixError.M_NOT_FOUND) return null;
      rethrow;
    }
  }

  @override
  Future<void> setAccountData(String type, Map<String, dynamic> content) async {
    final uid = client.userID;
    if (uid == null) {
      throw StateError('Cannot set account data while logged out.');
    }
    await client.setAccountData(uid, type, content);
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

    final creationContent = <String, Object?>{
      if (isSpace)
        'type': 'm.space'
      else if (roomType != null && roomType.isNotEmpty)
        'type': roomType,
    };

    final stateEvents = <matrix.StateEvent>[
      matrix.StateEvent(
        type: matrix.EventTypes.RoomJoinRules,
        stateKey: '',
        content: {
          'join_rule': joinRule,
          if (allowRoomIds.isNotEmpty)
            'allow': allowRoomIds
                .map(
                  (id) => {
                    'room_id': id,
                    'type': 'm.room_membership',
                  },
                )
                .toList(),
        },
      ),
      if (isSpace && roomType != null && roomType.isNotEmpty && roomType != 'm.space')
        matrix.StateEvent(
          type: carpoolRoomTypeStateEvent,
          stateKey: '',
          content: {'type': roomType},
        ),
      if (enableEncryption)
        matrix.StateEvent(
          type: matrix.EventTypes.Encryption,
          stateKey: '',
          content: {'algorithm': matrix.AlgorithmTypes.megolmV1AesSha2},
        ),
      if (verifiedDevicesOnly) ...[
        matrix.StateEvent(
          type: carpoolEncryptionPolicyStateEvent,
          stateKey: '',
          content: {'verified_devices_only': true},
        ),
        matrix.StateEvent(
          type: matrix.EventTypes.HistoryVisibility,
          stateKey: '',
          content: {'history_visibility': 'joined'},
        ),
      ],
      for (final entry in initialState.entries)
        matrix.StateEvent(
          type: entry.key,
          stateKey: '',
          content: Map<String, Object?>.from(entry.value),
        ),
    ];

    final roomId = await client.createRoom(
      name: name,
      topic: topic,
      visibility: isPublic ? matrix.Visibility.public : matrix.Visibility.private,
      creationContent: creationContent.isEmpty ? null : creationContent,
      invite: inviteUserIds.isEmpty
          ? null
          : inviteUserIds.map(matrix.UserId.new).toList(),
      powerLevelContentOverride: initialPowerLevels == null
          ? null
          : Map<String, Object?>.from(initialPowerLevels),
      initialState: stateEvents,
    );

    if (client.getRoomById(roomId) == null) {
      await client.waitForRoomInSync(roomId, join: true);
    }
    return roomId;
  }

  @override
  Future<List<GatewayRoomSummary>> listRooms({
    List<String> memberships = const ['join', 'invite'],
  }) async {
    final allowed = memberships.toSet();
    final result = <GatewayRoomSummary>[];
    for (final room in client.rooms) {
      final membership = room.membership.name;
      if (!allowed.contains(membership)) continue;
      result.add(GatewayRoomSummary(
        roomId: room.id,
        name: room.name,
        membership: membership,
        isSpace: room.isSpace,
        roomType: _readRoomType(room),
        isEncrypted: room.encrypted,
      ));
    }
    return result;
  }

  @override
  Future<bool> isEncryptedRoom(String roomId) async {
    return _requireRoom(roomId).encrypted;
  }

  @override
  Future<String> roomName(String roomId) async {
    return _requireRoom(roomId).name;
  }

  @override
  Future<String?> roomType(String roomId) async {
    return _readRoomType(_requireRoom(roomId));
  }

  String? _readRoomType(matrix.Room room) {
    final customTag =
        room.getState(carpoolRoomTypeStateEvent)?.content['type'] as String?;
    if (customTag != null && customTag.isNotEmpty) return customTag;
    return room.getState(matrix.EventTypes.RoomCreate)?.content['type'] as String?;
  }

  @override
  Future<Map<String, dynamic>?> getRoomState(
    String roomId,
    String eventType, {
    String stateKey = '',
  }) async {
    final room = client.getRoomById(matrix.RoomId(roomId));
    if (room != null && room.membership != matrix.Membership.join) {
      final cached = room.getState(eventType, stateKey);
      return cached == null ? null : Map<String, dynamic>.from(cached.content);
    }
    try {
      final content = await client.getRoomStateWithKey(
        matrix.RoomId(roomId),
        eventType,
        stateKey,
      );
      return Map<String, dynamic>.from(content);
    } on matrix.MatrixException catch (e) {
      if (e.error == matrix.MatrixError.M_NOT_FOUND) return null;
      if (e.error == matrix.MatrixError.M_FORBIDDEN && room != null) {
        final cached = room.getState(eventType, stateKey);
        return cached == null ? null : Map<String, dynamic>.from(cached.content);
      }
      rethrow;
    }
  }

  @override
  Future<String> setRoomState(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String stateKey = '',
  }) async {
    return await client.setRoomStateWithKey(
      matrix.RoomId(roomId),
      eventType,
      stateKey,
      Map<String, Object?>.from(content),
    );
  }

  @override
  Future<String> sendTimelineEvent(
    String roomId,
    String eventType,
    Map<String, dynamic> content, {
    String? txnId,
    bool requireVerifiedDevicesOnly = false,
  }) async {
    // Serialize ALL sends because `client.shareKeysWith` is Client-scoped in
    // `matrix ^21.0.0`. Running non-enforced sends concurrently with an
    // enforced send would otherwise race on the global key-sharing policy.
    final release = Completer<void>();
    final previous = _sendChain;
    _sendChain = release.future;

    await previous;
    try {
      final room = _requireRoom(roomId);
      final policyVerifiedOnly =
          room.getState(carpoolEncryptionPolicyStateEvent)?.content['verified_devices_only'] == true;
      final enforceVerified = requireVerifiedDevicesOnly || policyVerifiedOnly;

      if (!enforceVerified) {
        final eventId = await room.sendEvent(
          Map<String, dynamic>.from(content),
          type: eventType,
          txid: txnId,
        );
        if (eventId == null) {
          throw StateError(
            'Matrix SDK did not return an event ID for $eventType in $roomId',
          );
        }
        return eventId;
      }

      if (!room.encrypted) {
        throw StateError(
          'Cannot send $eventType in $roomId: room is not encrypted.',
        );
      }
      if (!client.encryptionEnabled) {
        throw StateError(
          'Cannot send $eventType in $roomId: client encryption is disabled.',
        );
      }

      final members = await getJoinedMembers(roomId);
      final selfId = userId;
      for (final member in members) {
        if (member == selfId) continue;
        final verified = await hasVerifiedDevice(member, forceRefresh: true);
        if (!verified) {
          throw StateError(
            'Cannot send $eventType in $roomId: $member has no verified device.',
          );
        }
      }

      final previousPolicy = client.shareKeysWith;
      client.shareKeysWith = matrix.ShareKeysWith.verifiedOnly;
      try {
        // `displayPendingEvent: false` prevents unencrypted local timeline
        // placeholders on failed sends. Failures propagate loudly so callers
        // (e.g. ActiveDriveOutbox) can queue explicitly without silent fallback.
        final eventId = await room.sendEvent(
          Map<String, dynamic>.from(content),
          type: eventType,
          txid: txnId,
          displayPendingEvent: false,
        );
        if (eventId == null) {
          throw StateError(
            'Matrix SDK did not return an event ID for $eventType in $roomId',
          );
        }
        return eventId;
      } finally {
        client.shareKeysWith = previousPolicy;
      }
    } finally {
      release.complete();
    }
  }

  @override
  Future<String> redactEvent(
    String roomId,
    String eventId, {
    String? reason,
  }) async {
    final result = await _requireRoom(roomId).redactEvent(
      matrix.EventId(eventId),
      reason: reason,
    );
    if (result == null) {
      throw StateError('Matrix SDK did not return a redaction event ID for $eventId');
    }
    return result;
  }

  @override
  Future<List<GatewayRoomEvent>> readTimelineEvents(
    String roomId, {
    int limit = 100,
    List<String>? eventTypes,
    bool includeRedacted = false,
  }) async {
    final room = _requireRoom(roomId);
    final timeline = await room.getTimeline(limit: limit);
    final typeFilter = eventTypes?.toSet();

    // `Timeline.events` is newest-first; reverse for chronological order.
    final events = <GatewayRoomEvent>[];
    for (final event in timeline.events.reversed) {
      if (!includeRedacted && event.redacted) continue;
      if (typeFilter != null && !typeFilter.contains(event.type)) continue;
      events.add(_mapEvent(event));
    }
    return events;
  }

  @override
  Future<int> getPowerLevel(String roomId, String userId) async {
    return _requireRoom(roomId)
        .getPowerLevelByUserId(matrix.UserId(userId))
        .level;
  }

  @override
  Future<void> setPowerLevel(
    String roomId,
    String userId,
    int powerLevel,
  ) async {
    await _requireRoom(roomId).setPower(matrix.UserId(userId), powerLevel);
  }

  @override
  Future<void> invite(String roomId, String userId) async {
    await _requireRoom(roomId).invite(matrix.UserId(userId));
  }

  @override
  Future<void> kick(String roomId, String userId, {String? reason}) async {
    await client.kick(
      matrix.RoomId(roomId),
      matrix.UserId(userId),
      reason: reason,
    );
  }

  @override
  Future<void> leave(String roomId, {String? reason}) async {
    await client.leaveRoom(matrix.RoomId(roomId), reason: reason);
  }

  @override
  Future<void> join(String roomId) async {
    await client.joinRoomById(matrix.RoomId(roomId));
  }

  @override
  Future<List<KnockRequest>> listPendingKnocks(String roomId) async {
    final room = _requireRoom(roomId);
    final users = await room.requestParticipants(
      [matrix.Membership.knock],
      false,
      null,
      true,
    );
    return users
        .map(
          (user) => KnockRequest(
            roomId: roomId,
            userId: user.id,
            displayName: user.displayName,
            reason: user.content['reason'] as String?,
            timestampMs: user.originServerTs?.millisecondsSinceEpoch ?? 0,
          ),
        )
        .toList();
  }

  @override
  Future<void> approveKnock(String roomId, String userId) async {
    await _requireRoom(roomId).invite(matrix.UserId(userId));
  }

  @override
  Future<void> rejectKnock(
    String roomId,
    String userId, {
    String? reason,
  }) async {
    await client.kick(
      matrix.RoomId(roomId),
      matrix.UserId(userId),
      reason: reason,
    );
  }

  @override
  Future<List<String>> getJoinedMembers(String roomId) async {
    final users = await _requireRoom(roomId).requestParticipants(
      [matrix.Membership.join],
      false,
      null,
      true,
    );
    return users.map((u) => u.id).toList();
  }

  @override
  Future<List<String>> getInvitedMembers(String roomId) async {
    final users = await _requireRoom(roomId).requestParticipants(
      [matrix.Membership.invite],
      false,
      null,
      true,
    );
    return users.map((u) => u.id).toList();
  }

  @override
  Future<void> setSpaceChild(
    String spaceId,
    String childRoomId, {
    List<String>? via,
    bool suggested = false,
  }) async {
    await _requireRoom(spaceId).setSpaceChild(
      childRoomId,
      via: via,
      suggested: suggested,
    );
  }

  // --- Crypto / verification / devices ---

  @override
  bool get isCurrentDeviceVerified {
    final uid = client.userID;
    final did = client.deviceID;
    if (uid == null || did == null) return false;
    final deviceKey = client.userDeviceKeys[uid]?.deviceKeys[did];
    return deviceKey != null && deviceKey.verified && !deviceKey.blocked;
  }

  @override
  bool get isKeyBackupEnabled => client.encryption?.keyManager.enabled ?? false;

  @override
  Future<bool> hasVerifiedDevice(
    String userId, {
    bool forceRefresh = true,
  }) async {
    if (forceRefresh || !client.userDeviceKeys.containsKey(userId)) {
      await client.updateUserDeviceKeys(additionalUsers: {userId});
    }
    final keys = client.userDeviceKeys[userId]?.deviceKeys.values;
    if (keys == null || keys.isEmpty) return false;
    return keys.any((k) => k.verified && !k.blocked);
  }

  @override
  Future<List<MatrixDevice>> listDevices() async {
    final uid = client.userID;
    if (uid == null) return const [];
    final currentDeviceId = client.deviceID?.toString() ?? '';

    final serverDevices = await client.getDevices() ?? const <matrix.Device>[];
    await client.updateUserDeviceKeys(additionalUsers: {uid});
    final deviceKeysMap = client.userDeviceKeys[uid]?.deviceKeys ?? const {};

    return serverDevices.map((device) {
      final key = deviceKeysMap[device.deviceId];
      final status = key == null
          ? 'Unverified'
          : (key.blocked
              ? 'Blocked'
              : (key.verified ? 'Verified' : 'Unverified'));
      final ed25519 = key?.ed25519Key ?? '';
      return MatrixDevice(
        deviceId: device.deviceId,
        displayName: device.displayName?.isNotEmpty == true
            ? device.displayName!
            : device.deviceId,
        lastSeenIp: device.lastSeenIp ?? '',
        lastSeenTs: device.lastSeenTs ?? 0,
        verificationStatus: status,
        fingerprint: _formatFingerprint(ed25519),
        isCurrent: device.deviceId == currentDeviceId,
      );
    }).toList();
  }

  @override
  Future<void> unlockSsssAndRestoreBackup(String keyOrPassphrase) async {
    final encryption = client.encryption;
    if (encryption == null) {
      throw StateError('Encryption is not initialized on this Matrix client.');
    }

    final ssss = encryption.ssss;
    final openKey = ssss.open();
    if (openKey.keyData.iv != null && openKey.keyData.mac != null) {
      await openKey.unlock(keyOrPassphrase: keyOrPassphrase);
    } else {
      // `matrix ^21.0.0`'s `SSSS.checkKey()` returns `false` when optional
      // `iv`/`mac` metadata fields are omitted. Verify the derived key by
      // decrypting at least one stored SSSS secret (whose per-secret MAC is
      // checked by AES-CTR + HMAC-SHA-256).
      final Uint8List rawKey;
      if (matrix_crypto.SSSS.looksLikeRecoveryKey(keyOrPassphrase)) {
        rawKey = matrix_crypto.SSSS.decodeRecoveryKey(keyOrPassphrase);
      } else if (openKey.hasPassphrase) {
        rawKey = await client.nativeImplementations.keyFromPassphrase(
          matrix_crypto.KeyFromPassphraseArgs(
            passphrase: keyOrPassphrase,
            info: openKey.keyData.passphrase!,
          ),
        );
      } else {
        throw matrix_crypto.InvalidPassphraseException(
          'Recovery key format required when SSSS key has no passphrase metadata.',
        );
      }

      var verifiedSecret = false;
      for (final secretType in matrix_crypto.cacheTypes) {
        try {
          final decrypted =
              await ssss.getStored(secretType, openKey.keyId, rawKey);
          if (decrypted.isNotEmpty) {
            verifiedSecret = true;
          }
        } on Exception catch (e) {
          final msg = e.toString();
          if (msg.contains('Bad MAC')) {
            throw matrix_crypto.InvalidPassphraseException(
              'Invalid recovery key or passphrase.',
            );
          }
          if (msg.contains('Not found') ||
              msg.contains('Wrong / unknown key:')) {
            continue;
          }
          rethrow;
        }
      }
      if (!verifiedSecret) {
        throw matrix_crypto.InvalidPassphraseException(
          'Invalid recovery key or passphrase.',
        );
      }
      openKey.privateKey = rawKey;
      await ssss.maybeCacheAll(openKey.keyId, rawKey);
    }

    if (encryption.keyManager.enabled) {
      await encryption.keyManager.loadAllKeys();
    }

    final uid = client.userID;
    if (uid != null) {
      await client.updateUserDeviceKeys(additionalUsers: {uid});
    }
  }

  @override
  Future<SasVerificationSession> startEmojiVerification({
    String? targetDeviceId,
  }) async {
    _ensureEmojiMethodEnabled();
    final uid = client.userID;
    if (uid == null) {
      throw StateError('Cannot start verification while logged out.');
    }
    await client.updateUserDeviceKeys(additionalUsers: {uid});
    final devices = client.userDeviceKeys[uid]?.deviceKeys;
    if (devices == null || devices.isEmpty) {
      throw StateError('No device keys available for $uid.');
    }

    final currentDid = client.deviceID?.toString();
    final matrix.DeviceKeys? target;
    if (targetDeviceId != null && targetDeviceId.isNotEmpty) {
      final candidate = devices[targetDeviceId];
      if (candidate == null || candidate.blocked) {
        throw StateError(
          'Target device $targetDeviceId is unavailable or blocked for SAS verification.',
        );
      }
      target = candidate;
    } else {
      target = devices.values.cast<matrix.DeviceKeys?>().firstWhere(
            (d) =>
                d != null &&
                d.deviceId != currentDid &&
                !d.verified &&
                !d.blocked,
            orElse: () => null,
          );
    }
    if (target == null) {
      throw StateError('No eligible target device found for SAS verification.');
    }

    final request = await target.startVerification();
    final sessionId = _registerVerification(request, isIncoming: false);
    final mapped = _mapVerification(sessionId, request, isIncoming: false);
    _verificationUpdatesController.add(mapped);
    return mapped;
  }

  @override
  Stream<SasVerificationSession> get incomingVerificationRequests =>
      _incomingVerificationController.stream;

  @override
  Stream<SasVerificationSession> get verificationUpdates =>
      _verificationUpdatesController.stream;

  @override
  Future<void> confirmEmojiMatch(SasVerificationSession session) async {
    final request = _activeVerifications[session.sessionId];
    if (request == null) {
      throw StateError('Unknown verification session: ${session.sessionId}');
    }
    switch (request.state) {
      case matrix_crypto.KeyVerificationState.askAccept:
        await request.acceptVerification();
      case matrix_crypto.KeyVerificationState.askChoice:
        await request.continueVerification(matrix.EventTypes.Sas);
      case matrix_crypto.KeyVerificationState.askSas:
        await request.acceptSas();
      case matrix_crypto.KeyVerificationState.waitingAccept:
      case matrix_crypto.KeyVerificationState.askSSSS:
      case matrix_crypto.KeyVerificationState.waitingSas:
      case matrix_crypto.KeyVerificationState.showQRSuccess:
      case matrix_crypto.KeyVerificationState.confirmQRScan:
      case matrix_crypto.KeyVerificationState.done:
      case matrix_crypto.KeyVerificationState.error:
        throw StateError(
          'Cannot confirm emoji match in verification state ${request.state}.',
        );
    }
  }

  @override
  Future<void> cancelVerification(SasVerificationSession session) async {
    final request = _activeVerifications[session.sessionId];
    if (request == null) return;
    await request.cancel();
    _activeVerifications.remove(session.sessionId);
  }

  @override
  Future<void> setDeviceBlocked(String deviceId, bool blocked) async {
    final uid = client.userID;
    if (uid == null) {
      throw StateError('Cannot update device trust while logged out.');
    }
    var key = client.userDeviceKeys[uid]?.deviceKeys[deviceId];
    if (key == null) {
      await client.updateUserDeviceKeys(additionalUsers: {uid});
      key = client.userDeviceKeys[uid]?.deviceKeys[deviceId];
    }
    if (key == null) {
      throw StateError('Unknown device key: $deviceId');
    }
    await key.setBlocked(blocked);
  }

  @override
  Future<void> renameDevice(String deviceId, String displayName) async {
    await client.updateDevice(
      matrix.DeviceId(deviceId),
      displayName: displayName,
    );
  }

  @override
  Future<void> deleteDevice(String deviceId) async {
    await client.deleteDevice(matrix.DeviceId(deviceId));
  }

  // --- Sync event streams ---

  @override
  Stream<GatewayRoomEvent> get roomEvents => _roomEventsController.stream;

  @override
  Stream<GatewayMemberEvent> get memberEvents => _memberEventsController.stream;

  @override
  Stream<void> get syncCompleted => _syncCompletedController.stream;

  @override
  Stream<matrix.SyncStatus> get syncStatusStream => _syncStatusController.stream;

  String _registerVerification(
    matrix_crypto.KeyVerification request, {
    required bool isIncoming,
  }) {
    final id = request.transactionId ?? 'sas_${_verificationCounter++}';
    _activeVerifications[id] = request;
    final previousOnUpdate = request.onUpdate;
    request.onUpdate = () {
      previousOnUpdate?.call();
      if (!_verificationUpdatesController.isClosed) {
        _verificationUpdatesController.add(
          _mapVerification(id, request, isIncoming: isIncoming),
        );
      }
      if (request.isDone) {
        _activeVerifications.remove(id);
      }
    };
    return id;
  }

  SasVerificationSession _mapVerification(
    String sessionId,
    matrix_crypto.KeyVerification request, {
    required bool isIncoming,
  }) {
    final state = switch (request.state) {
      matrix_crypto.KeyVerificationState.waitingAccept =>
        SasVerificationState.waitingAccept,
      matrix_crypto.KeyVerificationState.askAccept ||
      matrix_crypto.KeyVerificationState.askChoice ||
      matrix_crypto.KeyVerificationState.askSSSS =>
        SasVerificationState.askAccept,
      matrix_crypto.KeyVerificationState.askSas => SasVerificationState.askSas,
      matrix_crypto.KeyVerificationState.waitingSas ||
      matrix_crypto.KeyVerificationState.showQRSuccess ||
      matrix_crypto.KeyVerificationState.confirmQRScan =>
        SasVerificationState.waitingSas,
      matrix_crypto.KeyVerificationState.done => SasVerificationState.done,
      matrix_crypto.KeyVerificationState.error =>
        request.canceled
            ? SasVerificationState.canceled
            : SasVerificationState.error,
    };

    final emojis = request.sasEmojis
        .map((e) => SasEmoji(emoji: e.emoji, name: e.name))
        .toList();

    return SasVerificationSession(
      sessionId: sessionId,
      userId: request.userId.toString(),
      deviceId: request.deviceId?.toString(),
      state: state,
      emojis: emojis,
      isIncoming: isIncoming,
      errorReason: request.canceledReason,
    );
  }

  GatewayRoomEvent _mapEvent(matrix.Event event) {
    return GatewayRoomEvent(
      eventId: event.eventId,
      roomId: event.roomId ?? event.room.id,
      senderId: event.senderId,
      type: event.type,
      stateKey: event.stateKey,
      content: Map<String, dynamic>.from(event.content),
      timestampMs: event.originServerTs.millisecondsSinceEpoch,
      redacted: event.redacted,
      redactsEventId: event.redacts,
      isUndecrypted: event.type == matrix.EventTypes.Encrypted,
    );
  }
}

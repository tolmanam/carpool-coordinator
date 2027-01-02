import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/models.dart';
import 'database_service.dart';
import 'ical_parser_service.dart';
import 'matrix_gateway.dart';

/// Custom Carpool room and Space subtypes stored via `org.carpool.room_type`
/// (for Spaces) or `m.room.create.type` (for non-Space rooms).
const String carpoolFamilySpaceType = 'org.carpool.family_space';
const String carpoolFamilyRoomType = 'org.carpool.family_room';
const String carpoolFamilyGrantsSpaceType = 'org.carpool.family_grants_space';
const String carpoolOrganizationType = 'org.carpool.organization';
const String carpoolCircleRoomType = 'org.carpool.circle';
const String carpoolPiiGrantRoomType = 'org.carpool.pii_grant';
const String carpoolRouteGpsRoomType = 'org.carpool.route_gps_room';

/// Matrix event types used across Family Spaces, Org Spaces, and Circle rooms.
const String carpoolFamilyProfileEventType = 'org.carpool.family.profile';
const String carpoolFamilyLocationEventType = 'org.carpool.family_location';
const String carpoolSchedulesEventType = 'org.carpool.schedules';
const String carpoolIcalLockEventType = 'org.carpool.ical_lock';
const String carpoolCircleDriversEventType = 'org.carpool.circle.drivers';
const String carpoolOrgParticipantsEventType = 'org.carpool.org_participants';
const String carpoolSignupEventType = 'org.carpool.signup';
const String carpoolClaimRideEventType = 'org.carpool.claim_ride';
const String carpoolTransferRouteEventType = 'org.carpool.transfer_route';
const String carpoolScheduleAnnouncementEventType =
    'org.carpool.schedule_announcement';
const String carpoolAnnouncementEventTypeAlias = 'org.carpool.announcement';
const String carpoolUrgentAlertEventType = 'org.carpool.urgent_alert';
const String carpoolCheckinEventType = 'org.carpool.checkin';
const String carpoolAlertEventType = 'org.carpool.alert';

const Set<String> _hiddenSensitiveRoomTypes = {
  carpoolPiiGrantRoomType,
  carpoolRouteGpsRoomType,
};

const Set<String> _nonCircleRoomTypes = {
  'm.space',
  carpoolFamilySpaceType,
  carpoolFamilyRoomType,
  carpoolFamilyGrantsSpaceType,
  carpoolOrganizationType,
  carpoolPiiGrantRoomType,
  carpoolRouteGpsRoomType,
};

/// Thrown when an on-demand iCal URL fetch fails due to CORS, network, or HTTP
/// errors so the UI can direct Web users to upload an `.ics` file instead.
class IcalCorsBlockedException implements Exception {
  final String feedUrl;
  final String message;
  final Object? cause;

  IcalCorsBlockedException({
    required this.feedUrl,
    String? message,
    this.cause,
  }) : message = message ??
            'Could not fetch "$feedUrl" directly (likely blocked by browser CORS or network policy). '
                'Download the .ics file and upload it manually on Web, or sync from the mobile app.';

  @override
  String toString() => 'IcalCorsBlockedException: $message';
}

/// Manages Family Spaces/Rooms, Organization Spaces (`knock`), restricted
/// Carpool Circle rooms, encrypted household profiles, iCal sync, Circle
/// coordination events, encrypted chat, and live sync ingestion via
/// [MatrixGateway].
class CarpoolMatrixService extends ChangeNotifier {
  final MatrixGateway gateway;
  final DatabaseService dbService;
  final http.Client httpClient;
  final bool _ownsHttpClient;

  /// Hook invoked when a joined member leaves (or is kicked/banned from) a
  /// Circle room so `PiiConsentService` can revoke grants / purge caches.
  Future<void> Function(String circleRoomId, String userId)? onMemberLeftCircle;

  /// Hook invoked after a Family profile is saved locally and published as an
  /// encrypted timeline event so `PiiConsentService` can refresh active grants.
  Future<void> Function(Family family, List<FamilyMember> members)?
      onFamilyProfileSaved;

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<String, Set<String>> _circleDriversCache = {};
  final Map<String, String> _knownRoomTypes = {};
  final Set<String> _knownSpaceIds = {};

  Future<void> _ingestionChain = Future<void>.value();
  String? _activeFamilySpaceId;
  String? _activeFamilyRoomId;
  bool _ingesting = false;
  bool _disposed = false;
  int _idSequence = 0;

  String? get activeFamilySpaceId => _activeFamilySpaceId;
  String? get activeFamilyRoomId => _activeFamilyRoomId;

  /// Hydrates [activeFamilySpaceId] and [activeFamilyRoomId] from joined
  /// `org.carpool.family_space` / `org.carpool.family_room` rooms without
  /// creating any room or falling back to unrelated cached families.
  Future<String?> hydrateActiveFamilyRoom() async {
    if (_activeFamilyRoomId != null && _activeFamilyRoomId!.isNotEmpty) {
      return _activeFamilyRoomId;
    }
    if (_disposed || !gateway.isLoggedIn) {
      return null;
    }

    try {
      final joinedRooms = await gateway.listRooms(memberships: const ['join']);
      for (final room in joinedRooms) {
        if (room.isSpace) _knownSpaceIds.add(room.roomId);
        if (room.roomType != null && room.roomType!.isNotEmpty) {
          _knownRoomTypes[room.roomId] = room.roomType!;
        }
      }

      final existingSpace = joinedRooms
          .where((r) => r.isSpace && r.roomType == carpoolFamilySpaceType)
          .firstOrNull;
      final candidateRooms = joinedRooms
          .where((r) => !r.isSpace && r.roomType == carpoolFamilyRoomType)
          .toList();

      String? familyRoomId;
      if (existingSpace != null) {
        _activeFamilySpaceId = existingSpace.roomId;
        for (final candidate in candidateRooms) {
          final link = await gateway.getRoomState(
            existingSpace.roomId,
            'm.space.child',
            stateKey: candidate.roomId,
          );
          if (link != null) {
            familyRoomId = candidate.roomId;
            break;
          }
        }
      }
      familyRoomId ??= candidateRooms.firstOrNull?.roomId;

      if (familyRoomId != null && familyRoomId.isNotEmpty) {
        _activeFamilyRoomId = familyRoomId;
        _notifyIfAlive();
      }
      return familyRoomId;
    } catch (e) {
      debugPrint('Error hydrating active Family Room: $e');
      return _activeFamilyRoomId;
    }
  }

  CarpoolMatrixService({
    required this.gateway,
    required this.dbService,
    http.Client? httpClient,
    this.onMemberLeftCircle,
    this.onFamilyProfileSaved,
  })  : httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null;

  /// Returns the cached potential driver Matrix user IDs for [circleRoomId].
  Set<String> potentialDriversForCircle(String circleRoomId) {
    return Set.unmodifiable(_circleDriversCache[circleRoomId] ?? const {});
  }

  /// Fetches `org.carpool.circle.drivers` state for [circleRoomId] and updates
  /// the in-memory driver pool cache.
  Future<Set<String>> loadPotentialDriversForCircle(String circleRoomId) async {
    try {
      final state = await gateway.getRoomState(
        circleRoomId,
        carpoolCircleDriversEventType,
      );
      final rawDrivers = state?['drivers'];
      if (rawDrivers is List) {
        final drivers = rawDrivers
            .whereType<String>()
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toSet();
        _circleDriversCache[circleRoomId] = drivers;
      }
    } catch (e) {
      debugPrint('Error loading potential drivers for $circleRoomId: $e');
    }
    return potentialDriversForCircle(circleRoomId);
  }

  /// Returns true when [roomId] is a hidden sensitive room (`org.carpool.pii_grant`
  /// or `org.carpool.route_gps_room`) that must never appear in chat room lists.
  Future<bool> isSensitiveHiddenRoom(String roomId) =>
      _isSensitiveHiddenRoom(roomId);

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _ingesting = false;
    if (_ownsHttpClient) {
      httpClient.close();
    }
    super.dispose();
  }

  /// Clears active family selection and room-type/space caches across logout.
  void resetSession() {
    _activeFamilySpaceId = null;
    _activeFamilyRoomId = null;
    _knownSpaceIds.clear();
    _knownRoomTypes.clear();
    _circleDriversCache.clear();
    _notifyIfAlive();
  }

  String _nextUniqueId(String prefix, {String suffix = ''}) {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final seq = _idSequence++;
    return '$prefix${ts}_$seq$suffix';
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Map<String, dynamic> _defaultParentPowerLevels({
    Map<String, int> eventLevels = const {},
  }) {
    return {
      'users': {
        if (gateway.userId.isNotEmpty) gateway.userId: 100,
      },
      'users_default': 0,
      'events_default': 0,
      'state_default': 50,
      'invite': 50,
      'kick': 50,
      'ban': 50,
      'redact': 50,
      if (eventLevels.isNotEmpty) 'events': Map<String, int>.from(eventLevels),
    };
  }

  // --- Family Space & Room ---

  Future<Family> createOrGetFamilySpace(String familyName) async {
    final joinedRooms = await gateway.listRooms(memberships: const ['join']);
    for (final room in joinedRooms) {
      if (room.isSpace) _knownSpaceIds.add(room.roomId);
      if (room.roomType != null && room.roomType!.isNotEmpty) {
        _knownRoomTypes[room.roomId] = room.roomType!;
      }
    }

    final existingSpace = joinedRooms
        .where((r) => r.isSpace && r.roomType == carpoolFamilySpaceType)
        .firstOrNull;
    final candidateRooms = joinedRooms
        .where((r) => !r.isSpace && r.roomType == carpoolFamilyRoomType)
        .toList();

    final String spaceId;
    if (existingSpace != null) {
      spaceId = existingSpace.roomId;
    } else {
      spaceId = await gateway.createRoom(
        name: '$familyName Family Space',
        isSpace: true,
        roomType: carpoolFamilySpaceType,
        joinRule: 'invite',
        initialPowerLevels: _defaultParentPowerLevels(),
      );
      _knownSpaceIds.add(spaceId);
      _knownRoomTypes[spaceId] = carpoolFamilySpaceType;
    }

    String? familyRoomId;
    for (final candidate in candidateRooms) {
      final link = await gateway.getRoomState(
        spaceId,
        'm.space.child',
        stateKey: candidate.roomId,
      );
      if (link != null) {
        familyRoomId = candidate.roomId;
        break;
      }
    }
    if (familyRoomId == null && candidateRooms.isNotEmpty) {
      familyRoomId = candidateRooms.first.roomId;
      await gateway.setSpaceChild(spaceId, familyRoomId, suggested: true);
    }

    if (familyRoomId == null) {
      familyRoomId = await gateway.createRoom(
        name: familyName,
        roomType: carpoolFamilyRoomType,
        joinRule: 'invite',
        enableEncryption: true,
        initialPowerLevels: _defaultParentPowerLevels(),
      );
      _knownRoomTypes[familyRoomId] = carpoolFamilyRoomType;
      await gateway.setSpaceChild(spaceId, familyRoomId, suggested: true);
    }

    _activeFamilySpaceId = spaceId;
    _activeFamilyRoomId = familyRoomId;

    var family = await dbService.getFamily(familyRoomId);
    if (family == null) {
      final timeline = await gateway.readTimelineEvents(
        familyRoomId,
        limit: 200,
        eventTypes: const [carpoolFamilyProfileEventType],
      );
      for (final event in timeline.reversed) {
        if (event.isUndecrypted || event.redacted || event.stateKey != null) {
          continue;
        }
        await _ingestFamilyProfile(event.roomId, event.content, event.timestampMs);
        family = await dbService.getFamily(familyRoomId);
        if (family != null) break;
      }
    }

    if (family == null) {
      family = Family(
        familyRoomId: familyRoomId,
        familyName: familyName,
        latitude: 0.0,
        longitude: 0.0,
        addressText: '',
        lastUpdated: 0,
      );
      await dbService.insertFamily(family);
    }

    _notifyIfAlive();
    return family;
  }

  /// Invites a parent (PL 100) or child (PL 0) strictly to the Family Space
  /// and Family Room. Children are never invited to `org.carpool.family_grants_space`.
  Future<void> inviteFamilyMember({
    required String familySpaceId,
    required String familyRoomId,
    required String userId,
    required bool isParent,
  }) async {
    final trimmedUser = userId.trim();
    if (trimmedUser.isEmpty) {
      throw ArgumentError.value(userId, 'userId', 'User ID cannot be empty.');
    }

    if (!isParent) {
      final spaceType = await _getRoomTypeSafe(familySpaceId);
      final roomType = await _getRoomTypeSafe(familyRoomId);
      if (spaceType == carpoolFamilyGrantsSpaceType ||
          roomType == carpoolFamilyGrantsSpaceType ||
          spaceType == carpoolPiiGrantRoomType ||
          roomType == carpoolPiiGrantRoomType ||
          spaceType == carpoolRouteGpsRoomType ||
          roomType == carpoolRouteGpsRoomType ||
          (spaceType != null && spaceType != carpoolFamilySpaceType) ||
          (roomType != null && roomType != carpoolFamilyRoomType)) {
        throw ArgumentError(
          'Children may only be invited to $carpoolFamilySpaceType and $carpoolFamilyRoomType.',
        );
      }
    }

    final powerLevel = isParent ? 100 : 0;
    await gateway.invite(familySpaceId, trimmedUser);
    await gateway.invite(familyRoomId, trimmedUser);
    await gateway.setPowerLevel(familySpaceId, trimmedUser, powerLevel);
    await gateway.setPowerLevel(familyRoomId, trimmedUser, powerLevel);
    _notifyIfAlive();
  }

  /// Saves household profile locally and emits an encrypted non-state timeline
  /// event (`org.carpool.family.profile`). Never writes PII as a state event.
  Future<void> saveFamilyProfile(
    Family family,
    List<FamilyMember> members,
  ) async {
    await _requireEncryptedFamilyRoom(
      family.familyRoomId,
      carpoolFamilyProfileEventType,
    );

    final payload = <String, dynamic>{
      'family_room_id': family.familyRoomId,
      'family_name': family.familyName,
      'last_updated': family.lastUpdated,
      'home_location': {
        'latitude': family.latitude,
        'longitude': family.longitude,
        'address_text': family.addressText,
      },
      'members': members.map((m) => m.toMap()).toList(),
    };

    await gateway.sendTimelineEvent(
      family.familyRoomId,
      carpoolFamilyProfileEventType,
      payload,
    );

    await dbService.insertFamily(family);
    for (final member in members) {
      await dbService.insertFamilyMember(member);
    }

    if (onFamilyProfileSaved != null) {
      await onFamilyProfileSaved!(family, members);
    }
    _notifyIfAlive();
  }

  /// Emits an encrypted non-state timeline event (`org.carpool.family_location`)
  /// inside the private Family Room.
  Future<void> sendFamilyLocation(
    String familyRoomId,
    double lat,
    double lng,
  ) async {
    await _requireEncryptedFamilyRoom(
      familyRoomId,
      carpoolFamilyLocationEventType,
    );

    await gateway.sendTimelineEvent(
      familyRoomId,
      carpoolFamilyLocationEventType,
      {
        'family_room_id': familyRoomId,
        'latitude': lat,
        'longitude': lng,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
    );
    _notifyIfAlive();
  }

  Future<void> _requireEncryptedFamilyRoom(
    String roomId,
    String eventType,
  ) async {
    final roomType = await _getRoomTypeSafe(roomId);
    if (roomType != carpoolFamilyRoomType) {
      throw StateError(
        'Refusing to send $eventType to non-family room $roomId (type: $roomType).',
      );
    }
    if (!await gateway.isEncryptedRoom(roomId)) {
      throw StateError(
        'Refusing to send $eventType to unencrypted room $roomId.',
      );
    }
  }

  // --- Org Space & Circles ---

  Future<Organization> createOrganization(
    String name,
    String icalFeedUrl,
  ) async {
    final spaceId = await gateway.createRoom(
      name: name,
      isSpace: true,
      roomType: carpoolOrganizationType,
      joinRule: 'knock',
      initialPowerLevels: _defaultParentPowerLevels(
        eventLevels: const {
          carpoolSchedulesEventType: 50,
          carpoolIcalLockEventType: 0,
        },
      ),
      initialState: {
        carpoolOrganizationType: {
          'name': name,
          'ical_feed_url': icalFeedUrl,
          'is_carpool_org': true,
        },
      },
    );
    _knownSpaceIds.add(spaceId);
    _knownRoomTypes[spaceId] = carpoolOrganizationType;

    final org = Organization(
      orgId: spaceId,
      name: name,
      icalFeedUrl: icalFeedUrl,
      matrixSpaceId: spaceId,
      homeserverUrl: gateway.homeserver,
    );
    await dbService.insertOrganization(org);

    final schedule = Schedule(
      scheduleId: spaceId,
      title: name,
      icalFeedUrl: icalFeedUrl,
      latitude: 0.0,
      longitude: 0.0,
      addressText: name,
      homeserverUrl: gateway.homeserver,
    );
    await dbService.insertSchedule(schedule);

    _notifyIfAlive();
    return org;
  }

  Future<List<KnockRequest>> listPendingKnocks(String orgSpaceId) {
    return gateway.listPendingKnocks(orgSpaceId);
  }

  Future<void> approveKnock(String orgSpaceId, String userId) async {
    await gateway.approveKnock(orgSpaceId, userId);
    _notifyIfAlive();
  }

  Future<void> rejectKnock(
    String orgSpaceId,
    String userId, {
    String? reason,
  }) async {
    await gateway.rejectKnock(orgSpaceId, userId, reason: reason);
    _notifyIfAlive();
  }

  Future<CarpoolCircle> createCircleForOrg(
    String orgId,
    String circleName,
    String pickupAddress,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final circleRoomId = await gateway.createRoom(
      name: circleName,
      topic: pickupAddress.isNotEmpty ? pickupAddress : null,
      roomType: carpoolCircleRoomType,
      joinRule: 'restricted',
      allowRoomIds: [orgId],
      enableEncryption: true,
      initialPowerLevels: _defaultParentPowerLevels(
        eventLevels: const {
          carpoolCircleDriversEventType: 0,
          carpoolOrgParticipantsEventType: 0,
        },
      ),
      initialState: {
        carpoolCircleDriversEventType: {
          'drivers': <String>[],
          'updated_at': now,
        },
      },
    );
    _knownRoomTypes[circleRoomId] = carpoolCircleRoomType;
    _circleDriversCache[circleRoomId] = <String>{};

    await gateway.setSpaceChild(orgId, circleRoomId, suggested: true);

    final circle = CarpoolCircle(
      circleId: circleRoomId,
      orgId: orgId,
      name: circleName,
      matrixRoomId: circleRoomId,
      pickupAddress: pickupAddress,
    );
    await dbService.insertCarpoolCircle(circle);

    _notifyIfAlive();
    return circle;
  }

  /// Registers [userId] in the Circle's potential driver pool without requiring
  /// moderator approval (`org.carpool.circle.drivers` event PL is 0).
  Future<void> registerPotentialDriver(
    String circleRoomId,
    String userId,
  ) async {
    final trimmedUser = userId.trim();
    if (trimmedUser.isEmpty) {
      throw ArgumentError.value(userId, 'userId', 'User ID cannot be empty.');
    }

    final existing = await gateway.getRoomState(
      circleRoomId,
      carpoolCircleDriversEventType,
    );
    final drivers = <String>{
      if (existing?['drivers'] is List)
        ...(existing!['drivers'] as List)
            .whereType<String>()
            .where((id) => id.trim().isNotEmpty)
      else
        ...?_circleDriversCache[circleRoomId],
      trimmedUser,
    };
    final sortedDrivers = drivers.toList()..sort();

    await gateway.setRoomState(
      circleRoomId,
      carpoolCircleDriversEventType,
      {
        'circle_room_id': circleRoomId,
        'drivers': sortedDrivers,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
    );
    _circleDriversCache[circleRoomId] = drivers;
    _notifyIfAlive();
  }

  Future<void> inviteMember(String roomId, String matrixId) async {
    await gateway.invite(roomId, matrixId);
    _notifyIfAlive();
  }

  Future<void> updateRoomPowerLevels(
    String roomId,
    String targetUserId,
    int powerLevel,
  ) async {
    await gateway.setPowerLevel(roomId, targetUserId, powerLevel);
    _notifyIfAlive();
  }

  String generateCircleShareUri(String roomId, String title) {
    final encodedId = Uri.encodeComponent(roomId);
    return 'https://matrix.to/#/$encodedId?name=${Uri.encodeComponent(title)}';
  }

  String generateEmailInviteLink(
    String roomId,
    String circleTitle,
    String recipientEmail,
  ) {
    final cleanRoomId = Uri.encodeComponent(roomId);
    final joinLink = 'https://matrix.to/#/$cleanRoomId';
    return Uri(
      scheme: 'mailto',
      path: recipientEmail.trim(),
      queryParameters: {
        'subject': 'Join $circleTitle on Carpool Coordinator',
        'body':
            'You have been invited to join the Carpool Coordinator circle "$circleTitle".\n\n'
            'Click the link below to join the encrypted Matrix room:\n$joinLink\n\n'
            'Homeserver: ${gateway.homeserver}',
      },
    ).toString();
  }

  // --- iCal Sync ---

  Future<bool> shouldSyncIcalFeed(
    String orgSpaceId,
    String scheduleId, {
    int intervalMinutes = 120,
  }) async {
    final lockState = await gateway.getRoomState(
      orgSpaceId,
      carpoolIcalLockEventType,
      stateKey: scheduleId,
    );
    if (lockState == null) return true;

    final lastSyncTs = (lockState['last_sync_ts'] as num?)?.toInt() ?? 0;
    final windowMs = intervalMinutes * 60 * 1000;
    return (DateTime.now().millisecondsSinceEpoch - lastSyncTs) >= windowMs;
  }

  Future<void> recordIcalFeedSynced(
    String orgSpaceId,
    String scheduleId,
  ) async {
    await gateway.setRoomState(
      orgSpaceId,
      carpoolIcalLockEventType,
      {
        'schedule_id': scheduleId,
        'last_sync_ts': DateTime.now().millisecondsSinceEpoch,
        'device_id': gateway.deviceId,
        'synced_by': gateway.userId,
      },
      stateKey: scheduleId,
    );
  }

  /// Parses [icsContent], caches `local_ical_events` locally, and publishes
  /// `org.carpool.schedules` to [orgSpaceId] when the current user has PL >= 50.
  Future<int> importIcsContent({
    required String orgSpaceId,
    required String scheduleId,
    required String icsContent,
  }) async {
    final result = await _importIcsContentInternal(
      orgSpaceId: orgSpaceId,
      scheduleId: scheduleId,
      icsContent: icsContent,
    );
    return result.count;
  }

  Future<({int count, bool published})> _importIcsContentInternal({
    required String orgSpaceId,
    required String scheduleId,
    required String icsContent,
  }) async {
    final events = IcalParserService.parseIcalContent(icsContent, scheduleId);
    final schedule = await _ensureScheduleRow(orgSpaceId, scheduleId);
    await dbService.insertIcalEvents(events);

    var published = false;
    final powerLevel = gateway.userId.isEmpty
        ? 0
        : await gateway.getPowerLevel(orgSpaceId, gateway.userId);
    if (powerLevel >= 50 && events.isNotEmpty) {
      await gateway.setRoomState(
        orgSpaceId,
        carpoolSchedulesEventType,
        {
          'schedule_id': scheduleId,
          'title': schedule.title,
          'ical_feed_url': schedule.icalFeedUrl,
          'destination': {
            'latitude': schedule.latitude,
            'longitude': schedule.longitude,
            'address_text': schedule.addressText,
          },
          'updated_at': DateTime.now().millisecondsSinceEpoch,
          'events': events.map((e) => e.toMap()).toList(),
        },
        stateKey: scheduleId,
      );
      published = true;
    }

    _notifyIfAlive();
    return (count: events.length, published: published);
  }

  /// Fetches an iCal feed on demand over HTTP. Throws [IcalCorsBlockedException]
  /// on CORS, network, or non-2xx HTTP failures so Web users can upload an `.ics`
  /// file manually instead.
  Future<int> syncIcalUrlOnDemand({
    required String orgSpaceId,
    required String scheduleId,
    required String feedUrl,
  }) async {
    final trimmedUrl = feedUrl.trim();
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw ArgumentError.value(
        feedUrl,
        'feedUrl',
        'Feed URL must be a valid http(s) URL.',
      );
    }

    final String body;
    try {
      final response = await httpClient.get(uri);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw IcalCorsBlockedException(
          feedUrl: trimmedUrl,
          message:
              'Failed to fetch "$trimmedUrl" (HTTP ${response.statusCode}). '
              'Download the .ics file and upload it manually on Web, or sync from the mobile app.',
        );
      }
      body = response.body;
    } on IcalCorsBlockedException {
      rethrow;
    } catch (e) {
      throw IcalCorsBlockedException(feedUrl: trimmedUrl, cause: e);
    }

    final result = await _importIcsContentInternal(
      orgSpaceId: orgSpaceId,
      scheduleId: scheduleId,
      icsContent: body,
    );
    if (result.published && result.count > 0) {
      await recordIcalFeedSynced(orgSpaceId, scheduleId);
    }
    return result.count;
  }

  Future<Schedule> _ensureScheduleRow(
    String orgSpaceId,
    String scheduleId,
  ) async {
    final schedules = await dbService.getSchedules();
    final existing =
        schedules.where((s) => s.scheduleId == scheduleId).firstOrNull;
    if (existing != null) return existing;

    final org = await dbService.getOrganization(orgSpaceId);
    final created = Schedule(
      scheduleId: scheduleId,
      title: org?.name ?? 'Schedule ($scheduleId)',
      icalFeedUrl: org?.icalFeedUrl ?? '',
      latitude: 0.0,
      longitude: 0.0,
      addressText: org?.name ?? '',
      homeserverUrl: gateway.homeserver,
    );
    await dbService.insertSchedule(created);
    return created;
  }

  // --- Circle Events (all carry circle_room_id + schedule_id) ---

  Future<void> publishOrgParticipants({
    required String circleRoomId,
    required String scheduleId,
    required List<OrganizationParticipant> participants,
  }) async {
    final normalized = participants
        .map(
          (p) => OrganizationParticipant(
            id: p.id,
            orgId: p.orgId,
            memberId: p.memberId,
            circleId: p.circleId,
            circleRoomId:
                p.circleRoomId.isNotEmpty ? p.circleRoomId : circleRoomId,
          ),
        )
        .toList();

    await gateway.setRoomState(
      circleRoomId,
      carpoolOrgParticipantsEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'participants': normalized.map((p) => p.toMap()).toList(),
      },
      stateKey: gateway.userId,
    );

    for (final participant in normalized) {
      await dbService.insertOrgParticipant(participant);
    }
    _notifyIfAlive();
  }

  Future<Signup> sendSignup({
    required String circleRoomId,
    required String scheduleId,
    required String memberId,
    required String role,
    required String status,
    required int eventTimestamp,
    String equipmentTags = '',
    int boosterCount = 0,
    int seatCapacity = 4,
    String claimedByDriverId = '',
    bool handoffPinRequired = false,
    String handoffPin = '',
    String transferredFromDriverId = '',
  }) async {
    // Raw handoffPin stays local only; never broadcast on the Matrix timeline.
    final eventId = await gateway.sendTimelineEvent(
      circleRoomId,
      carpoolSignupEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'member_id': memberId,
        'role': role,
        'status': status,
        'event_timestamp': eventTimestamp,
        'seat_capacity': seatCapacity,
        'equipment_tags': equipmentTags,
        'booster_count': boosterCount,
        'claimed_by_driver_id': claimedByDriverId,
        'handoff_pin_required': handoffPinRequired,
        'transferred_from_driver_id': transferredFromDriverId,
      },
    );

    final signup = Signup(
      id: eventId.isNotEmpty ? eventId : _nextUniqueId('signup_'),
      scheduleId: scheduleId,
      circleRoomId: circleRoomId,
      eventTimestamp: eventTimestamp,
      memberId: memberId,
      ownerUserId: gateway.userId,
      role: role,
      status: status,
      seatCapacity: seatCapacity,
      equipmentTags: equipmentTags,
      boosterCount: boosterCount,
      claimedByDriverId: claimedByDriverId,
      handoffPinRequired: handoffPinRequired,
      handoffPin: handoffPin,
      transferredFromDriverId: transferredFromDriverId,
    );
    await _runSerialized(() => dbService.insertSignup(signup));
    _notifyIfAlive();
    return signup;
  }

  Future<void> claimPassengerRide({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String passengerMemberId,
    required String driverMemberId,
  }) async {
    await gateway.sendTimelineEvent(
      circleRoomId,
      carpoolClaimRideEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'passenger_member_id': passengerMemberId,
        'driver_member_id': driverMemberId,
        'event_timestamp': eventTimestamp,
      },
    );

    await _applyClaimLocally(
      circleRoomId: circleRoomId,
      scheduleId: scheduleId,
      eventTimestamp: eventTimestamp,
      passengerMemberId: passengerMemberId,
      driverMemberId: driverMemberId,
    );
    _notifyIfAlive();
  }

  Future<void> transferRouteSegment({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String fromDriverId,
    required String toDriverId,
    List<String>? passengerMemberIds,
  }) async {
    final targetPassengerIds = passengerMemberIds ??
        (await _findTransferMatches(
          circleRoomId: circleRoomId,
          scheduleId: scheduleId,
          eventTimestamp: eventTimestamp,
          fromDriverId: fromDriverId,
        ))
            .map((s) => s.memberId)
            .toList();

    await gateway.sendTimelineEvent(
      circleRoomId,
      carpoolTransferRouteEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'from_driver_id': fromDriverId,
        'to_driver_id': toDriverId,
        'event_timestamp': eventTimestamp,
        'passenger_ids': targetPassengerIds,
      },
    );

    await _applyTransferLocally(
      circleRoomId: circleRoomId,
      scheduleId: scheduleId,
      eventTimestamp: eventTimestamp,
      fromDriverId: fromDriverId,
      toDriverId: toDriverId,
      passengerMemberIds: targetPassengerIds,
    );
    _notifyIfAlive();
  }

  Future<Announcement> sendScheduleAnnouncement({
    required String circleRoomId,
    required String scheduleId,
    required String title,
    required String message,
    bool isUrgent = false,
  }) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final eventType = isUrgent
        ? carpoolUrgentAlertEventType
        : carpoolScheduleAnnouncementEventType;

    final eventId = await gateway.sendTimelineEvent(
      circleRoomId,
      eventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'title': title,
        'message': message,
        'is_urgent': isUrgent,
        'timestamp': timestamp,
      },
    );

    final announcement = Announcement(
      id: eventId.isNotEmpty ? eventId : _nextUniqueId('ann_'),
      scheduleId: scheduleId,
      circleRoomId: circleRoomId,
      title: title,
      message: message,
      isUrgent: isUrgent,
      timestamp: timestamp,
    );
    await dbService.insertAnnouncement(announcement);
    _notifyIfAlive();
    return announcement;
  }

  Future<AttendanceRecord> sendCheckin({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String memberId,
    required String checkInType,
    required String driverId,
    String notes = '',
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final eventId = await gateway.sendTimelineEvent(
      circleRoomId,
      carpoolCheckinEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'schedule_event_timestamp': eventTimestamp,
        'event_timestamp': now,
        'member_id': memberId,
        'checkin_type': checkInType,
        'driver_id': driverId,
        'notes': notes,
      },
    );

    final record = AttendanceRecord(
      id: eventId.isNotEmpty
          ? eventId
          : _nextUniqueId('att_', suffix: '_$memberId'),
      scheduleId: scheduleId,
      circleRoomId: circleRoomId,
      eventTimestamp: eventTimestamp,
      memberId: memberId,
      checkInType: checkInType,
      timestamp: now,
      driverId: driverId,
    );
    await dbService.insertAttendanceRecord(record);
    _notifyIfAlive();
    return record;
  }

  Future<void> sendAlert({
    required String circleRoomId,
    required String scheduleId,
    required String alertType,
    required String message,
  }) async {
    await gateway.sendTimelineEvent(
      circleRoomId,
      carpoolAlertEventType,
      {
        'circle_room_id': circleRoomId,
        'schedule_id': scheduleId,
        'event_timestamp': DateTime.now().millisecondsSinceEpoch,
        'alert_type': alertType,
        'message': message,
      },
    );
    _notifyIfAlive();
  }

  Future<ChatMessage> sendChatMessage({
    required String roomId,
    required String content,
    required String senderName,
    String? scheduleId,
  }) async {
    if (await _isSensitiveHiddenRoom(roomId)) {
      throw StateError(
        'Cannot send chat messages inside hidden room $roomId.',
      );
    }
    if (!await gateway.isEncryptedRoom(roomId)) {
      throw StateError(
        'Refusing to send chat message to unencrypted room $roomId.',
      );
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final eventId = await gateway.sendTimelineEvent(
      roomId,
      'm.room.message',
      {
        'msgtype': 'm.text',
        'body': content,
        'sender_name': senderName,
        'circle_room_id': roomId,
        if (scheduleId != null && scheduleId.isNotEmpty)
          'schedule_id': scheduleId,
      },
    );

    final msg = ChatMessage(
      id: eventId.isNotEmpty ? eventId : _nextUniqueId('msg_'),
      roomId: roomId,
      senderId: gateway.userId.isNotEmpty ? gateway.userId : 'unknown',
      senderName: senderName,
      content: content,
      timestamp: timestamp,
    );
    await dbService.insertChatMessage(msg);
    _notifyIfAlive();
    return msg;
  }

  // --- Live Sync Ingestion ---

  /// Subscribes to [MatrixGateway.roomEvents] and [MatrixGateway.memberEvents]
  /// to ingest decrypted Carpool events and notify leave hooks. Idempotent.
  void startSyncIngestion() {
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
  }

  void _enqueueIngestion(Future<void> Function() task) {
    _ingestionChain = _ingestionChain.then((_) async {
      if (_disposed) return;
      try {
        await task();
      } catch (e, st) {
        debugPrint('CarpoolMatrixService sync ingestion error: $e\n$st');
      }
    });
  }

  Future<T> _runSerialized<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _ingestionChain = _ingestionChain.then((_) async {
      if (_disposed) {
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('CarpoolMatrixService has been disposed.'),
          );
        }
        return;
      }
      try {
        completer.complete(await task());
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<String?> _getRoomTypeSafe(String roomId) async {
    final cached = _knownRoomTypes[roomId];
    if (cached != null) return cached;
    try {
      final fetched = await gateway.roomType(roomId);
      if (fetched != null && fetched.isNotEmpty) {
        _knownRoomTypes[roomId] = fetched;
      }
      return fetched;
    } on StateError {
      return null;
    }
  }

  Future<bool> _isSpaceRoom(String roomId) async {
    if (_knownSpaceIds.contains(roomId)) return true;
    final rooms = await gateway.listRooms(memberships: const ['join', 'invite']);
    for (final room in rooms) {
      if (room.roomId == roomId) {
        if (room.isSpace) _knownSpaceIds.add(roomId);
        if (room.roomType != null && room.roomType!.isNotEmpty) {
          _knownRoomTypes[roomId] = room.roomType!;
        }
        return room.isSpace;
      }
    }
    return false;
  }

  Future<bool> _isEncryptedRoomSafe(String roomId) async {
    try {
      return await gateway.isEncryptedRoom(roomId);
    } on StateError {
      return false;
    }
  }

  bool _matchesRoomId(Map<String, dynamic> content, String roomId) {
    final claimed = content['circle_room_id'];
    if (claimed == null) return true;
    if (claimed is! String) return false;
    final trimmed = claimed.trim();
    return trimmed.isEmpty || trimmed == roomId;
  }

  Future<bool> _isSensitiveHiddenRoom(String roomId) async {
    final type = await _getRoomTypeSafe(roomId);
    return type != null && _hiddenSensitiveRoomTypes.contains(type);
  }

  Future<bool> _isCircleRoom(String roomId) async {
    if (_knownSpaceIds.contains(roomId)) return false;
    final type = await _getRoomTypeSafe(roomId);
    if (type != null && _nonCircleRoomTypes.contains(type)) return false;
    if (type == carpoolCircleRoomType) return true;

    final circles = await dbService.getAllCarpoolCircles();
    return circles.any(
      (c) => c.matrixRoomId == roomId || c.circleId == roomId,
    );
  }

  Future<void> _handleRoomEvent(GatewayRoomEvent event) async {
    if (event.isUndecrypted || event.redacted) return;
    if (event.type == 'm.room.redaction') return;
    if (await _isSensitiveHiddenRoom(event.roomId)) return;

    final content = event.content;

    switch (event.type) {
      case carpoolFamilyProfileEventType:
        // Never ingest unencrypted state events or events outside an encrypted Family Room.
        if (event.stateKey != null) return;
        if (await _getRoomTypeSafe(event.roomId) != carpoolFamilyRoomType) {
          return;
        }
        if (!await _isEncryptedRoomSafe(event.roomId)) return;
        if (await _ingestFamilyProfile(
          event.roomId,
          content,
          event.timestampMs,
        )) {
          _notifyIfAlive();
        }

      case carpoolOrganizationType:
        // Only accept empty-stateKey org metadata on an actual Organization Space.
        if (event.stateKey != '') return;
        final roomType = await _getRoomTypeSafe(event.roomId);
        final isOrgSpace = roomType == carpoolOrganizationType ||
            (roomType == 'm.space' && await _isSpaceRoom(event.roomId));
        if (!isOrgSpace) return;
        final orgId = event.roomId;
        final name = content['name'] as String? ?? 'Organization ($orgId)';
        final icalFeedUrl = content['ical_feed_url'] as String? ?? '';
        await dbService.insertOrganization(
          Organization(
            orgId: orgId,
            name: name,
            icalFeedUrl: icalFeedUrl,
            matrixSpaceId: orgId,
            homeserverUrl: gateway.homeserver,
            additionalIcalFeedsJson:
                content['additional_ical_feeds_json'] as String? ?? '',
          ),
        );
        _knownSpaceIds.add(orgId);
        _knownRoomTypes[orgId] = carpoolOrganizationType;
        await _ensureScheduleRow(orgId, orgId);
        _notifyIfAlive();

      case carpoolSchedulesEventType:
        // Only accept state events coming from an Organization Space.
        if (event.stateKey == null) return;
        if (await _getRoomTypeSafe(event.roomId) != carpoolOrganizationType) {
          return;
        }
        final scheduleId = event.stateKey!.isNotEmpty
            ? event.stateKey!
            : (content['schedule_id'] as String? ?? event.roomId);
        final dest = content['destination'] as Map<String, dynamic>? ?? const {};
        await dbService.insertSchedule(
          Schedule(
            scheduleId: scheduleId,
            title: content['title'] as String? ?? 'Schedule ($scheduleId)',
            icalFeedUrl: content['ical_feed_url'] as String? ?? '',
            latitude: (dest['latitude'] as num?)?.toDouble() ?? 0.0,
            longitude: (dest['longitude'] as num?)?.toDouble() ?? 0.0,
            addressText: dest['address_text'] as String? ?? '',
            homeserverUrl: gateway.homeserver,
          ),
        );
        final rawEvents = content['events'];
        if (rawEvents is List) {
          final parsed = <LocalIcalEvent>[];
          for (final item in rawEvents) {
            if (item is! Map) continue;
            final map = Map<String, dynamic>.from(item);
            if (map['id'] == null ||
                map['title'] == null ||
                map['start_time'] == null ||
                map['end_time'] == null) {
              continue;
            }
            map['schedule_id'] = scheduleId;
            parsed.add(LocalIcalEvent.fromMap(map));
          }
          if (parsed.isNotEmpty) {
            await dbService.insertIcalEvents(parsed);
          }
        }
        _notifyIfAlive();

      case carpoolCircleDriversEventType:
        if (event.stateKey == null) return;
        final updated = _circleDriversCache.putIfAbsent(
          event.roomId,
          () => <String>{},
        );
        final rawDrivers = content['drivers'];
        if (rawDrivers is List) {
          updated
            ..clear()
            ..addAll(
              rawDrivers.whereType<String>().where((id) => id.trim().isNotEmpty),
            );
        } else if (event.stateKey!.isNotEmpty && content['user_id'] is String) {
          final driverId = (content['user_id'] as String).trim();
          if (driverId.isNotEmpty) updated.add(driverId);
        }
        _notifyIfAlive();

      case carpoolOrgParticipantsEventType:
        if (event.stateKey == null) return;
        if (!_matchesRoomId(content, event.roomId)) return;
        final rawParticipants = content['participants'];
        if (rawParticipants is List) {
          final knownCircles = await dbService.getAllCarpoolCircles();
          final matchedCircle = knownCircles
              .where(
                (c) =>
                    c.matrixRoomId == event.roomId ||
                    c.circleId == event.roomId,
              )
              .firstOrNull;
          final anchoredOrgId = matchedCircle?.orgId;
          var inserted = false;
          for (final item in rawParticipants) {
            if (item is! Map) continue;
            final map = Map<String, dynamic>.from(item);
            final memberId = map['member_id'] as String?;
            if (memberId == null || memberId.isEmpty) continue;
            if (!_matchesRoomId(map, event.roomId)) continue;
            final claimedOrgId = map['org_id'] as String?;
            if (anchoredOrgId != null &&
                claimedOrgId != null &&
                claimedOrgId.isNotEmpty &&
                claimedOrgId != anchoredOrgId) {
              continue;
            }
            await dbService.insertOrgParticipant(
              OrganizationParticipant(
                id: map['id'] as String? ?? '${event.roomId}_$memberId',
                orgId: anchoredOrgId ?? event.roomId,
                memberId: memberId,
                circleId: map['circle_id'] as String? ?? '',
                circleRoomId: event.roomId,
              ),
            );
            inserted = true;
          }
          if (inserted) _notifyIfAlive();
        }

      case carpoolSignupEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final memberId = content['member_id'] as String?;
        if (memberId == null || memberId.isEmpty) return;
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        final eventTimestamp =
            (content['event_timestamp'] as num?)?.toInt() ?? event.timestampMs;
        final signupId = event.eventId.isNotEmpty
            ? event.eventId
            : _nextUniqueId('signup_');
        // Preserve local-only handoffPin when our own signup echoes back.
        final existingPin = event.eventId.isEmpty
            ? ''
            : ((await dbService.getSignupsByEvent(scheduleId, eventTimestamp))
                    .where((s) => s.id == signupId)
                    .firstOrNull
                    ?.handoffPin ??
                '');
        await dbService.insertSignup(
          Signup(
            id: signupId,
            scheduleId: scheduleId,
            circleRoomId: circleRoomId,
            eventTimestamp: eventTimestamp,
            memberId: memberId,
            ownerUserId: event.senderId,
            role: content['role'] as String? ?? 'rider',
            status: content['status'] as String? ?? 'scheduled',
            seatCapacity: (content['seat_capacity'] as num?)?.toInt() ?? 4,
            equipmentTags: content['equipment_tags'] as String? ?? '',
            boosterCount: (content['booster_count'] as num?)?.toInt() ?? 0,
            claimedByDriverId: content['claimed_by_driver_id'] as String? ?? '',
            handoffPinRequired: content['handoff_pin_required'] == true,
            handoffPin: existingPin,
            transferredFromDriverId:
                content['transferred_from_driver_id'] as String? ?? '',
          ),
        );
        _notifyIfAlive();

      case carpoolClaimRideEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final passengerId = content['passenger_member_id'] as String?;
        final driverId = content['driver_member_id'] as String?;
        final eventTs = (content['event_timestamp'] as num?)?.toInt();
        if (passengerId == null || driverId == null || eventTs == null) return;
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        await _applyClaimLocally(
          circleRoomId: circleRoomId,
          scheduleId: scheduleId,
          eventTimestamp: eventTs,
          passengerMemberId: passengerId,
          driverMemberId: driverId,
        );
        _notifyIfAlive();

      case carpoolTransferRouteEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final fromDriverId = content['from_driver_id'] as String?;
        final toDriverId = content['to_driver_id'] as String?;
        final eventTs = (content['event_timestamp'] as num?)?.toInt();
        if (fromDriverId == null || toDriverId == null || eventTs == null) {
          return;
        }
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        final rawPassengers = content['passenger_ids'];
        final passengerIds = rawPassengers is List
            ? rawPassengers.whereType<String>().toList()
            : null;
        await _applyTransferLocally(
          circleRoomId: circleRoomId,
          scheduleId: scheduleId,
          eventTimestamp: eventTs,
          fromDriverId: fromDriverId,
          toDriverId: toDriverId,
          passengerMemberIds: passengerIds,
        );
        _notifyIfAlive();

      case carpoolScheduleAnnouncementEventType:
      case carpoolAnnouncementEventTypeAlias:
      case carpoolUrgentAlertEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final title = content['title'] as String? ?? '';
        final message = content['message'] as String? ?? '';
        if (title.isEmpty && message.isEmpty) return;
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        await dbService.insertAnnouncement(
          Announcement(
            id: event.eventId.isNotEmpty
                ? event.eventId
                : _nextUniqueId('ann_'),
            scheduleId: scheduleId,
            circleRoomId: circleRoomId,
            title: title,
            message: message,
            isUrgent: event.type == carpoolUrgentAlertEventType ||
                content['is_urgent'] == true,
            timestamp:
                (content['timestamp'] as num?)?.toInt() ?? event.timestampMs,
          ),
        );
        _notifyIfAlive();

      case carpoolAlertEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final message = content['message'] as String? ?? '';
        if (message.isEmpty) return;
        final alertType = content['alert_type'] as String? ?? 'alert';
        final rawTitle = content['title'] as String? ?? '';
        final title = rawTitle.isNotEmpty
            ? rawTitle
            : (alertType == 'delay_10m'
                ? 'Driver Delay Alert (10m)'
                : 'Active Drive Alert');
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        await dbService.insertAnnouncement(
          Announcement(
            id: event.eventId.isNotEmpty
                ? event.eventId
                : _nextUniqueId('alert_'),
            scheduleId: scheduleId,
            circleRoomId: circleRoomId,
            title: title,
            message: message,
            isUrgent: true,
            timestamp: (content['event_timestamp'] as num?)?.toInt() ??
                (content['timestamp'] as num?)?.toInt() ??
                event.timestampMs,
          ),
        );
        _notifyIfAlive();

      case carpoolCheckinEventType:
        if (!_matchesRoomId(content, event.roomId)) return;
        final memberId = content['member_id'] as String?;
        final checkInType = content['checkin_type'] as String?;
        if (memberId == null || checkInType == null) return;
        final circleRoomId = event.roomId;
        final scheduleId = content['schedule_id'] as String? ?? circleRoomId;
        final scheduleEventTs =
            (content['schedule_event_timestamp'] as num?)?.toInt() ??
                (content['event_timestamp'] as num?)?.toInt() ??
                event.timestampMs;
        await dbService.insertAttendanceRecord(
          AttendanceRecord(
            id: event.eventId.isNotEmpty
                ? event.eventId
                : _nextUniqueId('att_', suffix: '_$memberId'),
            scheduleId: scheduleId,
            circleRoomId: circleRoomId,
            eventTimestamp: scheduleEventTs,
            memberId: memberId,
            checkInType: checkInType,
            timestamp: (content['event_timestamp'] as num?)?.toInt() ??
                event.timestampMs,
            driverId: content['driver_id'] as String? ?? event.senderId,
          ),
        );
        _notifyIfAlive();

      case 'm.room.message':
        // Fail closed when room type is unknown or belongs to a hidden sensitive room.
        final roomType = await _getRoomTypeSafe(event.roomId);
        if (roomType == null || _hiddenSensitiveRoomTypes.contains(roomType)) {
          return;
        }
        if (content['msgtype'] != 'm.text') return;
        final body = content['body'] as String? ?? '';
        if (body.isEmpty) return;
        await dbService.insertChatMessage(
          ChatMessage(
            id: event.eventId.isNotEmpty
                ? event.eventId
                : _nextUniqueId('msg_'),
            roomId: event.roomId,
            senderId: event.senderId,
            senderName: content['sender_name'] as String? ?? event.senderId,
            content: body,
            timestamp: event.timestampMs,
          ),
        );
        _notifyIfAlive();
    }
  }

  Future<void> _handleMemberEvent(GatewayMemberEvent event) async {
    if (event.membership != 'leave' && event.membership != 'ban') return;
    if (event.previousMembership == 'knock' ||
        event.previousMembership == 'invite') {
      return;
    }
    if (!await _isCircleRoom(event.roomId)) return;

    await onMemberLeftCircle?.call(event.roomId, event.userId);
  }

  Future<bool> _ingestFamilyProfile(
    String familyRoomId,
    Map<String, dynamic> content,
    int fallbackTimestampMs,
  ) async {
    final lastUpdated =
        (content['last_updated'] as num?)?.toInt() ?? fallbackTimestampMs;
    final existing = await dbService.getFamily(familyRoomId);
    if (existing != null && lastUpdated < existing.lastUpdated) {
      return false;
    }

    final homeLocation =
        content['home_location'] as Map<String, dynamic>? ?? const {};
    final lat = (homeLocation['latitude'] as num?)?.toDouble() ??
        (content['latitude'] as num?)?.toDouble() ??
        0.0;
    final lng = (homeLocation['longitude'] as num?)?.toDouble() ??
        (content['longitude'] as num?)?.toDouble() ??
        0.0;
    final addressText = homeLocation['address_text'] as String? ??
        content['address_text'] as String? ??
        '';
    final familyName = content['family_name'] as String? ?? 'My Family';

    await dbService.insertFamily(
      Family(
        familyRoomId: familyRoomId,
        familyName: familyName,
        latitude: lat,
        longitude: lng,
        addressText: addressText,
        lastUpdated: lastUpdated,
      ),
    );

    final rawMembers = content['members'];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final memberId = (map['member_id'] ?? map['id']) as String?;
        if (memberId == null || memberId.isEmpty) continue;
        map['member_id'] = memberId;
        map['family_room_id'] = familyRoomId;
        map['name'] = map['name'] as String? ?? '';
        map['role'] = map['role'] as String? ?? 'child';
        await dbService.insertFamilyMember(FamilyMember.fromMap(map));
      }
    }
    return true;
  }

  Future<List<Signup>> _findTransferMatches({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String fromDriverId,
    List<String>? passengerMemberIds,
  }) async {
    return (await dbService.getSignupsByEvent(
      scheduleId,
      eventTimestamp,
    ))
        .where(
          (s) =>
              (s.circleRoomId.isEmpty || s.circleRoomId == circleRoomId) &&
              (passengerMemberIds != null
                  ? passengerMemberIds.contains(s.memberId)
                  : s.claimedByDriverId == fromDriverId),
        )
        .toList();
  }

  Future<void> _applyClaimLocally({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String passengerMemberId,
    required String driverMemberId,
  }) async {
    final matches = (await dbService.getSignupsByEvent(
      scheduleId,
      eventTimestamp,
    ))
        .where(
          (s) =>
              s.memberId == passengerMemberId &&
              (s.circleRoomId.isEmpty || s.circleRoomId == circleRoomId),
        );
    for (final s in matches) {
      await dbService.insertSignup(
        Signup(
          id: s.id,
          scheduleId: s.scheduleId,
          circleRoomId: circleRoomId,
          eventTimestamp: s.eventTimestamp,
          memberId: s.memberId,
          ownerUserId: s.ownerUserId,
          role: s.role,
          status: 'claimed',
          seatCapacity: s.seatCapacity,
          equipmentTags: s.equipmentTags,
          boosterCount: s.boosterCount,
          claimedByDriverId: driverMemberId,
          handoffPinRequired: s.handoffPinRequired,
          handoffPin: s.handoffPin,
          transferredFromDriverId: s.transferredFromDriverId,
        ),
      );
    }
  }

  Future<List<String>> _applyTransferLocally({
    required String circleRoomId,
    required String scheduleId,
    required int eventTimestamp,
    required String fromDriverId,
    required String toDriverId,
    List<String>? passengerMemberIds,
  }) async {
    final matches = await _findTransferMatches(
      circleRoomId: circleRoomId,
      scheduleId: scheduleId,
      eventTimestamp: eventTimestamp,
      fromDriverId: fromDriverId,
      passengerMemberIds: passengerMemberIds,
    );

    for (final s in matches) {
      await dbService.insertSignup(
        Signup(
          id: s.id,
          scheduleId: s.scheduleId,
          circleRoomId: circleRoomId,
          eventTimestamp: s.eventTimestamp,
          memberId: s.memberId,
          ownerUserId: s.ownerUserId,
          role: s.role,
          status: 'claimed',
          seatCapacity: s.seatCapacity,
          equipmentTags: s.equipmentTags,
          boosterCount: s.boosterCount,
          claimedByDriverId: toDriverId,
          handoffPinRequired: s.handoffPinRequired,
          handoffPin: s.handoffPin,
          transferredFromDriverId: fromDriverId,
        ),
      );
    }
    return matches.map((s) => s.memberId).toList();
  }
}

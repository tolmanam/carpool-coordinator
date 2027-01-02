import 'dart:async';

import 'package:flutter/foundation.dart';

import 'active_route_room_service.dart';

/// Service managing Active Drive background GPS location streaming via
/// [ActiveRouteRoomService].
class BackgroundStreamingService extends ChangeNotifier {
  final ActiveRouteRoomService activeRouteRoomService;

  bool _isBackgroundStreamingActive = false;
  String? _activeScheduleId;
  String? _activeRouteRoomId;
  Timer? _streamingTimer;
  int _updateIntervalSeconds = 10;
  bool _disposed = false;

  bool get isBackgroundStreamingActive => _isBackgroundStreamingActive;
  String? get activeScheduleId => _activeScheduleId;
  String? get activeRouteRoomId => _activeRouteRoomId;

  BackgroundStreamingService({
    required this.activeRouteRoomService,
  });

  @override
  void dispose() {
    _disposed = true;
    _streamingTimer?.cancel();
    _streamingTimer = null;
    super.dispose();
  }

  /// Stops active background streaming and clears route state across logout.
  void resetSession() {
    unawaited(stopBackgroundLocationStreaming());
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Starts background GPS location streaming for [routeRoomId] and [scheduleId].
  Future<void> startBackgroundLocationStreaming({
    required String routeRoomId,
    required String scheduleId,
    int updateIntervalSeconds = 10,
    double initialLat = 34.0522,
    double initialLng = -118.2437,
    List<Map<String, dynamic>> etaUpdates = const [],
  }) async {
    _streamingTimer?.cancel();
    _streamingTimer = null;

    _activeRouteRoomId = routeRoomId;
    _activeScheduleId = scheduleId;
    _updateIntervalSeconds =
        updateIntervalSeconds > 0 ? updateIntervalSeconds : 10;
    _isBackgroundStreamingActive = true;

    try {
      await activeRouteRoomService.sendRouteLocation(
        routeRoomId: routeRoomId,
        scheduleId: scheduleId,
        lat: initialLat,
        lng: initialLng,
        etaUpdates: etaUpdates,
      );
    } catch (_) {
      _isBackgroundStreamingActive = false;
      _activeScheduleId = null;
      _activeRouteRoomId = null;
      _notifyIfAlive();
      rethrow;
    }

    _streamingTimer = Timer.periodic(
      Duration(seconds: _updateIntervalSeconds),
      (timer) async {
        final activeRoom = _activeRouteRoomId;
        final activeSchedule = _activeScheduleId;
        if (_disposed ||
            !_isBackgroundStreamingActive ||
            activeRoom == null ||
            activeSchedule == null ||
            !activeRouteRoomService.isRouteActive(activeRoom)) {
          timer.cancel();
          if (identical(_streamingTimer, timer)) {
            _streamingTimer = null;
          }
          if (!_disposed && _isBackgroundStreamingActive) {
            _isBackgroundStreamingActive = false;
            _activeScheduleId = null;
            _activeRouteRoomId = null;
            _notifyIfAlive();
          }
          return;
        }

        final currentLat = initialLat + (timer.tick * 0.0001);
        final currentLng = initialLng + (timer.tick * 0.0001);

        try {
          await activeRouteRoomService.sendRouteLocation(
            routeRoomId: activeRoom,
            scheduleId: activeSchedule,
            lat: currentLat,
            lng: currentLng,
            etaUpdates: [
              {
                'waypoint_id': 'waypoint_next',
                'eta_timestamp': DateTime.now()
                    .add(const Duration(minutes: 15))
                    .millisecondsSinceEpoch,
              },
            ],
          );
          _notifyIfAlive();
        } catch (error) {
          debugPrint('BackgroundStreamingService tick error: $error');
        }
      },
    );

    _notifyIfAlive();
  }

  /// Stops active background GPS location streaming, optionally completing and
  /// leaving the route room.
  Future<void> stopBackgroundLocationStreaming({
    bool completeRoute = false,
  }) async {
    final routeRoomId = _activeRouteRoomId;
    _isBackgroundStreamingActive = false;
    _streamingTimer?.cancel();
    _streamingTimer = null;
    _activeScheduleId = null;
    _activeRouteRoomId = null;

    if (completeRoute && routeRoomId != null) {
      await activeRouteRoomService.completeRoute(routeRoomId);
    }
    _notifyIfAlive();
  }
}

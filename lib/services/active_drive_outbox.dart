import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'database_service.dart';
import 'matrix_gateway.dart';

/// Encrypted timeline event type for Active Route GPS + ETA updates.
const String carpoolLocationEventType = 'org.carpool.location';

/// Persistent SQLite-backed FIFO outbox (**US-207**) for Active Drive events
/// (`org.carpool.location`, `org.carpool.checkin`, `org.carpool.alert`) during
/// cellular dead zones. Reuses each queued row's `id` as its idempotent `txnId`.
class ActiveDriveOutbox extends ChangeNotifier {
  final MatrixGateway gateway;
  final DatabaseService dbService;

  StreamSubscription<void>? _syncSubscription;
  Future<void>? _activeFlush;
  final Set<String> _deactivatedRoomIds = {};
  int _idSequence = 0;
  int _sessionEpoch = 0;
  bool _disposed = false;

  bool get isFlushing => _activeFlush != null;

  ActiveDriveOutbox({
    required this.gateway,
    required this.dbService,
    bool autoFlushOnSync = true,
  }) {
    if (autoFlushOnSync) {
      _syncSubscription = gateway.syncCompleted.listen((_) {
        if (_disposed || !gateway.isLoggedIn) return;
        unawaited(
          flush().catchError((Object error, StackTrace stackTrace) {
            debugPrint('ActiveDriveOutbox auto-flush error: $error\n$stackTrace');
          }),
        );
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _syncSubscription?.cancel();
    _syncSubscription = null;
    super.dispose();
  }

  /// Clears deactivated room guards and resets in-flight flush state across logout.
  void resetSession() {
    _sessionEpoch++;
    _deactivatedRoomIds.clear();
    _activeFlush = null;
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

  String _nextOutboxId() {
    final ts = DateTime.now().microsecondsSinceEpoch;
    return 'outbox_${ts}_${_idSequence++}';
  }

  static bool isPermanentSendRejection(Object error) {
    if (error is! StateError) {
      final msg = error.toString();
      return msg.contains('M_FORBIDDEN');
    }
    final msg = error.message;
    return msg.contains('has no verified device') ||
        msg.contains('room is not encrypted') ||
        msg.contains('client encryption is disabled') ||
        msg.contains('Unknown Matrix room') ||
        msg.contains('Unknown fake Matrix room') ||
        msg.contains('M_FORBIDDEN');
  }

  /// Persists an Active Drive event into `cached_pending_events` for FIFO
  /// delivery on reconnect.
  Future<String> enqueue({
    required String eventType,
    required String roomId,
    required String scheduleId,
    required Map<String, dynamic> payload,
  }) async {
    final cleanEventType = _requireNonEmpty(eventType, 'eventType');
    final cleanRoomId = _requireNonEmpty(roomId, 'roomId');
    final cleanScheduleId = _requireNonEmpty(scheduleId, 'scheduleId');

    if (_deactivatedRoomIds.contains(cleanRoomId)) {
      throw StateError(
        'Refusing to enqueue $cleanEventType for deactivated route room $cleanRoomId.',
      );
    }

    final id = _nextOutboxId();
    await dbService.insertPendingEvent(
      id,
      cleanEventType,
      cleanRoomId,
      cleanScheduleId,
      jsonEncode(payload),
    );
    _notifyIfAlive();
    return id;
  }

  /// Marks [roomId] as deactivated (completed route) and removes all queued
  /// entries for it so they can never be flushed.
  Future<void> deactivateRoom(String roomId) async {
    final cleanRoomId = _requireNonEmpty(roomId, 'roomId');
    _deactivatedRoomIds.add(cleanRoomId);
    await clearForRoom(cleanRoomId);
  }

  /// Deletes all queued pending events targeting [roomId].
  Future<void> clearForRoom(String roomId) async {
    final cleanRoomId = _requireNonEmpty(roomId, 'roomId');
    final pending = await dbService.getPendingEvents();
    var removedAny = false;
    for (final row in pending) {
      if (row['room_id'] == cleanRoomId) {
        final id = row['id'] as String?;
        if (id != null && id.isNotEmpty) {
          await dbService.deletePendingEvent(id);
          removedAny = true;
        }
      }
    }
    if (removedAny) {
      _notifyIfAlive();
    }
  }

  /// Replays queued events in strict FIFO order using each item's `id` as its
  /// idempotent `txnId`. Concurrent calls await the active flush.
  Future<void> flush() {
    if (_disposed || !gateway.isLoggedIn) {
      return Future<void>.value();
    }
    final existing = _activeFlush;
    if (existing != null) return existing;

    final future = _runFlush();
    _activeFlush = future;
    _notifyIfAlive();
    return future.whenComplete(() {
      if (identical(_activeFlush, future)) {
        _activeFlush = null;
        _notifyIfAlive();
      }
    });
  }

  Future<void> _runFlush() async {
    final epoch = _sessionEpoch;
    while (!_disposed && epoch == _sessionEpoch && gateway.isLoggedIn) {
      final pending = await dbService.getPendingEvents();
      if (pending.isEmpty ||
          _disposed ||
          epoch != _sessionEpoch ||
          !gateway.isLoggedIn) {
        break;
      }

      final joinedRooms = await gateway.listRooms(memberships: const ['join']);
      final joinedRoomIds = joinedRooms.map((r) => r.roomId).toSet();

      if (_disposed || epoch != _sessionEpoch || !gateway.isLoggedIn) {
        break;
      }

      // Re-verify the head row still exists in SQLite in case purgeAllData() or
      // clearForRoom() ran while awaiting listRooms().
      final currentPending = await dbService.getPendingEvents();
      if (currentPending.isEmpty ||
          _disposed ||
          epoch != _sessionEpoch ||
          !gateway.isLoggedIn) {
        break;
      }

      final row = currentPending.first;
      final id = row['id'] as String;
      final eventType = row['event_type'] as String;
      final roomId = row['room_id'] as String;
      final payloadJson = row['payload_json'] as String;

      if (!joinedRoomIds.contains(roomId) ||
          _deactivatedRoomIds.contains(roomId)) {
        await dbService.deletePendingEvent(id);
        continue;
      }

      final Map<String, dynamic> payload;
      try {
        final decoded = jsonDecode(payloadJson);
        if (decoded is! Map) {
          await dbService.deletePendingEvent(id);
          continue;
        }
        payload = Map<String, dynamic>.from(decoded);
      } catch (_) {
        await dbService.deletePendingEvent(id);
        continue;
      }

      try {
        await gateway.sendTimelineEvent(
          roomId,
          eventType,
          payload,
          txnId: id,
          requireVerifiedDevicesOnly: eventType == carpoolLocationEventType,
        );
        await dbService.deletePendingEvent(id);
      } catch (error) {
        if (isPermanentSendRejection(error)) {
          await dbService.deletePendingEvent(id);
          continue;
        }
        // Transient connectivity/server failure: preserve strict FIFO order.
        break;
      }
    }
  }
}

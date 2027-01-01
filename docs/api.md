# Client-Side Flows & Internal APIs - Carpool Coordinator

This document specifies the internal module contracts, background task interfaces, and the routing/TSP engine logic running client-side in Dart/Flutter. For Matrix server connection handling, homeserver discovery, exponential backoff sync loops, and offline queueing requirements, reference [Matrix Connection Specification](MATRIX_CONNECTION.md).

---

## 1. Matrix Authentication & Room Setup Flows

Since this is a decentralized, serverless model, we interface directly with the user's selected Matrix homeserver via `MatrixService` (`lib/services/matrix_service.dart`).

```dart
class MatrixClientConfig {
  final String baseUrl;
  final String userId;
  final String accessToken;
  final String deviceId;

  MatrixClientConfig({
    required this.baseUrl,
    required this.userId,
    required this.accessToken,
    required this.deviceId,
  });
}

class MatrixDevice {
  final String deviceId;
  final String? displayName;
  final String? lastSeenIp;
  final int? lastSeenTs;
  final String verificationStatus; // 'Verified' | 'Unverified' | 'Blocked'

  MatrixDevice({
    required this.deviceId,
    this.displayName,
    this.lastSeenIp,
    this.lastSeenTs,
    required this.verificationStatus,
  });
}
```

---

## 2. iCal Parsing & Distributed Synchronization Service

We implement client-side iCal feed parsing in `IcalParserService` (`lib/services/ical_parser_service.dart`) with local SQLite synchronization via `DatabaseService`.

```dart
class IcalParserService {
  /// Detects overlapping schedule events for multi-child or multi-circle coordination.
  static List<ScheduleConflict> detectScheduleConflicts(List<LocalIcalEvent> events) {
    // ...
    return [];
  }

  /// Parses RFC 5545 iCal feed string into local event instances.
  /// Note: RRULE parsing is not yet implemented; current implementation
  /// repeats each VEVENT weekly for 3 additional weeks.
  static List<LocalIcalEvent> parseIcalContent(String icalString, String scheduleId) {
    // 1. Extract VEVENT blocks
    // 2. Parse UID, SUMMARY, DTSTART, DTEND attributes
    // 3. Return list of LocalIcalEvent objects
    return [];
  }
}
```

---

## 3. Client-Side Route Optimizer (TSP Solver)

The assigned driver's client runs a Traveling Salesperson Problem (TSP) solver locally in `RouteOptimizerService` (`lib/services/route_optimizer_service.dart`) to plan optimal routing waypoints and times.

```dart
class RouteWaypoint {
  final String id;
  final String scheduleId;
  final int eventTimestamp;
  final String memberId;
  final String type; // 'driver_start' | 'pickup' | 'destination'
  final double latitude;
  final double longitude;
  final int estimatedTime; // Unix timestamp in ms
  final bool isCompleted;

  RouteWaypoint({
    required this.id,
    required this.scheduleId,
    required this.eventTimestamp,
    required this.memberId,
    required this.type,
    required this.latitude,
    required this.longitude,
    required this.estimatedTime,
    this.isCompleted = false,
  });
}

class RouteOptimizerService {
  /// Resolves the pickup location for a family member for a given event timestamp,
  /// factoring in co-parenting custody schedules (weekday 1=Mon..7=Sun in UTC).
  static LocationCoord resolveRiderLocation({
    required FamilyMember member,
    required Family family,
    required int eventTimestamp,
  }) {
    // ...
  }

  /// Solves TSP using a Greedy Nearest Neighbor heuristic using Haversine distance formula.
  static List<RouteWaypoint> solveOptimalRoute(
    LocationCoord driverHome,
    LocationCoord destination,
    List<LocationCoord> riders,
    int eventTimestamp,
  ) {
    // 1. Add driver_start waypoint (30 mins before eventTimestamp)
    // 2. Order rider stops by greedy nearest neighbor using haversineDistance
    // 3. Add destination waypoint at eventTimestamp
    return [];
  }

  /// Calculates spherical distance between coordinates in kilometers using Haversine formula.
  static double haversineDistance(
      double lat1, double lon1, double lat2, double lon2) {
    const double r = 6371.0; // Earth's radius in kilometers
    final dLat = _degreesToRadians(lat2 - lat1);
    final dLon = _degreesToRadians(lon2 - lon1);

    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_degreesToRadians(lat1)) *
            cos(_degreesToRadians(lat2)) *
            sin(dLon / 2) *
            sin(dLon / 2);
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return r * c;
  }

  static double _degreesToRadians(double degree) => degree * (pi / 180.0);
}
```

---

## 4. Real-Time Tracking, Dynamic ETAs, and Delay Alerts

While driving, `ActiveRouteScreen` updates GPS coordinates, updates estimated remaining times, and automatically dispatches room alerts (`org.carpool.alert`) if running behind schedule (>5 minutes). Delayed alerts queue locally in SQLite if offline and broadcast upon reconnection.

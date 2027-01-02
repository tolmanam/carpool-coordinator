import 'package:flutter_test/flutter_test.dart';
import 'package:carpool_coordinator/models/models.dart';
import 'package:carpool_coordinator/services/route_optimizer_service.dart';

void main() {
  group('RouteOptimizerService Tests', () {
    test('Calculates Haversine distance accurately', () {
      final dist = RouteOptimizerService.haversineDistance(34.0194, -118.4912, 34.0415, -118.4520);
      expect(dist, closeTo(4.36, 0.1));
      expect(RouteOptimizerService.haversineDistance(34.0, -118.0, 34.0, -118.0), equals(0.0));
    });

    test('Orders pickup stops by nearest neighbor and preserves monotonic ETAs', () {
      const eventTs = 1698393600000;
      final driverHome = LocationCoord(latitude: 34.0194, longitude: -118.4912, memberId: 'driver_1');
      final destination = LocationCoord(latitude: 34.0415, longitude: -118.4520, memberId: 'dest');
      // Deliberately list farther rider first to confirm reordering.
      final riders = [
        LocationCoord(latitude: 34.0350, longitude: -118.4580, memberId: 'rider_far'),
        LocationCoord(latitude: 34.0220, longitude: -118.4850, memberId: 'rider_near'),
      ];

      final route = RouteOptimizerService.solveOptimalRoute(driverHome, destination, riders, eventTs);

      expect(route.length, equals(4)); // start + 2 pickups + dest
      expect(route.map((w) => w.type).toList(), equals(['driver_start', 'pickup', 'pickup', 'destination']));
      expect(route[1].memberId, equals('rider_near'));
      expect(route[2].memberId, equals('rider_far'));
      expect(route[0].estimatedTime, equals(eventTs - (30 * 60 * 1000)));
      expect(route[1].estimatedTime, greaterThan(route[0].estimatedTime));
      expect(route[2].estimatedTime, greaterThan(route[1].estimatedTime));
      expect(route[3].estimatedTime, equals(eventTs));
    });

    test('US-208: Route Impact Preview & Detour Threshold Calculation', () {
      final driverHome = LocationCoord(latitude: 34.0194, longitude: -118.4912, memberId: 'driver_1');
      final destination = LocationCoord(latitude: 34.0415, longitude: -118.4520, memberId: 'dest');
      final existingRiders = [
        LocationCoord(latitude: 34.0250, longitude: -118.4700, memberId: 'rider_1'),
      ];
      final candidateNear = LocationCoord(latitude: 34.0260, longitude: -118.4680, memberId: 'rider_2');
      final candidateFar = LocationCoord(latitude: 34.2000, longitude: -118.1000, memberId: 'rider_far');

      final impactNear = RouteOptimizerService.calculateDetourImpact(
        driverHome: driverHome,
        destination: destination,
        existingRiders: existingRiders,
        candidateRider: candidateNear,
      );
      final impactFar = RouteOptimizerService.calculateDetourImpact(
        driverHome: driverHome,
        destination: destination,
        existingRiders: existingRiders,
        candidateRider: candidateFar,
      );

      expect(impactNear['distance_delta_km'] as double, lessThan(1.0));
      expect(impactFar['distance_delta_km'] as double, greaterThan(impactNear['distance_delta_km'] as double));
      expect(impactFar['time_delta_minutes'] as int, greaterThan(15));

      expect(
        RouteOptimizerService.isWithinDetourThreshold(
          driverHome: driverHome,
          destination: destination,
          existingRiders: existingRiders,
          candidateRider: candidateNear,
          maxDetourMinutes: 15,
        ),
        isTrue,
      );
      expect(
        RouteOptimizerService.isWithinDetourThreshold(
          driverHome: driverHome,
          destination: destination,
          existingRiders: existingRiders,
          candidateRider: candidateFar,
          maxDetourMinutes: 15,
        ),
        isFalse,
      );
    });

    test('resolveRiderLocation evaluates custody schedule weekday in UTC', () {
      final family = Family(
        familyRoomId: '!fam:matrix.org',
        familyName: 'Household A',
        latitude: 34.0,
        longitude: -118.0,
        addressText: '100 A St',
        lastUpdated: 0,
      );
      final child = FamilyMember(
        memberId: 'child_1',
        familyRoomId: '!fam:matrix.org',
        name: 'Jordan',
        role: 'child',
        custodyScheduleJson: '{"1": {"latitude": 34.1, "longitude": -118.1, "address": "200 B St"}}',
      );

      // 2023-10-16 00:30:00Z is Monday in UTC even in US-West (which is still Sunday local).
      final earlyMondayUtc = DateTime.utc(2023, 10, 16, 0, 30).millisecondsSinceEpoch;
      final loc = RouteOptimizerService.resolveRiderLocation(
        member: child,
        family: family,
        eventTimestamp: earlyMondayUtc,
      );
      expect(loc.latitude, equals(34.1));
      expect(loc.longitude, equals(-118.1));
    });
  });
}

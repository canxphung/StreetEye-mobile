import 'package:flutter_test/flutter_test.dart';
import 'package:streeteye_test/services/maps/map_models.dart';
import 'package:streeteye_test/services/maps/route_converter.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/route_snapshot.dart';

void main() {
  test('Converts Route v4 GeoJSON [lng, lat] into RouteRequest with bearings', () {
    final route = RouteConverter.fromRouteV4Json(
      {
        'paths': [
          {
            'distance': 444.0,
            'time': 55000,
            'points': {
              'type': 'LineString',
              'coordinates': [
                [106.798, 10.880],
                [106.800, 10.880],
                [106.800, 10.882],
              ],
            },
            'instructions': [
              {
                'interval': [1, 2],
                'text': 'Rẽ trái vào đường Bắc',
                'street_name': 'Đường Bắc',
                'distance': 222.0,
              },
            ],
          },
        ],
      },
      routeRevision: 'live-1',
      destination: SampleMapService.dhqgDestination,
      dataMode: 'demo',
    );

    expect(route.source, MapRouteSource.live);
    expect(route.distanceMeters, 444.0);
    expect(route.durationSeconds, 55);
    expect(route.coordinates.first, [106.798, 10.880]);
    expect(route.maneuvers, hasLength(1));

    final m = route.maneuvers.single;
    expect(m.maneuverId, 'm-1');
    expect(m.location, const GeoPoint(latitude: 10.880, longitude: 106.800));
    expect(m.approachBearing, closeTo(90, 1.0));
    expect(m.exitBearing, closeTo(0, 1.0));

    final req = route.toRouteRequest();
    expect(req.routeRevision, 'live-1');
    expect(req.maneuvers.single['approach_bearing'], closeTo(90, 1.0));
    expect(req.maneuvers.single['exit_bearing'], closeTo(0, 1.0));
  });

  test('SampleMapService supports Vietnamese diacritic-insensitive search', () async {
    final maps = SampleMapService();
    expect(await maps.searchPlaces('   '), isEmpty);
    expect((await maps.searchPlaces('đhqg')).single.refId, 'sample-dhqg');
    expect((await maps.searchPlaces('dhqg')).single.refId, 'sample-dhqg');
    expect((await maps.searchPlaces('quan 10')).single.refId, 'sample-q10');
    expect((await maps.searchPlaces('ben thanh')).single.refId, 'sample-outside-pilot');
    expect(await maps.searchPlaces('khong-ton-tai'), isEmpty);

    final dhqg = await maps.planRoute(
      origin: SampleMapService.dhqgOrigin,
      destination: SampleMapService.dhqgDestination,
      dataMode: 'demo',
    );
    expect(dhqg.source, MapRouteSource.sample);
    expect(dhqg.coordinates, [
      [106.798, 10.880],
      [106.800, 10.880],
      [106.800, 10.882],
    ]);
  });

  test('Validates ClientConfig schema and RouteLimits before sending', () {
    final cfg = ClientConfig.fromJson({
      'api_version': 'v1',
      'policy_version': 'be04-draft-1',
      'confidence_policy_status': 'draft',
      'limits': {
        'max_request_bytes': 1024,
        'max_route_points': 3,
        'max_maneuvers': 1,
        'max_route_length_m': 500,
        'max_snapshot_hazards': 500,
        'max_snapshot_cues': 200,
        'max_page_size': 200,
        'snapshot_ttl_seconds': 1800,
      },
      'experimental': {
        'max_accuracy_m': 30,
        'future_clock_skew_seconds': 300,
        'route_corridor_m': 50,
        'quick_flag_timeout_seconds': 4,
        'verification_timeout_seconds': 5,
      },
    });
    expect(cfg.experimental.quickFlagTimeoutSeconds, 4);

    const shortOk = RouteRequest(
      routeRevision: 'r1',
      coordinates: [
        [106.798, 10.880],
        [106.800, 10.880],
      ],
    );
    expect(() => shortOk.validateLimits(cfg.limits), returnsNormally);

    const tooManyPoints = RouteRequest(
      routeRevision: 'r2',
      coordinates: [
        [106.798, 10.880],
        [106.799, 10.880],
        [106.800, 10.880],
        [106.801, 10.880],
      ],
    );
    expect(() => tooManyPoints.validateLimits(cfg.limits), throwsFormatException);

    const tooLong = RouteRequest(
      routeRevision: 'r3',
      coordinates: [
        [106.700, 10.800],
        [106.800, 10.880],
      ],
    );
    expect(() => tooLong.validateLimits(cfg.limits), throwsFormatException);
  });

  test('Keeps the Route v4 turn sign so the banner arrow matches the instruction', () {
    // East, then north (a left turn), then east again (a right turn).
    final route = RouteConverter.fromRouteV4Json(
      {
        'paths': [
          {
            'points': {
              'coordinates': [
                [106.798, 10.880],
                [106.800, 10.880],
                [106.800, 10.882],
                [106.802, 10.882],
              ],
            },
            'instructions': [
              {'interval': [0, 1], 'text': 'Tiếp tục', 'sign': 0},
              {'interval': [1, 2], 'text': 'Rẽ trái', 'sign': -2},
              {'interval': [2, 3], 'text': 'Rẽ phải', 'sign': 2},
              {'interval': [3, 3], 'text': 'Đến nơi', 'sign': 4},
            ],
          },
        ],
      },
      routeRevision: 'live-signs',
      destination: SampleMapService.dhqgDestination,
      dataMode: 'demo',
    );

    expect([for (final m in route.maneuvers) m.sign], [0, -2, 2, 4]);
    expect([for (final m in route.maneuvers) m.direction],
        [TurnDirection.straight, TurnDirection.left, TurnDirection.right, TurnDirection.arrive]);
    // The snapshot request keeps the API fields only.
    expect(route.toRouteRequest().maneuvers[1].containsKey('sign'), isFalse);
  });

  test('Without a sign the turn direction comes from the bearings', () {
    RouteManeuver turn(double? approach, double? exit, {int? sign}) => RouteManeuver(
          maneuverId: 'm',
          location: const GeoPoint(latitude: 10.88, longitude: 106.8),
          instructionVi: '',
          approachBearing: approach,
          exitBearing: exit,
          sign: sign,
        );

    expect(turn(90, 0).direction, TurnDirection.left);
    expect(turn(90, 180).direction, TurnDirection.right);
    expect(turn(350, 10).direction, TurnDirection.straight, reason: 'crossing north is a 20° bend');
    expect(turn(10, 300).direction, TurnDirection.left, reason: 'wraps across 0°');
    expect(turn(300, 10).direction, TurnDirection.right, reason: 'wraps across 0°');
    expect(turn(null, 0).direction, TurnDirection.straight);
    // Roundabouts and unknown U-turns carry no side, so the geometry decides.
    expect(turn(0, 270, sign: 6).direction, TurnDirection.left);
    expect(turn(0, 90, sign: -98).direction, TurnDirection.right);
  });
}

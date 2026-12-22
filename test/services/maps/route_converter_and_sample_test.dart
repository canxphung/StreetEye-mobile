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
}

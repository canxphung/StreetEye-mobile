import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:streeteye_test/app/app_config.dart';
import 'package:streeteye_test/features/b_map/streeteye_map_view.dart';
import 'package:streeteye_test/services/maps/map_models.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/ui/theme/app_theme.dart';
import 'package:streeteye_test/ui/widgets/hazard_marker.dart';
import 'package:streeteye_test/ui/widgets/report_location.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildAppTheme(), home: Scaffold(body: child));

final _hazard = HazardPoint(id: 'h1', type: 'pothole', severity: 'high', lat: 10.7702, lng: 106.6631, alertEligible: true);
const _route = [
  GeoPoint(latitude: 10.7680, longitude: 106.6668),
  GeoPoint(latitude: 10.7702, longitude: 106.6631),
  GeoPoint(latitude: 10.7725, longitude: 106.6580),
];

void main() {
  test('Without a tile key there is no tile URL; with one the key fills the VietMap template', () {
    expect(const AppConfig().tileUrlTemplate, isNull);
    expect(
      const AppConfig(vietmapTileKey: 'k+1').tileUrlTemplate,
      'https://maps.vietmap.vn/api/tm/{z}/{x}/{y}@2x.png?apikey=k%2B1',
    );
    expect(
      const AppConfig(vietmapTileKey: 'k', vietmapTileUrl: '').tileUrlTemplate,
      'https://maps.vietmap.vn/api/tm/{z}/{x}/{y}@2x.png?apikey=k',
      reason: 'an empty VIETMAP_TILE_URL define falls back to the default',
    );
  });

  testWidgets('Without tiles the canvas says it is not a real map', (tester) async {
    await tester.pumpWidget(_wrap(StreetEyeMapView(
      tileStatus: MapTileStatus.sampleFallback,
      routePoints: _route,
      hazards: [_hazard],
      userPosition: _route.first,
    )));
    expect(find.byType(FlutterMap), findsNothing);
    expect(find.text(MapTileStatus.sampleFallback.labelVi), findsOneWidget);
    expect(find.byType(UserLocationDot), findsOneWidget);
  });

  testWidgets('With tiles the same overlays sit on a VietMap tile layer', (tester) async {
    await tester.pumpWidget(_wrap(StreetEyeMapView(
      tileStatus: MapTileStatus.ready,
      tileUrlTemplate: 'https://tiles.invalid/{z}/{x}/{y}.png',
      routePoints: _route,
      hazards: [_hazard],
      userPosition: _route.first,
      destination: _route.last,
    )));
    await tester.pump();

    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.byType(TileLayer), findsOneWidget);
    expect(find.byType(PolylineLayer), findsOneWidget);
    expect(find.byType(UserLocationDot), findsOneWidget);
    expect(find.byType(HazardMarker), findsOneWidget);
    expect(find.text(MapTileStatus.sampleFallback.labelVi), findsNothing);
  });
}

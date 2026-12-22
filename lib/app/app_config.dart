import '../services/offline/streeteye_api.dart';

/// Build-time configuration injected with `--dart-define`.
class AppConfig {
  const AppConfig({
    this.apiBaseUrl = StreetEyeApi.defaultBaseUrl,
    this.dataMode = 'demo',
    this.supabaseUrl = '',
    this.supabasePublishableKey = '',
    this.devAccessToken = '',
    this.useBackendMaps = false,
    this.vietmapTileKey = '',
    this.vietmapTileUrl = defaultVietmapTileUrl,
  });

  /// VietMap raster tiles. `{apikey}` is filled with [vietmapTileKey].
  static const defaultVietmapTileUrl = 'https://maps.vietmap.vn/api/tm/{z}/{x}/{y}@2x.png?apikey={apikey}';

  factory AppConfig.fromEnvironment() {
    const publishable = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
    const anon = String.fromEnvironment('SUPABASE_ANON_KEY');
    return const AppConfig(
      apiBaseUrl: String.fromEnvironment(
        'STREETEYE_API',
        defaultValue: StreetEyeApi.defaultBaseUrl,
      ),
      dataMode: String.fromEnvironment('STREETEYE_DATA_MODE', defaultValue: 'demo'),
      supabaseUrl: String.fromEnvironment('SUPABASE_URL'),
      supabasePublishableKey: publishable != '' ? publishable : anon,
      devAccessToken: String.fromEnvironment('STREETEYE_ACCESS_TOKEN'),
      useBackendMaps: bool.fromEnvironment('STREETEYE_USE_BACKEND_MAPS'),
      // The public VietMap tile key, not the server's "default" key: it ships inside the APK.
      vietmapTileKey: String.fromEnvironment('VIETMAP_TILE_KEY'),
      vietmapTileUrl: String.fromEnvironment('VIETMAP_TILE_URL', defaultValue: defaultVietmapTileUrl),
    );
  }

  final String apiBaseUrl;
  final String dataMode;
  final String supabaseUrl;
  final String supabasePublishableKey;
  final String devAccessToken;
  final bool useBackendMaps;
  final String vietmapTileKey;
  final String vietmapTileUrl;

  /// Tile URL for the map background, or null to draw the plain vector canvas.
  String? get tileUrlTemplate => vietmapTileKey.isEmpty
      ? null
      : (vietmapTileUrl.isEmpty ? defaultVietmapTileUrl : vietmapTileUrl)
          .replaceAll('{apikey}', Uri.encodeQueryComponent(vietmapTileKey));

  bool get hasSupabase => supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;
}

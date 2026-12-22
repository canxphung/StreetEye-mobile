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
  });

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
    );
  }

  final String apiBaseUrl;
  final String dataMode;
  final String supabaseUrl;
  final String supabasePublishableKey;
  final String devAccessToken;
  final bool useBackendMaps;

  bool get hasSupabase => supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;
}

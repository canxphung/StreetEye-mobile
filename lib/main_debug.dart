import 'package:material_ui/material_ui.dart';
import 'debug/radar_debug_screen.dart';
import 'ui/theme/app_theme.dart';

/// Separate debug entrypoint for hardware/GPS/TTS testing (`flutter run -t lib/main_debug.dart`).
void main() => runApp(MaterialApp(theme: buildAppTheme(), home: const RadarDebugScreen()));

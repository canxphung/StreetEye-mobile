import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../features/a_access/access_screen.dart';
import '../features/f_tabs/main_shell_screen.dart';
import '../ui/theme/app_theme.dart';
import 'app_dependencies.dart';

/// Root StreetEye application widget.
///
/// Bootstraps session, outbox, config, and cached route without blocking the UI.
/// Navigates A2 (location permission) -> B2 (map home) via replacement so back
/// never returns to the permission prompt.
class StreetEyeApp extends StatefulWidget {
  const StreetEyeApp({super.key, required this.dependencies, this.ownsDependencies = true});

  final AppDependencies dependencies;
  final bool ownsDependencies;

  @override
  State<StreetEyeApp> createState() => _StreetEyeAppState();
}

class _StreetEyeAppState extends State<StreetEyeApp> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.dependencies.bootstrap());
  }

  @override
  void dispose() {
    if (widget.ownsDependencies) {
      widget.dependencies.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'StreetEye',
      theme: buildAppTheme(),
      home: Builder(
        builder: (context) => AccessScreen(
          permissions: widget.dependencies.permissions,
          onGranted: () {
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => MainShellScreen(dependencies: widget.dependencies),
              ),
            );
          },
        ),
      ),
    );
  }
}

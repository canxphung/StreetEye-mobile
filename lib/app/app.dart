import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../features/a_access/access_screen.dart';
import '../features/a_access/welcome_screen.dart';
import '../features/f_tabs/main_shell_screen.dart';
import '../services/radar/permissions_service.dart';
import '../ui/theme/app_colors.dart';
import '../ui/theme/app_theme.dart';
import '../ui/widgets/brand_logo.dart';
import 'app_dependencies.dart';

/// Root StreetEye application widget.
///
/// Bootstraps local flags, session, outbox, config, and cached route without
/// blocking the UI:
/// - First launch: A1 (welcome) -> A2 (location permission) -> B2 (or A3/A6)
/// - Later launches: straight into B2 when location is granted, otherwise A2.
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

  void _openMap(BuildContext context) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => MainShellScreen(dependencies: widget.dependencies),
      ),
    );
  }

  void _openAccess(BuildContext context) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (navContext) => AccessScreen(
          permissions: widget.dependencies.permissions,
          onGranted: () => _openMap(navContext),
          onContinueWithoutLocation: () => _openMap(navContext),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'StreetEye',
      theme: buildAppTheme(),
      home: ValueListenableBuilder<bool>(
        valueListenable: widget.dependencies.startupReady,
        builder: (context, ready, _) {
          if (!ready) {
            return const Scaffold(
              backgroundColor: AppColors.bgSurface,
              body: Center(child: BrandLogoMark(size: 64)),
            );
          }
          if (!widget.dependencies.prefs.onboardingSeen) {
            return WelcomeScreen(
              onStart: () async {
                try {
                  await widget.dependencies.prefs.setOnboardingSeen(true);
                } on Exception {
                  // Still continue so first-launch storage trouble never blocks entry.
                }
                if (context.mounted) _openAccess(context);
              },
            );
          }
          if (widget.dependencies.initialLocationStatus == AppPermissionStatus.granted) {
            return MainShellScreen(dependencies: widget.dependencies);
          }
          return AccessScreen(
            permissions: widget.dependencies.permissions,
            onGranted: () => _openMap(context),
            onContinueWithoutLocation: () => _openMap(context),
          );
        },
      ),
    );
  }
}

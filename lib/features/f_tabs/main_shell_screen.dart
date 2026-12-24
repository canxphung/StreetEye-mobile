import 'package:material_ui/material_ui.dart';
import '../../app/app_dependencies.dart';
import '../../ui/widgets/app_bottom_nav.dart';
import '../b_map/map_home_screen.dart';
import '../c_navigation/trip_controller.dart';
import 'contributions_tab_screen.dart';
import 'me_tab_screen.dart';
import 'trips_tab_screen.dart';

/// Main four-tab shell hosting B2/C2/C3 (`Bản đồ`), F1/F2 (`Chuyến đi`),
/// F3/F5 (`Đóng góp`), and F4 (`Tôi`).
///
/// Uses an [IndexedStack] so switching tabs keeps [MapHomeScreen] mounted and
/// avoids reloading map tiles or hazard queries. Hides [AppBottomNav] while
/// previewing, navigating, or ending a trip (C2/C3/C20).
class MainShellScreen extends StatefulWidget {
  const MainShellScreen({
    super.key,
    required this.dependencies,
    this.initialTab = AppTab.map,
  });

  final AppDependencies dependencies;
  final AppTab initialTab;

  @override
  State<MainShellScreen> createState() => _MainShellScreenState();
}

class _MainShellScreenState extends State<MainShellScreen> {
  late AppTab _currentTab;

  @override
  void initState() {
    super.initState();
    _currentTab = widget.initialTab;
  }

  void _selectTab(AppTab tab) {
    if (_currentTab == tab) return;
    setState(() => _currentTab = tab);
  }

  @override
  Widget build(BuildContext context) {
    final deps = widget.dependencies;
    return ListenableBuilder(
      listenable: deps.trip,
      builder: (context, _) {
        final hideBottomNav = deps.trip.phase != TripPhase.idle;
        return Scaffold(
          body: IndexedStack(
            index: _currentTab.index,
            children: [
              MapHomeScreen(dependencies: deps),
              TripsTabScreen(
                contributions: deps.contributions,
                onStartFirstTrip: () => _selectTab(AppTab.map),
              ),
              ContributionsTabScreen(
                contributions: deps.contributions,
                sessions: deps.sessionProvider,
                api: deps.adminApi,
                supabaseAuth: deps.supabaseAuth,
                permissions: deps.permissions,
              ),
              MeTabScreen(dependencies: deps),
            ],
          ),
          bottomNavigationBar: hideBottomNav
              ? null
              : AppBottomNav(
                  current: _currentTab,
                  onSelect: _selectTab,
                ),
        );
      },
    );
  }
}

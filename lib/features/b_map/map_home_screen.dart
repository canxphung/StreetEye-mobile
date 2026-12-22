import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../app/app_dependencies.dart';
import '../../services/contributions/contribution.dart';
import '../../services/maps/map_models.dart';
import '../../services/radar/location_service.dart';
import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_shadows.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_status_badge.dart';
import '../../ui/widgets/app_toast.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../../ui/widgets/hazard_detail_sheet.dart';
import '../../ui/widgets/hazard_marker.dart' as ui;
import '../c_navigation/background_permission_dialog.dart';
import '../c_navigation/destination_search_screen.dart';
import '../c_navigation/navigation_overlay.dart';
import '../c_navigation/route_preview_panel.dart';
import '../c_navigation/trip_controller.dart';
import '../d_report/quick_report_controller.dart';
import '../d_report/quick_report_sheet.dart';
import '../e_review/trip_review_screen.dart';
import 'diagnostics_sheet.dart';
import 'streeteye_map_view.dart';

/// B2: Main map screen hosting the single shared [StreetEyeMapView] for B2, C2, and C3.
class MapHomeScreen extends StatefulWidget {
  const MapHomeScreen({super.key, required this.dependencies});

  final AppDependencies dependencies;

  @override
  State<MapHomeScreen> createState() => _MapHomeScreenState();
}

class _MapHomeScreenState extends State<MapHomeScreen> {
  int _recenterToken = 0;
  PlaceLocation? _lastSelectedDestination;

  AppDependencies get _deps => widget.dependencies;
  TripController get _trip => _deps.trip;

  @override
  void initState() {
    super.initState();
    // A2 has granted location by now: show where the rider is and plan routes from there.
    unawaited(_trip.refreshLocation());
  }

  Future<void> _openSearch() async {
    final destination = await Navigator.of(context).push<PlaceLocation>(
      MaterialPageRoute(
        builder: (_) => DestinationSearchScreen(mapService: _deps.mapService),
      ),
    );
    if (destination == null || !mounted) return;
    _lastSelectedDestination = destination;
    await _trip.previewDestination(destination);
  }

  Future<void> _startTripFromPreview() async {
    await showBackgroundPermissionDialogIfNeeded(context, _deps.permissions);
    if (!mounted) return;
    await _trip.startTrip();
  }

  Future<void> _retryPreview() async {
    final dest = _lastSelectedDestination ?? _trip.previewRoute?.destination;
    if (dest == null) return;
    await _trip.previewDestination(dest);
  }

  Future<void> _openQuickReport() async {
    final controller = QuickReportController(
      repository: _deps.contributions,
      capturedPosition: _trip.lastPosition,
      dataMode: _deps.config.dataMode,
      countdown: _deps.quickFlagTimeout,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => QuickReportSheet(controller: controller),
    );
  }

  Future<void> _endTrip() async {
    final summary = await _trip.endTrip();
    if (summary == null || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => TripReviewScreen(
          summary: summary,
          contributions: _deps.contributions,
          onDone: () {
            Navigator.of(context).pop();
            _trip.finishReview();
          },
        ),
      ),
    );
  }

  void _openDiagnostics() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DiagnosticsSheet(dependencies: _deps),
    );
  }

  void _openHazardDetail(HazardPoint h) {
    final uiType = switch (h.type) {
      'pothole' => ui.HazardType.pothole,
      'flood' => ui.HazardType.flood,
      'roadwork' => ui.HazardType.construction,
      _ => ui.HazardType.unknown,
    };
    final pos = _trip.lastPosition;
    final dist = _trip.distanceTo(h.lat, h.lng);
    final subtitle = dist != null ? 'Cách ${dist.round()} m' : 'Tọa độ ${h.lat.toStringAsFixed(4)}, ${h.lng.toStringAsFixed(4)}';

    Future<void> vote(VerificationResult result) async {
      final lat = pos?.latitude ?? h.lat;
      final lng = pos?.longitude ?? h.lng;
      await _deps.contributions.enqueue(
        Contribution.verification(
          hazardId: h.id,
          result: result,
          dataMode: _deps.config.dataMode,
          latitude: lat,
          longitude: lng,
          accuracyM: pos?.accuracy,
          observedAt: DateTime.now().toUtc(),
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      showAppToast(
        context,
        type: AppToastType.info,
        title: 'Đã ghi nhận phản hồi',
        message: 'Đang gửi xác minh lên server.',
      );
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => HazardDetailSheet(
        type: uiType,
        title: uiType.label,
        subtitle: subtitle,
        status: h.alertEligible ? HazardStatus.active : HazardStatus.pending,
        verified: h.alertEligible,
        showMarker: true,
        confidenceLabel: h.alertEligible ? 'Đủ điều kiện' : 'Chưa xác thực',
        confidence: h.alertEligible ? 0.8 : 0.3,
        confirmations: h.warningLabel == 'unverified' ? 'Chưa đủ' : 'Đã duyệt',
        confirmationsWindow: 'trên tuyến',
        updated: h.severity,
        updatedSuffix: 'mức độ',
        question: 'Bạn vừa đi qua? Điểm này còn không?',
        footnote: 'Báo cáo được xếp hàng an toàn và chỉ gửi khi có mạng.',
        onStillThere: () => vote(VerificationResult.stillPresent),
        onGone: () => vote(VerificationResult.cleared),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([_trip, _deps.routes, _deps.contributions]),
        builder: (context, _) {
          final pos = _trip.lastPosition;
          final userGeo = pos != null
              ? GeoPoint(latitude: pos.latitude, longitude: pos.longitude)
              : null;
          final phase = _trip.phase;
          final isIdle = phase == TripPhase.idle;
          final isPreview = phase == TripPhase.preview;
          final isActive = phase == TripPhase.active || phase == TripPhase.ending;
          final destination = isPreview
              ? _trip.previewRoute?.destination.point
              : (isActive ? _trip.activeRoute?.destination.point : null);

          return Stack(
            fit: StackFit.expand,
            children: [
              StreetEyeMapView(
                tileStatus: _deps.mapService.tileStatus,
                routePoints: _trip.visibleRoutePoints,
                hazards: _trip.visibleHazards,
                turnCue: isActive ? _trip.approachingCue : null,
                userPosition: userGeo,
                destination: destination,
                onHazardTap: _openHazardDetail,
                recenterToken: _recenterToken,
                tileUrlTemplate: _deps.config.tileUrlTemplate,
              ),
              if (isIdle) _buildIdleOverlay(context),
              if (isPreview)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: RoutePreviewPanel(
                    trip: _trip,
                    onStart: _startTripFromPreview,
                    onRetry: _retryPreview,
                    onCancel: _trip.cancelPreview,
                  ),
                ),
              if (isActive)
                NavigationOverlay(
                  trip: _trip,
                  routes: _deps.routes,
                  contributions: _deps.contributions,
                  onReport: _openQuickReport,
                  onEndTrip: _endTrip,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildIdleOverlay(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final queued = _deps.contributions.count(OutboxStatus.queued);

    return Stack(
      children: [
        Positioned(
          left: AppSpace.s16,
          right: AppSpace.s16,
          top: top + AppSpace.s12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                button: true,
                label: 'Tìm điểm đến',
                child: GestureDetector(
                  onTap: _openSearch,
                  child: Container(
                    height: 56,
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.s16),
                    decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      boxShadow: AppShadows.floating,
                    ),
                    child: Row(
                      children: [
                        const AppIcon(AppIcons.search, color: AppColors.brandPrimary),
                        const SizedBox(width: AppSpace.s12),
                        Expanded(
                          child: Text(
                            'Bạn muốn đi đâu?',
                            style: AppText.bodyStrong.copyWith(color: AppColors.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_trip.restoredOfferPending) ...[
                const SizedBox(height: AppSpace.s12),
                Container(
                  padding: const EdgeInsets.all(AppSpace.s12),
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    boxShadow: AppShadows.banner,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Còn chuyến đi chưa kết thúc',
                        style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Tiếp tục để bật lại GPS và cảnh báo trên tuyến đã lưu.',
                        style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                      ),
                      const SizedBox(height: AppSpace.s8),
                      Row(
                        children: [
                          Expanded(
                            child: AppButton(
                              label: 'Bỏ qua',
                              height: 44,
                              variant: AppButtonVariant.secondary,
                              onPressed: _trip.dismissRestoredOffer,
                            ),
                          ),
                          const SizedBox(width: AppSpace.s8),
                          Expanded(
                            child: AppButton(
                              label: 'Tiếp tục chuyến',
                              height: 44,
                              onPressed: () async {
                                await showBackgroundPermissionDialogIfNeeded(
                                  context,
                                  _deps.permissions,
                                );
                                if (mounted) await _trip.resumeRestoredTrip();
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              if (_trip.locationIssue case final issue?
                  when issue != LocationIssue.noFix && _trip.lastPosition == null) ...[
                const SizedBox(height: AppSpace.s8),
                AppBanner(
                  type: AppBannerType.warning,
                  message: issue == LocationIssue.servicesOff
                      ? 'Định vị trên máy đang tắt. Bật lên để thấy vị trí và đi từ chỗ bạn đứng.'
                      : 'App chưa có quyền vị trí. Cấp quyền để thấy vị trí của bạn.',
                  action: 'Mở cài đặt',
                  onAction: issue == LocationIssue.servicesOff
                      ? _deps.location.openLocationSettings
                      : _deps.permissions.openAppSettings,
                ),
              ],
              if (queued > 0) ...[
                const SizedBox(height: AppSpace.s8),
                AppBanner(
                  type: _deps.contributions.waitingForLogin
                      ? AppBannerType.warning
                      : AppBannerType.offline,
                  message: _deps.contributions.waitingForLogin
                      ? '$queued báo cáo chờ phiên đăng nhập để gửi.'
                      : '$queued báo cáo đang chờ mạng để gửi (D5).',
                  action: 'Thử gửi',
                  onAction: _deps.contributions.flush,
                ),
              ],
            ],
          ),
        ),
        Positioned(
          right: AppSpace.s16,
          bottom: MediaQuery.paddingOf(context).bottom + AppSpace.s24,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MapIconButton(
                icon: AppIcons.layers,
                semanticLabel: 'Kiểm tra tích hợp',
                onTap: _openDiagnostics,
              ),
              const SizedBox(height: AppSpace.s12),
              MapIconButton(
                icon: AppIcons.locate,
                semanticLabel: 'Về trung tâm bản đồ',
                onTap: () {
                  setState(() => _recenterToken++);
                  unawaited(_trip.refreshLocation());
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

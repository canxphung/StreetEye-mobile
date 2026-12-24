import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../app/app_dependencies.dart';
import '../../services/contributions/contribution.dart';
import '../../services/maps/map_models.dart';
import '../../services/radar/location_service.dart';
import '../../services/radar/permissions_service.dart';
import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_shadows.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_chip.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_toast.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../a_access/email_otp_sheet.dart';
import '../c_navigation/background_permission_dialog.dart';
import '../c_navigation/destination_search_screen.dart';
import '../c_navigation/navigation_overlay.dart';
import '../c_navigation/route_preview_panel.dart';
import '../c_navigation/trip_controller.dart';
import '../d_report/quick_report_controller.dart';
import '../d_report/quick_report_sheet.dart';
import '../d_report/session_expired_dialog.dart';
import '../e_review/trip_review_screen.dart';
import 'area_hazards_controller.dart';
import 'diagnostics_sheet.dart';
import 'hazard_cluster_sheet.dart';
import 'hazard_detail_modal.dart';
import 'map_status_overlays.dart';
import 'streeteye_map_view.dart';

/// B2 (`Sau · B2`) / A3 / A6 / B1 / B3 / B11: Main map screen hosting the
/// single shared [StreetEyeMapView] for B2, C2, and C3.
class MapHomeScreen extends StatefulWidget {
  const MapHomeScreen({super.key, required this.dependencies});

  final AppDependencies dependencies;

  @override
  State<MapHomeScreen> createState() => _MapHomeScreenState();
}

class _MapHomeScreenState extends State<MapHomeScreen> with WidgetsBindingObserver {
  int _recenterToken = 0;
  PlaceLocation? _lastSelectedDestination;
  AppPermissionStatus _permissionStatus = AppPermissionStatus.granted;
  bool _permissionChecked = false;
  bool _loadedAroundFix = false;

  AppDependencies get _deps => widget.dependencies;
  TripController get _trip => _deps.trip;
  AreaHazardsController get _areaHazards => _deps.areaHazards;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _permissionStatus = _deps.initialLocationStatus ?? AppPermissionStatus.granted;
    unawaited(_syncPermissionAndLoad());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncPermissionAndLoad());
    }
  }

  Future<void> _syncPermissionAndLoad() async {
    AppPermissionStatus status;
    try {
      status = await _deps.permissions.locationWhenInUseStatus();
    } on Exception {
      status = _permissionStatus;
    }
    if (!mounted) return;
    final changedToGranted =
        status == AppPermissionStatus.granted && _permissionStatus != AppPermissionStatus.granted;
    setState(() {
      _permissionStatus = status;
      _permissionChecked = true;
    });

    // Query nearby hazards immediately (B1) so a slow GPS fix cannot block the map for 12 s.
    if (!_loadedAroundFix && _areaHazards.allHazards.isEmpty) {
      final pos = _trip.lastPosition;
      final center = pos != null
          ? GeoPoint(latitude: pos.latitude, longitude: pos.longitude)
          : null;
      _loadedAroundFix = center != null;
      unawaited(_areaHazards.loadAround(center));
    }

    if (status == AppPermissionStatus.granted) {
      if (_trip.lastPosition == null || changedToGranted) {
        await _trip.refreshLocation();
      }
      if (!mounted) return;
      final pos = _trip.lastPosition;
      final center = pos != null
          ? GeoPoint(latitude: pos.latitude, longitude: pos.longitude)
          : null;
      if (center != null && (!_loadedAroundFix || changedToGranted)) {
        _loadedAroundFix = true;
        unawaited(_areaHazards.loadAround(center));
      }
    }
  }

  Future<void> _requestLocationFromBanner() async {
    final status = await _deps.permissions.requestLocationWhenInUse();
    if (!mounted) return;
    setState(() {
      _permissionStatus = status;
      _permissionChecked = true;
    });
    if (status == AppPermissionStatus.granted) {
      await _trip.refreshLocation();
      if (!mounted) return;
      final pos = _trip.lastPosition;
      final center = pos != null
          ? GeoPoint(latitude: pos.latitude, longitude: pos.longitude)
          : null;
      _loadedAroundFix = center != null;
      await _areaHazards.loadAround(center);
    }
  }

  void _reloadAreaHazards() {
    final pos = _trip.lastPosition;
    final center = pos != null
        ? GeoPoint(latitude: pos.latitude, longitude: pos.longitude)
        : null;
    unawaited(_areaHazards.loadAround(center));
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
      tripId: _trip.activeTripId,
      dataMode: _deps.config.dataMode,
      countdown: _deps.quickFlagTimeout,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => QuickReportSheet(
        controller: controller,
        onSavedDraft: _showSavedDraftToast,
        onRelogin: _handleReloginHint,
      ),
    );
  }

  /// D7: brief dark confirmation toast after D2 saves a weak-GPS report locally.
  void _showSavedDraftToast() {
    if (!mounted) return;
    showAppToast(
      context,
      type: AppToastType.saved,
      title: 'Đã lưu tạm · Chưa gửi',
      message: 'Xem lại sau chuyến đi để gửi.',
      duration: const Duration(seconds: 4),
    );
  }

  void _openSessionExpiredDialog() {
    final queued = _deps.contributions.count(OutboxStatus.queued);
    showDialog<void>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (dialogContext) => SessionExpiredDialog(
        queuedCount: queued,
        onRelogin: () {
          Navigator.of(dialogContext).pop();
          _handleReloginHint();
        },
        onLater: () => Navigator.of(dialogContext).pop(),
      ),
    );
  }

  Future<void> _handleReloginHint() async {
    final supabase = _deps.supabaseAuth;
    if (supabase != null) {
      final verified = await showEmailOtpSheet(
        context,
        client: SupabaseEmailOtpAdapter(supabase),
        queuedCount: _deps.contributions.count(OutboxStatus.queued),
        expectedOwnerId: _deps.contributions.activeUserId,
        isLinkingGuest: supabase.userId != null && supabase.isAnonymous,
      );
      if (!mounted || verified == null) return;
      final queued = _deps.contributions.count(OutboxStatus.queued);
      await _deps.contributions.flush();
      if (!mounted) return;
      // A10 (`136:5362`): confirm sign-in and queued report flush.
      showAppToast(
        context,
        type: AppToastType.saved,
        title: 'Đã đăng nhập',
        message: queued > 0
            ? 'Báo cáo bạn bấm lúc nãy đã được gửi'
            : 'Bạn đã sẵn sàng gửi báo cáo và xác thực',
      );
      return;
    }
    unawaited(_deps.contributions.flush());
    if (!mounted) return;
    showAppToast(
      context,
      type: AppToastType.info,
      title: 'Đang kiểm tra lại phiên đăng nhập',
      message: 'Cấu hình SUPABASE_URL và SUPABASE_PUBLISHABLE_KEY để đăng nhập email.',
    );
  }

  Future<void> _endTrip({bool openReview = true}) async {
    final summary = await _trip.endTrip();
    if (summary == null || !mounted) return;
    final bumpCount = _deps.contributions.pendingBumpsForTrip(summary.tripId).length;
    await _deps.contributions.saveTrip(
      TripRecord(
        id: summary.tripId,
        destinationName: summary.destinationName,
        routeSource: summary.routeSource.name,
        startedAt: summary.startedAt,
        endedAt: summary.endedAt,
        distanceMeters: summary.distanceMeters,
        bumpCount: bumpCount,
        reviewed: bumpCount == 0,
      ),
    );
    if (!mounted) return;
    if (!openReview) {
      _trip.finishReview();
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => TripReviewScreen(
          summary: summary,
          contributions: _deps.contributions,
          permissions: _deps.permissions,
          onDone: () {
            if (bumpCount > 0) {
              unawaited(_deps.contributions.markTripReviewed(summary.tripId));
            }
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
    final pos = _trip.lastPosition;
    final isPreview = _trip.phase == TripPhase.preview;
    final isSample = _trip.previewRoute?.source == MapRouteSource.sample;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => HazardDetailModal(
        hazard: h,
        contributions: _deps.contributions,
        dataMode: _deps.config.dataMode,
        distanceMeters: _trip.distanceTo(h.lat, h.lng),
        latitude: pos?.latitude,
        longitude: pos?.longitude,
        accuracyM: pos?.accuracy,
        previewOnly: isPreview,
        isSampleRoute: isSample,
        apiBaseUrl: _deps.config.apiBaseUrl,
      ),
    );
  }

  void _openHazardCluster(List<HazardPoint> cluster) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => HazardClusterSheet(
        hazards: cluster,
        distanceFor: (h) => _trip.distanceTo(h.lat, h.lng),
        onClose: () => Navigator.of(sheetContext).pop(),
        onSelect: (selected) {
          Navigator.of(sheetContext).pop();
          _openHazardDetail(selected);
        },
      ),
    );
  }

  /// C4 -> C23 / C15: submits a post-pass vote through the outbox and shows a brief toast.
  Future<void> _votePostPass(HazardPoint h, VerificationResult result) async {
    final pos = _trip.lastPosition;
    final eventId = newEventId();
    await _deps.contributions.enqueue(
      Contribution.verification(
        id: eventId,
        hazardId: h.id,
        result: result,
        dataMode: _deps.config.dataMode,
        latitude: pos?.latitude ?? h.lat,
        longitude: pos?.longitude ?? h.lng,
        accuracyM: pos?.accuracy,
        observedAt: DateTime.now().toUtc(),
      ),
    );
    if (!mounted) return;
    final item = _deps.contributions.itemById(eventId);
    final label = HazardCopy.forHazard(h).title;
    if (item?.status == OutboxStatus.sent) {
      showAppToast(
        context,
        type: AppToastType.success,
        title: 'Đã ghi nhận · cảm ơn bạn',
        message: '$label đã được cập nhật',
      );
    } else if (item?.status == OutboxStatus.rejected) {
      showAppToast(
        context,
        type: AppToastType.error,
        title: 'Chưa gửi được phiếu',
        message: 'Thử lại khi dừng xe.',
      );
    } else {
      showAppToast(
        context,
        type: AppToastType.offline,
        title: 'Đã lưu phiếu trên máy',
        message: 'Đang offline · sẽ tự gửi khi có mạng',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([
          _trip,
          _deps.routes,
          _deps.contributions,
          _areaHazards,
        ]),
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
          final hazards = isIdle ? _areaHazards.filteredHazards : _trip.visibleHazards;

          final noPermission = isIdle &&
              _permissionChecked &&
              _permissionStatus != AppPermissionStatus.granted;
          final areaEmpty = _areaHazards.allHazards.isEmpty;
          final showEmptyCard = isIdle &&
              !noPermission &&
              areaEmpty &&
              (_areaHazards.status == AreaHazardsStatus.offline ||
                  _areaHazards.status == AreaHazardsStatus.loaded);
          final attributionBottom = MediaQuery.paddingOf(context).bottom +
              (isIdle
                  ? AppSize.button +
                      AppSpace.s24 +
                      4 +
                      (noPermission ? 40 : 0) +
                      (showEmptyCard ? 188 : 0)
                  : (isActive ? 116 : AppSpace.s8));

          return Stack(
            fit: StackFit.expand,
            children: [
              StreetEyeMapView(
                tileStatus: _deps.mapService.tileStatus,
                routePoints: _trip.visibleRoutePoints,
                hazards: hazards,
                turnCue: isActive ? _trip.approachingCue : null,
                userPosition: userGeo,
                destination: destination,
                onHazardTap: _openHazardDetail,
                onClusterTap: _openHazardCluster,
                recenterToken: _recenterToken,
                tileUrlTemplate: _deps.config.tileUrlTemplate,
                attributionBottomOffset: attributionBottom,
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
                    clientConfig: _deps.clientConfig,
                  ),
                ),
              if (isActive)
                NavigationOverlay(
                  trip: _trip,
                  routes: _deps.routes,
                  contributions: _deps.contributions,
                  onReport: _openQuickReport,
                  onEndTrip: () => _endTrip(openReview: true),
                  onGoHomeFromArrival: () => _endTrip(openReview: false),
                  onVotePostPass: _votePostPass,
                  apiBaseUrl: _deps.config.apiBaseUrl,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildIdleOverlay(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final queued = _deps.contributions.count(OutboxStatus.queued);
    final isDemo = _deps.config.dataMode == 'demo';
    final noPermission = _permissionChecked && _permissionStatus != AppPermissionStatus.granted;
    final permanentlyDenied =
        _permissionChecked && _permissionStatus == AppPermissionStatus.permanentlyDenied;
    final areaEmpty = _areaHazards.allHazards.isEmpty;
    final showLoadingB1 = !noPermission &&
        areaEmpty &&
        _areaHazards.status == AreaHazardsStatus.loading;
    final showOfflineB3 = !noPermission &&
        areaEmpty &&
        _areaHazards.status == AreaHazardsStatus.offline;
    final showEmptyB11 = !noPermission &&
        areaEmpty &&
        _areaHazards.status == AreaHazardsStatus.loaded;

    return Stack(
      children: [
        if (showLoadingB1) MapLoadingOverlay(topOffset: top + 72),
        Positioned(
          left: AppSpace.s16,
          right: AppSpace.s16,
          top: top + AppSpace.s8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSearchBar(isDemo: isDemo),
              if (noPermission) ...[
                const SizedBox(height: AppSpace.s12),
                // A3 (denied) / A6 (permanently denied)
                AppBanner(
                  type: AppBannerType.info,
                  message: permanentlyDenied
                      ? 'Quyền vị trí đang bị chặn · chỉ xem được bản đồ'
                      : 'Chưa cấp quyền vị trí · chỉ xem được bản đồ',
                  action: permanentlyDenied ? 'Mở Cài đặt' : 'Cho phép',
                  onAction: permanentlyDenied
                      ? _deps.permissions.openAppSettings
                      : _requestLocationFromBanner,
                ),
              ] else if (!showLoadingB1 && !showOfflineB3 && !showEmptyB11) ...[
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final filter in HazardFilter.values) ...[
                        AppChip(
                          label: filter.label,
                          selected: _areaHazards.filter == filter,
                          onTap: () => _areaHazards.setFilter(filter),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Flexible(child: HazardLegendPill()),
                    if (!showLoadingB1 && !showOfflineB3 && !showEmptyB11) ...[
                      const SizedBox(width: AppSpace.s8),
                      MapIconButton(
                        icon: AppIcons.layers,
                        semanticLabel: 'Kiểm tra tích hợp',
                        onTap: _openDiagnostics,
                      ),
                    ],
                  ],
                ),
              ],
              if (showOfflineB3) ...[
                const SizedBox(height: AppSpace.s12),
                AppBanner(
                  type: AppBannerType.offline,
                  message: 'Đang offline · dùng dữ liệu đã tải',
                  action: 'Thử lại',
                  onAction: _reloadAreaHazards,
                ),
              ],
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
              if (!noPermission &&
                  _trip.locationIssue == LocationIssue.servicesOff &&
                  _trip.lastPosition == null) ...[
                const SizedBox(height: AppSpace.s8),
                AppBanner(
                  type: AppBannerType.warning,
                  message: 'Định vị trên máy đang tắt. Bật lên để thấy vị trí và đi từ chỗ bạn đứng.',
                  action: 'Mở cài đặt',
                  onAction: _deps.location.openLocationSettings,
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
                  action: _deps.contributions.waitingForLogin ? 'Xem' : 'Thử gửi',
                  onAction: _deps.contributions.waitingForLogin
                      ? _openSessionExpiredDialog
                      : _deps.contributions.flush,
                ),
              ],
            ],
          ),
        ),
        if (!noPermission && !showOfflineB3 && !showEmptyB11 && !showLoadingB1)
          Positioned(
            right: AppSpace.s16,
            bottom: bottom + AppSize.button + AppSpace.s24 + AppSpace.s12,
            child: MapIconButton(
              icon: AppIcons.locate,
              semanticLabel: 'Về trung tâm bản đồ',
              onTap: () {
                setState(() => _recenterToken++);
                unawaited(_trip.refreshLocation());
                _reloadAreaHazards();
              },
            ),
          ),
        Positioned(
          left: AppSpace.s16,
          right: AppSpace.s16,
          bottom: bottom + AppSpace.s16,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showOfflineB3) ...[
                const MapEmptyAreaCard(offline: true),
                const SizedBox(height: AppSpace.s16),
              ] else if (showEmptyB11) ...[
                const MapEmptyAreaCard(offline: false),
                const SizedBox(height: AppSpace.s16),
              ],
              if (noPermission) ...[
                _DisabledReasonPill(
                  text: permanentlyDenied
                      ? 'Bật lại: Cài đặt › StreetEye › Vị trí'
                      : 'Cần quyền vị trí để dẫn đường và báo cáo',
                ),
                const SizedBox(height: AppSpace.s12),
              ],
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      label: 'Bắt đầu đi',
                      icon: AppIcons.navigation,
                      onPressed: noPermission ? null : _openSearch,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppButton(
                      label: 'Báo nhanh',
                      variant: AppButtonVariant.danger,
                      icon: AppIcons.alert,
                      onPressed: noPermission ? null : _openQuickReport,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSearchBar({required bool isDemo}) {
    return Semantics(
      button: true,
      label: 'Tìm điểm đến',
      child: GestureDetector(
        onTap: _openSearch,
        child: Container(
          height: 52,
          padding: const EdgeInsets.only(left: AppSpace.s16, right: 10),
          decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.circular(16),
            boxShadow: AppShadows.floating,
          ),
          child: Row(
            children: [
              const AppIcon(AppIcons.search, size: 22, color: AppColors.textSecondary),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Text(
                  'Tìm điểm đến…',
                  style: AppText.body.copyWith(color: AppColors.textMuted),
                ),
              ),
              if (isDemo)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.statusPendingSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'DEMO',
                    style: AppText.caption.copyWith(color: AppColors.statusPending),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DisabledReasonPill extends StatelessWidget {
  const _DisabledReasonPill({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(12),
        boxShadow: AppShadows.low,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppIcon(AppIcons.locate, size: 16, color: AppColors.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

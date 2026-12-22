import 'package:material_ui/material_ui.dart';
import '../../services/maps/map_models.dart';
import '../../services/offline/route_snapshot.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_pill.dart';
import 'trip_controller.dart';

/// C2: Route preview panel overlaid on the shared map widget.
///
/// Canceling discards the in-memory preview without starting GPS, sensors, or cache.
class RoutePreviewPanel extends StatelessWidget {
  const RoutePreviewPanel({
    super.key,
    required this.trip,
    required this.onStart,
    required this.onRetry,
    required this.onCancel,
    this.clientConfig,
  });

  final TripController trip;
  final VoidCallback onStart;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

  /// Optional `/config` payload used for C17 coverage-polygon checks when provided by P5.
  final ClientConfig? clientConfig;

  @override
  Widget build(BuildContext context) {
    final route = trip.previewRoute;
    final snapshot = trip.previewSnapshot;
    final routeError = trip.previewRouteError;
    final snapshotError = trip.previewSnapshotError;

    return Container(
      padding: EdgeInsets.fromLTRB(
        AppSpace.s16,
        AppSpace.s16,
        AppSpace.s16,
        MediaQuery.paddingOf(context).bottom + AppSpace.s16,
      ),
      decoration: const BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        boxShadow: [BoxShadow(color: Color(0x290A1221), offset: Offset(0, -4), blurRadius: 20)],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (trip.isPreviewLoading && route == null) ...[
            const Row(
              children: [
                AppSpinner(size: 22, color: AppColors.brandPrimary),
                SizedBox(width: AppSpace.s12),
                Expanded(
                  child: Text(
                    'Đang tính tuyến xe máy...',
                    style: AppText.bodyStrong,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.s16),
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: 'Hủy',
                variant: AppButtonVariant.secondary,
                onPressed: onCancel,
              ),
            ),
          ] else if (routeError != null) ...[
            AppBanner(
              type: AppBannerType.error,
              message: 'Không tính được tuyến đường: $routeError',
            ),
            const SizedBox(height: AppSpace.s16),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Hủy',
                    variant: AppButtonVariant.secondary,
                    onPressed: onCancel,
                  ),
                ),
                const SizedBox(width: AppSpace.s8),
                Expanded(
                  child: AppButton(
                    label: 'Thử lại',
                    icon: AppIcons.refresh,
                    onPressed: onRetry,
                  ),
                ),
              ],
            ),
          ] else if (route != null) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    route.destination.name,
                    style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                  ),
                ),
                const SizedBox(width: AppSpace.s8),
                AppPill(
                  label: route.source.labelVi,
                  icon: route.source == MapRouteSource.sample ? AppIcons.map : AppIcons.navigation,
                  color: route.source == MapRouteSource.sample
                      ? AppColors.statusPending
                      : AppColors.brandPrimary,
                  background: route.source == MapRouteSource.sample
                      ? AppColors.statusPendingSoft
                      : AppColors.brandPrimarySoft,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.s4),
            Text(
              '${_formatDistance(route.distanceMeters)} · ~${_formatMinutes(route.durationSeconds)}'
              ' · ${route.maneuvers.length} mốc rẽ',
              style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpace.s12),
            if (trip.isPreviewLoading)
              const Row(
                children: [
                  AppSpinner(size: 16, color: AppColors.brandPrimary),
                  SizedBox(width: AppSpace.s8),
                  Expanded(
                    child: Text(
                      'Đang kiểm tra điểm nguy hiểm...',
                      style: AppText.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              )
            else if (snapshotError != null)
              AppBanner(
                type: AppBannerType.warning,
                message: 'Đã có tuyến nhưng chưa tải được dữ liệu cảnh báo ($snapshotError).',
                action: 'Thử lại',
                onAction: onRetry,
              )
            else if (snapshot != null) ...[
              if (_isOutsideCoverage(route, snapshot))
                const AppBanner(
                  type: AppBannerType.warning,
                  message: 'Chưa có dữ liệu cho tuyến này · vùng demo: ĐHQG, Quận 10, Bách Khoa.',
                )
              else
                AppBanner(
                  type: AppBannerType.info,
                  message: 'Tìm thấy ${snapshot.hazards.length} điểm nguy hiểm và '
                      '${snapshot.turnCues.length} mốc rẽ StreetEye.',
                ),
              if (snapshot.hazards.any((h) => h.type == 'flood')) ...[
                const SizedBox(height: AppSpace.s8),
                AppBanner(
                  type: AppBannerType.warning,
                  message: 'Tuyến đi qua '
                      '${snapshot.hazards.where((h) => h.type == 'flood').length} điểm ngập · '
                      'chú ý quan sát mặt đường.',
                ),
              ],
            ],
            const SizedBox(height: AppSpace.s16),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Hủy',
                    variant: AppButtonVariant.secondary,
                    onPressed: onCancel,
                  ),
                ),
                const SizedBox(width: AppSpace.s8),
                Expanded(
                  child: AppButton(
                    label: 'Bắt đầu đi',
                    icon: AppIcons.navigation,
                    onPressed: onStart,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  bool _isOutsideCoverage(PlannedRoute route, RouteSnapshot snapshot) {
    if (snapshot.covered == false) return true;
    if (route.destination.regionHint == 'outside') return true;
    final cfg = clientConfig;
    if (cfg != null && cfg.coverageRegions.isNotEmpty) {
      final anyCovered = route.points.any((p) => cfg.isPointCovered(p.latitude, p.longitude));
      if (!anyCovered) return true;
    }
    return false;
  }

  static String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  static String _formatMinutes(int seconds) {
    final mins = (seconds / 60).ceil().clamp(1, 999);
    return '$mins phút';
  }
}

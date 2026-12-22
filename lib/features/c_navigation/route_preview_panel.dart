import 'package:material_ui/material_ui.dart';
import '../../services/maps/map_models.dart';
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
  });

  final TripController trip;
  final VoidCallback onStart;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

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
                Text('Đang tính tuyến xe máy...', style: AppText.bodyStrong),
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
                  Text('Đang kiểm tra điểm nguy hiểm...', style: AppText.bodySmall),
                ],
              )
            else if (snapshotError != null)
              AppBanner(
                type: AppBannerType.warning,
                message: 'Đã có tuyến nhưng chưa tải được dữ liệu cảnh báo ($snapshotError).',
                action: 'Thử lại',
                onAction: onRetry,
              )
            else if (snapshot != null)
              AppBanner(
                type: AppBannerType.info,
                message: 'Tìm thấy ${snapshot.hazards.length} điểm nguy hiểm và '
                    '${snapshot.turnCues.length} mốc rẽ StreetEye.',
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

  static String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  static String _formatMinutes(int seconds) {
    final mins = (seconds / 60).ceil().clamp(1, 999);
    return '$mins phút';
  }
}

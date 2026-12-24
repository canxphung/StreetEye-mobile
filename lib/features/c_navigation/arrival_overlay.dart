import 'package:material_ui/material_ui.dart';

import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/turn_banner.dart';

/// C20: Arrival overlay shown when the rider comes within 30 m of or passes the destination.
///
/// Hands off cleanly to E1 post-ride review or back to B2 without forcing review.
class ArrivalOverlay extends StatelessWidget {
  const ArrivalOverlay({
    super.key,
    required this.destinationName,
    required this.startedAt,
    required this.endedAt,
    required this.distanceMeters,
    required this.bumpCount,
    required this.quickReportCount,
    required this.ending,
    required this.onReview,
    required this.onGoHome,
  });

  final String destinationName;
  final DateTime startedAt;
  final DateTime endedAt;
  final double distanceMeters;
  final int bumpCount;
  final int quickReportCount;
  final bool ending;
  final VoidCallback onReview;
  final VoidCallback onGoHome;

  @override
  Widget build(BuildContext context) {
    final startStr = _hhmm(startedAt.toLocal());
    final endStr = _hhmm(endedAt.toLocal());
    final distStr = _formatDistanceVi(distanceMeters);

    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: TurnBanner(
            icon: AppIcons.check,
            distance: 'Đã đến',
            instruction: destinationName,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(
              AppSpace.s20,
              10,
              AppSpace.s20,
              MediaQuery.paddingOf(context).bottom + AppSpace.s24,
            ),
            decoration: const BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              boxShadow: [
                BoxShadow(color: Color(0x290A1221), offset: Offset(0, -4), blurRadius: 20),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.borderDefault,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpace.s12),
                Text(
                  'Bạn đã đến nơi',
                  style: AppText.titleL.copyWith(color: AppColors.textPrimary),
                ),
                const SizedBox(height: AppSpace.s8),
                Text(
                  'Hôm nay · $startStr – $endStr · $distStr',
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpace.s12),
                Text(
                  'Đã ghi nhận $bumpCount lần xóc mạnh và $quickReportCount báo cáo nhanh. '
                  'Xem lại khi đã dừng xe để cảnh báo người đi sau.',
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpace.s16),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Xem lại chuyến đi',
                    loading: ending,
                    onPressed: ending ? null : onReview,
                  ),
                ),
                const SizedBox(height: AppSpace.s12),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Về bản đồ',
                    variant: AppButtonVariant.secondary,
                    onPressed: ending ? null : onGoHome,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static String _formatDistanceVi(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = (meters / 1000).toStringAsFixed(1).replaceAll('.', ',');
    return '$km km';
  }
}

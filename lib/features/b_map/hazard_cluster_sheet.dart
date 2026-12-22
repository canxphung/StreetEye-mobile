import 'package:material_ui/material_ui.dart';

import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/hazard_marker.dart' as ui;
import 'hazard_detail_modal.dart';

/// B15: Bottom sheet listing hazards that overlap on the same road segment.
class HazardClusterSheet extends StatelessWidget {
  const HazardClusterSheet({
    super.key,
    required this.hazards,
    required this.onSelect,
    required this.onClose,
    this.distanceFor,
  });

  final List<HazardPoint> hazards;
  final ValueChanged<HazardPoint> onSelect;
  final VoidCallback onClose;
  final double? Function(HazardPoint h)? distanceFor;

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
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
          const SizedBox(height: AppSpace.s16),
          Text(
            '${hazards.length} điểm gần nhau',
            style: AppText.titleL.copyWith(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 6),
          Text(
            'Các điểm quá gần nhau nên không tách được trên bản đồ. Chọn một điểm để xem chi tiết.',
            style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpace.s16),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: hazards.length,
              separatorBuilder: (_, _) => const SizedBox(height: AppSpace.s12),
              itemBuilder: (_, index) {
                final h = hazards[index];
                final copy = HazardCopy.forHazard(h);
                final dist = distanceFor?.call(h);
                final statusLabel = copy.verified ? 'Đang cảnh báo' : 'Chờ xác thực';
                final subtitle =
                    dist != null ? '$statusLabel · cách ${dist.round()} m' : statusLabel;
                return Material(
                  color: AppColors.bgCanvas,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => onSelect(h),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.s12,
                        vertical: AppSpace.s12,
                      ),
                      child: Row(
                        children: [
                          IgnorePointer(
                            child: ui.HazardMarker(
                              type: copy.uiType,
                              verified: copy.verified,
                            ),
                          ),
                          const SizedBox(width: AppSpace.s12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  copy.title,
                                  style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: AppSpace.s8),
                          const AppIcon(
                            AppIcons.chevronRight,
                            size: 20,
                            color: AppColors.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpace.s16),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              label: 'Quay lại bản đồ',
              variant: AppButtonVariant.secondary,
              onPressed: onClose,
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_shadows.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_icon.dart';

/// B1: Subtle veil, pin skeletons, and loading pill while B2 fetches nearby hazards.
class MapLoadingOverlay extends StatelessWidget {
  const MapLoadingOverlay({super.key, required this.topOffset});

  /// Vertical offset below the B2 search bar where chip skeletons sit.
  final double topOffset;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: AppColors.mapLand.withValues(alpha: 0.55)),
          const Align(alignment: Alignment(-0.72, -0.42), child: _PinSkeleton()),
          const Align(alignment: Alignment(0.28, -0.35), child: _PinSkeleton()),
          const Align(alignment: Alignment(-0.28, -0.09), child: _PinSkeleton()),
          const Align(alignment: Alignment(0.78, 0.02), child: _PinSkeleton()),
          const Align(alignment: Alignment(-0.52, 0.22), child: _PinSkeleton()),
          const Align(alignment: Alignment(0.48, 0.37), child: _PinSkeleton()),
          Positioned(
            left: AppSpace.s16,
            right: AppSpace.s16,
            top: topOffset,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: const [
                    _ChipSkeleton(width: 72),
                    SizedBox(width: AppSpace.s8),
                    _ChipSkeleton(width: 60),
                    SizedBox(width: AppSpace.s8),
                    _ChipSkeleton(width: 70),
                    SizedBox(width: AppSpace.s8),
                    _ChipSkeleton(width: 96),
                  ],
                ),
                const SizedBox(height: AppSpace.s16),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 16, 10),
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    boxShadow: AppShadows.floating,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const AppSpinner(size: 20, color: AppColors.brandPrimary),
                      const SizedBox(width: AppSpace.s8),
                      Flexible(
                        child: Text(
                          'Đang tải điểm nguy hiểm quanh bạn…',
                          style: AppText.label.copyWith(color: AppColors.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PinSkeleton extends StatelessWidget {
  const _PinSkeleton();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: const Color(0xFFE5E7EB),
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.bgSurface, width: 3),
      ),
    );
  }
}

class _ChipSkeleton extends StatelessWidget {
  const _ChipSkeleton({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: 36,
      decoration: BoxDecoration(
        color: AppColors.bgSurface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(18),
      ),
    );
  }
}

/// B3 / B11: Empty-area notice card placed above the B2 bottom action row.
///
/// Uses [offline] copy when offline (B3) and online empty-area copy otherwise (B11).
class MapEmptyAreaCard extends StatelessWidget {
  const MapEmptyAreaCard({super.key, required this.offline});

  final bool offline;

  @override
  Widget build(BuildContext context) {
    final title = offline ? 'Chưa có dữ liệu cảnh báo ở đây' : 'Chưa ai báo điểm nguy hiểm ở đây';
    final body = offline
        ? 'Bạn đang offline. Dữ liệu đã tải chưa có điểm nào ở đây – không có nghĩa là đường an toàn.'
        : 'Vẫn quan sát mặt đường khi đi. Thấy ổ gà, ngập hay công trình? Bấm Báo nhanh để cảnh báo người đi sau.';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.s20),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: AppShadows.floating,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.statusResolvedSoft,
              shape: BoxShape.circle,
            ),
            child: const AppIcon(
              AppIcons.shieldCheck,
              size: 26,
              color: AppColors.statusResolved,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: AppText.titleM.copyWith(color: AppColors.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Legend pill from `Sau · B2` (`156:7531`): solid dot = verified, dashed ring = pending.
class HazardLegendPill extends StatelessWidget {
  const HazardLegendPill({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: AppShadows.low,
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: AppColors.textSecondary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                'Đã xác thực',
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 10,
                height: 10,
                child: CustomPaint(painter: _DashedDotPainter()),
              ),
              const SizedBox(width: 5),
              Text(
                'Chờ xác thực',
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DashedDotPainter extends CustomPainter {
  const _DashedDotPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.textSecondary
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.width / 2 - 1,
    );
    const dashes = 8;
    const sweep = 2 * math.pi / dashes;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(rect, i * sweep, sweep * 0.55, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _DashedDotPainter oldDelegate) => false;
}

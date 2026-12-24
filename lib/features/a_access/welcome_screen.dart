import 'package:material_ui/material_ui.dart';

import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/brand_logo.dart';
import '../../ui/widgets/hazard_marker.dart';
import '../../ui/widgets/report_location.dart';

/// A1: First-launch welcome screen introducing StreetEye before A2.
///
/// Shown once on first launch; tapping "Bắt đầu" persists the flag in SQLite
/// via [onStart] so subsequent launches open straight into B2 (or A2 if denied).
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key, required this.onStart});

  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgSurface,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.s16,
            AppSpace.s8,
            AppSpace.s16,
            AppSpace.s16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _WelcomeIllustration(),
                      const SizedBox(height: AppSpace.s16),
                      const BrandLogo(),
                      const SizedBox(height: AppSpace.s16),
                      Text(
                        'Biết trước ổ gà, ngập nước trên đường bạn sắp đi',
                        style: AppText.titleL.copyWith(color: AppColors.textPrimary),
                      ),
                      const SizedBox(height: AppSpace.s16),
                      const _FeatureRow(
                        color: AppColors.hazardPothole,
                        icon: AppIcons.alert,
                        text: 'Cảnh báo bằng giọng nói trước khi tới điểm nguy hiểm',
                      ),
                      const SizedBox(height: AppSpace.s16),
                      const _FeatureRow(
                        color: AppColors.statusActive,
                        icon: AppIcons.flag,
                        text: 'Báo nhanh 1 chạm ngay khi đang chạy xe',
                      ),
                      const SizedBox(height: AppSpace.s16),
                      const _FeatureRow(
                        color: AppColors.brandPrimary,
                        icon: AppIcons.users,
                        text: 'Cộng đồng cùng xác thực – càng nhiều người càng chính xác',
                      ),
                      const SizedBox(height: AppSpace.s16),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: AppButton(
                  label: 'Bắt đầu',
                  onPressed: onStart,
                ),
              ),
              const SizedBox(height: AppSpace.s8),
              SizedBox(
                width: double.infinity,
                child: Text(
                  'Bản thử nghiệm · dữ liệu demo tại ĐHQG TP.HCM và Quận 10',
                  style: AppText.caption.copyWith(color: AppColors.textSecondary),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({
    required this.color,
    required this.icon,
    required this.text,
  });

  final Color color;
  final AppIcons icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          child: AppIcon(icon, size: 18, color: AppColors.textOnColor),
        ),
        const SizedBox(width: AppSpace.s12),
        Expanded(
          child: Text(
            text,
            style: AppText.body.copyWith(color: AppColors.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// Decorative map preview matching Figma `16:699`.
class _WelcomeIllustration extends StatelessWidget {
  const _WelcomeIllustration();

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        height: 260,
        width: double.infinity,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final cx = constraints.maxWidth / 2;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                const Positioned.fill(
                  child: CustomPaint(painter: _MiniMapPainter()),
                ),
                Positioned(
                  left: cx - 59 - 24,
                  top: 138,
                  child: const IgnorePointer(
                    child: HazardMarker(type: HazardType.pothole, verified: true),
                  ),
                ),
                Positioned(
                  left: cx + 53 - 24,
                  top: 208,
                  child: const IgnorePointer(
                    child: HazardMarker(type: HazardType.flood, verified: true),
                  ),
                ),
                Positioned(
                  left: cx + 93 - 24,
                  top: 208,
                  child: const IgnorePointer(
                    child: HazardMarker(type: HazardType.construction, verified: false),
                  ),
                ),
                Positioned(
                  left: cx - 59 - 28,
                  top: 200,
                  child: const IgnorePointer(child: UserLocationDot()),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _MiniMapPainter extends CustomPainter {
  const _MiniMapPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.mapLand);

    // Park & decorative blocks matching Figma A1.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.42, size.height * 0.25, size.width * 0.22, size.height * 0.62),
        const Radius.circular(10),
      ),
      Paint()..color = AppColors.mapPark,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.04, size.height * 0.36, size.width * 0.14, size.height * 0.36),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0xFFE3E7EC),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.80, size.height * 0.06, size.width * 0.16, size.height * 0.22),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0xFFE3E7EC),
    );

    final road = Paint()
      ..color = AppColors.mapRoad
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(Offset(0, size.height * 0.30), Offset(size.width, size.height * 0.26), road);
    canvas.drawLine(Offset(0, size.height * 0.86), Offset(size.width, size.height * 0.80), road);
    canvas.drawLine(Offset(size.width * 0.11, 0), Offset(size.width * 0.09, size.height), road);
    canvas.drawLine(Offset(size.width * 0.34, 0), Offset(size.width * 0.32, size.height), road);
    canvas.drawLine(Offset(size.width * 0.56, 0), Offset(size.width * 0.54, size.height), road);
    canvas.drawLine(Offset(size.width * 0.77, 0), Offset(size.width * 0.75, size.height), road);

    // Subtle route polyline from rider dot toward right edge.
    final cx = size.width / 2;
    final routePath = Path()
      ..moveTo(cx - 59, 260)
      ..lineTo(cx - 59, 232)
      ..lineTo(size.width + 8, 224);
    canvas.drawPath(
      routePath,
      Paint()
        ..color = AppColors.bgSurface
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      routePath,
      Paint()
        ..color = AppColors.brandRoute
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter oldDelegate) => false;
}

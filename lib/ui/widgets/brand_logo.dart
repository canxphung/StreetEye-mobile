import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// StreetEye app mark from Figma (`15:155`): eye overlooking a road lane.
class BrandLogoMark extends StatelessWidget {
  const BrandLogoMark({super.key, this.size = 64});

  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = size * (18 / 64);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.brandPrimary,
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: SvgPicture.asset(
        'assets/icons/brand_logo_mark.svg',
        width: size,
        height: size,
        excludeFromSemantics: true,
      ),
    );
  }
}

/// Brand mark paired with the "StreetEye" wordmark from Figma (`15:161`).
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.markSize = 44});

  final double markSize;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'StreetEye',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BrandLogoMark(size: markSize),
          const SizedBox(width: 12),
          Text.rich(
            TextSpan(
              style: AppText.display.copyWith(color: AppColors.textPrimary),
              children: const [
                TextSpan(text: 'Street'),
                TextSpan(text: 'Eye', style: TextStyle(color: AppColors.brandPrimary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

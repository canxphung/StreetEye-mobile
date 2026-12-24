import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'app_icon.dart';

/// The dark banner at the top of the navigation screen.
///
/// Shows the next maneuver. Add [photo] for a landmark photo card, or set
/// [noPhotoNote] when the turn has no landmark photo. Hide the photo while the
/// rider is fast or a hazard alert is showing. Set [urgent] for alerts at
/// 20 m or less: the banner turns red.
class TurnBanner extends StatelessWidget {
  const TurnBanner({
    super.key,
    required this.icon,
    required this.distance,
    required this.instruction,
    this.urgent = false,
    this.photo,
    this.photoHint,
    this.photoAttribution,
    this.noPhotoNote = false,
  });

  /// [AppIcons.turnRight], [AppIcons.turnLeft], [AppIcons.alert], [AppIcons.flood]…
  final AppIcons icon;

  /// For example "90 m".
  final String distance;

  /// For example "Rẽ phải vào Tô Hiến Thành".
  final String instruction;
  final bool urgent;

  /// Landmark photo, from the route data.
  final ImageProvider? photo;

  /// Text on the photo, such as "Rẽ ngay sau cây xăng bên phải".
  final String? photoHint;

  /// Credit for the photo, such as "© Mapillary".
  final String? photoAttribution;
  final bool noPhotoNote;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(16, top + 8, 16, 16),
        decoration: BoxDecoration(
          color: urgent ? AppColors.statusActive : AppColors.bgScrim,
          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
          boxShadow: const [BoxShadow(color: Color(0x400A1221), offset: Offset(0, 4), blurRadius: 16)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppIcon(icon, size: 44, color: AppColors.textOnColor),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(distance, style: AppText.display.copyWith(color: AppColors.textOnColor)),
                      Text(instruction, style: AppText.titleM.copyWith(color: AppColors.textOnColor)),
                    ],
                  ),
                ),
              ],
            ),
            if (photo != null) ...[const SizedBox(height: 14), _photoCard()],
            if (photo == null && noPhotoNote) ...[
              const SizedBox(height: 14),
              Opacity(
                opacity: 0.75,
                child: Row(
                  children: [
                    const AppIcon(AppIcons.image, size: 16, color: AppColors.textOnColor),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Chưa có ảnh mốc · dùng chỉ dẫn chữ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.bodyStrong.copyWith(color: AppColors.textOnColor),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _photoCard() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        height: 124,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(
              image: photo!,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                color: AppColors.textPrimary,
                alignment: Alignment.center,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppIcon(AppIcons.image, size: 16, color: AppColors.textOnColor),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Chưa có ảnh mốc · dùng chỉ dẫn chữ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.label.copyWith(color: AppColors.textOnColor),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (photoAttribution != null)
              Positioned(
                top: 10,
                right: 10,
                child: Text(
                  photoAttribution!,
                  style: AppText.caption.copyWith(
                    color: AppColors.textOnColor.withValues(alpha: 0.9),
                    shadows: const [Shadow(color: Color(0x99000000), offset: Offset(0, 1), blurRadius: 3)],
                  ),
                ),
              ),
            if (photoHint != null)
              Positioned(
                left: 10,
                top: 88,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.bgScrim.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppIcon(icon, size: 16, color: AppColors.textOnColor),
                      const SizedBox(width: 6),
                      Text(photoHint!, style: AppText.bodyStrong.copyWith(color: AppColors.textOnColor)),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

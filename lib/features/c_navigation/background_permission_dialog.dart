import 'package:material_ui/material_ui.dart';
import '../../services/radar/permissions_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';

/// C19: Optional background location & notification prompt shown only when
/// starting a trip. Declining still lets navigation run while the app is open (K01).
Future<void> showBackgroundPermissionDialogIfNeeded(
  BuildContext context,
  PermissionService permissions,
) async {
  final bgStatus = await permissions.locationAlwaysStatus();
  final notifStatus = await permissions.notificationStatus();
  if (bgStatus == AppPermissionStatus.granted && notifStatus == AppPermissionStatus.granted) {
    return;
  }
  if (!context.mounted) return;

  final shouldRequest = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (context) => AlertDialog(
      backgroundColor: AppColors.bgSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xl)),
      title: Row(
        children: [
          const AppIcon(AppIcons.shieldCheck, color: AppColors.brandPrimary),
          const SizedBox(width: AppSpace.s8),
          Expanded(
            child: Text(
              'Cảnh báo khi khóa màn hình?',
              style: AppText.titleM.copyWith(color: AppColors.textPrimary),
            ),
          ),
        ],
      ),
      content: Text(
        'Cho phép chạy nền và thông báo để StreetEye tiếp tục cảnh báo giọng nói khi bạn tắt màn hình. '
        'Nếu từ chối, ứng dụng vẫn dẫn đường bình thường khi đang mở.',
        style: AppText.body.copyWith(color: AppColors.textSecondary),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Chỉ khi mở app', style: AppText.bodyStrong.copyWith(color: AppColors.textSecondary)),
        ),
        AppButton(
          label: 'Cho phép',
          height: 44,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
    ),
  );

  if (shouldRequest == true) {
    if (bgStatus != AppPermissionStatus.granted) {
      await permissions.requestLocationAlways();
    }
    if (notifStatus != AppPermissionStatus.granted) {
      await permissions.requestNotification();
    }
  }
}

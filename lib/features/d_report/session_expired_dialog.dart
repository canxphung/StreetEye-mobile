import 'package:material_ui/material_ui.dart';

import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_shadows.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';

/// D4: Centered modal shown when the session expires while reports are queued.
///
/// Queued reports remain safely on device and upload only after the same
/// account signs back in.
class SessionExpiredDialog extends StatelessWidget {
  const SessionExpiredDialog({
    super.key,
    required this.queuedCount,
    required this.onRelogin,
    required this.onLater,
  });

  final int queuedCount;
  final VoidCallback onRelogin;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final count = queuedCount < 1 ? 1 : queuedCount;
    return Material(
      color: AppColors.bgScrim.withValues(alpha: 0.55),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.s24),
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxWidth: 342),
            padding: const EdgeInsets.all(AppSpace.s20),
            decoration: BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.circular(24),
              boxShadow: AppShadows.floating,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppColors.statusPendingSoft,
                    shape: BoxShape.circle,
                  ),
                  child: const AppIcon(
                    AppIcons.user,
                    size: 28,
                    color: AppColors.statusPending,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Phiên đăng nhập đã hết hạn',
                  style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                Text(
                  '$count báo cáo của bạn vẫn được lưu trên máy và sẽ tự gửi sau khi bạn đăng nhập lại.',
                  style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Đăng nhập lại',
                    onPressed: onRelogin,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Để sau',
                    variant: AppButtonVariant.secondary,
                    onPressed: onLater,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_shadows.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text.dart';
import 'app_icon.dart';

enum AppToastType {
  success(AppIcons.check, AppColors.statusResolved),
  saved(AppIcons.clock, AppColors.brandPrimary),
  offline(AppIcons.wifiOff, AppColors.statusPending),
  error(AppIcons.alert, AppColors.statusActive),
  info(AppIcons.shieldCheck, AppColors.brandPrimary);

  const AppToastType(this.icon, this.badge);
  final AppIcons icon;
  final Color badge;
}

/// Short feedback after an action. Use [showAppToast] to show it: it hides
/// itself after 3 seconds and never blocks touches, so it is safe while riding.
class AppToast extends StatelessWidget {
  const AppToast({super.key, required this.type, required this.title, this.message});

  final AppToastType type;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.s16, vertical: AppSpace.s12),
      decoration: BoxDecoration(
        color: AppColors.textPrimary,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        boxShadow: AppShadows.toast,
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: type.badge, shape: BoxShape.circle),
            child: AppIcon(type.icon, size: 18, color: AppColors.textOnColor),
          ),
          const SizedBox(width: AppSpace.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: AppText.bodyStrong.copyWith(color: AppColors.textOnColor)),
                if (message != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: AppText.caption.copyWith(color: AppColors.textOnColor.withValues(alpha: 0.8)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows an [AppToast] near the top of the screen for [duration].
void showAppToast(
  BuildContext context, {
  required AppToastType type,
  required String title,
  String? message,
  Duration duration = const Duration(seconds: 3),
}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => Positioned(
      left: AppSpace.screenMargin,
      right: AppSpace.screenMargin,
      top: MediaQuery.paddingOf(context).top + AppSpace.s16,
      child: IgnorePointer(
        child: Semantics(
          liveRegion: true,
          child: AppToast(type: type, title: title, message: message),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Timer(duration, () {
    if (entry.mounted) entry.remove();
  });
}

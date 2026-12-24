import 'package:material_ui/material_ui.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'app_icon.dart';

/// The four main tabs, in the order the bottom bar shows them.
enum AppTab {
  map('Bản đồ', AppIcons.map),
  trips('Chuyến đi', AppIcons.route),
  contributions('Đóng góp', AppIcons.flag),
  me('Tôi', AppIcons.user);

  const AppTab(this.label, this.icon);
  final String label;
  final AppIcons icon;
}

/// The bottom tab bar. The selected tab gets a soft blue pill behind its icon.
class AppBottomNav extends StatelessWidget {
  const AppBottomNav({super.key, required this.current, required this.onSelect});

  final AppTab current;
  final ValueChanged<AppTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.bgSurface,
        border: Border(top: BorderSide(color: AppColors.borderDefault)),
      ),
      padding: EdgeInsets.fromLTRB(8, 10, 8, bottomInset > 12 ? bottomInset : 12),
      child: Row(
        children: [for (final tab in AppTab.values) Expanded(child: _item(tab))],
      ),
    );
  }

  Widget _item(AppTab tab) {
    final selected = tab == current;
    final color = selected ? AppColors.brandPrimary : AppColors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: () => onSelect(tab),
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? AppColors.brandPrimarySoft : null,
                borderRadius: BorderRadius.circular(16),
              ),
              child: AppIcon(tab.icon, color: color),
            ),
            const SizedBox(height: 4),
            Text(
              tab.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

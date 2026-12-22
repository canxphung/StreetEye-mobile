import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../services/contributions/contribution.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/trip_status.dart';
import 'quick_report_controller.dart';

/// D1 -> D6 -> D3 / D5 modal sheet for 1-Tap Quick Flag.
///
/// Opens while C3 navigation keeps GPS and audio radar running underneath.
class QuickReportSheet extends StatefulWidget {
  const QuickReportSheet({super.key, required this.controller});

  final QuickReportController controller;

  @override
  State<QuickReportSheet> createState() => _QuickReportSheetState();
}

class _QuickReportSheetState extends State<QuickReportSheet> {
  Timer? _autoCloseTimer;
  bool _closed = false;

  QuickReportController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
  }

  void _onChanged() {
    if (_closed || !mounted) return;
    if (_c.phase == QuickReportPhase.cancelled) {
      _close();
      return;
    }
    if (_c.phase == QuickReportPhase.accepted && _autoCloseTimer == null) {
      // Give the rider a brief moment to see D3 receipt confirmation before returning to C3.
      _autoCloseTimer = Timer(const Duration(seconds: 2), _close);
    }
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _autoCloseTimer?.cancel();
    _c.removeListener(_onChanged);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        return Container(
          padding: EdgeInsets.fromLTRB(
            AppSpace.s20,
            AppSpace.s12,
            AppSpace.s20,
            MediaQuery.paddingOf(context).bottom + AppSpace.s20,
          ),
          decoration: const BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
            boxShadow: [BoxShadow(color: Color(0x290A1221), offset: Offset(0, -4), blurRadius: 20)],
          ),
          child: switch (_c.phase) {
            QuickReportPhase.choosing => _buildChooser(),
            QuickReportPhase.sending => _buildSending(),
            QuickReportPhase.accepted => _buildAccepted(),
            QuickReportPhase.waitingNetwork => _buildWaiting(
                title: 'D5 · Đang chờ mạng để gửi',
                detail: 'Báo cáo đã lưu cục bộ (mã ${_short(_c.capturedEventId)}) và sẽ tự gửi lại khi có mạng.',
              ),
            QuickReportPhase.waitingLogin => _buildWaiting(
                title: 'D5 · Chờ phiên đăng nhập để gửi',
                detail: 'Báo cáo đã lưu an toàn (mã ${_short(_c.capturedEventId)}). Kiểm tra cấu hình phiên khách hoặc đăng nhập lại.',
              ),
            QuickReportPhase.rejected => _buildRejected(),
            QuickReportPhase.invalidReceipt => _buildInvalidReceipt(),
            QuickReportPhase.cancelled => const SizedBox.shrink(),
          },
        );
      },
    );
  }

  Widget _buildHandle() => Center(
        child: Container(
          width: 40,
          height: 4,
          margin: const EdgeInsets.only(bottom: AppSpace.s16),
          decoration: BoxDecoration(
            color: AppColors.borderDefault,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      );

  Widget _buildChooser() {
    if (!_c.hasValidLocation) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHandle(),
          const AppBanner(
            type: AppBannerType.warning,
            message: 'Chưa có tọa độ GPS hợp lệ để gắn vào báo cáo. Hãy chờ GPS ổn định rồi thử lại.',
          ),
          const SizedBox(height: AppSpace.s16),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              label: 'Đóng',
              variant: AppButtonVariant.secondary,
              onPressed: _c.cancel,
            ),
          ),
        ],
      );
    }

    final timeStr = _c.capturedAt.toLocal().toIso8601String().substring(11, 19);
    final accStr = _c.capturedAccuracyM != null ? '±${_c.capturedAccuracyM!.round()} m' : 'chưa rõ';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHandle(),
        Row(
          children: [
            Expanded(
              child: Text(
                'Báo nhanh · loại nào?',
                style: AppText.display.copyWith(color: AppColors.textPrimary),
              ),
            ),
            Text(
              '${_c.remainingSeconds}s',
              style: AppText.titleL.copyWith(color: AppColors.statusActive),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.s8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: _c.remainingFraction,
            minHeight: 6,
            color: AppColors.statusActive,
            backgroundColor: AppColors.statusActiveSoft,
          ),
        ),
        const SizedBox(height: AppSpace.s8),
        Text(
          'Chốt vị trí lúc $timeStr (GPS $accStr) · tự gửi "Chưa rõ" khi hết giờ.',
          style: AppText.caption.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpace.s16),
        Row(
          children: [
            Expanded(
              child: _TypeTile(
                label: 'Ổ gà',
                icon: AppIcons.pothole,
                color: AppColors.hazardPothole,
                onTap: () => _c.choose(HazardType.pothole),
              ),
            ),
            const SizedBox(width: AppSpace.s12),
            Expanded(
              child: _TypeTile(
                label: 'Ngập',
                icon: AppIcons.flood,
                color: AppColors.hazardFlood,
                onTap: () => _c.choose(HazardType.flood),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.s12),
        Row(
          children: [
            Expanded(
              child: _TypeTile(
                label: 'Công trình',
                icon: AppIcons.construction,
                color: AppColors.hazardConstruction,
                onTap: () => _c.choose(HazardType.roadwork),
              ),
            ),
            const SizedBox(width: AppSpace.s12),
            Expanded(
              child: _TypeTile(
                label: 'Chưa rõ',
                icon: AppIcons.unknown,
                color: AppColors.hazardUnknown,
                onTap: () => _c.choose(HazardType.unknown),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.s16),
        SizedBox(
          width: double.infinity,
          child: AppButton(
            label: 'Hủy báo cáo',
            variant: AppButtonVariant.secondary,
            onPressed: _c.cancel,
          ),
        ),
      ],
    );
  }

  Widget _buildSending() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHandle(),
          Row(
            children: [
              const AppSpinner(size: 28, color: AppColors.brandPrimary),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('D6 · Đang gửi báo cáo...', style: AppText.titleM.copyWith(color: AppColors.textPrimary)),
                    const SizedBox(height: 2),
                    Text(
                      _c.timedOut ? 'Hết 4 giây · gửi dạng Chưa rõ loại' : 'event: ${_short(_c.capturedEventId)}',
                      style: AppText.caption.copyWith(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.s16),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              label: 'Đóng và để gửi nền',
              variant: AppButtonVariant.secondary,
              onPressed: _close,
            ),
          ),
        ],
      );

  Widget _buildAccepted() {
    final receipt = _c.receipt!;
    final reviewNote = receipt.needsReview
        ? 'Đã nhận (chờ duyệt) — chưa đồng nghĩa điểm đã được xác thực cộng đồng.'
        : (receipt.isIneligible
            ? 'Đã nhận (không đủ điều kiện cảnh báo: ${receipt.reasonCodes.join(", ")}).'
            : 'Biên nhận hợp lệ từ server.');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHandle(),
        TripStatus(
          type: TripStatusType.success,
          title: 'D3 · Đã nhận báo cáo',
          detail: '$reviewNote\nreport_id: ${receipt.reportId}\nevent_id: ${receipt.clientEventId}',
        ),
        const SizedBox(height: AppSpace.s16),
        SizedBox(
          width: double.infinity,
          child: AppButton(
            label: 'Về dẫn đường',
            onPressed: _close,
          ),
        ),
      ],
    );
  }

  Widget _buildWaiting({required String title, required String detail}) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHandle(),
          TripStatus(type: TripStatusType.info, title: title, detail: detail),
          const SizedBox(height: AppSpace.s16),
          SizedBox(
            width: double.infinity,
            child: AppButton(label: 'Về dẫn đường', onPressed: _close),
          ),
        ],
      );

  Widget _buildRejected() {
    final code = _c.rejectionCode ?? 'REJECTED';
    final message = code == 'OUTSIDE_PILOT'
        ? 'Điểm này nằm ngoài khu vực thử nghiệm (OUTSIDE_PILOT) nên không tự gửi lại.'
        : 'Server từ chối báo cáo ($code) nên không tự gửi lại.';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHandle(),
        AppBanner(type: AppBannerType.error, message: message),
        const SizedBox(height: AppSpace.s16),
        SizedBox(
          width: double.infinity,
          child: AppButton(label: 'Đóng', onPressed: _close),
        ),
      ],
    );
  }

  Widget _buildInvalidReceipt() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHandle(),
          const AppBanner(
            type: AppBannerType.warning,
            message: 'Phản hồi chưa có biên nhận hợp lệ khớp mã sự kiện. Chưa hiển thị trạng thái Đã nhận.',
          ),
          const SizedBox(height: AppSpace.s16),
          SizedBox(
            width: double.infinity,
            child: AppButton(label: 'Đóng', onPressed: _close),
          ),
        ],
      );

  static String _short(String id) => id.length > 8 ? '${id.substring(0, 8)}…' : id;
}

class _TypeTile extends StatelessWidget {
  const _TypeTile({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final AppIcons icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: AppColors.bgCanvas,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Container(
            height: 76,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.s12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: AppColors.borderDefault, width: 1.5),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  child: AppIcon(icon, size: 20, color: AppColors.textOnColor),
                ),
                const SizedBox(width: AppSpace.s8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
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

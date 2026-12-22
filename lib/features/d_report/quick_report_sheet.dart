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
import 'session_expired_dialog.dart';

/// D1 (`Sau · D1`) -> D2 / D6 -> D3 / D4 / D5 / D7 modal flow for 1-Tap Quick Flag.
///
/// Opens while C3 navigation keeps GPS and audio radar running underneath.
class QuickReportSheet extends StatefulWidget {
  const QuickReportSheet({
    super.key,
    required this.controller,
    this.onSavedDraft,
    this.onRelogin,
  });

  final QuickReportController controller;

  /// Fired after D2 saves a weak-GPS draft locally so the host screen can show D7.
  final VoidCallback? onSavedDraft;

  /// Triggered by D4's "Đăng nhập lại" button; defaults to closing the sheet.
  final VoidCallback? onRelogin;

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
    if (_c.phase == QuickReportPhase.savedDraft) {
      _close();
      widget.onSavedDraft?.call();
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
        final phase = _c.phase;
        if (phase == QuickReportPhase.choosing && _c.hasValidLocation) {
          return _buildChooserOverlay();
        }
        if (phase == QuickReportPhase.weakGps) {
          return _buildWeakGpsOverlay();
        }
        if (phase == QuickReportPhase.waitingLogin) {
          return SessionExpiredDialog(
            queuedCount: _c.queuedCount,
            onRelogin: () {
              final handler = widget.onRelogin;
              _close();
              handler?.call();
            },
            onLater: _close,
          );
        }
        if (phase == QuickReportPhase.cancelled || phase == QuickReportPhase.savedDraft) {
          return const SizedBox.shrink();
        }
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
          child: switch (phase) {
            QuickReportPhase.choosing => _buildNoLocationCard(),
            QuickReportPhase.sending => _buildSending(),
            QuickReportPhase.accepted => _buildAccepted(),
            QuickReportPhase.waitingNetwork => _buildWaiting(
                title: 'D5 · Đang chờ mạng để gửi',
                detail: 'Báo cáo đã lưu cục bộ (mã ${_short(_c.capturedEventId)}) và sẽ tự gửi lại khi có mạng.',
              ),
            QuickReportPhase.rejected => _buildRejected(),
            QuickReportPhase.invalidReceipt => _buildInvalidReceipt(),
            QuickReportPhase.weakGps ||
            QuickReportPhase.savedDraft ||
            QuickReportPhase.waitingLogin ||
            QuickReportPhase.cancelled =>
              const SizedBox.shrink(),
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

  /// `Sau · D1` (`156:7431`): high-contrast 2×2 cards on a dark scrim.
  Widget _buildChooserOverlay() {
    final timeStr = _c.capturedAt.toLocal().toIso8601String().substring(11, 19);
    return Material(
      color: AppColors.bgScrim.withValues(alpha: 0.78),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.s16,
            AppSpace.s16,
            AppSpace.s16,
            AppSpace.s24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                'Bạn thấy gì?',
                style: AppText.display.copyWith(color: AppColors.textOnColor),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  const AppIcon(AppIcons.check, size: 16, color: AppColors.statusResolved),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Đã ghi vị trí lúc bấm · $timeStr',
                      style: AppText.body.copyWith(color: AppColors.textOnColor),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.s20),
              Row(
                children: [
                  Expanded(
                    child: _TypeCard(
                      label: 'Ổ gà',
                      icon: AppIcons.pothole,
                      color: AppColors.hazardPothole,
                      onTap: () => _c.choose(HazardType.pothole),
                    ),
                  ),
                  const SizedBox(width: AppSpace.s12),
                  Expanded(
                    child: _TypeCard(
                      label: 'Ngập nước',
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
                    child: _TypeCard(
                      label: 'Công trình',
                      icon: AppIcons.construction,
                      color: AppColors.hazardConstruction,
                      onTap: () => _c.choose(HazardType.roadwork),
                    ),
                  ),
                  const SizedBox(width: AppSpace.s12),
                  Expanded(
                    child: _TypeCard(
                      label: 'Khác',
                      icon: AppIcons.unknown,
                      color: AppColors.hazardUnknown,
                      onTap: () => _c.choose(HazardType.unknown),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.s20),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: _c.remainingFraction,
                  minHeight: 6,
                  color: AppColors.textOnColor,
                  backgroundColor: AppColors.textOnColor.withValues(alpha: 0.2),
                ),
              ),
              const SizedBox(height: AppSpace.s8),
              Text(
                'Không chọn → tự gửi “Chưa rõ loại” sau ${_c.countdownSeconds} giây · sửa loại được ở cuối chuyến',
                style: AppText.body.copyWith(color: AppColors.textOnColor),
              ),
              const SizedBox(height: AppSpace.s20),
              SizedBox(
                width: double.infinity,
                child: AppButton(
                  label: 'Huỷ báo cáo',
                  icon: AppIcons.x,
                  variant: AppButtonVariant.secondary,
                  onPressed: _c.cancel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// D2 (`18:1819`): weak-GPS quick report saved locally for post-ride review.
  Widget _buildWeakGpsOverlay() {
    final accM = _c.capturedAccuracyM?.round() ?? 0;
    return Material(
      color: AppColors.bgScrim.withValues(alpha: 0.78),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.s16,
            AppSpace.s16,
            AppSpace.s16,
            AppSpace.s24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                'Lưu báo cáo để xem lại?',
                style: AppText.display.copyWith(color: AppColors.textOnColor),
              ),
              const SizedBox(height: 18),
              AppBanner(
                type: AppBannerType.warning,
                message: 'GPS yếu · Vị trí có thể lệch $accM m.',
              ),
              const SizedBox(height: 18),
              Text(
                'Báo cáo chỉ được gửi khi bạn xác nhận sau chuyến đi.',
                style: AppText.body.copyWith(color: AppColors.textOnColor),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: AppButton(
                  label: 'Lưu tạm trên máy',
                  icon: AppIcons.clock,
                  onPressed: _c.saveDraft,
                ),
              ),
              const SizedBox(height: AppSpace.s16),
              SizedBox(
                width: double.infinity,
                child: AppButton(
                  label: 'Huỷ báo cáo',
                  icon: AppIcons.x,
                  variant: AppButtonVariant.secondary,
                  onPressed: _c.cancel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNoLocationCard() => Column(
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

class _TypeCard extends StatelessWidget {
  const _TypeCard({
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
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.s16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  child: AppIcon(icon, size: 29, color: AppColors.textOnColor),
                ),
                const SizedBox(height: 10),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

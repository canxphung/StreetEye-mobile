import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_chip.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_top_bar.dart';

/// E4 (`161:8405`): Post-ride screen to reclassify sent `unknown` quick reports
/// (`PATCH /api/v1/reports/{id}` through the outbox) and confirm/delete
/// weak-GPS quick report drafts saved locally (D2).
class QuickReportsReviewScreen extends StatefulWidget {
  const QuickReportsReviewScreen({
    super.key,
    required this.contributions,
    this.reportIds = const [],
    this.draftBumps = const [],
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ContributionRepository contributions;

  /// Sent `report_id`s eligible for E4 inspection; if empty, shows every sent
  /// `unknown` report found in the local outbox.
  final List<String> reportIds;

  /// Local weak-GPS quick-report drafts (`peakG <= 0`).
  final List<BumpCandidate> draftBumps;
  final DateTime Function() _now;

  @override
  State<QuickReportsReviewScreen> createState() => _QuickReportsReviewScreenState();
}

class _QuickReportsReviewScreenState extends State<QuickReportsReviewScreen> {
  final Set<String> _busyIds = {};
  final Map<String, String> _selectedType = {};
  final Set<String> _handledDrafts = {};

  Future<void> _reclassify(String reportId, HazardType type) async {
    if (type == HazardType.unknown || _busyIds.contains(reportId)) return;
    setState(() {
      _busyIds.add(reportId);
      _selectedType[reportId] = type.name;
    });
    try {
      await widget.contributions.enqueue(
        Contribution.typeCorrection(
          reportId: reportId,
          hazardType: type,
          createdAt: widget._now(),
        ),
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(reportId));
    }
  }

  Future<void> _sendDraft(BumpCandidate bump) async {
    if (_busyIds.contains(bump.id)) return;
    setState(() => _busyIds.add(bump.id));
    try {
      await widget.contributions.confirmBump(bump.id);
      if (mounted) setState(() => _handledDrafts.add(bump.id));
    } finally {
      if (mounted) setState(() => _busyIds.remove(bump.id));
    }
  }

  Future<void> _deleteDraft(BumpCandidate bump) async {
    if (_busyIds.contains(bump.id)) return;
    setState(() => _busyIds.add(bump.id));
    try {
      await widget.contributions.dismissBump(bump.id);
      if (mounted) setState(() => _handledDrafts.add(bump.id));
    } finally {
      if (mounted) setState(() => _busyIds.remove(bump.id));
    }
  }

  List<(OutboxItem item, ReportReceipt receipt)> _unknownSentReports() {
    final filter = widget.reportIds.toSet();
    final out = <(OutboxItem, ReportReceipt)>[];
    for (final item in widget.contributions.items.reversed) {
      if (item.isVerification || item.isTypeCorrection || item.status != OutboxStatus.sent) {
        continue;
      }
      final receipt = ReportReceipt.tryParse(item.result, expectedClientEventId: item.id);
      if (receipt == null) continue;
      if (filter.isNotEmpty && !filter.contains(receipt.reportId)) continue;
      final hazardType = _payloadHazardType(item.payload);
      if (hazardType == 'unknown' || filter.contains(receipt.reportId)) {
        out.add((item, receipt));
      }
    }
    return out;
  }

  static String _payloadHazardType(String payload) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map && decoded['hazard_type'] is String) {
        return decoded['hazard_type'] as String;
      }
    } on FormatException {
      // Fall back to unknown.
    }
    return 'unknown';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: AppTopBar(
        title: 'Báo cáo nhanh trong chuyến',
        onBack: () => Navigator.of(context).pop(),
      ),
      body: ListenableBuilder(
        listenable: widget.contributions,
        builder: (context, _) {
          final sentUnknown = _unknownSentReports();
          final drafts = [
            for (final d in widget.draftBumps)
              if (!_handledDrafts.contains(d.id) &&
                  widget.contributions.pendingBumps.any((b) => b.id == d.id))
                d,
          ];
          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpace.s16),
                  children: [
                    Text(
                      'Kiểm tra lại báo cáo khi đã dừng xe.',
                      style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: AppSpace.s12),
                    if (sentUnknown.isEmpty && drafts.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(AppSpace.s24),
                        decoration: BoxDecoration(
                          color: AppColors.bgSurface,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                        ),
                        child: Text(
                          'Không còn báo cáo nhanh nào cần xem lại.',
                          style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    for (final (item, receipt) in sentUnknown) ...[
                      _buildUnknownCard(item, receipt),
                      const SizedBox(height: AppSpace.s12),
                    ],
                    for (final draft in drafts) ...[
                      _buildDraftCard(draft),
                      const SizedBox(height: AppSpace.s12),
                    ],
                  ],
                ),
              ),
              Container(
                padding: EdgeInsets.fromLTRB(
                  AppSpace.s16,
                  AppSpace.s12,
                  AppSpace.s16,
                  MediaQuery.paddingOf(context).bottom + AppSpace.s16,
                ),
                decoration: const BoxDecoration(
                  color: AppColors.bgSurface,
                  border: Border(top: BorderSide(color: AppColors.borderDefault)),
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Xong',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildUnknownCard(OutboxItem item, ReportReceipt receipt) {
    final correction = widget.contributions.latestTypeCorrectionForReport(receipt.reportId);
    final selected = _selectedType[receipt.reportId] ??
        (correction != null ? _payloadHazardType(correction.payload) : null);
    final hm = item.createdAt.toLocal().toIso8601String().substring(11, 16);
    final busy = _busyIds.contains(receipt.reportId);
    final locked = correction?.status == OutboxStatus.sent ||
        (correction?.status == OutboxStatus.rejected &&
            (correction?.result == 'EDIT_WINDOW_CLOSED' ||
                correction?.result == 'REPORT_ALREADY_CLASSIFIED'));

    String statusLine = 'Đã gửi · Chưa rõ loại';
    String helperNote = 'Chọn một loại để cập nhật báo cáo này (trong 30 phút sau khi gửi).';
    Color noteColor = AppColors.textSecondary;

    if (correction != null) {
      final typeLabel = _typeLabel(_payloadHazardType(correction.payload));
      switch (correction.status) {
        case OutboxStatus.sent:
          statusLine = 'Đã cập nhật thành $typeLabel';
          helperNote = 'Đã lưu thay đổi trên server.';
          noteColor = AppColors.statusResolved;
        case OutboxStatus.queued:
          statusLine = 'Chờ gửi cập nhật · $typeLabel';
          helperNote = 'Sẽ tự gửi lại khi có mạng.';
          noteColor = AppColors.statusPending;
        case OutboxStatus.rejected:
          statusLine = 'Chưa đổi được loại';
          helperNote = correction.result == 'EDIT_WINDOW_CLOSED'
              ? 'Đã quá hạn 30 phút để sửa loại báo cáo.'
              : (correction.result == 'REPORT_ALREADY_CLASSIFIED'
                  ? 'Báo cáo này đã được phân loại trước đó.'
                  : 'Lỗi (${correction.result ?? "HTTP"}). Thử lại sau.');
          noteColor = AppColors.statusActive;
      }
    }

    return Container(
      padding: const EdgeInsets.all(AppSpace.s16),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: AppColors.hazardUnknown,
                  shape: BoxShape.circle,
                ),
                child: const AppIcon(AppIcons.flag, size: 20, color: AppColors.textOnColor),
              ),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(hm, style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary)),
                    Text(statusLine, style: AppText.caption.copyWith(color: AppColors.textSecondary)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.s12),
          Text(
            'Bạn đã thấy gì?',
            style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
          ),
          const SizedBox(height: AppSpace.s8),
          Wrap(
            spacing: AppSpace.s8,
            runSpacing: AppSpace.s8,
            children: [
              for (final (type, label) in const [
                (HazardType.pothole, 'Ổ gà'),
                (HazardType.flood, 'Ngập'),
                (HazardType.roadwork, 'Công trình'),
              ])
                AppChip(
                  label: label,
                  selected: selected == type.name,
                  onTap: (busy || locked) ? null : () => _reclassify(receipt.reportId, type),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.s8),
          Text(helperNote, style: AppText.caption.copyWith(color: noteColor)),
        ],
      ),
    );
  }

  Widget _buildDraftCard(BumpCandidate draft) {
    final hm = draft.observedAt.toLocal().toIso8601String().substring(11, 16);
    final accM = draft.accuracyM?.round() ?? 0;
    final busy = _busyIds.contains(draft.id);
    return Container(
      padding: const EdgeInsets.all(AppSpace.s16),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: AppColors.textSecondary,
                  shape: BoxShape.circle,
                ),
                child: const AppIcon(AppIcons.locate, size: 20, color: AppColors.textOnColor),
              ),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(hm, style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary)),
                    Text(
                      'Chưa gửi vì GPS yếu. Vị trí có thể lệch $accM m.',
                      style: AppText.caption.copyWith(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.s12),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Xoá',
                  height: 44,
                  variant: AppButtonVariant.secondary,
                  onPressed: busy ? null : () => _deleteDraft(draft),
                ),
              ),
              const SizedBox(width: AppSpace.s8),
              Expanded(
                child: AppButton(
                  label: 'Gửi báo cáo',
                  height: 44,
                  onPressed: busy ? null : () => _sendDraft(draft),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _typeLabel(String type) => switch (type) {
        'pothole' => 'Ổ gà',
        'flood' => 'Ngập',
        'roadwork' => 'Công trình',
        _ => 'Chưa rõ loại',
      };
}

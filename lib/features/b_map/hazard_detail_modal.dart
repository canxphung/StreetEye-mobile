import 'package:material_ui/material_ui.dart';

import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../services/offline/streeteye_api.dart';
import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_status_badge.dart';
import '../../ui/widgets/app_toast.dart';
import '../../ui/widgets/hazard_detail_sheet.dart';
import '../../ui/widgets/hazard_marker.dart' as ui;

/// Copy mapping for B4, B5, B6, B7, B12, and B13 (type × verification status).
class HazardCopy {
  const HazardCopy({
    required this.uiType,
    required this.title,
    required this.question,
    required this.footnote,
    required this.status,
    required this.verified,
  });

  final ui.HazardType uiType;
  final String title;
  final String question;
  final String footnote;
  final HazardStatus status;
  final bool verified;

  static HazardCopy forHazard(HazardPoint h) {
    final verified = h.status == 'active' || (h.status == null && h.alertEligible);
    final status = verified ? HazardStatus.active : HazardStatus.pending;
    return switch (h.type) {
      'pothole' => HazardCopy(
          uiType: ui.HazardType.pothole,
          title: verified ? 'Ổ gà lớn giữa làn' : 'Ổ gà vừa được báo',
          question: 'Bạn vừa đi qua? Điểm này còn không?',
          footnote: verified
              ? 'Tự hết hạn sau 7 ngày nếu không ai xác nhận lại.'
              : 'Hạn bằng chứng: 7 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      'roadwork' => HazardCopy(
          uiType: ui.HazardType.construction,
          title: verified ? 'Công trình trên đường' : 'Rào chắn thi công',
          question: 'Bạn vừa đi qua? Công trình này còn không?',
          footnote: 'Hạn bằng chứng: 3 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      'flood' => HazardCopy(
          uiType: ui.HazardType.flood,
          title: verified ? 'Đoạn đường ngập' : 'Đoạn ngập vừa được báo',
          question: 'Bạn vừa đi qua? Đoạn này còn ngập không?',
          footnote: 'Hạn bằng chứng: 6 giờ từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      _ => HazardCopy(
          uiType: ui.HazardType.unknown,
          title: verified ? 'Sự cố trên đường' : 'Sự cố chưa rõ loại',
          question: 'Bạn vừa đi qua? Sự cố này còn không?',
          footnote: 'Hạn bằng chứng: 1 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
    };
  }
}

/// B4–B7, B12, B13 + B8–B10, B16: Outbox-backed hazard detail & vote modal.
///
/// Reflects vote status straight from [ContributionRepository] so offline votes
/// show B9 immediately, uploaded votes show B8 + B16 toast, and failed votes
/// stay retryable (B10).
class HazardDetailModal extends StatefulWidget {
  const HazardDetailModal({
    super.key,
    required this.hazard,
    required this.contributions,
    required this.dataMode,
    this.distanceMeters,
    this.latitude,
    this.longitude,
    this.accuracyM,
    this.previewOnly = false,
    this.isSampleRoute = false,
    this.apiBaseUrl = StreetEyeApi.defaultBaseUrl,
    this.now,
  });

  final HazardPoint hazard;
  final ContributionRepository contributions;
  final String dataMode;
  final double? distanceMeters;
  final double? latitude;
  final double? longitude;
  final double? accuracyM;

  /// C12–C14: hides vote buttons when previewing a pin on a C2 route.
  final bool previewOnly;
  final bool isSampleRoute;
  final String apiBaseUrl;
  final DateTime Function()? now;

  @override
  State<HazardDetailModal> createState() => _HazardDetailModalState();
}

class _HazardDetailModalState extends State<HazardDetailModal> {
  String? _activeVoteId;
  bool _enqueueInFlight = false;
  OutboxStatus? _lastToastStatus;

  @override
  void initState() {
    super.initState();
    widget.contributions.addListener(_onContributionsChanged);
  }

  void _onContributionsChanged() {
    if (!mounted) return;
    _maybeShowOutcomeToast();
    setState(() {});
  }

  @override
  void dispose() {
    widget.contributions.removeListener(_onContributionsChanged);
    super.dispose();
  }

  DateTime _now() => (widget.now ?? DateTime.now)();

  HazardVoteState _voteState() {
    final since = _now().toUtc().subtract(const Duration(hours: 24));
    final latest = widget.contributions.latestVerificationForHazard(
      widget.hazard.id,
      since: since,
    );
    if (latest == null) return HazardVoteState.idle;
    return switch (latest.status) {
      OutboxStatus.sent => HazardVoteState.sent,
      OutboxStatus.queued => widget.contributions.isSending
          ? HazardVoteState.sending
          : HazardVoteState.queuedOffline,
      OutboxStatus.rejected => HazardVoteState.failed,
    };
  }

  Future<void> _vote(VerificationResult result) async {
    final eventId = newEventId();
    _activeVoteId = eventId;
    _lastToastStatus = null;
    _enqueueInFlight = true;
    try {
      await widget.contributions.enqueue(
        Contribution.verification(
          id: eventId,
          hazardId: widget.hazard.id,
          result: result,
          dataMode: widget.dataMode,
          latitude: widget.latitude ?? widget.hazard.lat,
          longitude: widget.longitude ?? widget.hazard.lng,
          accuracyM: widget.accuracyM,
          observedAt: _now().toUtc(),
        ),
      );
    } finally {
      _enqueueInFlight = false;
    }
    if (!mounted) return;
    _maybeShowOutcomeToast();
  }

  void _maybeShowOutcomeToast() {
    final id = _activeVoteId;
    if (id == null || _enqueueInFlight || !mounted) return;
    final item = widget.contributions.itemById(id);
    if (item == null) return;
    if (item.status == OutboxStatus.queued && widget.contributions.isSending) return;
    if (_lastToastStatus == item.status) return;
    if (!WidgetsBinding.instance.isRootWidgetAttached) return;

    _lastToastStatus = item.status;
    switch (item.status) {
      case OutboxStatus.sent:
        // B16: confirmation toast
        showAppToast(
          context,
          type: AppToastType.success,
          title: 'Đã ghi nhận phiếu của bạn',
          message: 'Cảm ơn! Điểm này đã được cập nhật',
        );
      case OutboxStatus.queued:
        // B9: saved locally, waiting for network
        showAppToast(
          context,
          type: AppToastType.offline,
          title: 'Đã lưu phiếu trên máy',
          message: 'Đang offline · sẽ tự gửi khi có mạng',
        );
      case OutboxStatus.rejected:
        // B10: failed, allow retrying
        showAppToast(
          context,
          type: AppToastType.error,
          title: 'Chưa gửi được phiếu',
          message: 'Bấm lại Vẫn còn / Đã hết để thử lại',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.hazard;
    final copy = HazardCopy.forHazard(h);
    final subtitle = widget.distanceMeters != null
        ? 'Cách ${widget.distanceMeters!.round()} m'
        : 'Tọa độ ${h.lat.toStringAsFixed(4)}, ${h.lng.toStringAsFixed(4)}';
    final hasStats = h.confidenceScore != null || h.updatedAt != null;
    final score = (h.confidenceScore ?? (copy.verified ? 0.8 : 0.3)).clamp(0.0, 1.0);
    final confidenceLabel = score >= 0.7 ? 'Cao' : (score >= 0.4 ? 'Vừa' : 'Thấp');
    final (updated, updatedSuffix) = _relativeUpdated(h.updatedAt ?? h.lastObservedAt);
    final photoUrls = h.livePhotoUrls(apiBaseUrl: widget.apiBaseUrl, now: _now());
    final photoProviders = [for (final url in photoUrls) NetworkImage(url)];

    return ListenableBuilder(
      listenable: widget.contributions,
      builder: (context, _) {
        final voteState = _voteState();
        return HazardDetailSheet(
          type: copy.uiType,
          title: copy.title,
          subtitle: subtitle,
          status: copy.status,
          verified: copy.verified,
          showMarker: true,
          showStats: hasStats,
          previewMode: widget.previewOnly,
          previewNote: widget.isSampleRoute
              ? 'Dữ liệu minh họa · xem trước khi khởi hành'
              : 'Xem trước trên tuyến · xác thực sau khi đi qua',
          voteState: voteState,
          photos: photoProviders,
          onPhotoTap: photoUrls.isEmpty
              ? null
              : (index) => _openPhotoPreview(context, photoUrls[index], copy.title),
          confidenceLabel: confidenceLabel,
          confidence: score,
          confirmations: h.warningLabel == 'unverified' ? 'Chưa đủ' : 'Đã duyệt',
          confirmationsWindow: 'trên tuyến',
          updated: updated,
          updatedSuffix: updatedSuffix,
          question: copy.question,
          footnote: copy.footnote,
          onStillThere: widget.previewOnly ? null : () => _vote(VerificationResult.stillPresent),
          onGone: widget.previewOnly ? null : () => _vote(VerificationResult.cleared),
          onBackToMap: widget.previewOnly ? () => Navigator.of(context).pop() : null,
        );
      },
    );
  }

  /// C18 (`56:156`): Full-screen preview of an approved evidence photo before riding.
  void _openPhotoPreview(BuildContext context, String url, String title) {
    showDialog<void>(
      context: context,
      barrierColor: AppColors.bgScrim.withValues(alpha: 0.9),
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(AppSpace.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: Image.network(
                  url,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const ColoredBox(
                    color: AppColors.bgCanvas,
                    child: Center(
                      child: AppIcon(AppIcons.image, size: 32, color: AppColors.textMuted),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpace.s12),
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: 'Quay lại chi tiết',
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  (String, String) _relativeUpdated(DateTime? timestamp) {
    if (timestamp == null) return (widget.hazard.severity, 'mức độ');
    final diff = _now().toUtc().difference(timestamp.toUtc());
    if (diff.inMinutes < 1) return ('Vừa xong', 'cập nhật');
    if (diff.inMinutes < 60) return ('${diff.inMinutes} phút', 'trước');
    if (diff.inHours < 24) return ('${diff.inHours} giờ', 'trước');
    return ('${diff.inDays} ngày', 'trước');
  }
}

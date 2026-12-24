import 'package:material_ui/material_ui.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../services/radar/permissions_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_pill.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../../ui/widgets/bump_card.dart';
import '../c_navigation/trip_controller.dart';
import 'evidence_photo_screen.dart';
import 'quick_reports_review_screen.dart';

/// E1: Post-ride review screen showing bumps recorded strictly in [summary]'s trip.
///
/// No sensor bump is ever sent to the server until the rider confirms it here.
class TripReviewScreen extends StatefulWidget {
  const TripReviewScreen({
    super.key,
    required this.summary,
    required this.contributions,
    required this.onDone,
    this.permissions = const DevicePermissionService(),
  });

  final TripSummary summary;
  final ContributionRepository contributions;
  final VoidCallback onDone;
  final PermissionService permissions;

  @override
  State<TripReviewScreen> createState() => _TripReviewScreenState();
}

class _TripReviewScreenState extends State<TripReviewScreen> {
  late final List<BumpCandidate> _tripBumps;
  final Map<String, BumpCardState> _states = {};
  final Set<String> _busyIds = {};

  @override
  void initState() {
    super.initState();
    _tripBumps = List.of(widget.contributions.pendingBumpsForTrip(widget.summary.tripId));
    for (final b in _tripBumps) {
      _states[b.id] = BumpCardState.pending;
    }
  }

  Future<void> _confirm(BumpCandidate bump) async {
    if (_busyIds.contains(bump.id) || _states[bump.id] != BumpCardState.pending) return;
    setState(() => _busyIds.add(bump.id));
    try {
      await widget.contributions.confirmBump(bump.id);
      if (!mounted) return;
      setState(() => _states[bump.id] = BumpCardState.sent);
    } finally {
      if (mounted) setState(() => _busyIds.remove(bump.id));
    }
  }

  Future<void> _skip(BumpCandidate bump) async {
    if (_busyIds.contains(bump.id) || _states[bump.id] != BumpCardState.pending) return;
    setState(() => _busyIds.add(bump.id));
    try {
      await widget.contributions.dismissBump(bump.id);
      if (!mounted) return;
      setState(() => _states[bump.id] = BumpCardState.skipped);
    } finally {
      if (mounted) setState(() => _busyIds.remove(bump.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    final mins = s.duration.inMinutes.clamp(0, 999);
    final secs = s.duration.inSeconds % 60;
    final dist = s.distanceMeters < 1000
        ? '${s.distanceMeters.round()} m'
        : '${(s.distanceMeters / 1000).toStringAsFixed(1)} km';

    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: AppTopBar(title: 'Xem lại chuyến đi'),
      body: ListenableBuilder(
        listenable: widget.contributions,
        builder: (context, _) {
          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpace.s16),
                  children: [
                    Container(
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
                              Expanded(
                                child: Text(
                                  s.destinationName,
                                  style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                                ),
                              ),
                              AppPill(
                                label: s.routeSource.labelVi,
                                color: AppColors.textSecondary,
                                background: AppColors.bgCanvas,
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpace.s8),
                          Text(
                            '$dist · ${mins}p ${secs}s · ${_tripBumps.length} lần xóc cần xem lại',
                            style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.s16),
                    if (_tripBumps.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(AppSpace.s24),
                        decoration: BoxDecoration(
                          color: AppColors.bgSurface,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                        ),
                        child: Column(
                          children: [
                            const AppIcon(AppIcons.check, size: 32, color: AppColors.statusResolved),
                            const SizedBox(height: AppSpace.s12),
                            Text(
                              'Không ghi nhận lần xóc nào trong chuyến này.',
                              style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: AppSpace.s4),
                            Text(
                              'GPS, cảm biến và cache tuyến đã dừng sạch sẽ.',
                              style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    else ...[
                      const AppBanner(
                        type: AppBannerType.info,
                        message: 'Dữ liệu xóc chỉ rời khỏi máy sau khi bạn bấm "Là ổ gà".',
                      ),
                      const SizedBox(height: AppSpace.s12),
                      for (final bump in _tripBumps) ...[
                        BumpCard(
                          state: _states[bump.id] ?? BumpCardState.pending,
                          title: _bumpTitle(bump),
                          subtitle: _bumpSubtitle(bump),
                          note: _bumpNote(bump),
                          onConfirm: _busyIds.contains(bump.id) ? null : () => _confirm(bump),
                          onSkip: _busyIds.contains(bump.id) ? null : () => _skip(bump),
                        ),
                        if (_sentReceiptFor(bump) case final receipt?) ...[
                          const SizedBox(height: AppSpace.s8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: AppButton(
                              label: 'Thêm ảnh chứng cứ',
                              height: 44,
                              icon: AppIcons.camera,
                              variant: AppButtonVariant.secondary,
                              onPressed: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => EvidencePhotoScreen(
                                    reportId: receipt.reportId,
                                    hazardType: 'pothole',
                                    reportedAt: bump.observedAt,
                                    contributions: widget.contributions,
                                    permissions: widget.permissions,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpace.s12),
                      ],
                    ],
                    if (_hasQuickReportsToReview()) ...[
                      const SizedBox(height: AppSpace.s8),
                      SizedBox(
                        width: double.infinity,
                        child: AppButton(
                          label: 'Xem lại báo cáo nhanh',
                          height: 44,
                          icon: AppIcons.flag,
                          variant: AppButtonVariant.secondary,
                          onPressed: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => QuickReportsReviewScreen(
                                contributions: widget.contributions,
                                draftBumps: [for (final b in _tripBumps) if (b.peakG <= 0) b],
                              ),
                            ),
                          ),
                        ),
                      ),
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
                    label: 'Xong · về bản đồ',
                    onPressed: widget.onDone,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  ReportReceipt? _sentReceiptFor(BumpCandidate bump) {
    if (_states[bump.id] != BumpCardState.sent) return null;
    final item = widget.contributions.itemById(bump.id);
    if (item == null || item.status != OutboxStatus.sent) return null;
    return ReportReceipt.tryParse(item.result, expectedClientEventId: bump.id);
  }

  bool _hasQuickReportsToReview() {
    if (_tripBumps.any((b) => b.peakG <= 0)) return true;
    return widget.contributions.items.any(
      (i) =>
          !i.isVerification &&
          !i.isTypeCorrection &&
          i.status == OutboxStatus.sent &&
          i.payload.contains('"hazard_type":"unknown"') &&
          !i.createdAt.isBefore(widget.summary.startedAt),
    );
  }

  String _bumpTitle(BumpCandidate bump) {
    final t = bump.observedAt.toLocal().toIso8601String().substring(11, 19);
    if (bump.peakG <= 0) return '$t · Báo nhanh lưu tạm';
    return '$t · ${bump.peakG.toStringAsFixed(1)} g';
  }

  String _bumpSubtitle(BumpCandidate bump) {
    final speed = bump.speedKmh != null ? '${bump.speedKmh!.round()} km/h' : 'không rõ tốc độ';
    final acc = bump.accuracyM != null ? 'GPS ±${bump.accuracyM!.round()} m' : 'chưa rõ GPS';
    return '$speed · $acc';
  }

  String? _bumpNote(BumpCandidate bump) {
    if (_states[bump.id] != BumpCardState.sent) return null;
    final item = widget.contributions.itemById(bump.id);
    if (item == null) return 'Đang đưa vào hàng đợi...';
    switch (item.status) {
      case OutboxStatus.queued:
        return widget.contributions.waitingForLogin
            ? 'Đã xếp hàng — chờ phiên đăng nhập để gửi.'
            : 'Đã xếp hàng offline — sẽ tự gửi lại khi có mạng.';
      case OutboxStatus.sent:
        final receipt = ReportReceipt.tryParse(item.result, expectedClientEventId: bump.id);
        if (receipt == null) return 'Đã gửi, đang chờ đối chiếu biên nhận.';
        return receipt.needsReview
            ? 'Server đã nhận (chờ duyệt) · report_id: ${receipt.reportId}'
            : 'Server đã nhận · report_id: ${receipt.reportId}';
      case OutboxStatus.rejected:
        return 'Server từ chối (${item.result ?? "REJECTED"}) — không tự gửi lại.';
    }
  }
}

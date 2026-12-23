import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import '../../services/auth/api_session.dart';
import '../../services/auth/supabase_session_provider.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../services/offline/streeteye_api.dart';
import '../../services/radar/permissions_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_pill.dart';
import '../../ui/widgets/app_toast.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../a_access/email_otp_sheet.dart';
import '../e_review/evidence_photo_screen.dart';
import '../e_review/quick_reports_review_screen.dart';

enum _ContributionFilter { all, queued, failed }

class _ServerReportState {
  const _ServerReportState({
    required this.eligibility,
    required this.eligibleForAlert,
    this.hazardStatus,
    this.classification,
  });

  final String eligibility;
  final bool eligibleForAlert;
  final String? hazardStatus;
  final ReportClassification? classification;
}

/// F3 (`19:2481`) / F5 (`139:5790`): My contributions tab.
///
/// Built strictly from the local SQLite outbox and saved receipts, refreshing
/// sent report statuses individually via `GET /api/v1/reports/{id}` (no new
/// backend list endpoint). Shows F5 when no active account session exists.
class ContributionsTabScreen extends StatefulWidget {
  const ContributionsTabScreen({
    super.key,
    required this.contributions,
    required this.sessions,
    required this.api,
    this.supabaseAuth,
    this.permissions = const DevicePermissionService(),
    this.onLoginPressed,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ContributionRepository contributions;
  final SessionProvider sessions;
  final StreetEyeApi api;
  final SupabaseSessionProvider? supabaseAuth;
  final PermissionService permissions;
  final VoidCallback? onLoginPressed;
  final DateTime Function() _now;

  @override
  State<ContributionsTabScreen> createState() => _ContributionsTabScreenState();
}

class _ContributionsTabScreenState extends State<ContributionsTabScreen> {
  _ContributionFilter _filter = _ContributionFilter.all;
  bool _signedIn = false;
  bool _sessionChecked = false;
  bool _refreshing = false;
  String? _refreshError;
  final Map<String, _ServerReportState> _serverStates = {};

  @override
  void initState() {
    super.initState();
    _signedIn = widget.contributions.activeUserId != null;
    widget.contributions.addListener(_onRepoChanged);
    unawaited(_checkSession());
  }

  @override
  void dispose() {
    widget.contributions.removeListener(_onRepoChanged);
    super.dispose();
  }

  void _onRepoChanged() {
    if (!mounted) return;
    if (widget.contributions.activeUserId != null && !_signedIn) {
      setState(() {
        _signedIn = true;
        _sessionChecked = true;
      });
    } else if (widget.contributions.waitingForLogin && widget.contributions.activeUserId == null) {
      setState(() {
        _signedIn = false;
        _sessionChecked = true;
      });
    }
  }

  Future<void> _checkSession() async {
    ApiSession? session;
    try {
      session = await widget.sessions.current();
    } on Exception {
      session = null;
    }
    if (!mounted) return;
    setState(() {
      _signedIn = session != null;
      _sessionChecked = true;
    });
  }

  Future<void> _handleLogin() async {
    if (widget.onLoginPressed != null) {
      widget.onLoginPressed!();
      return;
    }
    final supabase = widget.supabaseAuth;
    if (supabase != null) {
      final verified = await showEmailOtpSheet(
        context,
        client: SupabaseEmailOtpAdapter(supabase),
        queuedCount: widget.contributions.count(OutboxStatus.queued),
        expectedOwnerId: widget.contributions.activeUserId,
        isLinkingGuest: supabase.userId != null && supabase.isAnonymous,
      );
      if (!mounted || verified == null) return;
      setState(() {
        _signedIn = true;
        _sessionChecked = true;
      });
      final queued = widget.contributions.count(OutboxStatus.queued);
      await widget.contributions.flush();
      if (!mounted) return;
      showAppToast(
        context,
        type: AppToastType.saved,
        title: 'Đã đăng nhập',
        message: queued > 0
            ? 'Báo cáo bạn bấm lúc nãy đã được gửi'
            : 'Đã sẵn sàng gửi và theo dõi đóng góp của bạn',
      );
      return;
    }
    final session = await widget.sessions.current(refresh: true);
    if (!mounted) return;
    if (session != null) {
      setState(() {
        _signedIn = true;
        _sessionChecked = true;
      });
      unawaited(widget.contributions.flush());
      return;
    }
    showAppToast(
      context,
      type: AppToastType.info,
      title: 'Chưa cấu hình đăng nhập',
      message: 'Kiểm tra SUPABASE_URL và SUPABASE_PUBLISHABLE_KEY.',
    );
  }

  Future<void> _refreshReports() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _refreshError = null;
    });
    try {
      final session = await widget.sessions.current();
      if (!mounted) return;
      if (session == null) {
        setState(() {
          _signedIn = false;
          _sessionChecked = true;
        });
        return;
      }

      var unauthorized = false;
      var failedCount = 0;
      for (final item in widget.contributions.items) {
        if (item.isVerification || item.isTypeCorrection || item.status != OutboxStatus.sent) {
          continue;
        }
        final receipt = ReportReceipt.tryParse(item.result, expectedClientEventId: item.id);
        if (receipt == null) continue;
        try {
          final res = await widget.api.getOwnReport(receipt.reportId, session.accessToken);
          final parsed = _parseServerState(res.data);
          if (parsed != null && mounted) {
            _serverStates[item.id] = parsed;
          }
        } on ApiException catch (e) {
          if (e.statusCode == 401) {
            unauthorized = true;
            break;
          }
          failedCount++;
        } on Exception {
          failedCount++;
        }
      }

      if (!mounted) return;
      setState(() {
        if (unauthorized) {
          _refreshError = 'Phiên đăng nhập đã hết hạn. Đăng nhập lại để cập nhật trạng thái.';
        } else if (failedCount > 0) {
          _refreshError = 'Chưa cập nhật được $failedCount báo cáo · đang hiện dữ liệu trên máy.';
        }
      });
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  static _ServerReportState? _parseServerState(Map<String, dynamic> body) {
    final receipt = body['receipt'];
    if (receipt is! Map) return null;
    final hazard = body['hazard'];
    String? hazardStatus;
    if (hazard is Map && hazard['status'] is String) {
      hazardStatus = hazard['status'] as String;
    } else if (body['hazard_status'] is String) {
      hazardStatus = body['hazard_status'] as String;
    }
    return _ServerReportState(
      eligibility: (receipt['eligibility'] as String?) ?? 'unknown',
      eligibleForAlert: receipt['eligible_for_alert'] == true,
      hazardStatus: hazardStatus,
      classification: ReportClassification.tryParse(body['classification']),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: AppTopBar(
        title: 'Đóng góp của tôi',
        trailing: _signedIn
            ? Semantics(
                button: true,
                label: 'Cập nhật trạng thái đóng góp',
                child: GestureDetector(
                  onTap: _refreshing ? null : _refreshReports,
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox.square(
                    dimension: AppSize.touchTarget,
                    child: Center(
                      child: _refreshing
                          ? const AppSpinner(size: 20, color: AppColors.brandPrimary)
                          : const AppIcon(
                              AppIcons.refresh,
                              size: 22,
                              color: AppColors.textPrimary,
                            ),
                    ),
                  ),
                ),
              )
            : null,
      ),
      body: ListenableBuilder(
        listenable: widget.contributions,
        builder: (context, _) {
          if (!_sessionChecked && !_signedIn) {
            return const Center(child: AppSpinner(size: 28, color: AppColors.brandPrimary));
          }
          if (!_signedIn) {
            return _buildLoginPromptF5();
          }
          return _buildListF3();
        },
      ),
    );
  }

  Widget _buildLoginPromptF5() {
    final localCount = widget.contributions.items.length;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.s24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - AppSpace.s24 * 2).clamp(0.0, double.infinity),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 80,
                  height: 80,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppColors.brandPrimarySoft,
                    shape: BoxShape.circle,
                  ),
                  child: const AppIcon(AppIcons.users, size: 32, color: AppColors.brandPrimary),
                ),
                const SizedBox(height: AppSpace.s20),
                Text(
                  'Đăng nhập để xem đóng góp',
                  style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpace.s8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: Text(
                    'Bạn vẫn xem bản đồ và nhận cảnh báo không cần tài khoản. Đăng nhập để báo cáo, xác thực và theo dõi đóng góp của mình.',
                    style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ),
                if (localCount > 0) ...[
                  const SizedBox(height: AppSpace.s12),
                  Text(
                    'Có $localCount mục đang lưu tạm trên máy.',
                    style: AppText.caption.copyWith(color: AppColors.statusPending),
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: AppSpace.s24),
                AppButton(
                  label: 'Đăng nhập',
                  onPressed: _handleLogin,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildListF3() {
    final allItems = [
      for (final i in widget.contributions.items.reversed)
        if (!i.isTypeCorrection) i,
    ];
    final queuedItems = [for (final i in allItems) if (i.status == OutboxStatus.queued) i];
    final failedItems = [for (final i in allItems) if (i.status == OutboxStatus.rejected) i];

    var sentReports = 0;
    var alertingCount = 0;
    var sentVerifications = 0;
    for (final item in allItems) {
      if (item.status != OutboxStatus.sent) continue;
      if (item.isVerification) {
        sentVerifications++;
        continue;
      }
      sentReports++;
      final server = _serverStates[item.id];
      final receipt = ReportReceipt.tryParse(item.result, expectedClientEventId: item.id);
      if (server != null) {
        if (server.eligibleForAlert ||
            server.hazardStatus == 'open' ||
            server.hazardStatus == 'active' ||
            server.hazardStatus == 'resolved' ||
            server.hazardStatus == 'cleared') {
          alertingCount++;
        }
      } else if (receipt?.eligibleForAlert == true) {
        alertingCount++;
      }
    }

    final visible = switch (_filter) {
      _ContributionFilter.all => allItems,
      _ContributionFilter.queued => queuedItems,
      _ContributionFilter.failed => failedItems,
    };

    return RefreshIndicator(
      onRefresh: _refreshReports,
      color: AppColors.brandPrimary,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(AppSpace.s16, AppSpace.s4, AppSpace.s16, AppSpace.s24),
        children: [
          Row(
            children: [
              Expanded(child: _statCard(sentReports, 'báo cáo đã gửi')),
              const SizedBox(width: AppSpace.s8),
              Expanded(child: _statCard(alertingCount, 'đang/đã cảnh báo')),
              const SizedBox(width: AppSpace.s8),
              Expanded(child: _statCard(sentVerifications, 'lượt xác thực')),
            ],
          ),
          const SizedBox(height: AppSpace.s16),
          _buildSegmentedTabs(queuedCount: queuedItems.length, failedCount: failedItems.length),
          if (_refreshError != null) ...[
            const SizedBox(height: AppSpace.s12),
            AppBanner(type: AppBannerType.warning, message: _refreshError!),
          ],
          const SizedBox(height: AppSpace.s12),
          if (visible.isEmpty)
            _buildFilterEmpty()
          else
            for (var i = 0; i < visible.length; i++) ...[
              _buildItemCard(visible[i]),
              if (i < visible.length - 1) const SizedBox(height: AppSpace.s12),
            ],
        ],
      ),
    );
  }

  Widget _statCard(int count, String label) {
    return Container(
      padding: const EdgeInsets.all(AppSpace.s12),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$count', style: AppText.titleL.copyWith(color: AppColors.brandPrimary)),
          const SizedBox(height: 2),
          Text(
            label,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentedTabs({required int queuedCount, required int failedCount}) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.borderDefault,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          _segmentButton(_ContributionFilter.all, 'Tất cả'),
          _segmentButton(_ContributionFilter.queued, 'Chờ gửi ($queuedCount)'),
          _segmentButton(_ContributionFilter.failed, 'Lỗi ($failedCount)'),
        ],
      ),
    );
  }

  Widget _segmentButton(_ContributionFilter filter, String label) {
    final active = _filter == filter;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        child: GestureDetector(
          onTap: () => setState(() => _filter = filter),
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 36,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: active ? AppColors.bgSurface : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(
                color: active ? AppColors.textPrimary : AppColors.textSecondary,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterEmpty() {
    final message = switch (_filter) {
      _ContributionFilter.all => 'Chưa có đóng góp nào trên máy này.',
      _ContributionFilter.queued => 'Không có báo cáo nào đang chờ gửi.',
      _ContributionFilter.failed => 'Không có báo cáo nào bị lỗi.',
    };
    return Container(
      padding: const EdgeInsets.all(AppSpace.s24),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Text(
        message,
        style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildItemCard(OutboxItem item) {
    final meta = _decodePayload(item.payload);
    final receipt = !item.isVerification && item.status == OutboxStatus.sent
        ? ReportReceipt.tryParse(item.result, expectedClientEventId: item.id)
        : null;
    final server = _serverStates[item.id];
    final localEdit =
        receipt != null ? widget.contributions.latestTypeCorrectionForReport(receipt.reportId) : null;
    final effectiveType = server?.classification?.hazardType ??
        (localEdit?.status == OutboxStatus.sent
            ? (_decodePayload(localEdit!.payload)['hazard_type'] as String?)
            : null) ??
        (meta['hazard_type'] as String?);
    final visual = _visualForItem(item, meta, overrideType: effectiveType);
    final statusBadge = _statusBadgeFor(item);
    final timeLabel = _formatTimestamp(item.createdAt, widget._now());
    final subtitleText = item.status == OutboxStatus.rejected && item.result != null
        ? '$timeLabel · ${item.result}'
        : timeLabel;
    final canEditType = receipt != null &&
        effectiveType == 'unknown' &&
        (server?.classification == null || server!.classification!.canEditAt(widget._now()));
    final photoCount = receipt != null ? widget.contributions.photosForReport(receipt.reportId).length : 0;

    return Container(
      padding: const EdgeInsets.all(AppSpace.s12),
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
                decoration: BoxDecoration(
                  color: visual.color,
                  shape: BoxShape.circle,
                ),
                child: AppIcon(visual.icon, size: 20, color: AppColors.textOnColor),
              ),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      visual.title,
                      style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: AppSpace.s8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          subtitleText,
                          style: AppText.caption.copyWith(color: AppColors.textSecondary),
                        ),
                        AppPill(
                          label: statusBadge.label,
                          icon: statusBadge.icon,
                          color: statusBadge.color,
                          background: statusBadge.background,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (receipt != null) ...[
            const SizedBox(height: AppSpace.s8),
            Wrap(
              spacing: AppSpace.s8,
              runSpacing: AppSpace.s8,
              children: [
                AppButton(
                  label: photoCount > 0 ? 'Ảnh ($photoCount)' : 'Thêm ảnh',
                  height: 40,
                  icon: AppIcons.camera,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => EvidencePhotoScreen(
                        reportId: receipt.reportId,
                        hazardType: effectiveType ?? 'unknown',
                        reportedAt: item.createdAt,
                        contributions: widget.contributions,
                        permissions: widget.permissions,
                      ),
                    ),
                  ),
                ),
                if (canEditType)
                  AppButton(
                    label: 'Sửa loại',
                    height: 40,
                    icon: AppIcons.flag,
                    variant: AppButtonVariant.secondary,
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => QuickReportsReviewScreen(
                          contributions: widget.contributions,
                          reportIds: [receipt.reportId],
                          now: widget._now,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  _ItemVisual _visualForItem(
    OutboxItem item,
    Map<String, Object?> meta, {
    String? overrideType,
  }) {
    if (item.isVerification) {
      final result = meta['result'];
      final suffix = result == 'cleared' ? 'Đã hết' : 'Vẫn còn';
      return _ItemVisual(
        title: 'Xác thực · $suffix',
        icon: AppIcons.shieldCheck,
        color: AppColors.brandPrimary,
      );
    }
    final type = overrideType ?? (meta['hazard_type'] as String?);
    final source = meta['source'] as String?;
    final sourceSuffix = switch (source) {
      'sensor_confirmed' => ' · Tự phát hiện',
      'manual' => ' · Báo nhanh',
      _ => '',
    };
    return switch (type) {
      'pothole' => _ItemVisual(
          title: 'Ổ gà$sourceSuffix',
          icon: AppIcons.pothole,
          color: AppColors.hazardPothole,
        ),
      'flood' => _ItemVisual(
          title: 'Ngập nước$sourceSuffix',
          icon: AppIcons.flood,
          color: AppColors.hazardFlood,
        ),
      'roadwork' => _ItemVisual(
          title: 'Công trình$sourceSuffix',
          icon: AppIcons.construction,
          color: AppColors.hazardConstruction,
        ),
      _ => _ItemVisual(
          title: 'Chưa rõ loại$sourceSuffix',
          icon: AppIcons.unknown,
          color: AppColors.hazardUnknown,
        ),
    };
  }

  _BadgeStyle _statusBadgeFor(OutboxItem item) {
    switch (item.status) {
      case OutboxStatus.queued:
        if (widget.contributions.waitingForLogin) {
          return const _BadgeStyle(
            label: 'Chờ đăng nhập',
            icon: AppIcons.clock,
            color: AppColors.statusPending,
            background: AppColors.statusPendingSoft,
          );
        }
        return const _BadgeStyle(
          label: 'Chờ gửi · offline',
          icon: AppIcons.wifiOff,
          color: AppColors.textSecondary,
          background: AppColors.bgCanvas,
        );
      case OutboxStatus.rejected:
        return const _BadgeStyle(
          label: 'Bị từ chối',
          icon: AppIcons.alert,
          color: AppColors.statusActive,
          background: AppColors.statusActiveSoft,
        );
      case OutboxStatus.sent:
        if (item.isVerification) {
          return const _BadgeStyle(
            label: 'Đã ghi nhận',
            icon: AppIcons.check,
            color: AppColors.statusResolved,
            background: AppColors.statusResolvedSoft,
          );
        }
        final server = _serverStates[item.id];
        if (server != null) {
          if (server.hazardStatus == 'resolved' || server.hazardStatus == 'cleared') {
            return const _BadgeStyle(
              label: 'Đã hết',
              icon: AppIcons.check,
              color: AppColors.statusResolved,
              background: AppColors.statusResolvedSoft,
            );
          }
          if (server.eligibleForAlert ||
              server.hazardStatus == 'open' ||
              server.hazardStatus == 'active') {
            return const _BadgeStyle(
              label: 'Đang cảnh báo',
              icon: AppIcons.alert,
              color: AppColors.statusActive,
              background: AppColors.statusActiveSoft,
            );
          }
          if (server.eligibility == 'needs_review') {
            return const _BadgeStyle(
              label: 'Chờ duyệt',
              icon: AppIcons.clock,
              color: AppColors.statusPending,
              background: AppColors.statusPendingSoft,
            );
          }
          if (server.eligibility == 'ineligible') {
            return const _BadgeStyle(
              label: 'Không đủ điều kiện',
              icon: AppIcons.clock,
              color: AppColors.textSecondary,
              background: AppColors.bgCanvas,
            );
          }
          return const _BadgeStyle(
            label: 'Chờ người khác xác nhận',
            icon: AppIcons.clock,
            color: AppColors.statusPending,
            background: AppColors.statusPendingSoft,
          );
        }
        final receipt = ReportReceipt.tryParse(item.result, expectedClientEventId: item.id);
        if (receipt == null) {
          return const _BadgeStyle(
            label: 'Đã gửi',
            icon: AppIcons.check,
            color: AppColors.statusResolved,
            background: AppColors.statusResolvedSoft,
          );
        }
        if (receipt.eligibleForAlert) {
          return const _BadgeStyle(
            label: 'Đang cảnh báo',
            icon: AppIcons.alert,
            color: AppColors.statusActive,
            background: AppColors.statusActiveSoft,
          );
        }
        if (receipt.needsReview) {
          return const _BadgeStyle(
            label: 'Chờ duyệt',
            icon: AppIcons.clock,
            color: AppColors.statusPending,
            background: AppColors.statusPendingSoft,
          );
        }
        if (receipt.isIneligible) {
          return const _BadgeStyle(
            label: 'Không đủ điều kiện',
            icon: AppIcons.clock,
            color: AppColors.textSecondary,
            background: AppColors.bgCanvas,
          );
        }
        return const _BadgeStyle(
          label: 'Chờ người khác xác nhận',
          icon: AppIcons.clock,
          color: AppColors.statusPending,
          background: AppColors.statusPendingSoft,
        );
    }
  }

  static Map<String, Object?> _decodePayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.cast<String, Object?>();
      }
    } on FormatException {
      // Ignore malformed payloads when rendering history.
    }
    return const {};
  }

  static String _formatTimestamp(DateTime utc, DateTime now) {
    final local = utc.toLocal();
    final localNow = now.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    final today = DateTime(localNow.year, localNow.month, localNow.day);
    final diff = today.difference(day).inDays;
    final hm = '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    if (diff == 0) return 'Hôm nay $hm';
    if (diff == 1) return 'Hôm qua $hm';
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    return '$d/$m';
  }
}

class _ItemVisual {
  const _ItemVisual({
    required this.title,
    required this.icon,
    required this.color,
  });

  final String title;
  final AppIcons icon;
  final Color color;
}

class _BadgeStyle {
  const _BadgeStyle({
    required this.label,
    required this.icon,
    required this.color,
    required this.background,
  });

  final String label;
  final AppIcons icon;
  final Color color;
  final Color background;
}

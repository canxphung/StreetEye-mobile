import 'package:material_ui/material_ui.dart';
import '../../app/app_dependencies.dart';
import '../../services/contributions/contribution.dart';
import '../../services/offline/streeteye_api.dart';
import '../../services/telemetry/diagnostics_log.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_pill.dart';
import '../../ui/widgets/app_text_field.dart';

/// On-device M05 / T05 / K04 verification sheet.
///
/// Allows reading a saved report (`GET /api/v1/reports/{report_id}`), replaying
/// the exact frozen payload for an outbox item to verify `Idempotency-Replayed: true`,
/// inspecting sanitized `X-Request-Id` records, and checking backend readiness.
/// Never displays access tokens or API keys.
class DiagnosticsSheet extends StatefulWidget {
  const DiagnosticsSheet({super.key, required this.dependencies});

  final AppDependencies dependencies;

  @override
  State<DiagnosticsSheet> createState() => _DiagnosticsSheetState();
}

class _DiagnosticsSheetState extends State<DiagnosticsSheet> {
  final _reportIdController = TextEditingController();
  String? _statusMessage;
  bool _busy = false;

  AppDependencies get _deps => widget.dependencies;

  @override
  void dispose() {
    _reportIdController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String> Function() action) async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final msg = await action();
      if (mounted) setState(() => _statusMessage = msg);
    } on Exception catch (e) {
      if (mounted) setState(() => _statusMessage = 'Lỗi: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String> _checkReady() async {
    final info = await _deps.adminApi.checkHealthReady();
    return 'Readiness HTTP ${info.statusCode}: ${info.status} (db: ${info.database})\n'
        'Revision: ${info.serverRevision ?? "n/a"}\n'
        'X-Request-Id: ${info.requestId ?? "n/a"}';
  }

  Future<String> _fetchConfig() async {
    final res = await _deps.adminApi.getConfig();
    _deps.routes.routeLimits = res.data.limits;
    return 'Config HTTP ${res.statusCode} (policy ${res.data.policyVersion})\n'
        'Tối đa ${res.data.limits.maxRoutePoints} điểm, '
        '${res.data.limits.maxManeuvers} mốc rẽ, '
        'đếm ngược ${res.data.experimental.quickFlagTimeoutSeconds}s\n'
        'X-Request-Id: ${res.requestId ?? "n/a"}';
  }

  Future<String> _checkMe() async {
    final session = await _deps.sessionProvider.current();
    if (session == null) {
      return 'Chưa có phiên đăng nhập/khách. Kiểm tra SUPABASE_URL & SUPABASE_PUBLISHABLE_KEY hoặc STREETEYE_ACCESS_TOKEN.';
    }
    final res = await _deps.adminApi.getMe(session.accessToken);
    return 'GET /me HTTP ${res.statusCode}\n'
        'contributor_id: ${res.data.contributorId}\n'
        'role: ${res.data.role}, disabled: ${res.data.disabled}\n'
        'X-Request-Id: ${res.requestId ?? "n/a"}';
  }

  Future<String> _readReport() async {
    final id = _reportIdController.text.trim();
    if (id.isEmpty) return 'Nhập report_id trước khi đọc.';
    final session = await _deps.sessionProvider.current();
    if (session == null) return 'Chưa có phiên để đọc báo cáo.';
    final res = await _deps.adminApi.getOwnReport(id, session.accessToken);
    final receipt = res.data['receipt'] as Map?;
    final obs = res.data['observation'] as Map?;
    return 'GET report HTTP ${res.statusCode}\n'
        'receipt.report_id: ${receipt?['report_id']}\n'
        'observation.client_event_id: ${obs?['client_event_id']}\n'
        'eligibility: ${receipt?['eligibility']}\n'
        'X-Request-Id: ${res.requestId ?? "n/a"}';
  }

  Future<String> _replay(OutboxItem item) async {
    final ContributionResponse? res = await _deps.contributions.replayItem(item.id);
    if (res == null) return 'Không thể phát lại (chưa có phiên hoặc khác tài khoản chủ).';
    final parsed = ReportReceipt.tryParse(res.body, expectedClientEventId: item.id);
    return 'Replay HTTP ${res.statusCode}\n'
        'Idempotency-Replayed: ${res.replayed}\n'
        'report_id: ${parsed?.reportId ?? "n/a"}\n'
        'client_event_id: ${item.id}\n'
        'X-Request-Id: ${res.requestId ?? "n/a"}';
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scrollController) => ListenableBuilder(
        listenable: Listenable.merge([_deps.contributions, _deps.diagnostics, _deps.routes]),
        builder: (context, _) {
          final items = _deps.contributions.items.reversed.take(10).toList();
          final logs = _deps.diagnostics.entries.take(15).toList();
          final authLabel = _deps.supabaseAuth != null
              ? 'Supabase (${_deps.supabaseAuth!.status.name})'
              : (_deps.config.devAccessToken.isNotEmpty ? 'Debug JWT cố định' : 'Chưa cấu hình');

          return Container(
            decoration: const BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
            ),
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.all(AppSpace.s16),
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.borderDefault,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpace.s12),
                Text('Kiểm tra tích hợp (M05 / T05)', style: AppText.titleM.copyWith(color: AppColors.textPrimary)),
                const SizedBox(height: AppSpace.s4),
                Text(
                  'API: ${_deps.config.apiBaseUrl}\n'
                  'data_mode: ${_deps.config.dataMode} · Phiên: $authLabel\n'
                  'Revision gần nhất: ${_deps.diagnostics.lastServerRevision ?? "chưa có"}\n'
                  'Nguồn bản đồ: ${_deps.mapService.source.labelVi}',
                  style: AppText.caption.copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpace.s12),
                if (_statusMessage != null) ...[
                  AppBanner(
                    type: AppBannerType.info,
                    message: _statusMessage!,
                  ),
                  const SizedBox(height: AppSpace.s12),
                ],
                Wrap(
                  spacing: AppSpace.s8,
                  runSpacing: AppSpace.s8,
                  children: [
                    AppButton(
                      label: 'Health',
                      height: 44,
                      variant: AppButtonVariant.secondary,
                      onPressed: _busy ? null : () => _run(_checkReady),
                    ),
                    AppButton(
                      label: 'Config',
                      height: 44,
                      variant: AppButtonVariant.secondary,
                      onPressed: _busy ? null : () => _run(_fetchConfig),
                    ),
                    AppButton(
                      label: '/me',
                      height: 44,
                      variant: AppButtonVariant.secondary,
                      onPressed: _busy ? null : () => _run(_checkMe),
                    ),
                    AppButton(
                      label: 'Gửi hàng đợi',
                      height: 44,
                      onPressed: _busy ? null : () => _run(() async {
                        await _deps.contributions.flush();
                        return 'Hàng đợi: ${_deps.contributions.count(OutboxStatus.queued)} chờ, '
                            '${_deps.contributions.count(OutboxStatus.sent)} đã gửi, '
                            '${_deps.contributions.count(OutboxStatus.rejected)} từ chối.';
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.s16),
                AppTextField(
                  label: 'Đọc báo cáo theo report_id (M05)',
                  controller: _reportIdController,
                  hint: 'Dán report_id nhận được từ M04',
                ),
                const SizedBox(height: AppSpace.s8),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Gọi GET /api/v1/reports/{report_id}',
                    height: 44,
                    onPressed: _busy ? null : () => _run(_readReport),
                  ),
                ),
                const SizedBox(height: AppSpace.s16),
                Text('Hàng đợi gần đây (${_deps.contributions.items.length})', style: AppText.label),
                const SizedBox(height: AppSpace.s8),
                if (items.isEmpty)
                  Text('Chưa có báo cáo nào trong outbox.', style: AppText.caption.copyWith(color: AppColors.textMuted))
                else
                  for (final item in items) _outboxCard(item),
                const SizedBox(height: AppSpace.s16),
                Text('Nhật ký HTTP ẩn danh', style: AppText.label),
                const SizedBox(height: AppSpace.s8),
                if (logs.isEmpty)
                  Text('Chưa ghi nhận request nào.', style: AppText.caption.copyWith(color: AppColors.textMuted))
                else
                  for (final e in logs) _logRow(e),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _outboxCard(OutboxItem item) {
    final receipt = item.status == OutboxStatus.sent
        ? ReportReceipt.tryParse(item.result, expectedClientEventId: item.id)
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpace.s8),
      padding: const EdgeInsets.all(AppSpace.s12),
      decoration: BoxDecoration(
        color: AppColors.bgCanvas,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'event: ${item.id}',
                  style: AppText.caption.copyWith(color: AppColors.textPrimary),
                ),
              ),
              AppPill(
                label: item.status.name,
                color: switch (item.status) {
                  OutboxStatus.sent => AppColors.statusResolved,
                  OutboxStatus.queued => AppColors.statusPending,
                  OutboxStatus.rejected => AppColors.statusActive,
                },
                background: switch (item.status) {
                  OutboxStatus.sent => AppColors.statusResolvedSoft,
                  OutboxStatus.queued => AppColors.statusPendingSoft,
                  OutboxStatus.rejected => AppColors.statusActiveSoft,
                },
              ),
            ],
          ),
          if (receipt != null) ...[
            const SizedBox(height: 4),
            Text(
              'report_id: ${receipt.reportId} (${receipt.eligibility})',
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
          ],
          if (item.status == OutboxStatus.rejected && item.result != null) ...[
            const SizedBox(height: 4),
            Text('Mã lỗi: ${item.result}', style: AppText.caption.copyWith(color: AppColors.statusActive)),
          ],
          const SizedBox(height: AppSpace.s8),
          Wrap(
            spacing: AppSpace.s8,
            children: [
              if (receipt != null)
                AppButton(
                  label: 'Điền report_id',
                  height: 40,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _reportIdController.text = receipt.reportId,
                ),
              if (item.status == OutboxStatus.sent)
                AppButton(
                  label: 'Phát lại (T05)',
                  height: 40,
                  variant: AppButtonVariant.secondary,
                  onPressed: _busy ? null : () => _run(() => _replay(item)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _logRow(DiagnosticEvent e) {
    final time = e.timestamp.toLocal().toIso8601String().substring(11, 19);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        '$time · ${e.method} ${e.path} → ${e.statusCode ?? "?"}'
        '${e.replayed ? " [REPLAY]" : ""}'
        '${e.errorCode != null ? " [${e.errorCode}]" : ""}'
        '\n  req=${e.requestId ?? "n/a"}'
        '${e.reportId != null ? " · report=${e.reportId}" : ""}',
        style: AppText.caption.copyWith(color: AppColors.textSecondary),
      ),
    );
  }
}

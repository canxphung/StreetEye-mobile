import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../app/app_dependencies.dart';
import '../../services/contributions/contribution.dart';
import '../../services/radar/permissions_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_list_row.dart';
import '../../ui/widgets/app_toast.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../a_access/email_otp_sheet.dart';
import '../b_map/diagnostics_sheet.dart';

/// F4 (`19:2641`): Settings, alert/voice toggles, permission shortcuts, account,
/// and diagnostics shortcut.
class MeTabScreen extends StatefulWidget {
  const MeTabScreen({super.key, required this.dependencies});

  final AppDependencies dependencies;

  @override
  State<MeTabScreen> createState() => _MeTabScreenState();
}

class _MeTabScreenState extends State<MeTabScreen> with WidgetsBindingObserver {
  static const _distanceOptions = [80, 100, 150];

  AppPermissionStatus _locationStatus = AppPermissionStatus.denied;
  AppPermissionStatus _backgroundStatus = AppPermissionStatus.denied;
  AppPermissionStatus _cameraStatus = AppPermissionStatus.denied;
  AppPermissionStatus _notificationStatus = AppPermissionStatus.denied;

  AppDependencies get _deps => widget.dependencies;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshPermissions());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPermissions());
    }
  }

  Future<void> _refreshPermissions() async {
    try {
      final results = await Future.wait([
        _deps.permissions.locationWhenInUseStatus(),
        _deps.permissions.locationAlwaysStatus(),
        _deps.permissions.cameraStatus(),
        _deps.permissions.notificationStatus(),
      ]);
      if (!mounted) return;
      setState(() {
        _locationStatus = results[0];
        _backgroundStatus = results[1];
        _cameraStatus = results[2];
        _notificationStatus = results[3];
      });
    } on Exception {
      // Keep last known permission snapshot when platform channels fail.
    }
  }

  Future<void> _handlePermissionTap({
    required AppPermissionStatus current,
    required Future<AppPermissionStatus> Function() request,
  }) async {
    if (current == AppPermissionStatus.denied) {
      try {
        await request();
      } on Exception {
        // Fall through to refresh.
      }
      await _refreshPermissions();
      return;
    }
    await _deps.permissions.openAppSettings();
  }

  Future<void> _setVoiceEnabled(bool enabled) async {
    _deps.trip.setAudioMuted(!enabled);
    try {
      await _deps.prefs.setVoiceEnabled(enabled);
    } on Exception {
      // Keep in-memory setting live even if disk write fails.
    }
  }

  Future<void> _pickAlertDistance() async {
    final current = _deps.trip.alertDistanceMeters.round();
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.s16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Khoảng cách cảnh báo',
                style: AppText.titleM.copyWith(color: AppColors.textPrimary),
              ),
              const SizedBox(height: AppSpace.s8),
              for (final meters in _distanceOptions)
                Semantics(
                  button: true,
                  selected: meters == current,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    onTap: () => Navigator.of(sheetContext).pop(meters),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.s12,
                        vertical: AppSpace.s12,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$meters m',
                              style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                            ),
                          ),
                          if (meters == current)
                            const AppIcon(
                              AppIcons.check,
                              size: 20,
                              color: AppColors.brandPrimary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    _deps.trip.setAlertDistanceMeters(chosen.toDouble());
    try {
      await _deps.prefs.setAlertDistanceMeters(chosen);
    } on Exception {
      // Keep in-memory setting live even if disk write fails.
    }
  }

  Future<void> _setAutoBumpDetect(bool enabled) async {
    _deps.trip.setAutoBumpDetect(enabled);
    try {
      await _deps.prefs.setAutoBumpDetect(enabled);
    } on Exception {
      // Keep in-memory setting live even if disk write fails.
    }
  }

  void _openDiagnostics() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DiagnosticsSheet(dependencies: _deps),
    );
  }

  Future<void> _openEmailLogin() async {
    final supabase = _deps.supabaseAuth;
    if (supabase == null) return;
    final verified = await showEmailOtpSheet(
      context,
      client: SupabaseEmailOtpAdapter(supabase),
      queuedCount: _deps.contributions.count(OutboxStatus.queued),
      expectedOwnerId: _deps.contributions.activeUserId,
      isLinkingGuest: supabase.userId != null && supabase.isAnonymous,
    );
    if (!mounted || verified == null) return;
    final queued = _deps.contributions.count(OutboxStatus.queued);
    await _deps.contributions.flush();
    if (!mounted) return;
    showAppToast(
      context,
      type: AppToastType.saved,
      title: 'Đã đăng nhập',
      message: queued > 0
          ? 'Báo cáo bạn bấm lúc nãy đã được gửi'
          : 'Email đã được gắn với tài khoản StreetEye của bạn',
    );
  }

  Future<void> _confirmSignOut() async {
    final supabase = _deps.supabaseAuth;
    if (supabase == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Đăng xuất tài khoản?'),
        content: const Text(
          'Các báo cáo chưa gửi vẫn nằm trên máy nhưng cần đăng nhập lại đúng tài khoản này để gửi tiếp.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Huỷ'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Đăng xuất',
              style: TextStyle(color: AppColors.statusActive),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await supabase.signOutAndClear();
    unawaited(_deps.contributions.flush());
    if (!mounted) return;
    showAppToast(
      context,
      type: AppToastType.info,
      title: 'Đã đăng xuất',
      message: 'Bạn vẫn xem bản đồ và nhận cảnh báo bình thường.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      _deps.trip,
      _deps.contributions,
      if (_deps.supabaseAuth != null) _deps.supabaseAuth!,
    ];
    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: const AppTopBar(title: 'Tôi'),
      body: ListenableBuilder(
        listenable: Listenable.merge(listenables),
        builder: (context, _) {
          final userId = _deps.supabaseAuth?.userId ?? _deps.contributions.activeUserId;
          final linkedEmail = _deps.supabaseAuth?.email;
          final isAnon = _deps.supabaseAuth?.isAnonymous ?? true;
          final signedIn = userId != null && !_deps.contributions.waitingForLogin;
          final initials = linkedEmail != null && linkedEmail.isNotEmpty
              ? linkedEmail.substring(0, linkedEmail.length >= 2 ? 2 : 1).toUpperCase()
              : (signedIn ? 'SE' : 'KH');
          final accountTitle = linkedEmail != null && linkedEmail.isNotEmpty
              ? linkedEmail
              : (_deps.supabaseAuth != null
                  ? (signedIn ? 'Tài khoản khách' : 'Chưa đăng nhập')
                  : (signedIn ? 'Đóng góp viên' : 'Chưa đăng nhập'));
          final accountSubtitle = userId != null
              ? 'ID: ${_shortId(userId)} · data_mode: ${_deps.config.dataMode}'
              : 'Xem bản đồ không cần tài khoản';

          return ListView(
            padding: const EdgeInsets.fromLTRB(AppSpace.s16, AppSpace.s4, AppSpace.s16, AppSpace.s24),
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpace.s16),
                decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: AppColors.brandPrimary,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        initials,
                        style: AppText.titleM.copyWith(color: AppColors.textOnColor),
                      ),
                    ),
                    const SizedBox(width: AppSpace.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            accountTitle,
                            style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            accountSubtitle,
                            style: AppText.caption.copyWith(color: AppColors.textSecondary),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.s16),
              _sectionLabel('Cảnh báo khi lái xe'),
              const SizedBox(height: AppSpace.s8),
              _cardGroup([
                AppListRow.toggle(
                  icon: AppIcons.volume,
                  title: 'Cảnh báo bằng giọng nói',
                  subtitle: 'Đọc to khi sắp tới điểm nguy hiểm',
                  toggled: !_deps.trip.audioMuted,
                  onToggle: _setVoiceEnabled,
                ),
                AppListRow.value(
                  icon: AppIcons.alert,
                  title: 'Khoảng cách cảnh báo',
                  value: '${_deps.trip.alertDistanceMeters.round()} m',
                  onTap: _pickAlertDistance,
                ),
                AppListRow.toggle(
                  icon: AppIcons.activity,
                  title: 'Tự phát hiện xóc mạnh',
                  subtitle: 'Gợi ý báo cáo sau chuyến',
                  toggled: _deps.trip.autoBumpDetect,
                  onToggle: _setAutoBumpDetect,
                ),
              ]),
              const SizedBox(height: AppSpace.s16),
              _sectionLabel('Quyền truy cập'),
              const SizedBox(height: AppSpace.s8),
              _cardGroup([
                _permissionRow(
                  icon: AppIcons.locate,
                  title: 'Vị trí',
                  status: _locationStatus,
                  grantedLabel: 'Khi dùng app',
                  onTap: () => _handlePermissionTap(
                    current: _locationStatus,
                    request: _deps.permissions.requestLocationWhenInUse,
                  ),
                ),
                _permissionRow(
                  icon: AppIcons.navigation,
                  title: 'Vị trí nền',
                  status: _backgroundStatus,
                  grantedLabel: 'Luôn cho phép',
                  onTap: () => _handlePermissionTap(
                    current: _backgroundStatus,
                    request: _deps.permissions.requestLocationAlways,
                  ),
                ),
                _permissionRow(
                  icon: AppIcons.camera,
                  title: 'Camera',
                  status: _cameraStatus,
                  grantedLabel: 'Đã cho phép',
                  onTap: () => _handlePermissionTap(
                    current: _cameraStatus,
                    request: _deps.permissions.requestCamera,
                  ),
                ),
                _permissionRow(
                  icon: AppIcons.volume,
                  title: 'Thông báo',
                  status: _notificationStatus,
                  grantedLabel: 'Đã cho phép',
                  onTap: () => _handlePermissionTap(
                    current: _notificationStatus,
                    request: _deps.permissions.requestNotification,
                  ),
                ),
              ]),
              const SizedBox(height: AppSpace.s16),
              _sectionLabel('Hệ thống'),
              const SizedBox(height: AppSpace.s8),
              _cardGroup([
                if (_deps.supabaseAuth != null && (isAnon || !signedIn))
                  AppListRow.chevron(
                    icon: AppIcons.users,
                    title: signedIn ? 'Liên kết email' : 'Đăng nhập bằng email',
                    subtitle: 'Giữ nguyên các đóng góp cũ bằng mã 6 số',
                    onTap: _openEmailLogin,
                  ),
                AppListRow.chevron(
                  icon: AppIcons.layers,
                  title: 'Kiểm tra tích hợp',
                  subtitle: 'Nhật ký HTTP, outbox, M05 / T05',
                  onTap: _openDiagnostics,
                ),
              ]),
              if (_deps.supabaseAuth != null && userId != null) ...[
                const SizedBox(height: AppSpace.s16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _confirmSignOut,
                    child: Text(
                      'Đăng xuất',
                      style: AppText.bodyStrong.copyWith(color: AppColors.statusActive),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _sectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(left: AppSpace.s4),
      child: Text(label, style: AppText.label.copyWith(color: AppColors.textSecondary)),
    );
  }

  Widget _cardGroup(List<Widget> children) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: ColoredBox(
        color: AppColors.bgSurface,
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              children[i],
              if (i < children.length - 1)
                const Divider(height: 1, thickness: 1, indent: 64, color: AppColors.borderDefault),
            ],
          ],
        ),
      ),
    );
  }

  Widget _permissionRow({
    required AppIcons icon,
    required String title,
    required AppPermissionStatus status,
    required String grantedLabel,
    required VoidCallback onTap,
  }) {
    final (label, color) = switch (status) {
      AppPermissionStatus.granted => (grantedLabel, AppColors.statusResolved),
      AppPermissionStatus.denied => ('Chưa cấp', AppColors.statusActive),
      AppPermissionStatus.permanentlyDenied => ('Bị chặn', AppColors.statusActive),
    };
    return Semantics(
      button: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.s16, vertical: AppSpace.s12),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.bgCanvas,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: AppIcon(icon, size: 20, color: AppColors.textPrimary),
              ),
              const SizedBox(width: AppSpace.s12),
              Expanded(
                child: Text(title, style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary)),
              ),
              const SizedBox(width: AppSpace.s8),
              Text(label, style: AppText.label.copyWith(color: color)),
            ],
          ),
        ),
      ),
    );
  }

  static String _shortId(String id) {
    if (id.length <= 12) return id;
    return '${id.substring(0, 6)}…${id.substring(id.length - 4)}';
  }
}

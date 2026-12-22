import 'package:material_ui/material_ui.dart';
import '../../services/radar/permissions_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';

/// A2: Requests foreground location (`locationWhenInUse`) before entering B2.
///
/// Background location is intentionally NOT asked here; it is requested only
/// when the rider starts a trip (C19).
class AccessScreen extends StatefulWidget {
  const AccessScreen({
    super.key,
    required this.permissions,
    required this.onGranted,
    this.onContinueWithoutLocation,
  });

  final PermissionService permissions;
  final VoidCallback onGranted;

  /// Lets the rider browse the map in read-only mode (A3 / A6) instead of being stuck.
  final VoidCallback? onContinueWithoutLocation;

  @override
  State<AccessScreen> createState() => _AccessScreenState();
}

class _AccessScreenState extends State<AccessScreen> {
  bool _checking = true;
  bool _requesting = false;
  AppPermissionStatus? _lastStatus;

  @override
  void initState() {
    super.initState();
    _checkCurrent();
  }

  Future<void> _checkCurrent() async {
    final status = await widget.permissions.locationWhenInUseStatus();
    if (!mounted) return;
    if (status == AppPermissionStatus.granted) {
      widget.onGranted();
      return;
    }
    setState(() {
      _checking = false;
      _lastStatus = status;
    });
  }

  Future<void> _request() async {
    setState(() => _requesting = true);
    final status = await widget.permissions.requestLocationWhenInUse();
    if (!mounted) return;
    if (status == AppPermissionStatus.granted) {
      widget.onGranted();
      return;
    }
    setState(() {
      _requesting = false;
      _lastStatus = status;
    });
  }

  Future<void> _openSettings() async {
    await widget.permissions.openAppSettings();
  }

  @override
  Widget build(BuildContext context) {
    final permanentlyDenied = _lastStatus == AppPermissionStatus.permanentlyDenied;
    final denied = _lastStatus == AppPermissionStatus.denied;

    return Scaffold(
      backgroundColor: AppColors.bgSurface,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.s24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: constraints.maxHeight),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 64,
                            height: 64,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppColors.brandPrimarySoft,
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                            ),
                            child: const AppIcon(AppIcons.locate, size: 32, color: AppColors.brandPrimary),
                          ),
                          const SizedBox(height: AppSpace.s24),
                          Text(
                            'Cho phép vị trí để cảnh báo khi đi đường',
                            style: AppText.titleL.copyWith(color: AppColors.textPrimary),
                          ),
                          const SizedBox(height: AppSpace.s12),
                          Text(
                            'StreetEye dùng vị trí khi bạn mở ứng dụng để hiển thị bản đồ, tính tuyến và nhắc điểm nguy hiểm phía trước.',
                            style: AppText.body.copyWith(color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: AppSpace.s16),
                          const AppBanner(
                            type: AppBannerType.info,
                            message: 'Quyền chạy nền sẽ chỉ được hỏi khi bạn bắt đầu chuyến đi.',
                          ),
                          if (denied) ...[
                            const SizedBox(height: AppSpace.s12),
                            const AppBanner(
                              type: AppBannerType.warning,
                              message: 'Chưa được cấp quyền vị trí. StreetEye không dùng tọa độ giả — hãy bấm thử lại và chọn "Khi dùng ứng dụng".',
                            ),
                          ],
                          if (permanentlyDenied) ...[
                            const SizedBox(height: AppSpace.s12),
                            const AppBanner(
                              type: AppBannerType.error,
                              message: 'Quyền vị trí đã bị chặn trong hệ thống. Mở Cài đặt ứng dụng → Quyền → Vị trí → "Khi dùng ứng dụng".',
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.s16),
              if (_checking)
                const Center(child: AppSpinner(size: 28, color: AppColors.brandPrimary))
              else ...[
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: permanentlyDenied ? 'Kiểm tra lại quyền vị trí' : 'Cho phép vị trí khi dùng app',
                    icon: AppIcons.locate,
                    loading: _requesting,
                    onPressed: permanentlyDenied ? _checkCurrent : _request,
                  ),
                ),
                if (permanentlyDenied) ...[
                  const SizedBox(height: AppSpace.s12),
                  SizedBox(
                    width: double.infinity,
                    child: AppButton(
                      label: 'Mở cài đặt ứng dụng',
                      variant: AppButtonVariant.secondary,
                      onPressed: _openSettings,
                    ),
                  ),
                ],
                if (widget.onContinueWithoutLocation != null && (denied || permanentlyDenied)) ...[
                  const SizedBox(height: AppSpace.s12),
                  SizedBox(
                    width: double.infinity,
                    child: AppButton(
                      label: 'Để sau · xem bản đồ',
                      variant: AppButtonVariant.secondary,
                      onPressed: widget.onContinueWithoutLocation,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';
import 'package:image_picker/image_picker.dart';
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

/// Returned by the photo picker adapter so widget tests need no camera plugin.
class PickedEvidencePhoto {
  const PickedEvidencePhoto({required this.path, required this.mimeType});

  final String path;
  final String mimeType;
}

typedef EvidencePhotoPicker = Future<PickedEvidencePhoto?> Function(ImageSource source);

Future<PickedEvidencePhoto?> _defaultPickPhoto(ImageSource source) async {
  final picker = ImagePicker();
  final file = await picker.pickImage(
    source: source,
    maxWidth: 1600,
    maxHeight: 1600,
    imageQuality: 80,
  );
  if (file == null) return null;
  final lower = file.path.toLowerCase();
  final mime = lower.endsWith('.png')
      ? 'image/png'
      : (lower.endsWith('.webp') ? 'image/webp' : 'image/jpeg');
  return PickedEvidencePhoto(path: file.path, mimeType: mime);
}

/// E2 (`7:696`) / E3 (`19:2087`): Evidence photo attachment screen.
///
/// Enqueues selected images into SQLite `photo_outbox` and uploads raw bytes
/// via `POST /api/v1/reports/{id}/photos`. Shows E3 when camera permission is
/// denied/permanently denied while still letting the rider pick from gallery.
class EvidencePhotoScreen extends StatefulWidget {
  const EvidencePhotoScreen({
    super.key,
    required this.reportId,
    required this.hazardType,
    required this.reportedAt,
    required this.contributions,
    required this.permissions,
    this.pickPhoto,
  });

  final String reportId;
  final String hazardType;
  final DateTime reportedAt;
  final ContributionRepository contributions;
  final PermissionService permissions;
  final EvidencePhotoPicker? pickPhoto;

  @override
  State<EvidencePhotoScreen> createState() => _EvidencePhotoScreenState();
}

class _EvidencePhotoScreenState extends State<EvidencePhotoScreen> with WidgetsBindingObserver {
  static const maxPhotos = 5;

  AppPermissionStatus _cameraStatus = AppPermissionStatus.granted;
  bool _permissionChecked = false;
  bool _picking = false;

  EvidencePhotoPicker get _picker => widget.pickPhoto ?? _defaultPickPhoto;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshCameraPermission());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshCameraPermission());
    }
  }

  Future<void> _refreshCameraPermission() async {
    AppPermissionStatus status;
    try {
      status = await widget.permissions.cameraStatus();
    } on Exception {
      status = AppPermissionStatus.denied;
    }
    if (!mounted) return;
    setState(() {
      _cameraStatus = status;
      _permissionChecked = true;
    });
  }

  Future<void> _requestOrOpenSettings() async {
    if (_cameraStatus == AppPermissionStatus.denied) {
      final updated = await widget.permissions.requestCamera();
      if (!mounted) return;
      setState(() {
        _cameraStatus = updated;
        _permissionChecked = true;
      });
      if (updated == AppPermissionStatus.granted) {
        await _captureFrom(ImageSource.camera);
      }
      return;
    }
    await widget.permissions.openAppSettings();
  }

  Future<void> _captureFrom(ImageSource source) async {
    if (_picking) return;
    if (widget.contributions.photosForReport(widget.reportId).length >= maxPhotos) return;

    if (source == ImageSource.camera) {
      final status = await widget.permissions.cameraStatus();
      if (!mounted) return;
      if (status != AppPermissionStatus.granted) {
        final next = status == AppPermissionStatus.denied
            ? await widget.permissions.requestCamera()
            : status;
        if (!mounted) return;
        setState(() {
          _cameraStatus = next;
          _permissionChecked = true;
        });
        if (next != AppPermissionStatus.granted) return;
      }
    }

    setState(() => _picking = true);
    try {
      final picked = await _picker(source);
      if (picked == null || !mounted) return;
      await widget.contributions.enqueuePhoto(
        reportId: widget.reportId,
        localPath: picked.path,
        mimeType: picked.mimeType,
      );
      if (mounted && source == ImageSource.gallery) {
        setState(() => _cameraStatus = AppPermissionStatus.granted);
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = switch (widget.hazardType) {
      'pothole' => ('Ổ gà', AppColors.hazardPothole, AppIcons.pothole),
      'flood' => ('Ngập nước', AppColors.hazardFlood, AppIcons.flood),
      'roadwork' => ('Công trình', AppColors.hazardConstruction, AppIcons.construction),
      _ => ('Chưa rõ loại', AppColors.hazardUnknown, AppIcons.unknown),
    };
    final shortId = widget.reportId.length > 6
        ? widget.reportId.substring(0, 6).toUpperCase()
        : widget.reportId.toUpperCase();
    final hm = widget.reportedAt.toLocal().toIso8601String().substring(11, 16);

    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: AppTopBar(
        title: 'Thêm ảnh chứng cứ',
        onBack: () => Navigator.of(context).pop(),
      ),
      body: ListenableBuilder(
        listenable: widget.contributions,
        builder: (context, _) {
          final photos = widget.contributions.photosForReport(widget.reportId);
          final showCameraDeniedE3 = _permissionChecked &&
              _cameraStatus != AppPermissionStatus.granted &&
              photos.isEmpty;

          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpace.s16),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(AppSpace.s12),
                      decoration: BoxDecoration(
                        color: AppColors.bgSurface,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                            child: AppIcon(icon, size: 20, color: AppColors.textOnColor),
                          ),
                          const SizedBox(width: AppSpace.s12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
                                ),
                                Text(
                                  'Mã $shortId · gửi lúc $hm',
                                  style: AppText.caption.copyWith(color: AppColors.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const AppPill(
                            label: 'Đã gửi',
                            icon: AppIcons.check,
                            color: AppColors.statusResolved,
                            background: AppColors.statusResolvedSoft,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.s12),
                    if (showCameraDeniedE3)
                      _buildCameraDeniedCard()
                    else
                      _buildGridSection(photos),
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
                child: showCameraDeniedE3
                    ? SizedBox(
                        width: double.infinity,
                        child: AppButton(
                          label: 'Bỏ qua, không thêm ảnh',
                          variant: AppButtonVariant.secondary,
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: AppButton(
                              label: 'Để sau',
                              variant: AppButtonVariant.secondary,
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ),
                          const SizedBox(width: AppSpace.s12),
                          Expanded(
                            child: AppButton(
                              label: 'Xong',
                              icon: AppIcons.check,
                              onPressed: () => Navigator.of(context).pop(),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// E3 (`19:2087`)
  Widget _buildCameraDeniedCard() {
    return Container(
      padding: const EdgeInsets.all(AppSpace.s24),
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.bgCanvas,
              shape: BoxShape.circle,
            ),
            child: const AppIcon(AppIcons.camera, size: 28, color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpace.s16),
          Text(
            'Chưa có quyền dùng camera',
            style: AppText.titleM.copyWith(color: AppColors.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpace.s8),
          Text(
            'Bật quyền Camera trong Cài đặt để chụp ảnh chứng cứ. Báo cáo của bạn đã được gửi – ảnh chỉ là tuỳ chọn.',
            style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpace.s20),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              label: _cameraStatus == AppPermissionStatus.permanentlyDenied
                  ? 'Mở Cài đặt'
                  : 'Cho phép camera',
              onPressed: _requestOrOpenSettings,
            ),
          ),
          const SizedBox(height: AppSpace.s12),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              label: 'Chọn ảnh từ thư viện',
              icon: AppIcons.image,
              variant: AppButtonVariant.secondary,
              onPressed: () => _captureFrom(ImageSource.gallery),
            ),
          ),
        ],
      ),
    );
  }

  /// E2 (`7:696`)
  Widget _buildGridSection(List<PhotoOutboxItem> photos) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppBanner(
          type: AppBannerType.info,
          message: 'Báo cáo đã lưu. Ảnh chỉ hiện công khai sau khi được duyệt, lỗi tải ảnh không ảnh hưởng báo cáo.',
        ),
        const SizedBox(height: AppSpace.s16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Ảnh (${photos.length}/$maxPhotos)',
              style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary),
            ),
            TextButton.icon(
              onPressed: photos.length >= maxPhotos ? null : () => _captureFrom(ImageSource.gallery),
              icon: const AppIcon(AppIcons.image, size: 16, color: AppColors.brandPrimary),
              label: Text(
                'Thư viện',
                style: AppText.label.copyWith(color: AppColors.brandPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.s8),
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 3,
          mainAxisSpacing: AppSpace.s8,
          crossAxisSpacing: AppSpace.s8,
          children: [
            for (final photo in photos) _photoTile(photo),
            if (photos.length < maxPhotos) _addTile(),
          ],
        ),
        const SizedBox(height: AppSpace.s12),
        Row(
          children: [
            const AppIcon(AppIcons.alert, size: 16, color: AppColors.statusPending),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Chỉ chụp khi đã dừng xe an toàn.',
                style: AppText.caption.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _photoTile(PhotoOutboxItem photo) {
    final uploading = widget.contributions.isUploadingPhoto(photo.id);
    final isFailed = photo.status == PhotoOutboxStatus.failed;
    return GestureDetector(
      onTap: isFailed ? () => widget.contributions.retryPhoto(photo.id) : null,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: isFailed ? Border.all(color: AppColors.statusActive, width: 2) : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.file(
              File(photo.localPath),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const ColoredBox(
                color: AppColors.bgCanvas,
                child: Center(
                  child: AppIcon(AppIcons.image, size: 24, color: AppColors.textMuted),
                ),
              ),
            ),
            if (uploading)
              ColoredBox(
                color: AppColors.bgScrim.withValues(alpha: 0.55),
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppSpinner(size: 22, color: AppColors.textOnColor),
                      SizedBox(height: 4),
                      Text(
                        'Đang tải...',
                        style: TextStyle(color: AppColors.textOnColor, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              )
            else if (isFailed)
              ColoredBox(
                color: AppColors.bgScrim.withValues(alpha: 0.65),
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppIcon(AppIcons.refresh, size: 20, color: AppColors.textOnColor),
                      SizedBox(height: 4),
                      Text(
                        'Lỗi · Thử lại',
                        style: TextStyle(
                          color: AppColors.textOnColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              )
            else if (photo.status == PhotoOutboxStatus.queued)
              const Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.all(4),
                  child: AppPill(
                    label: 'Chờ mạng',
                    icon: AppIcons.wifiOff,
                    color: AppColors.textSecondary,
                    background: AppColors.bgSurface,
                  ),
                ),
              )
            else
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: AppPill(
                    label: photo.moderationStatus == 'approved'
                        ? 'Đã duyệt'
                        : (photo.moderationStatus == 'rejected' ? 'Từ chối' : 'Chờ duyệt'),
                    icon: photo.moderationStatus == 'approved' ? AppIcons.check : AppIcons.clock,
                    color: photo.moderationStatus == 'approved'
                        ? AppColors.statusResolved
                        : (photo.moderationStatus == 'rejected'
                            ? AppColors.statusActive
                            : AppColors.statusPending),
                    background: photo.moderationStatus == 'approved'
                        ? AppColors.statusResolvedSoft
                        : (photo.moderationStatus == 'rejected'
                            ? AppColors.statusActiveSoft
                            : AppColors.statusPendingSoft),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _addTile() {
    return Semantics(
      button: true,
      label: 'Chụp thêm ảnh',
      child: GestureDetector(
        onTap: _picking ? null : () => _captureFrom(ImageSource.camera),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: AppColors.textMuted, width: 1.5),
          ),
          child: const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(AppIcons.camera, size: 24, color: AppColors.textSecondary),
              SizedBox(height: 4),
              Text(
                'Chụp thêm',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

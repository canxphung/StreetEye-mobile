import 'package:material_ui/material_ui.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../services/maps/map_models.dart';
import '../../services/offline/offline_route_repository.dart';
import '../../services/offline/streeteye_api.dart';
import '../../services/radar/location_service.dart';
import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/report_fab.dart';
import '../../ui/widgets/trip_panel.dart';
import '../../ui/widgets/trip_status.dart';
import '../../ui/widgets/turn_banner.dart';
import 'arrival_overlay.dart';
import 'post_pass_verification_card.dart';
import 'trip_controller.dart';

/// The turn banner's arrow for [direction]; "straight on" uses the navigation arrow.
AppIcons turnIconFor(TurnDirection direction) => switch (direction) {
      TurnDirection.left => AppIcons.turnLeft,
      TurnDirection.right => AppIcons.turnRight,
      TurnDirection.straight => AppIcons.navigation,
      TurnDirection.arrive => AppIcons.flag,
    };

/// C3: Active navigation overlay mounted above the shared [StreetEyeMapView].
class NavigationOverlay extends StatelessWidget {
  const NavigationOverlay({
    super.key,
    required this.trip,
    required this.routes,
    required this.contributions,
    required this.onReport,
    required this.onEndTrip,
    this.onGoHomeFromArrival,
    this.onVotePostPass,
    this.apiBaseUrl = StreetEyeApi.defaultBaseUrl,
  });

  final TripController trip;
  final OfflineRouteRepository routes;
  final ContributionRepository contributions;
  final VoidCallback onReport;
  final VoidCallback onEndTrip;
  final VoidCallback? onGoHomeFromArrival;
  final void Function(HazardPoint hazard, VerificationResult result)? onVotePostPass;
  final String apiBaseUrl;

  @override
  Widget build(BuildContext context) {
    if (trip.arrived) {
      final startedAt = trip.tripStartedAt ?? DateTime.now();
      final endedAt = trip.arrivedAt ?? DateTime.now();
      final bumpCount = contributions.pendingBumpsForTrip(trip.activeTripId).length;
      final reportCount = contributions.items
          .where((i) => !i.isVerification && !i.createdAt.isBefore(startedAt))
          .length;
      return ArrivalOverlay(
        destinationName: trip.activeRoute?.destination.name ?? 'Chuyến đi StreetEye',
        startedAt: startedAt,
        endedAt: endedAt,
        distanceMeters: trip.activeRoute?.distanceMeters ?? routes.route?.lengthMeters ?? 0,
        bumpCount: bumpCount,
        quickReportCount: reportCount,
        ending: trip.phase == TripPhase.ending,
        onReview: onEndTrip,
        onGoHome: onGoHomeFromArrival ?? onEndTrip,
      );
    }

    final banner = _buildTopBanner();
    final notice = _buildSingleNotice();
    final route = trip.activeRoute;
    final ending = trip.phase == TripPhase.ending;
    final postPassHazard = trip.activePostPassPrompt;

    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              banner,
              if (notice != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpace.s16, AppSpace.s8, AppSpace.s16, 0),
                  child: notice,
                ),
            ],
          ),
        ),
        if (postPassHazard != null && onVotePostPass != null)
          Positioned(
            left: AppSpace.s16,
            right: AppSpace.s16,
            bottom: MediaQuery.paddingOf(context).bottom + AppSpace.s16,
            child: PostPassVerificationCard(
              hazard: postPassHazard,
              onVote: (result) {
                trip.dismissPostPassPrompt();
                onVotePostPass!(postPassHazard, result);
              },
              onDismiss: trip.dismissPostPassPrompt,
            ),
          )
        else ...[
          Positioned(
            right: AppSpace.s16,
            bottom: 120 + MediaQuery.paddingOf(context).bottom * 0.5,
            child: ReportFab(
              onPressed: ending ? () {} : onReport,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: TripPanel(
              timeLeft: route == null ? 'Đang dẫn đường' : _formatMinutes(route.durationSeconds),
              details: _detailsText(),
              exitLabel: ending ? 'Đang dừng...' : 'Kết thúc',
              onVoice: trip.toggleMute,
              onExit: ending ? () {} : onEndTrip,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTopBanner() {
    if (trip.isRerouting) {
      return const TurnBanner(
        icon: AppIcons.refresh,
        distance: 'Lệch tuyến',
        instruction: 'Đang tìm tuyến mới...',
      );
    }

    final hazard = trip.activeHazardAlert;
    if (hazard != null) {
      final dist = trip.activeHazardDistanceM?.round() ?? 0;
      final (icon, label) = switch (hazard.type) {
        'pothole' => (AppIcons.pothole, 'Ổ gà phía trước'),
        'flood' => (AppIcons.flood, 'Đường ngập phía trước'),
        'roadwork' => (AppIcons.construction, 'Công trình phía trước'),
        _ => (AppIcons.alert, 'Điểm nguy hiểm phía trước'),
      };
      // C8 (`52:2589`): show approved evidence photo only below 10 km/h for rider safety.
      final speedMps = trip.lastPosition?.speed;
      final slowEnough = speedMps != null && speedMps < TripController.safePromptMaxSpeedMps;
      final photos = slowEnough
          ? hazard.livePhotoUrls(apiBaseUrl: apiBaseUrl, now: DateTime.now())
          : const <String>[];
      return TurnBanner(
        icon: icon,
        distance: '$dist m',
        instruction: label,
        urgent: dist <= 20,
        photo: photos.isNotEmpty ? NetworkImage(photos.first) : null,
        photoHint: photos.isNotEmpty ? 'Ảnh minh họa' : null,
      );
    }

    final cue = trip.approachingCue;
    if (cue != null) {
      final dist = trip.distanceTo(cue.lat, cue.lng)?.round() ?? 0;
      final turn = trip.activeRoute?.maneuvers.where((m) => m.maneuverId == cue.maneuverId).firstOrNull;
      final photoUrl = cue.liveImageUrl(DateTime.now());
      return TurnBanner(
        icon: turnIconFor(turn?.direction ?? TurnDirection.straight),
        distance: '$dist m',
        instruction: cue.instructionVi.isNotEmpty ? cue.instructionVi : cue.landmarkNameVi,
        photo: photoUrl != null ? NetworkImage(photoUrl) : null,
        photoHint: photoUrl != null && cue.landmarkNameVi.isNotEmpty ? cue.landmarkNameVi : null,
        photoAttribution: photoUrl != null ? cue.imageAttribution : null,
        noPhotoNote: photoUrl == null,
      );
    }

    final maneuver = trip.nextProviderManeuver;
    if (maneuver != null) {
      final dist = trip.distanceTo(maneuver.location.latitude, maneuver.location.longitude)?.round();
      return TurnBanner(
        icon: turnIconFor(maneuver.direction),
        distance: dist != null ? '$dist m' : 'Đi tiếp',
        instruction: maneuver.instructionVi,
        noPhotoNote: true,
      );
    }

    return TurnBanner(
      icon: AppIcons.navigation,
      distance: trip.gpsMode == GpsMode.stopped ? 'Đang dừng' : 'Đang chạy',
      instruction: trip.activeRoute?.destination.name ?? 'Chuyến đi StreetEye',
    );
  }

  Widget? _buildSingleNotice() {
    final routeStatus = routes.status;
    if (routeStatus == RouteDataStatus.expired) {
      return AppBanner(
        type: AppBannerType.error,
        message: 'Dữ liệu cảnh báo đã hết hạn · tạm ngừng cảnh báo (C10).',
        action: 'Tải lại',
        onAction: routes.refresh,
      );
    }
    if (routeStatus == RouteDataStatus.offline) {
      return AppBanner(
        type: AppBannerType.offline,
        message: 'Mất mạng · vẫn cảnh báo bằng dữ liệu đã tải',
        action: 'Thử lại',
        onAction: routes.refresh,
      );
    }
    if (trip.gpsWeak) {
      return const TripStatus(
        type: TripStatusType.warning,
        title: 'Tín hiệu GPS yếu',
        detail: 'Đang chờ độ chính xác tốt hơn để cảnh báo và gắn vị trí báo cáo.',
      );
    }
    final queued = contributions.count(OutboxStatus.queued);
    if (queued > 0) {
      if (contributions.waitingForLogin) {
        return const TripStatus(
          type: TripStatusType.info,
          title: 'Chờ phiên đăng nhập để gửi',
          detail: 'Báo cáo đã lưu an toàn trên máy và sẽ tự gửi khi khôi phục phiên.',
        );
      }
      if (contributions.hasItemsForAnotherOwner) {
        return const TripStatus(
          type: TripStatusType.warning,
          title: 'Chờ đúng tài khoản gửi trước đó',
          detail: 'Một số báo cáo được giữ lại để không tạo bản sao trên server.',
        );
      }
      return TripStatus(
        type: TripStatusType.info,
        title: 'D5 · $queued báo cáo chờ mạng',
        detail: 'Sẽ tự gửi lại khi có kết nối mà không làm trùng bản ghi.',
      );
    }
    return null;
  }

  String _detailsText() {
    final route = trip.activeRoute;
    final distText = route == null
        ? ''
        : (route.distanceMeters < 1000
            ? '${route.distanceMeters.round()} m'
            : '${(route.distanceMeters / 1000).toStringAsFixed(1)} km');
    final sourceNote = route?.source.labelVi ?? 'Đang theo dõi';
    final muteNote = trip.audioMuted ? ' · Đã tắt tiếng' : '';
    final gpsNote = ' · GPS ${trip.gpsMode.interval.inSeconds}s';
    return '$distText · $sourceNote$gpsNote$muteNote';
  }

  static String _formatMinutes(int seconds) {
    final mins = (seconds / 60).ceil().clamp(1, 999);
    return '$mins phút';
  }
}

import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';
import '../../services/maps/map_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_top_bar.dart';
import '../../ui/widgets/trip_card.dart';
import '../c_navigation/trip_controller.dart';
import '../e_review/trip_review_screen.dart';

/// F1 (`19:2154`) / F2 (`19:2418`): Local trip history tab.
///
/// Shows recorded trips from SQLite (`trips` table) with live unreviewed bump
/// counts (F1), or the onboarding empty state when no trips exist yet (F2).
class TripsTabScreen extends StatelessWidget {
  const TripsTabScreen({
    super.key,
    required this.contributions,
    required this.onStartFirstTrip,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ContributionRepository contributions;
  final VoidCallback onStartFirstTrip;
  final DateTime Function() _now;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgCanvas,
      appBar: const AppTopBar(title: 'Chuyến đi'),
      body: ListenableBuilder(
        listenable: contributions,
        builder: (context, _) {
          final trips = contributions.trips;
          if (trips.isEmpty) {
            return _buildEmptyState();
          }
          return _buildList(context, trips);
        },
      ),
    );
  }

  Widget _buildEmptyState() {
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
                  child: const AppIcon(AppIcons.route, size: 32, color: AppColors.brandPrimary),
                ),
                const SizedBox(height: AppSpace.s20),
                Text(
                  'Chưa có chuyến đi nào',
                  style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpace.s8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: Text(
                    'Bắt đầu dẫn đường, StreetEye sẽ ghi lại chuyến đi và gợi ý những chỗ xóc mạnh để bạn báo cáo.',
                    style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: AppSpace.s24),
                AppButton(
                  label: 'Bắt đầu chuyến đầu tiên',
                  icon: AppIcons.navigation,
                  onPressed: onStartFirstTrip,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context, List<TripRecord> trips) {
    final now = _now();
    final weekCutoff = now.subtract(const Duration(days: 7));
    final recent = [for (final t in trips) if (!t.endedAt.toLocal().isBefore(weekCutoff)) t];
    final summaryTrips = recent.isNotEmpty ? recent : trips;
    final summaryPrefix = recent.isNotEmpty ? 'Tuần này' : 'Tất cả';
    final totalKm = summaryTrips.fold<double>(0, (sum, t) => sum + t.distanceMeters) / 1000.0;
    final kmLabel = totalKm >= 10
        ? '${totalKm.round()} km'
        : '${totalKm.toStringAsFixed(1).replaceAll('.', ',')} km';

    return ListView(
      padding: const EdgeInsets.fromLTRB(AppSpace.s16, AppSpace.s4, AppSpace.s16, AppSpace.s24),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AppIcon(AppIcons.route, size: 15, color: AppColors.textPrimary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '$summaryPrefix · ${summaryTrips.length} chuyến · $kmLabel',
                    style: AppText.caption.copyWith(color: AppColors.textPrimary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpace.s12),
        for (var i = 0; i < trips.length; i++) ...[
          _buildCard(context, trips[i], now, i),
          if (i < trips.length - 1) const SizedBox(height: AppSpace.s12),
        ],
      ],
    );
  }

  Widget _buildCard(BuildContext context, TripRecord trip, DateTime now, int variant) {
    final pendingBumps = contributions.pendingBumpsForTrip(trip.id).length;
    final displayBumps = pendingBumps > trip.bumpCount ? pendingBumps : trip.bumpCount;
    final distText = _formatDistance(trip.distanceMeters);
    final bumpText = displayBumps == 0 ? 'không có xóc' : '$displayBumps lần xóc';

    return TripCard(
      title: _formatTripTitle(trip, now),
      subtitle: '$distText · $bumpText',
      bumpsToReview: pendingBumps,
      thumbnail: _RouteThumbnail(variant: variant),
      onTap: () => _openReview(context, trip),
    );
  }

  Future<void> _openReview(BuildContext context, TripRecord trip) async {
    final source = MapRouteSource.values.firstWhere(
      (s) => s.name == trip.routeSource,
      orElse: () => MapRouteSource.sample,
    );
    final summary = TripSummary(
      tripId: trip.id,
      destinationName: trip.destinationName,
      routeSource: source,
      startedAt: trip.startedAt,
      endedAt: trip.endedAt,
      distanceMeters: trip.distanceMeters,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (routeContext) => TripReviewScreen(
          summary: summary,
          contributions: contributions,
          onDone: () {
            if (!trip.reviewed || contributions.pendingBumpsForTrip(trip.id).isNotEmpty) {
              unawaited(contributions.markTripReviewed(trip.id));
            }
            Navigator.of(routeContext).pop();
          },
        ),
      ),
    );
  }

  static String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = (meters / 1000).toStringAsFixed(1).replaceAll('.', ',');
    return '$km km';
  }

  static String _formatTripTitle(TripRecord trip, DateTime now) {
    final localStart = trip.startedAt.toLocal();
    final localEnd = trip.endedAt.toLocal();
    final localNow = now.toLocal();
    final startDay = DateTime(localStart.year, localStart.month, localStart.day);
    final today = DateTime(localNow.year, localNow.month, localNow.day);
    final dayDiff = today.difference(startDay).inDays;

    final startHm = _hhmm(localStart);
    final endHm = _hhmm(localEnd);
    final timeRange = startHm == endHm ? startHm : '$startHm – $endHm';

    if (dayDiff == 0) return 'Hôm nay · $timeRange';
    if (dayDiff == 1) return 'Hôm qua · $timeRange';
    final weekday = switch (localStart.weekday) {
      DateTime.monday => 'Thứ Hai',
      DateTime.tuesday => 'Thứ Ba',
      DateTime.wednesday => 'Thứ Tư',
      DateTime.thursday => 'Thứ Năm',
      DateTime.friday => 'Thứ Sáu',
      DateTime.saturday => 'Thứ Bảy',
      DateTime.sunday => 'Chủ Nhật',
      _ => '',
    };
    final d = localStart.day.toString().padLeft(2, '0');
    final m = localStart.month.toString().padLeft(2, '0');
    return '$weekday $d/$m · $timeRange';
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

class _RouteThumbnail extends StatelessWidget {
  const _RouteThumbnail({required this.variant});

  final int variant;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.mapLand,
      child: CustomPaint(
        painter: _RouteThumbnailPainter(variant: variant),
      ),
    );
  }
}

class _RouteThumbnailPainter extends CustomPainter {
  const _RouteThumbnailPainter({required this.variant});

  final int variant;

  @override
  void paint(Canvas canvas, Size size) {
    final roadPaint = Paint()
      ..color = AppColors.mapRoad
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(0, size.height * 0.25), Offset(size.width, size.height * 0.25), roadPaint);
    canvas.drawLine(Offset(0, size.height * 0.72), Offset(size.width, size.height * 0.72), roadPaint);
    canvas.drawLine(Offset(size.width * 0.26, 0), Offset(size.width * 0.26, size.height), roadPaint);
    canvas.drawLine(Offset(size.width * 0.76, 0), Offset(size.width * 0.76, size.height), roadPaint);

    final routePaint = Paint()
      ..color = AppColors.brandRoute
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final path = Path();
    if (variant.isEven) {
      path
        ..moveTo(size.width * 0.26, size.height * 0.96)
        ..lineTo(size.width * 0.26, size.height * 0.26)
        ..lineTo(size.width * 0.88, size.height * 0.20);
    } else {
      path
        ..moveTo(size.width * 0.22, size.height * 0.92)
        ..lineTo(size.width * 0.30, size.height * 0.28)
        ..lineTo(size.width * 0.86, size.height * 0.22);
    }
    canvas.drawPath(path, routePaint);
  }

  @override
  bool shouldRepaint(_RouteThumbnailPainter oldDelegate) => oldDelegate.variant != variant;
}

import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../../services/maps/map_models.dart';
import '../../services/radar/radar_models.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_shadows.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/hazard_marker.dart' as ui;
import '../../ui/widgets/report_location.dart';

/// Map widget boundary owned by feature B.
///
/// No third-party map SDK types leak outside this file. While VietMap tile keys
/// are not yet configured, it renders an interactive vector canvas matching the
/// design system palette and transparently shows [tileStatus].
class StreetEyeMapView extends StatefulWidget {
  const StreetEyeMapView({
    super.key,
    required this.tileStatus,
    this.routePoints = const [],
    this.hazards = const [],
    this.turnCue,
    this.userPosition,
    this.destination,
    this.onHazardTap,
    this.recenterToken = 0,
  });

  final MapTileStatus tileStatus;
  final List<GeoPoint> routePoints;
  final List<HazardPoint> hazards;
  final TurnCuePoint? turnCue;
  final GeoPoint? userPosition;
  final GeoPoint? destination;
  final ValueChanged<HazardPoint>? onHazardTap;
  final int recenterToken;

  @override
  State<StreetEyeMapView> createState() => _StreetEyeMapViewState();
}

class _StreetEyeMapViewState extends State<StreetEyeMapView> {
  final TransformationController _transform = TransformationController();

  @override
  void didUpdateWidget(StreetEyeMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recenterToken != widget.recenterToken) {
      _transform.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.mapLand,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(
            constraints.maxWidth.isFinite ? constraints.maxWidth : 360,
            constraints.maxHeight.isFinite ? constraints.maxHeight : 640,
          );
          final projector = _MapProjector.fit(
            size: size,
            points: [
              ...widget.routePoints,
              for (final h in widget.hazards) GeoPoint(latitude: h.lat, longitude: h.lng),
              if (widget.turnCue != null)
                GeoPoint(latitude: widget.turnCue!.lat, longitude: widget.turnCue!.lng),
              ?widget.userPosition,
              ?widget.destination,
            ],
          );

          final routeOffsets = [for (final p in widget.routePoints) projector.toOffset(p)];
          final clustered = _clusterHazards(widget.hazards, projector);

          return Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                transformationController: _transform,
                minScale: 0.7,
                maxScale: 4.0,
                boundaryMargin: const EdgeInsets.all(240),
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: Stack(
                    children: [
                      CustomPaint(
                        size: size,
                        painter: _VectorMapPainter(routeOffsets: routeOffsets),
                      ),
                      if (widget.destination != null)
                        _positionedCenter(
                          projector.toOffset(widget.destination!),
                          const _DestinationPin(),
                        ),
                      if (widget.turnCue != null)
                        _positionedCenter(
                          projector.toOffset(
                            GeoPoint(
                              latitude: widget.turnCue!.lat,
                              longitude: widget.turnCue!.lng,
                            ),
                          ),
                          const _TurnPin(),
                        ),
                      for (final group in clustered)
                        _positionedCenter(
                          group.center,
                          group.items.length == 1
                              ? ui.HazardMarker(
                                  type: _hazardType(group.items.single.type),
                                  verified: group.items.single.alertEligible,
                                  onTap: widget.onHazardTap == null
                                      ? null
                                      : () => widget.onHazardTap!(group.items.single),
                                )
                              : ui.HazardCluster(
                                  count: group.items.length,
                                  onTap: widget.onHazardTap == null
                                      ? null
                                      : () => widget.onHazardTap!(group.items.first),
                                ),
                        ),
                      if (widget.userPosition != null)
                        _positionedCenter(
                          projector.toOffset(widget.userPosition!),
                          const UserLocationDot(),
                        ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: AppSpace.s12,
                bottom: AppSpace.s8,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.bgSurface.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      boxShadow: AppShadows.low,
                    ),
                    child: Text(
                      widget.tileStatus.labelVi,
                      style: AppText.caption.copyWith(color: AppColors.textSecondary),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static Widget _positionedCenter(Offset center, Widget child) => Positioned(
        left: center.dx - 28,
        top: center.dy - 28,
        width: 56,
        height: 56,
        child: Center(child: child),
      );

  static ui.HazardType _hazardType(String apiType) => switch (apiType) {
        'pothole' => ui.HazardType.pothole,
        'flood' => ui.HazardType.flood,
        'roadwork' => ui.HazardType.construction,
        _ => ui.HazardType.unknown,
      };

  List<_HazardGroup> _clusterHazards(List<HazardPoint> hazards, _MapProjector projector) {
    final groups = <_HazardGroup>[];
    for (final h in hazards) {
      final pos = projector.toOffset(GeoPoint(latitude: h.lat, longitude: h.lng));
      _HazardGroup? target;
      for (final g in groups) {
        if ((g.center - pos).distance < 48) {
          target = g;
          break;
        }
      }
      if (target != null) {
        target.add(h, pos);
      } else {
        groups.add(_HazardGroup(h, pos));
      }
    }
    return groups;
  }
}

class _HazardGroup {
  _HazardGroup(HazardPoint first, Offset pos)
      : items = [first],
        _sumX = pos.dx,
        _sumY = pos.dy;

  final List<HazardPoint> items;
  double _sumX;
  double _sumY;

  Offset get center => Offset(_sumX / items.length, _sumY / items.length);

  void add(HazardPoint h, Offset pos) {
    items.add(h);
    _sumX += pos.dx;
    _sumY += pos.dy;
  }
}

class _MapProjector {
  _MapProjector({
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
    required this.size,
  });

  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;
  final Size size;

  factory _MapProjector.fit({required Size size, required List<GeoPoint> points}) {
    if (points.isEmpty) {
      // Default view centered around ĐHQG TP.HCM demo area.
      return _MapProjector(
        minLat: 10.877,
        maxLat: 10.883,
        minLng: 106.797,
        maxLng: 106.803,
        size: size,
      );
    }
    var minLat = points.first.latitude;
    var maxLat = points.first.latitude;
    var minLng = points.first.longitude;
    var maxLng = points.first.longitude;
    for (final p in points.skip(1)) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLng = math.min(minLng, p.longitude);
      maxLng = math.max(maxLng, p.longitude);
    }
    const minSpan = 0.004;
    if (maxLat - minLat < minSpan) {
      final mid = (maxLat + minLat) / 2;
      minLat = mid - minSpan / 2;
      maxLat = mid + minSpan / 2;
    }
    if (maxLng - minLng < minSpan) {
      final mid = (maxLng + minLng) / 2;
      minLng = mid - minSpan / 2;
      maxLng = mid + minSpan / 2;
    }
    final padLat = (maxLat - minLat) * 0.25;
    final padLng = (maxLng - minLng) * 0.25;
    return _MapProjector(
      minLat: minLat - padLat,
      maxLat: maxLat + padLat,
      minLng: minLng - padLng,
      maxLng: maxLng + padLng,
      size: size,
    );
  }

  Offset toOffset(GeoPoint point) {
    final x = ((point.longitude - minLng) / (maxLng - minLng)) * size.width;
    final y = (1 - (point.latitude - minLat) / (maxLat - minLat)) * size.height;
    return Offset(x, y);
  }
}

class _VectorMapPainter extends CustomPainter {
  _VectorMapPainter({required this.routeOffsets});

  final List<Offset> routeOffsets;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.mapLand);

    // Subtle decorative park & water blocks matching design tokens.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.06, size.height * 0.14, size.width * 0.26, size.height * 0.16),
        const Radius.circular(18),
      ),
      Paint()..color = AppColors.mapPark,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * 0.72, size.height * 0.62, size.width * 0.24, size.height * 0.22),
        const Radius.circular(20),
      ),
      Paint()..color = AppColors.mapWater,
    );

    // Clean street grid lines.
    final road = Paint()
      ..color = AppColors.mapRoad
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i <= 5; i++) {
      final y = size.height * i / 6;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), road);
    }
    for (var i = 1; i <= 4; i++) {
      final x = size.width * i / 5;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), road);
    }

    // Active route polyline with soft outer casing.
    if (routeOffsets.length >= 2) {
      final path = Path()..moveTo(routeOffsets.first.dx, routeOffsets.first.dy);
      for (final point in routeOffsets.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = AppColors.bgSurface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 12
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = AppColors.brandRoute
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  bool shouldRepaint(_VectorMapPainter oldDelegate) =>
      oldDelegate.routeOffsets != routeOffsets;
}

class _DestinationPin extends StatelessWidget {
  const _DestinationPin();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.brandPrimary,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.bgSurface, width: 3),
        boxShadow: AppShadows.floating,
      ),
      child: const AppIcon(AppIcons.flag, size: 16, color: AppColors.textOnColor),
    );
  }
}

class _TurnPin extends StatelessWidget {
  const _TurnPin();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.bgScrim,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.bgSurface, width: 2.5),
      ),
      child: const AppIcon(AppIcons.turnLeft, size: 16, color: AppColors.textOnColor),
    );
  }
}

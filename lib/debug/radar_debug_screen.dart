import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/auth/api_session.dart';
import '../services/contributions/contribution.dart';
import '../services/contributions/contribution_repository.dart';
import '../services/contributions/contribution_store.dart';
import '../services/offline/offline_route_repository.dart';
import '../services/offline/route_cache_store.dart';
import '../services/offline/route_snapshot.dart';
import '../services/offline/streeteye_api.dart';
import '../services/radar/audio_radar_service.dart';
import '../services/radar/geofence_engine.dart';
import '../services/radar/location_service.dart';
import '../services/radar/radar_models.dart';
import '../services/sensors/bump_detector.dart';
import '../services/sensors/bump_recorder.dart';

class RadarDebugScreen extends StatefulWidget {
  const RadarDebugScreen({super.key});
  @override
  State<RadarDebugScreen> createState() => _RadarDebugScreenState();
}

class _RadarDebugScreenState extends State<RadarDebugScreen> {
  final _engine = GeofenceEngine();
  final _audio = AudioRadarService();
  final _location = LocationService();
  final _routes = OfflineRouteRepository(api: StreetEyeApi(), store: RouteCacheStore());

  // No sign-in screen yet: for testing, build with
  // --dart-define=STREETEYE_ACCESS_TOKEN=<Supabase access token>
  static const _devToken = String.fromEnvironment('STREETEYE_ACCESS_TOKEN');
  final _contributions = ContributionRepository(
    api: StreetEyeApi(),
    store: ContributionStore(),
    sessions: FixedTokenSessionProvider.fromJwt(_devToken) ?? const NoSessionProvider(),
  );
  late final _bumps = BumpRecorder(onBump: _contributions.recordBump);

  bool _running = false;
  GpsMode _gpsMode = GpsMode.moving;
  RouteDataStatus _routeStatus = RouteDataStatus.none;
  bool _gpsWeak = false;
  String _status = 'Idle';
  final List<String> _logs = [];

  // Route from demo.json (dhqg), until P1 supplies the real one
  static const _demoRoute = RouteRequest(
    routeRevision: 'demo-dhqg-1',
    coordinates: [
      [106.798, 10.880],
      [106.800, 10.880],
      [106.800, 10.882],
    ],
    maneuvers: [
      {
        'maneuver_id': 'turn-1',
        'location': {'longitude': 106.800, 'latitude': 10.880},
        'approach_bearing': 90,
        'exit_bearing': 0,
      },
    ],
  );

  final _ttsSample = HazardPoint(
    id: 'tts-sample',
    type: 'pothole',
    severity: 'low',
    lat: 10.880,
    lng: 106.799,
    alertEligible: true,
  );

  @override
  void initState() {
    super.initState();
    _audio.init();
    _routes.addListener(_onRouteData);
    unawaited(_routes.restore());
    _bumps.addListener(_refresh);
    _contributions.addListener(_refresh);
    unawaited(_contributions.start());
    _location.onModeChanged = (mode) {
      setState(() => _gpsMode = mode);
      _log('GPS every ${mode.interval.inSeconds}s (${mode.name})');
    };
    _location.onGpsWeakState = (weak) {
      setState(() => _gpsWeak = weak);
      if (weak) _log('GPS signal weak');
    };
    _location.onPosition = (pos) {
      _bumps.addFix(pos);
      setState(() {
        _status =
            'Lat: ${pos.latitude.toStringAsFixed(5)}, Lng: ${pos.longitude.toStringAsFixed(5)}\n'
            'Heading: ${pos.heading.toStringAsFixed(1)}° | Speed: ${(pos.speed * 3.6).toStringAsFixed(1)} km/h | Acc: ${pos.accuracy.toStringAsFixed(1)}m';
      });

      final alerts = _engine.evaluate(
        userLat: pos.latitude,
        userLng: pos.longitude,
        userHeading: pos.heading,
        hazards: _routes.hazards,
        turnCues: _routes.turnCues,
        onApproachingTurn: (cue) {
          _log('APPROACHING TURN: ${cue.landmarkNameVi}');
          _audio.enqueue(cue.instructionVi);
        },
        onPassedTurn: (id) => _log('PASSED TURN: $id'),
      );

      for (final h in alerts) {
        _log('ALERT HAZARD: ${h.type} (${h.id})');
        _audio.speakHazard(h);
      }
    };
  }

  void _onRouteData() {
    final status = _routes.status;
    if (status != _routeStatus) _log('Route data: ${status.name}');
    setState(() => _routeStatus = status);
  }

  String get _routeText {
    final minutes = _routes.remaining?.inMinutes ?? 0;
    final points = '${_routes.hazards.length} điểm nguy hiểm, ${_routes.turnCues.length} mốc rẽ';
    final text = switch (_routeStatus) {
      RouteDataStatus.none => 'Chưa có dữ liệu tuyến',
      RouteDataStatus.fresh => 'Dữ liệu mới: $points, còn $minutes phút',
      RouteDataStatus.offline => 'Ngoại tuyến, dùng dữ liệu đã lưu: $points, còn $minutes phút',
      RouteDataStatus.expired => 'Dữ liệu tuyến đã hết hạn, tạm ngừng cảnh báo',
    };
    final error = _routes.lastError;
    return [
      text,
      if (_routes.isRefreshing) 'Đang tải dữ liệu tuyến...',
      if (error != null) 'Lỗi: $error',
    ].join('\n');
  }

  void _refresh() => setState(() {});

  String get _bumpText {
    final ignored = _bumps.ignored;
    final c = _contributions;
    final error = _bumps.error ?? c.lastError;
    final retry = c.nextRetryAt;
    final mount = _bumps.mounted ? 'máy đã cố định' : 'máy chưa cố định';
    return [
      'Cảm biến xóc: ${_bumps.recording ? 'đang ghi, $mount' : 'tắt'}',
      'Đỉnh chuyến này: ${_bumps.tripMaxG.toStringAsFixed(2)} g (ngưỡng ${BumpDetector.thresholdG} g)',
      'Đã ghi ${_bumps.detected}, bỏ qua: chậm ${ignored[BumpIgnoreReason.slow]}, '
          'mất GPS ${ignored[BumpIgnoreReason.noGps]}, máy rung ${ignored[BumpIgnoreReason.notMounted]}',
      'Gửi lên server: ${c.count(OutboxStatus.queued)} chờ, ${c.count(OutboxStatus.sent)} đã gửi, '
          '${c.count(OutboxStatus.rejected)} bị từ chối${c.isSending ? ' (đang gửi...)' : ''}',
      if (c.waitingForLogin) 'Chờ đăng nhập để gửi',
      if (retry != null) 'Thử lại lúc ${retry.toLocal().toIso8601String().substring(11, 19)}',
      if (error != null) 'Lỗi: $error',
    ].join('\n');
  }

  String _outboxLine(OutboxItem item) {
    final kind = item.isVerification ? 'Xác nhận' : 'Báo cáo';
    final detail = switch (item.status) {
      OutboxStatus.queued => 'chờ gửi (${item.attempts} lần thử)',
      OutboxStatus.sent => 'đã gửi',
      OutboxStatus.rejected => 'bị từ chối: ${item.result}',
    };
    return '$kind ${item.id.substring(0, 8)}: $detail';
  }

  Future<void> _startTrip() async {
    _bumps.startTrip(tripId: 'debug-dhqg');
    _log('Trip started, recording bumps');
    await _routes.startRoute(_demoRoute, tripId: 'debug-dhqg');
  }

  Future<void> _endTrip() async {
    await _bumps.endTrip();
    _log('Trip ended: ${_contributions.pendingBumps.length} bumps to review');
    await _routes.endRoute();
  }

  /// Lets the review and upload be tested without riding over a pothole.
  Future<void> _simulateBump() async {
    await _contributions.recordBump(BumpCandidate(
      id: newEventId(),
      observedAt: DateTime.now().toUtc(),
      latitude: 10.880,
      longitude: 106.799,
      accuracyM: 8,
      headingDeg: 90,
      speedKmh: 20,
      peakG: 2.8,
      tripId: _bumps.tripId ?? 'debug-dhqg',
    ));
    _log('Simulated bump at ĐHQG');
  }

  void _log(String msg) {
    setState(() {
      _logs.insert(0, '${DateTime.now().toIso8601String().substring(11, 19)} - $msg');
      if (_logs.length > 200) _logs.removeLast();
    });
  }

  Future<void> _requestPermissions() async {
    await Permission.locationWhenInUse.request();
    await Permission.locationAlways.request();
    await Permission.notification.request();
    _log('Permissions requested');
  }

  Future<void> _toggleTracking() async {
    if (_running) {
      await _location.stop();
      setState(() => _running = false);
      _log('Stopped GPS');
    } else {
      await _requestPermissions();
      await _location.start();
      setState(() => _running = true);
      _log('Started GPS Foreground Service');
    }
  }

  @override
  void dispose() {
    _routes.removeListener(_onRouteData);
    _routes.dispose();
    _bumps.removeListener(_refresh);
    _bumps.dispose();
    _contributions.removeListener(_refresh);
    _contributions.dispose();
    _location.stop();
    _audio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('StreetEye P3 Debug')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(
          children: [
            Text(_status, style: const TextStyle(fontFamily: 'monospace')),
            if (_gpsWeak)
              const Text('WARNING: GPS WEAK', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(_routeText),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: _startTrip,
              child: const Text('Start trip (demo route ĐHQG)'),
            ),
            ElevatedButton(
              onPressed: _routes.route == null && !_bumps.recording ? null : _endTrip,
              child: const Text('End trip (clear route cache)'),
            ),
            ElevatedButton(
              onPressed: _toggleTracking,
              child: Text(_running ? 'Stop GPS Service' : 'Start GPS Service'),
            ),
            ElevatedButton(
              onPressed: () {
                _audio.speakHazard(_ttsSample);
                _log('Manual TTS test triggered');
              },
              child: const Text('Test Vietnamese TTS (Play Music First!)'),
            ),
            SwitchListTile(
              title: const Text('Auto-throttle GPS when stopped'),
              subtitle: Text('Now: one fix every ${_gpsMode.interval.inSeconds}s'),
              value: _location.autoThrottle,
              onChanged: (val) {
                setState(() => _location.autoThrottle = val);
                _log('Auto-throttle: $val');
              },
            ),
            const Divider(),
            Text(_bumpText),
            ElevatedButton(
              onPressed: _simulateBump,
              child: const Text('Simulate a bump'),
            ),
            ElevatedButton(
              onPressed: _contributions.flush,
              child: const Text('Send queued now'),
            ),
            for (final bump in _contributions.pendingBumps)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${bump.observedAt.toLocal().toIso8601String().substring(11, 19)} '
                      '${bump.peakG.toStringAsFixed(1)} g, ${bump.speedKmh?.toStringAsFixed(0) ?? '?'} km/h',
                    ),
                  ),
                  TextButton(
                    onPressed: () => _contributions.confirmBump(bump.id),
                    child: const Text('Xác nhận'),
                  ),
                  TextButton(
                    onPressed: () => _contributions.dismissBump(bump.id),
                    child: const Text('Bỏ qua'),
                  ),
                ],
              ),
            for (final item in _contributions.items.reversed.take(5))
              Text(_outboxLine(item), style: const TextStyle(fontSize: 12)),
            const Divider(),
            for (final line in _logs) Text(line, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

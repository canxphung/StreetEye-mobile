import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'gps_throttle_policy.dart';

enum GpsMode {
  /// One fix per second.
  moving(interval: Duration(seconds: 1), weakAfter: Duration(seconds: 10)),

  /// Bike is standing still. Accuracy stays high on purpose: "medium" means
  /// 100-500 m on Android, and those fixes are dropped by the 25 m filter, so
  /// the app could never tell that the bike has started moving again.
  stopped(interval: Duration(seconds: 5), weakAfter: Duration(seconds: 15));

  const GpsMode({required this.interval, required this.weakAfter});

  final Duration interval;
  final Duration weakAfter;
}

/// Why the app has no position outside a trip.
enum LocationIssue {
  /// The phone's Location switch is off.
  servicesOff,

  /// Location permission was taken away after A2.
  permissionDenied,

  /// No fix yet, for example indoors or right after boot.
  noFix,
}

class LocationService {
  LocationService({
    Stream<Position> Function(LocationSettings settings)? openStream,
    Future<Position?> Function()? locate,
  })  : _openStream = openStream ??
            ((settings) => Geolocator.getPositionStream(locationSettings: settings)),
        _locate = locate ?? _deviceLocate;

  final Stream<Position> Function(LocationSettings settings) _openStream;
  final Future<Position?> Function() _locate;

  /// One position for the map and the route origin before a trip starts.
  ///
  /// Unlike [start], this runs no foreground service and shows no tracking
  /// notification: outside a trip the app only needs to know where the rider is.
  /// Throws [LocationServiceDisabledException] or [PermissionDeniedException].
  Future<Position?> currentPosition() => _locate();

  /// Opens the phone's Location settings, for when [LocationIssue.servicesOff].
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();

  static Future<Position?> _deviceLocate() async {
    if (!await Geolocator.isLocationServiceEnabled()) throw const LocationServiceDisabledException();
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12)),
      );
    } on TimeoutException {
      // Indoors a fresh fix can take long; an older one still places the map and the route.
      return Geolocator.getLastKnownPosition();
    }
  }
  final GpsThrottlePolicy _policy = GpsThrottlePolicy();

  StreamSubscription<Position>? _sub;
  Timer? _weakGpsTimer;
  AppLifecycleListener? _lifecycle;
  Future<void>? _queue;

  bool _running = false;
  bool _appVisible = true;
  bool _autoThrottle = true;
  GpsMode? _activeMode;

  void Function(Position pos)? onPosition;
  void Function(bool isWeak)? onGpsWeakState;
  void Function(GpsMode mode)? onModeChanged;

  /// Lowers the GPS rate while the bike is stopped. Turn off to compare battery use.
  bool get autoThrottle => _autoThrottle;
  set autoThrottle(bool enabled) {
    _autoThrottle = enabled;
    unawaited(_sync());
  }

  Future<void> start() {
    _running = true;
    _policy.reset();
    final state = WidgetsBinding.instance.lifecycleState;
    _appVisible = state == null || state == AppLifecycleState.resumed;
    _lifecycle ??= AppLifecycleListener(onStateChange: (state) {
      _appVisible = state == AppLifecycleState.resumed;
      unawaited(_sync());
    });
    return _sync();
  }

  Future<void> stop() {
    _running = false;
    _weakGpsTimer?.cancel();
    _lifecycle?.dispose();
    _lifecycle = null;
    return _sync();
  }

  /// Changing the rate makes geolocator stop and restart its foreground service.
  /// Android 12+ forbids that restart from the background, so only throttle while
  /// the app is visible and return to the full rate as soon as it is leaving.
  GpsMode get _targetMode =>
      _autoThrottle && _appVisible && _policy.isStopped ? GpsMode.stopped : GpsMode.moving;

  /// Runs one stream change at a time so quick toggles cannot leave two streams open.
  Future<void> _sync() {
    final prev = _queue;
    final run = prev == null ? _applyTarget() : prev.then((_) => _applyTarget());
    _queue = run.catchError((_) {});
    return run;
  }

  Future<void> _applyTarget() async {
    final target = _running ? _targetMode : null;
    if (target == _activeMode) return;

    await _sub?.cancel();
    _sub = null;
    _activeMode = target;
    if (target == null) return;

    _sub = _openStream(_settingsFor(target)).listen(
      _handleFix,
      onError: (Object _) => onGpsWeakState?.call(true),
    );
    _resetWeakGpsTimer();
    onModeChanged?.call(target);
  }

  LocationSettings _settingsFor(GpsMode mode) => AndroidSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        // A distance filter would silence the stream while standing still, which
        // looks like lost GPS and hides the stop from the throttle policy.
        distanceFilter: 0,
        intervalDuration: mode.interval,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'StreetEye đang dẫn đường',
          notificationText: 'Đang theo dõi GPS và cảnh báo nguy hiểm',
          enableWakeLock: true,
        ),
      );

  void _handleFix(Position pos) {
    if (!_running) return;

    final changed = _policy.update(
      lat: pos.latitude,
      lng: pos.longitude,
      speedMps: pos.speed,
      accuracyM: pos.accuracy,
      at: pos.timestamp,
    );
    if (changed) unawaited(_sync());

    // Drop noisy GPS fixes (> 25m accuracy)
    if (pos.accuracy > 25.0) {
      onGpsWeakState?.call(true);
      return;
    }

    onGpsWeakState?.call(false);
    _resetWeakGpsTimer();
    onPosition?.call(pos);
  }

  void _resetWeakGpsTimer() {
    _weakGpsTimer?.cancel();
    if (!_running) return;
    _weakGpsTimer = Timer((_activeMode ?? GpsMode.moving).weakAfter, () {
      onGpsWeakState?.call(true);
    });
  }
}

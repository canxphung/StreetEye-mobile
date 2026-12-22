import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:sensors_plus/sensors_plus.dart';
import '../contributions/contribution.dart';
import 'bump_detector.dart';

/// One accelerometer reading in m/s², gravity included.
class AccelSample {
  const AccelSample(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;
}

/// 50 Hz is plenty for a wheel hitting a pothole and cheap on battery.
Stream<AccelSample> _accelerometer() =>
    accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval)
        .map((e) => AccelSample(e.x, e.y, e.z));

/// Listens to the accelerometer during a trip and stores every bump found.
///
/// Call [startTrip] when navigation starts, [addFix] on each GPS fix and
/// [endTrip] when the rider arrives. Bumps go to [onBump] right away (the app
/// saves them in SQLite), so they survive the app being killed mid-trip.
class BumpRecorder extends ChangeNotifier {
  BumpRecorder({
    required this._onBump,
    Stream<AccelSample> Function()? openSensor,
    DateTime Function()? now,
  })  : _openSensor = openSensor ?? _accelerometer,
        _now = now ?? DateTime.now;

  final Future<void> Function(BumpCandidate bump) _onBump;
  final Stream<AccelSample> Function() _openSensor;
  final DateTime Function() _now;
  final _detector = BumpDetector();

  StreamSubscription<AccelSample>? _sub;
  final Set<Future<void>> _pendingSaves = {};
  String? _tripId;
  Object? _error;
  bool _mounted = false;
  double _shownMaxG = 0;
  bool _disposed = false;

  bool get recording => _sub != null;
  String? get tripId => _tripId;
  bool get mounted => _mounted;
  int get detected => _detector.detected;
  Map<BumpIgnoreReason, int> get ignored => _detector.ignored;
  double get tripMaxG => _detector.tripMaxG;

  /// Last sensor or storage error, if any.
  Object? get error => _error;

  void startTrip({String? tripId}) {
    if (_sub != null || _disposed) return;
    _tripId = tripId ?? newEventId();
    _detector.reset();
    _error = null;
    _mounted = false;
    _shownMaxG = 0;
    _sub = _openSensor().listen(_onSample, onError: (Object e) {
      _error = e;
      _changed();
    });
    _changed();
  }

  /// Stops listening, flushes any bump still in progress, and waits for every
  /// in-flight save to finish before returning so E1 never misses a bump.
  Future<void> endTrip() async {
    final sub = _sub;
    if (sub == null) {
      if (_pendingSaves.isNotEmpty) {
        await Future.wait(_pendingSaves.toList());
      }
      return;
    }
    _sub = null;
    _mounted = false;
    await sub.cancel();
    final last = _detector.flush(_now());
    if (last != null) {
      await _trackSave(last);
    }
    if (_pendingSaves.isNotEmpty) {
      await Future.wait(_pendingSaves.toList());
    }
    _tripId = null;
    _changed();
  }

  void addFix(Position pos) {
    // Android leaves heading at 0 with no accuracy when it has no bearing.
    final hasHeading = pos.heading != 0 || pos.headingAccuracy != 0;
    _detector.addFix(GpsFix(
      latitude: pos.latitude,
      longitude: pos.longitude,
      accuracyM: pos.accuracy,
      speedMps: pos.speed,
      headingDeg: hasHeading ? pos.heading : null,
      at: _now(),
    ));
  }

  void _onSample(AccelSample s) {
    // The plugin's own timestamp counts from boot on Android, so stamp
    // samples with the same clock as GPS fixes.
    final ignoredBefore = _detector.ignoredTotal;
    final event = _detector.addSample(s.x, s.y, s.z, _now());
    if (event != null) unawaited(_trackSave(event));

    final mounted = _detector.mounted;
    final maxG = _detector.tripMaxG;
    if (mounted != _mounted || _detector.ignoredTotal != ignoredBefore || maxG - _shownMaxG >= 0.1) {
      _mounted = mounted;
      _shownMaxG = maxG;
      _changed();
    }
  }

  Future<void> _trackSave(BumpEvent event) {
    final tripId = _tripId;
    final future = _save(event, tripId: tripId);
    _pendingSaves.add(future);
    return future.whenComplete(() => _pendingSaves.remove(future));
  }

  Future<void> _save(BumpEvent event, {String? tripId}) async {
    final fix = event.fix;
    try {
      await _onBump(BumpCandidate(
        id: newEventId(),
        observedAt: event.at.toUtc(),
        latitude: fix.latitude,
        longitude: fix.longitude,
        accuracyM: fix.accuracyM,
        headingDeg: fix.headingDeg,
        speedKmh: fix.speedKmh,
        peakG: event.peakG,
        tripId: tripId,
      ));
    } on Exception catch (e) {
      _error = e;
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    _sub = null;
    super.dispose();
  }
}

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../../services/contributions/contribution.dart';
import '../../services/contributions/contribution_repository.dart';

/// Phases of the D1 -> D6 -> D3 / D5 / rejected quick-report sheet.
enum QuickReportPhase {
  choosing,
  sending,
  accepted,
  waitingNetwork,
  waitingLogin,
  rejected,
  invalidReceipt,
  cancelled,
}

/// Manages one 1-Tap Quick Flag interaction.
///
/// Guarantees (T01 / M04 / K03):
/// - Captures `client_event_id`, timestamp, and GPS position at the instant D1 opens.
/// - Canceling produces 0 queued reports.
/// - Choosing a hazard near the 4-second deadline races atomically with timeout,
///   creating at most 1 outbox item.
/// - Shows D3 ([QuickReportPhase.accepted]) ONLY after parsing a valid matching
///   server receipt (`accepted == true`, matching `client_event_id`, non-empty `report_id`).
class QuickReportController extends ChangeNotifier {
  QuickReportController({
    required this._repository,
    required Position? capturedPosition,
    required this._dataMode,
    this._countdown = const Duration(seconds: 4),
    String? eventId,
    DateTime Function()? now,
  })  : _now = now ?? DateTime.now,
        capturedEventId = eventId ?? newEventId(),
        capturedAt = (now ?? DateTime.now)().toUtc(),
        capturedLatitude = capturedPosition?.latitude,
        capturedLongitude = capturedPosition?.longitude,
        capturedAccuracyM = capturedPosition?.accuracy,
        capturedHeadingDeg = capturedPosition?.heading {
    _repository.addListener(_syncOutbox);
    _startCountdown();
  }

  final ContributionRepository _repository;
  final String _dataMode;
  final Duration _countdown;
  final DateTime Function() _now;

  final String capturedEventId;
  final DateTime capturedAt;
  final double? capturedLatitude;
  final double? capturedLongitude;
  final double? capturedAccuracyM;
  final double? capturedHeadingDeg;

  Timer? _tickTimer;
  Timer? _expireTimer;
  bool _resolved = false;
  bool _disposed = false;
  double _remainingFraction = 1.0;

  QuickReportPhase _phase = QuickReportPhase.choosing;
  HazardType? _chosenType;
  bool _timedOut = false;
  ReportReceipt? _receipt;
  String? _rejectionCode;

  QuickReportPhase get phase => _phase;
  HazardType? get chosenType => _chosenType;
  bool get timedOut => _timedOut;
  double get remainingFraction => _remainingFraction;
  int get remainingSeconds => (_remainingFraction * _countdown.inSeconds).ceil().clamp(0, _countdown.inSeconds);
  bool get hasValidLocation => capturedLatitude != null && capturedLongitude != null;
  ReportReceipt? get receipt => _receipt;
  String? get rejectionCode => _rejectionCode;

  void _startCountdown() {
    if (!hasValidLocation) return;
    final totalMs = _countdown.inMilliseconds.clamp(1000, 30000);
    final deadline = _now().add(_countdown);
    _tickTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_resolved || _disposed) return;
      final leftMs = deadline.difference(_now()).inMilliseconds;
      _remainingFraction = (leftMs / totalMs).clamp(0.0, 1.0);
      _changed();
    });
    _expireTimer = Timer(_countdown, () {
      _submit(hazardType: null, fromTimeout: true);
    });
  }

  /// Cancels D1 without creating any report.
  void cancel() {
    if (_resolved) return;
    _resolved = true;
    _cancelTimers();
    _phase = QuickReportPhase.cancelled;
    _changed();
  }

  /// Picks a hazard type atomically against the countdown timer.
  Future<void> choose(HazardType type) => _submit(hazardType: type, fromTimeout: false);

  Future<void> _submit({required HazardType? hazardType, required bool fromTimeout}) async {
    if (_resolved || _disposed) return;
    if (!hasValidLocation) {
      cancel();
      return;
    }
    _resolved = true;
    _cancelTimers();
    _chosenType = hazardType;
    _timedOut = fromTimeout;
    _phase = QuickReportPhase.sending;
    _changed();

    final item = Contribution.quickFlag(
      id: capturedEventId,
      dataMode: _dataMode,
      latitude: capturedLatitude!,
      longitude: capturedLongitude!,
      accuracyM: capturedAccuracyM,
      headingDeg: capturedHeadingDeg,
      observedAt: capturedAt,
      hazardType: hazardType,
    );
    await _repository.enqueue(item);
    _syncOutbox();
  }

  void _syncOutbox() {
    if (!_resolved || _phase == QuickReportPhase.cancelled || _disposed) return;
    final item = _repository.itemById(capturedEventId);
    if (item == null) return;

    switch (item.status) {
      case OutboxStatus.queued:
        if (_repository.isSending) {
          _phase = QuickReportPhase.sending;
        } else if (_repository.waitingForLogin) {
          _phase = QuickReportPhase.waitingLogin;
        } else {
          _phase = QuickReportPhase.waitingNetwork;
        }
      case OutboxStatus.sent:
        final parsed = ReportReceipt.tryParse(
          item.result,
          expectedClientEventId: capturedEventId,
        );
        if (parsed != null) {
          _receipt = parsed;
          _phase = QuickReportPhase.accepted;
        } else {
          _receipt = null;
          _phase = QuickReportPhase.invalidReceipt;
        }
      case OutboxStatus.rejected:
        _rejectionCode = item.result ?? 'REJECTED';
        _phase = QuickReportPhase.rejected;
    }
    _changed();
  }

  void _cancelTimers() {
    _tickTimer?.cancel();
    _tickTimer = null;
    _expireTimer?.cancel();
    _expireTimer = null;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    _repository.removeListener(_syncOutbox);
    super.dispose();
  }
}

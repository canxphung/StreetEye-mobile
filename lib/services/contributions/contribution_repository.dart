import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../auth/api_session.dart';
import '../offline/streeteye_api.dart';
import 'contribution.dart';
import 'contribution_store.dart';

/// Bumps waiting for the post-ride review, and contributions waiting to
/// reach the server. This is what the review screen and Quick Flag use.
///
/// Each contribution is stored once: its id and payload are frozen in SQLite
/// before the first attempt, every resend repeats them exactly, and the
/// server answers a repeat with the receipt it already stored.
class ContributionRepository extends ChangeNotifier {
  ContributionRepository({
    required this._api,
    required this._store,
    required this._sessions,
    this.dataMode = 'demo',
    this.retryDelays = defaultRetryDelays,
    DateTime Function()? now,
    Future<Uint8List> Function(String path)? readFileBytes,
  })  : _now = now ?? DateTime.now,
        _readFileBytes = readFileBytes ?? ((path) => File(path).readAsBytes());

  static const maxPhotoBytes = 2 * 1024 * 1024;

  static const defaultRetryDelays = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ];

  final StreetEyeApi _api;
  final ContributionStore _store;
  final SessionProvider _sessions;

  /// Must match the server's DATA_MODE, otherwise every contribution is refused.
  final String dataMode;
  final List<Duration> retryDelays;
  final DateTime Function() _now;
  final Future<Uint8List> Function(String path) _readFileBytes;

  List<BumpCandidate> _bumps = const [];
  List<OutboxItem> _items = const [];
  List<TripRecord> _trips = const [];
  List<PhotoOutboxItem> _photos = const [];
  final Set<String> _uploadingPhotoIds = {};
  Future<void>? _flushing;
  bool _flushAgain = false;
  bool _waitingForLogin = false;
  String? _activeUserId;
  Object? _lastError;
  int _failures = 0;
  Timer? _retryTimer;
  DateTime? _nextRetryAt;
  bool _disposed = false;

  /// Bumps for the post-ride review, oldest first.
  List<BumpCandidate> get pendingBumps => _bumps;

  /// Bumps recorded during [tripId] only (used by E1 so trips never mix).
  List<BumpCandidate> pendingBumpsForTrip(String? tripId) {
    if (tripId == null) return const [];
    return [for (final b in _bumps) if (b.tripId == tripId) b];
  }

  /// Completed local trips for F1/F2, newest first.
  List<TripRecord> get trips => _trips;

  /// Evidence photo upload items (E2/E3).
  List<PhotoOutboxItem> get photos => _photos;

  List<PhotoOutboxItem> photosForReport(String reportId) =>
      [for (final p in _photos) if (p.reportId == reportId) p];

  bool isUploadingPhoto(String id) => _uploadingPhotoIds.contains(id);

  /// Latest E4 `PATCH /api/v1/reports/{reportId}` item if one was queued/sent.
  OutboxItem? latestTypeCorrectionForReport(String reportId) {
    final targetPath = '/api/v1/reports/${Uri.encodeComponent(reportId)}';
    OutboxItem? latest;
    for (final item in _items) {
      if (!item.isTypeCorrection || item.path != targetPath) continue;
      if (latest == null || !item.createdAt.isBefore(latest.createdAt)) {
        latest = item;
      }
    }
    return latest;
  }

  /// Everything in the outbox, including recently sent and rejected items.
  List<OutboxItem> get items => _items;
  OutboxItem? itemById(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Returns the latest verification vote queued or completed for [hazardId].
  OutboxItem? latestVerificationForHazard(String hazardId, {DateTime? since}) {
    final targetPath = '/api/v1/hazards/${Uri.encodeComponent(hazardId)}/verifications';
    OutboxItem? latest;
    for (final item in _items) {
      if (item.path != targetPath) continue;
      if (since != null && item.createdAt.isBefore(since)) continue;
      if (latest == null || !item.createdAt.isBefore(latest.createdAt)) {
        latest = item;
      }
    }
    return latest;
  }

  /// True if there are queued items owned by a different account than the active one.
  bool get hasItemsForAnotherOwner {
    final active = _activeUserId;
    if (active == null) return false;
    return _items.any(
      (i) => i.status == OutboxStatus.queued && i.owner != null && i.owner != active,
    );
  }

  int count(OutboxStatus status) => _items.where((i) => i.status == status).length;

  bool get isSending => _flushing != null;

  /// Items are waiting because nobody is signed in or the token was refused.
  bool get waitingForLogin => _waitingForLogin;

  /// Why the last attempt failed (connection lost, server down, ...).
  Object? get lastError => _lastError;

  /// When the next automatic attempt is due, if one is scheduled.
  DateTime? get nextRetryAt => _nextRetryAt;

  /// Last signed-in user id seen by the repository.
  String? get activeUserId => _activeUserId;

  /// Loads what was saved before the app closed and sends what is pending.
  Future<void> start() async {
    await _store.prune(_now());
    await _reload();
    await flush();
  }

  Future<void> recordBump(BumpCandidate bump) async {
    await _store.addCandidate(bump);
    await _reload();
  }

  /// The rider confirmed the bump: queue it as a report and try to send it.
  /// Confirming twice does nothing the second time.
  Future<void> confirmBump(String id, {HazardType hazardType = HazardType.pothole}) async {
    final now = _now();
    final item = await _store.confirmCandidate(
      id,
      (bump) => Contribution.sensorReport(bump,
          confirmedAt: now, dataMode: dataMode, hazardType: hazardType),
      now,
    );
    await _reload();
    if (item != null) await flush();
  }

  /// The rider dismissed the bump: it is deleted and never sent.
  Future<void> dismissBump(String id) async {
    await _store.dismissCandidate(id);
    await _reload();
  }

  /// Persists a completed trip locally for the Trips tab (F1/F2).
  Future<void> saveTrip(TripRecord trip) async {
    if (trip.id.isEmpty) return;
    await _store.saveTrip(trip);
    await _reload();
  }

  /// Marks a trip as reviewed once the rider finishes E1.
  Future<void> markTripReviewed(String tripId) async {
    if (tripId.isEmpty) return;
    await _store.markTripReviewed(tripId);
    await _reload();
  }

  /// Queues a Quick Flag, verification, or E4 type correction built with [Contribution].
  Future<void> enqueue(OutboxItem item) async {
    await _store.enqueue(item, _now());
    await _reload();
    await flush();
  }

  /// Queues an evidence photo (E2/E3) for [reportId] and triggers background upload.
  Future<PhotoOutboxItem> enqueuePhoto({
    required String reportId,
    required String localPath,
    required String mimeType,
    String? id,
  }) async {
    final item = PhotoOutboxItem(
      id: id ?? newEventId(),
      reportId: reportId,
      localPath: localPath,
      mimeType: mimeType,
      createdAt: _now().toUtc(),
    );
    await _store.addPhoto(item, _now());
    await _reload();
    await flush();
    return item;
  }

  /// Resets a failed evidence photo back to queued and tries uploading again.
  Future<void> retryPhoto(String id) async {
    await _store.resetPhotoForRetry(id, _now());
    await _reload();
    await flush();
  }

  /// Sends what is queued. Safe to call at any time, for example after
  /// sign-in or when the app returns to the foreground. Calls made while a
  /// send is running join it.
  Future<void> flush() {
    if (_disposed) return Future.value();
    final running = _flushing;
    if (running != null) {
      _flushAgain = true;
      return running;
    }
    final run = _runFlush();
    _flushing = run;
    _changed();
    return run;
  }

  Future<void> _runFlush() async {
    try {
      do {
        _flushAgain = false;
        await _sendQueued();
        if (!_disposed && _retryTimer == null && !_waitingForLogin) {
          await _sendQueuedPhotos();
        }
      } while (_flushAgain && !_disposed && _retryTimer == null && !_waitingForLogin);
    } on Exception catch (e) {
      _lastError = e;
    } finally {
      _flushing = null;
      try {
        await _reload();
      } on Exception catch (e) {
        _lastError = e;
      } finally {
        _changed();
      }
    }
  }

  Future<void> _sendQueued() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    _nextRetryAt = null;

    var session = await _sessions.current();
    _activeUserId = session?.userId;
    _waitingForLogin = session == null;
    if (session == null) return;

    for (final item in await _store.sendable(session.userId)) {
      if (_disposed) return;
      if (!await _store.claim(item.id, session!.userId, _now())) continue;

      var response = await _attempt(item, session);
      if (response == null) return;
      if (response.statusCode == 401) {
        final fresh = await _sessions.current(refresh: true);
        // Another account must not resend this item: the server would store a copy.
        if (fresh == null || fresh.userId != session.userId) {
          _waitingForLogin = true;
          return;
        }
        session = fresh;
        response = await _attempt(item, session);
        if (response == null) return;
        if (response.statusCode == 401) {
          _waitingForLogin = true;
          return;
        }
      }

      if (response.accepted) {
        await _store.markSent(item.id, response.body, _now());
      } else if (response.canRetry) {
        _scheduleRetry(ApiException(response.statusCode), response.retryAfter);
        return;
      } else {
        // The server refused this item for good (outside the pilot area,
        // invalid data, ...). Resending would get the same answer.
        await _store.markRejected(item.id, response.errorCode ?? 'HTTP ${response.statusCode}', _now());
      }
      _failures = 0;
      _lastError = null;
      await _reload();
    }
  }

  Future<void> _sendQueuedPhotos() async {
    final session = await _sessions.current();
    if (session == null) {
      _waitingForLogin = true;
      return;
    }
    for (final photo in await _store.sendablePhotos(session.userId)) {
      if (_disposed) return;
      if (!await _store.claimPhoto(photo.id, session.userId, _now())) continue;

      Uint8List bytes;
      try {
        bytes = await _readFileBytes(photo.localPath);
      } on Exception {
        await _store.markPhotoFailed(photo.id, 'FILE_UNREADABLE', _now());
        await _reload();
        continue;
      }
      if (bytes.isEmpty || bytes.length > maxPhotoBytes) {
        await _store.markPhotoFailed(photo.id, 'PHOTO_TOO_LARGE', _now());
        await _reload();
        continue;
      }

      _uploadingPhotoIds.add(photo.id);
      _changed();
      ContributionResponse response;
      try {
        await _store.recordPhotoAttempt(photo.id, _now());
        response = await _api.uploadReportPhoto(
          reportId: photo.reportId,
          idempotencyKey: photo.id,
          mimeType: photo.mimeType,
          bytes: bytes,
          accessToken: session.accessToken,
        );
      } on Exception catch (e) {
        _uploadingPhotoIds.remove(photo.id);
        _scheduleRetry(e, null);
        return;
      } finally {
        _uploadingPhotoIds.remove(photo.id);
      }

      if (response.statusCode == 401) {
        _waitingForLogin = true;
        _changed();
        return;
      }
      if (response.accepted) {
        var photoNo = 1;
        var modStatus = 'pending';
        try {
          final decoded = jsonDecode(response.body);
          if (decoded is Map) {
            if (decoded['photo_no'] is num) photoNo = (decoded['photo_no'] as num).toInt();
            if (decoded['moderation_status'] is String) {
              modStatus = decoded['moderation_status'] as String;
            }
          }
        } on FormatException {
          // Keep defaults for accepted response.
        }
        await _store.markPhotoSent(
          photo.id,
          photoNo: photoNo,
          moderationStatus: modStatus,
          now: _now(),
        );
      } else if (response.canRetry) {
        _scheduleRetry(ApiException(response.statusCode), response.retryAfter);
        return;
      } else {
        await _store.markPhotoFailed(
          photo.id,
          response.errorCode ?? 'HTTP ${response.statusCode}',
          _now(),
        );
      }
      _failures = 0;
      _lastError = null;
      await _reload();
    }
  }

  /// Controlled idempotency replay for T05 verification: resends the exact
  /// stored payload of [id] under its original owner account without altering
  /// the outbox row's payload or creating a new UUID.
  Future<ContributionResponse?> replayItem(String id) async {
    final item = itemById(id);
    if (item == null) return null;
    final session = await _sessions.current();
    if (session == null) {
      _waitingForLogin = true;
      _changed();
      return null;
    }
    if (item.owner != null && item.owner != session.userId) {
      _lastError = StateError('Cannot replay item owned by another account');
      _changed();
      return null;
    }
    return _api.postContribution(
      item.path,
      item.payload,
      session.accessToken,
      method: item.method,
    );
  }

  /// Returns null when the request did not get an answer; a retry is then scheduled.
  Future<ContributionResponse?> _attempt(OutboxItem item, ApiSession session) async {
    await _store.recordAttempt(item.id, _now());
    try {
      return await _api.postContribution(
        item.path,
        item.payload,
        session.accessToken,
        method: item.method,
      );
    } on Exception catch (e) {
      // The server may have stored the item before the connection dropped.
      // The resend carries the same id and payload, so it gets the same receipt.
      _scheduleRetry(e, null);
      return null;
    }
  }

  void _scheduleRetry(Object error, Duration? serverHint) {
    _lastError = error;
    if (_disposed) return;
    final delay = serverHint ?? retryDelays[math.min(_failures, retryDelays.length - 1)];
    _failures++;
    _nextRetryAt = _now().add(delay);
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(flush());
    });
  }

  Future<void> _reload() async {
    if (_disposed) return;
    final bumps = await _store.candidates();
    final items = await _store.items();
    final trips = await _store.trips();
    final photos = await _store.photos();
    if (_disposed) return;
    _bumps = bumps;
    _items = items;
    _trips = trips;
    _photos = photos;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    // Closing the client aborts a request in flight; the store closes once
    // the send loop has stopped using it.
    _api.close();
    final running = _flushing ?? Future<void>.value();
    unawaited(running.whenComplete(_store.close));
    super.dispose();
  }
}

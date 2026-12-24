import 'dart:convert';
import 'dart:math';

/// Hazard types the backend accepts.
enum HazardType { pothole, flood, roadwork, unknown }

/// Answer to "Vẫn còn / Đã hết" for a hazard the rider just passed.
enum VerificationResult {
  stillPresent('still_present'),
  cleared('cleared');

  const VerificationResult(this.apiValue);
  final String apiValue;
}

final _random = Random.secure();

/// Random UUID v4. It becomes the event's client_event_id, which the server
/// uses to recognise a resend of the same contribution.
String newEventId() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// UTC time with exactly millisecond precision, as the API requires.
/// DateTime.toIso8601String would add microseconds, which the server rejects.
String isoMillis(DateTime time) =>
    DateTime.fromMillisecondsSinceEpoch(time.millisecondsSinceEpoch, isUtc: true).toIso8601String();

/// The API takes headings in [0, 360) or null.
double? cleanHeading(double? heading) {
  if (heading == null || !heading.isFinite || heading < 0) return null;
  return heading % 360;
}

/// A strong bump picked up by the accelerometer, waiting for the rider to
/// confirm or dismiss it after the trip. It never leaves the phone unconfirmed.
class BumpCandidate {
  const BumpCandidate({
    required this.id,
    required this.observedAt,
    required this.latitude,
    required this.longitude,
    required this.accuracyM,
    required this.headingDeg,
    required this.speedKmh,
    required this.peakG,
    this.tripId,
  });

  factory BumpCandidate.fromRow(Map<String, Object?> row) => BumpCandidate(
        id: row['id'] as String,
        observedAt: DateTime.fromMillisecondsSinceEpoch(row['observed_at'] as int, isUtc: true),
        latitude: row['latitude'] as double,
        longitude: row['longitude'] as double,
        accuracyM: row['accuracy_m'] as double?,
        headingDeg: row['heading_deg'] as double?,
        speedKmh: row['speed_kmh'] as double?,
        peakG: row['peak_accel_g'] as double,
        tripId: row['trip_id'] as String?,
      );

  /// Also the client_event_id once confirmed.
  final String id;
  final DateTime observedAt;
  final double latitude;
  final double longitude;
  final double? accuracyM;
  final double? headingDeg;
  final double? speedKmh;

  /// Peak vertical acceleration, gravity included.
  final double peakG;

  /// Local trip identifier so post-ride review (E1) only shows bumps from that trip.
  final String? tripId;

  Map<String, Object?> toRow() => {
        'id': id,
        'observed_at': observedAt.millisecondsSinceEpoch,
        'latitude': latitude,
        'longitude': longitude,
        'accuracy_m': accuracyM,
        'heading_deg': headingDeg,
        'speed_kmh': speedKmh,
        'peak_accel_g': peakG,
        'trip_id': tripId,
      };
}

/// Local summary of a completed trip saved for the Trips tab (F1/F2).
///
/// Stored strictly on-device and never uploaded to the server.
class TripRecord {
  const TripRecord({
    required this.id,
    required this.destinationName,
    required this.routeSource,
    required this.startedAt,
    required this.endedAt,
    required this.distanceMeters,
    required this.bumpCount,
    this.reviewed = false,
  });

  factory TripRecord.fromRow(Map<String, Object?> row) => TripRecord(
        id: row['id'] as String,
        destinationName: row['destination_name'] as String,
        routeSource: row['route_source'] as String,
        startedAt: DateTime.fromMillisecondsSinceEpoch(row['started_at'] as int, isUtc: true),
        endedAt: DateTime.fromMillisecondsSinceEpoch(row['ended_at'] as int, isUtc: true),
        distanceMeters: (row['distance_m'] as num).toDouble(),
        bumpCount: row['bump_count'] as int,
        reviewed: (row['reviewed'] as int) != 0,
      );

  final String id;
  final String destinationName;
  final String routeSource;
  final DateTime startedAt;
  final DateTime endedAt;
  final double distanceMeters;
  final int bumpCount;
  final bool reviewed;

  Duration get duration {
    final diff = endedAt.difference(startedAt);
    return diff.isNegative ? Duration.zero : diff;
  }

  Map<String, Object?> toRow() => {
        'id': id,
        'destination_name': destinationName,
        'route_source': routeSource,
        'started_at': startedAt.millisecondsSinceEpoch,
        'ended_at': endedAt.millisecondsSinceEpoch,
        'distance_m': distanceMeters,
        'bump_count': bumpCount,
        'reviewed': reviewed ? 1 : 0,
      };
}

enum OutboxStatus { queued, sent, rejected }

enum PhotoOutboxStatus { queued, sent, failed }

/// One evidence photo attached to a sent report (E2/E3), uploaded through SQLite
/// outbox using `Idempotency-Key` = [id].
class PhotoOutboxItem {
  const PhotoOutboxItem({
    required this.id,
    required this.reportId,
    required this.localPath,
    required this.mimeType,
    required this.createdAt,
    this.status = PhotoOutboxStatus.queued,
    this.owner,
    this.attempts = 0,
    this.photoNo,
    this.moderationStatus,
    this.errorCode,
  });

  factory PhotoOutboxItem.fromRow(Map<String, Object?> row) => PhotoOutboxItem(
        id: row['id'] as String,
        reportId: row['report_id'] as String,
        localPath: row['local_path'] as String,
        mimeType: row['mime_type'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int, isUtc: true),
        status: PhotoOutboxStatus.values.byName(row['status'] as String),
        owner: row['owner'] as String?,
        attempts: row['attempts'] as int,
        photoNo: row['photo_no'] as int?,
        moderationStatus: row['moderation_status'] as String?,
        errorCode: row['error_code'] as String?,
      );

  final String id;
  final String reportId;
  final String localPath;
  final String mimeType;
  final DateTime createdAt;
  final PhotoOutboxStatus status;
  final String? owner;
  final int attempts;
  final int? photoNo;
  final String? moderationStatus;
  final String? errorCode;

  Map<String, Object?> toRow(DateTime now) => {
        'id': id,
        'report_id': reportId,
        'local_path': localPath,
        'mime_type': mimeType,
        'status': status.name,
        'owner': owner,
        'attempts': attempts,
        'photo_no': photoNo,
        'moderation_status': moderationStatus,
        'error_code': errorCode,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': now.millisecondsSinceEpoch,
      };
}

/// Current classification returned by `GET/PATCH /api/v1/reports/{id}` (E4).
class ReportClassification {
  const ReportClassification({
    required this.reportId,
    required this.hazardType,
    required this.originalHazardType,
    this.correctedAt,
    this.editableUntil,
    this.hazardId,
    this.eligibility,
  });

  final String reportId;
  final String hazardType;
  final String originalHazardType;
  final DateTime? correctedAt;
  final DateTime? editableUntil;
  final String? hazardId;
  final String? eligibility;

  bool canEditAt(DateTime now) {
    final until = editableUntil;
    return hazardType == 'unknown' &&
        correctedAt == null &&
        until != null &&
        now.toUtc().isBefore(until.toUtc());
  }

  static ReportClassification? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final reportId = raw['report_id'];
    final type = raw['hazard_type'];
    final original = raw['original_hazard_type'];
    if (reportId is! String || type is! String || original is! String) return null;
    return ReportClassification(
      reportId: reportId,
      hazardType: type,
      originalHazardType: original,
      correctedAt: raw['corrected_at'] is String
          ? DateTime.tryParse(raw['corrected_at'] as String)
          : null,
      editableUntil: raw['editable_until'] is String
          ? DateTime.tryParse(raw['editable_until'] as String)
          : null,
      hazardId: raw['hazard_id'] is String ? raw['hazard_id'] as String : null,
      eligibility: raw['eligibility'] is String ? raw['eligibility'] as String : null,
    );
  }
}

/// A contribution waiting to be sent, or the record of how it ended.
///
/// [payload] is frozen when the item is created and sent byte for byte on
/// every attempt: the server answers a resend with the first receipt only if
/// nothing in it changed.
class OutboxItem {
  const OutboxItem({
    required this.id,
    required this.path,
    required this.payload,
    required this.createdAt,
    this.method = 'POST',
    this.status = OutboxStatus.queued,
    this.owner,
    this.attempts = 0,
    this.result,
  });

  factory OutboxItem.fromRow(Map<String, Object?> row) => OutboxItem(
        id: row['id'] as String,
        path: row['path'] as String,
        payload: row['payload'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int, isUtc: true),
        method: (row['method'] as String?) ?? 'POST',
        status: OutboxStatus.values.byName(row['status'] as String),
        owner: row['owner'] as String?,
        attempts: row['attempts'] as int,
        result: row['result'] as String?,
      );

  /// The client_event_id.
  final String id;

  /// API path, such as /api/v1/reports.
  final String path;
  final String payload;
  final DateTime createdAt;

  /// HTTP method (`POST` for reports/verifications, `PATCH` for E4 type edits).
  final String method;
  final OutboxStatus status;

  /// User the item was first sent as. Resends must use the same account,
  /// otherwise the server would store a second copy.
  final String? owner;
  final int attempts;

  /// Receipt JSON when sent, error code when rejected.
  final String? result;

  bool get isVerification => path.endsWith('/verifications');
  bool get isTypeCorrection => method.toUpperCase() == 'PATCH';

  Map<String, Object?> toRow(DateTime now) => {
        'id': id,
        'path': path,
        'payload': payload,
        'created_at': createdAt.millisecondsSinceEpoch,
        'method': method,
        'status': status.name,
        'owner': owner,
        'attempts': attempts,
        'updated_at': now.millisecondsSinceEpoch,
        'result': result,
      };
}

/// Builds outbox items whose payloads match the backend's request schemas.
/// The schemas reject unknown fields, so nothing else may be added.
abstract final class Contribution {
  static const reportsPath = '/api/v1/reports';

  /// A bump the rider confirmed after the trip.
  static OutboxItem sensorReport(
    BumpCandidate bump, {
    required DateTime confirmedAt,
    required String dataMode,
    HazardType hazardType = HazardType.pothole,
  }) {
    final confirmed = confirmedAt.isBefore(bump.observedAt) ? bump.observedAt : confirmedAt;
    return _item(bump.id, reportsPath, confirmed, {
      'client_event_id': bump.id,
      'data_mode': dataMode,
      'source': 'sensor_confirmed',
      'hazard_type': hazardType.name,
      'position': {'longitude': bump.longitude, 'latitude': bump.latitude},
      'observed_at': isoMillis(bump.observedAt),
      'confirmed_at': isoMillis(confirmed),
      'accuracy_m': bump.accuracyM,
      'heading_deg': cleanHeading(bump.headingDeg),
      'speed_kmh': bump.speedKmh,
      'peak_accel_g': double.parse(bump.peakG.toStringAsFixed(2)),
    });
  }

  /// 1-Tap Quick Flag. Leave [hazardType] null when the 4-second choice timed out.
  static OutboxItem quickFlag({
    required String dataMode,
    required double latitude,
    required double longitude,
    required double? accuracyM,
    required double? headingDeg,
    required DateTime observedAt,
    HazardType? hazardType,
    String? id,
  }) {
    final eventId = id ?? newEventId();
    return _item(eventId, reportsPath, observedAt, {
      'client_event_id': eventId,
      'data_mode': dataMode,
      'source': 'manual',
      'classification_method': hazardType == null ? 'timeout' : 'chosen',
      'hazard_type': (hazardType ?? HazardType.unknown).name,
      'position': {'longitude': longitude, 'latitude': latitude},
      'observed_at': isoMillis(observedAt),
      'accuracy_m': accuracyM,
      'heading_deg': cleanHeading(headingDeg),
    });
  }

  /// "Vẫn còn / Đã hết" for an existing hazard.
  static OutboxItem verification({
    required String hazardId,
    required VerificationResult result,
    required String dataMode,
    required double latitude,
    required double longitude,
    required double? accuracyM,
    required DateTime observedAt,
    String? id,
  }) {
    final eventId = id ?? newEventId();
    return _item(eventId, '/api/v1/hazards/${Uri.encodeComponent(hazardId)}/verifications', observedAt, {
      'client_event_id': eventId,
      'data_mode': dataMode,
      'result': result.apiValue,
      'position': {'longitude': longitude, 'latitude': latitude},
      'observed_at': isoMillis(observedAt),
      'accuracy_m': accuracyM,
    });
  }

  /// E4: one-time `unknown -> known` correction (`PATCH /api/v1/reports/{id}`).
  static OutboxItem typeCorrection({
    required String reportId,
    required HazardType hazardType,
    required DateTime createdAt,
    String? id,
  }) {
    assert(hazardType != HazardType.unknown, 'Type correction requires a known hazard type');
    final eventId = id ?? newEventId();
    return OutboxItem(
      id: eventId,
      path: '/api/v1/reports/${Uri.encodeComponent(reportId)}',
      payload: jsonEncode({'hazard_type': hazardType.name}),
      createdAt: createdAt.toUtc(),
      method: 'PATCH',
    );
  }

  static OutboxItem _item(String id, String path, DateTime createdAt, Map<String, Object?> body) =>
      OutboxItem(id: id, path: path, payload: jsonEncode(body), createdAt: createdAt.toUtc());
}

/// Verified server receipt returned by `POST /api/v1/reports` (201 or 200 replay).
class ReportReceipt {
  const ReportReceipt({
    required this.reportId,
    required this.clientEventId,
    required this.accepted,
    required this.eligibility,
    required this.reasonCodes,
    required this.eligibleForAlert,
    this.hazardId,
    this.dataMode,
    this.source,
    this.receivedAt,
  });

  final String reportId;
  final String clientEventId;
  final bool accepted;
  final String eligibility;
  final List<String> reasonCodes;
  final bool eligibleForAlert;
  final String? hazardId;
  final String? dataMode;
  final String? source;
  final DateTime? receivedAt;

  bool get needsReview => eligibility == 'needs_review';
  bool get isIneligible => eligibility == 'ineligible';

  /// Parses and validates a receipt body for [expectedClientEventId].
  /// Returns null when malformed, not accepted, missing `report_id`, or
  /// belonging to another event (so D3 never shows success falsely).
  static ReportReceipt? tryParse(String? body, {required String expectedClientEventId}) {
    if (body == null || body.isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      if (decoded['accepted'] != true) return null;
      final clientEventId = decoded['client_event_id'];
      final reportId = decoded['report_id'];
      if (clientEventId != expectedClientEventId) return null;
      if (reportId is! String || reportId.isEmpty) return null;
      final reasonsRaw = decoded['reason_codes'];
      final reasons = reasonsRaw is List
          ? [for (final r in reasonsRaw) if (r is String) r]
          : const <String>[];
      final receivedRaw = decoded['received_at'];
      return ReportReceipt(
        reportId: reportId,
        clientEventId: clientEventId as String,
        accepted: true,
        eligibility: (decoded['eligibility'] as String?) ?? 'unknown',
        reasonCodes: reasons,
        eligibleForAlert: decoded['eligible_for_alert'] == true,
        hazardId: decoded['hazard_id'] is String ? decoded['hazard_id'] as String : null,
        dataMode: decoded['data_mode'] is String ? decoded['data_mode'] as String : null,
        source: decoded['source'] is String ? decoded['source'] as String : null,
        receivedAt: receivedRaw is String ? DateTime.tryParse(receivedRaw) : null,
      );
    } on FormatException {
      return null;
    }
  }
}

/// Approved public evidence photo attached to a hazard (C8/C18).
class PublicHazardPhoto {
  const PublicHazardPhoto({
    required this.reportId,
    required this.photoNo,
    required this.url,
    this.mimeType,
    this.caption,
    this.urlExpiresAt,
  });

  final String reportId;
  final int photoNo;
  final String url;
  final String? mimeType;
  final String? caption;
  final DateTime? urlExpiresAt;

  /// Resolves a relative `/api/v1/evidence/...` path against [apiBaseUrl] and
  /// returns null once expired.
  String? liveUrl({required String apiBaseUrl, required DateTime now}) {
    final exp = urlExpiresAt;
    if (exp != null && !now.toUtc().isBefore(exp.toUtc())) return null;
    if (url.isEmpty) return null;
    if (url.startsWith('https://') || url.startsWith('http://')) return url;
    return Uri.parse(apiBaseUrl).resolve(url).toString();
  }

  static List<PublicHazardPhoto> parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <PublicHazardPhoto>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final reportId = item['report_id'];
      final photoNo = item['photo_no'];
      final url = item['url'];
      if (reportId is! String || photoNo is! num || url is! String) continue;
      out.add(PublicHazardPhoto(
        reportId: reportId,
        photoNo: photoNo.toInt(),
        url: url,
        mimeType: item['mime_type'] is String ? item['mime_type'] as String : null,
        caption: item['caption'] is String ? item['caption'] as String : null,
        urlExpiresAt: item['url_expires_at'] is String
            ? DateTime.tryParse(item['url_expires_at'] as String)
            : null,
      ));
    }
    return out;
  }
}

class HazardPoint {
  final String id;
  final String type; // e.g., "pothole", "roadwork", "flood", "unknown"
  final String severity;
  final double lat;
  final double lng;
  final double? directionBearing;
  final bool alertEligible;
  final String? warningLabel;
  final DateTime? expiresAt;
  final String? status; // e.g., "pending", "active"
  final double? confidenceScore;
  final DateTime? lastObservedAt;
  final DateTime? updatedAt;
  final List<PublicHazardPhoto> photos;

  HazardPoint({
    required this.id,
    required this.type,
    required this.severity,
    required this.lat,
    required this.lng,
    this.directionBearing,
    required this.alertEligible,
    this.warningLabel,
    this.expiresAt,
    this.status,
    this.confidenceScore,
    this.lastObservedAt,
    this.updatedAt,
    this.photos = const [],
  });

  /// Returns non-expired approved photo URLs resolved against [apiBaseUrl].
  List<String> livePhotoUrls({required String apiBaseUrl, required DateTime now}) => [
        for (final p in photos)
          ?p.liveUrl(apiBaseUrl: apiBaseUrl, now: now),
      ];

  factory HazardPoint.fromJson(Map<String, dynamic> json) {
    final loc = json['location'];
    return HazardPoint(
      id: json['hazard_id'],
      type: json['hazard_type'] ?? 'unknown',
      severity: json['severity'] ?? 'unknown',
      lat: (loc['latitude'] as num).toDouble(),
      lng: (loc['longitude'] as num).toDouble(),
      directionBearing: (json['direction_bearing'] as num?)?.toDouble(),
      alertEligible: json['alert_eligible'] == true,
      warningLabel: json['warning_label'],
      expiresAt: DateTime.tryParse(json['expires_at'] ?? ''),
      status: json['status'] is String ? json['status'] as String : null,
      confidenceScore: (json['confidence_score'] as num?)?.toDouble(),
      lastObservedAt: DateTime.tryParse(json['last_observed_at'] ?? ''),
      updatedAt: DateTime.tryParse(json['updated_at'] ?? ''),
      photos: PublicHazardPhoto.parseList(json['photos']),
    );
  }
}

class TurnCuePoint {
  final String maneuverId;
  final String landmarkNameVi;
  final String instructionVi;
  final double lat;
  final double lng;
  final double approachBearing;
  final double bearingToleranceDeg;
  final String? imageUrl;
  final String? imageAttribution;
  final DateTime? imageExpiresAt;

  TurnCuePoint({
    required this.maneuverId,
    required this.landmarkNameVi,
    required this.instructionVi,
    required this.lat,
    required this.lng,
    required this.approachBearing,
    required this.bearingToleranceDeg,
    this.imageUrl,
    this.imageAttribution,
    this.imageExpiresAt,
  });

  /// Returns an HTTPS landmark photo URL when present and not yet expired (C3).
  String? liveImageUrl(DateTime now) {
    final url = imageUrl;
    if (url == null || url.isEmpty || !url.startsWith('https://')) return null;
    final exp = imageExpiresAt;
    if (exp != null && !now.toUtc().isBefore(exp.toUtc())) return null;
    return url;
  }

  factory TurnCuePoint.fromJson(Map<String, dynamic> json) {
    final cue = json['cue'];
    final loc = cue['turn_location'];
    String? imageUrl;
    String? imageAttribution;
    DateTime? imageExpiresAt;
    final images = cue['images'];
    if (images is List && images.isNotEmpty && images.first is Map) {
      final first = images.first as Map;
      if (first['url'] is String) imageUrl = first['url'] as String;
      if (first['attribution'] is String) imageAttribution = first['attribution'] as String;
      if (first['url_expires_at'] is String) {
        imageExpiresAt = DateTime.tryParse(first['url_expires_at'] as String);
      }
    }
    return TurnCuePoint(
      maneuverId: json['maneuver_id'],
      landmarkNameVi: cue['landmark_name_vi'] ?? '',
      instructionVi: cue['instruction_vi'] ?? '',
      lat: (loc['latitude'] as num).toDouble(),
      lng: (loc['longitude'] as num).toDouble(),
      approachBearing: (cue['approach_bearing'] as num).toDouble(),
      bearingToleranceDeg: (cue['bearing_tolerance_deg'] as num? ?? 30).toDouble(),
      imageUrl: imageUrl,
      imageAttribution: imageAttribution,
      imageExpiresAt: imageExpiresAt,
    );
  }
}

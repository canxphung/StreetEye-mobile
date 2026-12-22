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
  });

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

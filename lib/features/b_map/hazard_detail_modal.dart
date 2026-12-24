import '../../services/radar/radar_models.dart';
import '../../ui/widgets/app_status_badge.dart';
import '../../ui/widgets/hazard_marker.dart' as ui;

/// Copy mapping for B4, B5, B6, B7, B12, and B13 (type × verification status).
class HazardCopy {
  const HazardCopy({
    required this.uiType,
    required this.title,
    required this.question,
    required this.footnote,
    required this.status,
    required this.verified,
  });

  final ui.HazardType uiType;
  final String title;
  final String question;
  final String footnote;
  final HazardStatus status;
  final bool verified;

  static HazardCopy forHazard(HazardPoint h) {
    final verified = h.status == 'active' || (h.status == null && h.alertEligible);
    final status = verified ? HazardStatus.active : HazardStatus.pending;
    return switch (h.type) {
      'pothole' => HazardCopy(
          uiType: ui.HazardType.pothole,
          title: verified ? 'Ổ gà lớn giữa làn' : 'Ổ gà vừa được báo',
          question: 'Bạn vừa đi qua? Điểm này còn không?',
          footnote: verified
              ? 'Tự hết hạn sau 7 ngày nếu không ai xác nhận lại.'
              : 'Hạn bằng chứng: 7 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      'roadwork' => HazardCopy(
          uiType: ui.HazardType.construction,
          title: verified ? 'Công trình trên đường' : 'Rào chắn thi công',
          question: 'Bạn vừa đi qua? Công trình này còn không?',
          footnote: 'Hạn bằng chứng: 3 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      'flood' => HazardCopy(
          uiType: ui.HazardType.flood,
          title: verified ? 'Đoạn đường ngập' : 'Đoạn ngập vừa được báo',
          question: 'Bạn vừa đi qua? Đoạn này còn ngập không?',
          footnote: 'Hạn bằng chứng: 6 giờ từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
      _ => HazardCopy(
          uiType: ui.HazardType.unknown,
          title: verified ? 'Sự cố trên đường' : 'Sự cố chưa rõ loại',
          question: 'Bạn vừa đi qua? Sự cố này còn không?',
          footnote: 'Hạn bằng chứng: 1 ngày từ lần ghi nhận.',
          status: status,
          verified: verified,
        ),
    };
  }
}

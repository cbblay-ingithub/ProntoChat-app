import 'package:cloud_firestore/cloud_firestore.dart';

/// Represents a saved Project Group report (minutes or progress) stored under
/// `Firms/{firmId}/projects/{projectId}/reports/{reportId}`.
class ProjectReport {
  final String reportId;
  final String firmId;
  final String projectId;
  final String mode; // 'progress' | 'minutes'
  final String content;
  final DateTime dateFrom;
  final DateTime dateTo;
  final int messageCount;
  final int participantCount;
  final int pollCount;
  final String createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;

  const ProjectReport({
    required this.reportId,
    required this.firmId,
    required this.projectId,
    required this.mode,
    required this.content,
    required this.dateFrom,
    required this.dateTo,
    required this.messageCount,
    required this.participantCount,
    required this.pollCount,
    required this.createdBy,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isMinutes => mode == 'minutes';

  factory ProjectReport.fromFirestore(
    DocumentSnapshot<Map<String, dynamic>> doc, {
    required String firmId,
    required String projectId,
  }) {
    final data = doc.data() ?? {};

    DateTime parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
      return DateTime.now();
    }

    return ProjectReport(
      reportId: doc.id,
      firmId: firmId,
      projectId: projectId,
      mode: (data['mode'] as String?) == 'minutes' ? 'minutes' : 'progress',
      content: data['content'] as String? ?? '',
      dateFrom: parseDate(data['dateFrom']),
      dateTo: parseDate(data['dateTo']),
      messageCount: (data['messageCount'] as num?)?.toInt() ?? 0,
      participantCount: (data['participantCount'] as num?)?.toInt() ?? 0,
      pollCount: (data['pollCount'] as num?)?.toInt() ?? 0,
      createdBy: data['createdBy'] as String? ?? '',
      createdAt: parseDate(data['createdAt']),
      updatedAt: parseDate(data['updatedAt']),
    );
  }
}

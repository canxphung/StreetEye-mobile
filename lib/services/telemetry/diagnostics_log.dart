import 'package:flutter/foundation.dart';

/// One sanitized HTTP / integration event kept in memory for M05 & T05 checks.
///
/// Never stores auth tokens, API keys, raw coordinates, or raw response bodies.
class DiagnosticEvent {
  const DiagnosticEvent({
    required this.timestamp,
    required this.method,
    required this.path,
    this.statusCode,
    this.requestId,
    this.serverRevision,
    this.clientEventId,
    this.reportId,
    this.replayed = false,
    this.errorCode,
    this.note,
  });

  final DateTime timestamp;
  final String method;
  final String path;
  final int? statusCode;
  final String? requestId;
  final String? serverRevision;
  final String? clientEventId;
  final String? reportId;
  final bool replayed;
  final String? errorCode;
  final String? note;
}

/// Bounded in-memory log of HTTP calls and receipts for on-device verification.
class DiagnosticsLog extends ChangeNotifier {
  DiagnosticsLog({this.maxEntries = 100});

  final int maxEntries;
  final List<DiagnosticEvent> _entries = [];

  List<DiagnosticEvent> get entries => List.unmodifiable(_entries);

  String? get lastServerRevision {
    for (final entry in _entries) {
      if (entry.serverRevision != null && entry.serverRevision!.isNotEmpty) {
        return entry.serverRevision;
      }
    }
    return null;
  }

  void record(DiagnosticEvent event) {
    _entries.insert(0, event);
    if (_entries.length > maxEntries) _entries.removeLast();
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }
}

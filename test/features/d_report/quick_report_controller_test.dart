import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streeteye_test/features/d_report/quick_report_controller.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import '../../helpers/temp_database.dart';

class _TestSession implements SessionProvider {
  @override
  Future<ApiSession?> current({bool refresh = false}) async =>
      const ApiSession(userId: 'u1', accessToken: 'tok');
}

Position _pos(double lat, double lng) => Position(
      longitude: lng,
      latitude: lat,
      timestamp: DateTime.utc(2026, 12, 22, 10),
      accuracy: 6,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 90,
      headingAccuracy: 5,
      speed: 7,
      speedAccuracy: 0,
    );

void main() {
  test('Cancel creates zero reports (T01)', () async {
    final repo = ContributionRepository(
      api: StreetEyeApi(client: MockClient((_) async => http.Response('', 500))),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _TestSession(),
    );
    addTearDown(repo.dispose);

    final c = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799),
      dataMode: 'demo',
    );
    addTearDown(c.dispose);

    c.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.phase, QuickReportPhase.cancelled);
    expect(repo.items, isEmpty);
  });

  test('Timeout submits single timeout/unknown report and preserves captured GPS', () async {
    final path = tempDatabasePath();
    String? sentBody;
    final repo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          sentBody = req.body;
          final id = (jsonDecode(req.body) as Map)['client_event_id'];
          return http.Response(
            jsonEncode({
              'report_id': 'r-1',
              'client_event_id': id,
              'accepted': true,
              'eligibility': 'needs_review',
              'reason_codes': ['NEEDS_REVIEW'],
              'eligible_for_alert': false,
            }),
            201,
          );
        }),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: path),
      sessions: _TestSession(),
    );
    addTearDown(repo.dispose);

    final c = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799),
      dataMode: 'demo',
      eventId: 'evt-timeout',
      countdown: const Duration(milliseconds: 40),
    );
    addTearDown(c.dispose);

    // Let timeout expire and attempt simultaneous user tap: only ONE event may be created.
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (c.phase == QuickReportPhase.choosing && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await c.choose(HazardType.pothole);
    while (c.phase == QuickReportPhase.sending && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(repo.items, hasLength(1));
    final payload = jsonDecode(sentBody!) as Map;
    expect(payload['client_event_id'], 'evt-timeout');
    expect(payload['classification_method'], 'timeout');
    expect(payload['hazard_type'], 'unknown');
    expect(payload['position']['latitude'], 10.880);
    expect(payload['position']['longitude'], 106.799);
    expect(c.phase, QuickReportPhase.accepted);
    expect(c.receipt!.needsReview, isTrue);
    expect(c.receipt!.reportId, 'r-1');
  });

  test('Never shows D3 when receipt mismatches client_event_id', () async {
    final repo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'report_id': 'r-wrong',
                'client_event_id': 'some-other-id',
                'accepted': true,
              }),
              201,
            )),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _TestSession(),
    );
    addTearDown(repo.dispose);

    final c = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799),
      dataMode: 'demo',
      eventId: 'evt-expected',
    );
    addTearDown(c.dispose);

    await c.choose(HazardType.pothole);
    expect(c.phase, QuickReportPhase.invalidReceipt);
    expect(c.receipt, isNull);
  });

  test('OUTSIDE_PILOT becomes rejected (K03) and network loss becomes waitingNetwork (D5)', () async {
    final rejectRepo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'error': {'code': 'OUTSIDE_PILOT', 'message': 'Outside'},
              }),
              422,
            )),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _TestSession(),
    );
    addTearDown(rejectRepo.dispose);

    final c1 = QuickReportController(
      repository: rejectRepo,
      capturedPosition: _pos(10.7725, 106.698),
      dataMode: 'demo',
    );
    addTearDown(c1.dispose);
    await c1.choose(HazardType.pothole);
    expect(c1.phase, QuickReportPhase.rejected);
    expect(c1.rejectionCode, 'OUTSIDE_PILOT');

    final offlineRepo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => throw const SocketException('no internet')),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _TestSession(),
    );
    addTearDown(offlineRepo.dispose);

    final c2 = QuickReportController(
      repository: offlineRepo,
      capturedPosition: _pos(10.880, 106.799),
      dataMode: 'demo',
    );
    addTearDown(c2.dispose);
    await c2.choose(HazardType.flood);
    expect(c2.phase, QuickReportPhase.waitingNetwork);
    expect(c2.receipt, isNull);
  });
}

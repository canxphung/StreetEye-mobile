import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/telemetry/diagnostics_log.dart';

void main() {
  test('Reads health, config, me, and own report while logging sanitized X-Request-Id', () async {
    final log = DiagnosticsLog();
    final api = StreetEyeApi(
      baseUrl: 'https://api.test',
      diagnostics: log,
      client: MockClient((req) async {
        final headers = {
          'x-request-id': 'req-${req.url.path}',
          'x-streeteye-revision': '69ed33c',
        };
        if (req.url.path == '/health/ready') {
          return http.Response(
            jsonEncode({
              'status': 'ready',
              'checks': {'database': 'up'},
            }),
            200,
            headers: headers,
          );
        }
        if (req.url.path == '/api/v1/config') {
          return http.Response(
            jsonEncode({
              'api_version': 'v1',
              'policy_version': 'be04-draft-1',
              'confidence_policy_status': 'draft',
              'limits': {
                'max_request_bytes': 1048576,
                'max_route_points': 2000,
                'max_maneuvers': 200,
                'max_route_length_m': 50000,
                'max_snapshot_hazards': 500,
                'max_snapshot_cues': 200,
                'max_page_size': 200,
                'snapshot_ttl_seconds': 1800,
              },
              'experimental': {
                'max_accuracy_m': 30,
                'future_clock_skew_seconds': 300,
                'route_corridor_m': 50,
                'quick_flag_timeout_seconds': 4,
                'verification_timeout_seconds': 5,
              },
            }),
            200,
            headers: headers,
          );
        }
        if (req.url.path == '/api/v1/me') {
          expect(req.headers['authorization'], 'Bearer secret-token');
          return http.Response(
            jsonEncode({
              'contributor_id': 'c-1',
              'role': 'rider',
              'disabled': false,
            }),
            200,
            headers: headers,
          );
        }
        if (req.url.path == '/api/v1/reports/rep-1') {
          expect(req.headers['authorization'], 'Bearer secret-token');
          return http.Response(
            jsonEncode({
              'receipt': {'report_id': 'rep-1', 'client_event_id': 'evt-1', 'accepted': true},
              'observation': {'client_event_id': 'evt-1'},
              'photos': [],
            }),
            200,
            headers: headers,
          );
        }
        return http.Response('', 404);
      }),
    );

    final ready = await api.checkHealthReady();
    expect(ready.isReady, isTrue);
    expect(ready.serverRevision, '69ed33c');

    final cfg = await api.getConfig();
    expect(cfg.data.limits.maxRoutePoints, 2000);

    final me = await api.getMe('secret-token');
    expect(me.data.contributorId, 'c-1');

    final report = await api.getOwnReport('rep-1', 'secret-token');
    expect(report.data['receipt']['report_id'], 'rep-1');
    expect(log.lastServerRevision, '69ed33c');

    final latest = log.entries.first;
    expect(latest.requestId, 'req-/api/v1/reports/rep-1');
    expect(latest.reportId, 'rep-1');
    expect(latest.clientEventId, 'evt-1');
    expect(latest.toString().contains('secret-token'), isFalse);
  });
}

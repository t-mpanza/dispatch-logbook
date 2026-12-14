// BACKEND CANARY — the live read-check. SKIPPED everywhere except the
// dedicated canary workflow, which runs it with RUN_CANARY=true and
// emails theolusmpanza@gmail.com on failure (Sir Kiddow, 2026-12-14).
import 'package:dispatch_diary/data/services/aws_auto_login_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';

const _runCanary = bool.fromEnvironment('RUN_CANARY');

void main() {
  test(
    'live backend read check',
    () async {
      if (!_runCanary) return; // normal suites never hit the network

      final token = await AwsAutoLoginService.login();
      expect(token, isNotNull, reason: 'auto-login failed');

      // A cheap READ against the live AppSync endpoint — the same
      // pipeline every commit uses.
      final res = await http.post(
        Uri.parse('https://w2jsgqhlgngcfn3d27xvl2r6iq.appsync-api.eu-central-1.amazonaws.com/graphql'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'query': r'''
          query {
            listFactoryPersonnel {
              idFactory_Personnel
              active
            }
          }
          ''',
        }),
      );
      expect(res.statusCode, 200, reason: 'canary HTTP ${res.statusCode}');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['errors'], isNull, reason: 'canary GraphQL errors');
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: _runCanary ? false : 'canary disabled — RUN_CANARY dart-define',
  );
}

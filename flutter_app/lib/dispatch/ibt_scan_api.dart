import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../data/services/appsync_manifest_service.dart';
import '../data/services/aws_auto_login_service.dart';
import '../data/services/diagnostics_service.dart';
import '../data/services/scan_log_service.dart';
import 'models/json_helpers.dart';

/// The `createDispatchDeliveryINV_V2` commit — the scan becomes the system
/// of record the moment the backend answers `successful == 1`.
sealed class ScanCommitResult {
  const ScanCommitResult();
}

final class ScanCommitSuccess extends ScanCommitResult {
  const ScanCommitSuccess({this.name, this.scanTime});
  final String? name;
  final String? scanTime;
}

final class ScanCommitDuplicate extends ScanCommitResult {
  const ScanCommitDuplicate({this.name, this.scanTime, this.previousReg});
  final String? name;
  final String? scanTime;

  /// The truck the backend says the tyre is already loaded on — the key
  /// for the duplicate-reconciliation path (flaky-AP self-healing).
  final String? previousReg;
}

final class ScanCommitRejected extends ScanCommitResult {
  const ScanCommitRejected();
}

class ScanCommitException implements Exception {
  const ScanCommitException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The fixed operator for IBT scans (no badge flow).
class IbtScanApi {
  IbtScanApi._();

  static const String fixedOperator = 'Theolus Mpanza';
  static const int locationId = 12;

  static const String _endpoint =
      'https://w2jsgqhlgngcfn3d27xvl2r6iq.appsync-api.eu-central-1.amazonaws.com/graphql';

  static int? _cachedOperatorId;
  static String? _cachedOperatorName;

  /// Resolve the fixed operator's idFactory_Personnel once per process.
  ///
  /// Path 1: `listFactoryPersonnel` (read-only — `getUserPoolPersonnel` has
  /// a live side effect: every call shape creates a new personnel row).
  /// Prefers the ACTIVE row with a real badge uid (the 30000000-uid rows
  /// are auto-generated duplicates).
  /// Path 2 (fallback): `getUserPoolPersonnel` with FIXED args (email '')
  /// so repeated calls can never proliferate more rows.
  ///
  /// Network/auth failures PROPAGATE as ScanCommitException so the UI can
  /// say "connection failed" — null means the operator truly was not found.
  /// The pure name selector — RV1: the operator is whoever Settings
  /// says. [operatorName] is the configured despatcher name (one token =
  /// first OR last name; two+ tokens = first + last). Active rows only;
  /// a real badge uid (not the shared 30000000 placeholder) wins.
  static int? selectOperatorId(
    List<Map<String, dynamic>> rows,
    String operatorName,
  ) {
    final tokens = operatorName
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return null;

    bool nameMatches(Map<String, dynamic> row) {
      final fn = (jsonString(row['first_name'] ?? '') ?? '').trim().toLowerCase();
      final ln = (jsonString(row['last_name'] ?? '') ?? '').trim().toLowerCase();
      if (tokens.length >= 2) {
        return fn == tokens.first && ln == tokens.last;
      }
      return fn == tokens.single || ln == tokens.single;
    }

    int? best;
    for (final row in rows) {
      if (!nameMatches(row)) continue;
      if (jsonInt(row['active']) != 1) continue;
      final uid = jsonString(row['uid']) ?? '';
      final id = jsonInt(row['idFactory_Personnel']);
      if (id == null) continue;
      if (uid.isNotEmpty && uid != '30000000') return id;
      best ??= id;
    }
    return best;
  }

  /// Resolve the configured despatcher's idFactory_Personnel once per
  /// process. RV1: [operatorName] comes from Settings. When it is empty
  /// the LEGACY fallback keeps the pre-existing screens working exactly
  /// as before (no destructive changes during the transition).
  static Future<int?> resolveOperatorId({String? operatorName}) async {
    final name = (operatorName ?? '').trim().isEmpty
        ? 'Theolus Mpanza'
        : operatorName!.trim();
    // M1: the cache is keyed by NAME — changing the operator in Settings
    // mid-session resolves the new person instead of returning a stale id.
    if (_cachedOperatorId != null && _cachedOperatorName == name) {
      return _cachedOperatorId;
    }
    final tokens = name
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final firstName = tokens.isNotEmpty ? tokens.first : '';
    final lastName = tokens.length >= 2 ? tokens.last : '';

    const listQuery = r'''
    query MyQuery {
      listFactoryPersonnel {
        idFactory_Personnel
        first_name
        last_name
        uid
        active
      }
    }
    ''';

    final data = await _post(query: listQuery);
    final rows = jsonMapList(data['listFactoryPersonnel']);

    final selected = selectOperatorId(rows, name);
    if (selected != null) {
      _cachedOperatorId = selected;
      _cachedOperatorName = name;
      return selected;
    }

    try {
      const poolQuery = r'''
      query MyQuery($first_name: String, $last_name: String, $email: String) {
        getUserPoolPersonnel(getUserPoolPersonnel: {first_name: $first_name, last_name: $last_name, email: $email}) {
          idFactory_Personnel
        }
      }
      ''';
      final poolData = await _post(
        query: poolQuery,
        variables: {'first_name': firstName, 'last_name': lastName, 'email': ''},
      );
      final poolRows = jsonMapList(poolData['getUserPoolPersonnel']);
      final id = poolRows.isEmpty
          ? null
          : jsonInt(poolRows.first['idFactory_Personnel']);
      if (id != null) {
        _cachedOperatorId = id;
        _cachedOperatorName = name;
        return id;
      }
    } catch (_) {}

    return null;
  }

  static Map<String, dynamic> buildScanPayload({
    required String uid,
    required String registration,
    required int personnelId,
    String? documentNo,
    int loaded = 1,
    int location = locationId,
  }) {
    return {
      'uid': uid,
      'registration': registration,
      'personnel_id': personnelId,
      // document_no is NULLABLE on the live input (introspected
      // 2026-12-10) — MANUAL scans commit without it.
      'document_no': ?documentNo,
      'loaded': loaded,
      'location_id': location,
    };
  }

  /// Connection-class failures (retryable) vs GraphQL/validation errors
  /// (never retried — they would fail identically).
  static bool isConnectionFailure(String message) {
    final m = message.toLowerCase();
    return m.contains('connection failed') ||
        m.contains('timeout') ||
        m.contains('closed') ||
        m.contains('socket');
  }

  /// Parse the mutation response defensively (Ints, not bools).
  ///
  /// LIVE-VERIFIED SHAPE + SENTINEL (2026-11-07):
  /// - The resolver returns `createDispatchDeliveryINV_V2` as a SINGLE
  ///   OBJECT (`DispatchDeliveryLog` is object-typed in the SDL). Reading it
  ///   through [jsonMapList] silently produced an empty row on every scan →
  ///   `successful=0, duplicate=0` → "Scan rejected by system" while the
  ///   backend recorded the tyre. [jsonMapField] accepts the object shape
  ///   AND the legacy single-element list shape.
  /// - The backend uses the factory-wide sentinel convention — `0` = no,
  ///   ANY non-zero = yes. A real duplicate scan returned
  ///   `duplicate_scan: 2` (not 1); truthy `!= 0` covers both sentinels.
  static ScanCommitResult parseCommitResponse(Map<String, dynamic> data) {
    final row = jsonMapField(data['createDispatchDeliveryINV_V2']);

    final successful = jsonInt(row['successful']) ?? 0;
    final duplicate = jsonInt(row['duplicate_scan']) ?? 0;
    final name = jsonString(row['name']);
    final scanTime = jsonString(row['scan_time']);

    if (successful != 0) {
      return ScanCommitSuccess(name: name, scanTime: scanTime);
    }
    if (duplicate != 0) {
      return ScanCommitDuplicate(
        name: name,
        scanTime: scanTime,
        previousReg: jsonString(row['previous_reg']),
      );
    }
    return const ScanCommitRejected();
  }

  /// Commit the scan. NEVER throws for a well-formed rejection.
  ///
  /// LIVE-VERIFIED (2026-12-03): the production schema has exactly ONE
  /// commit mutation — `createDispatchDeliveryINV_V2` — with input
  /// fields `uid, personnel_id, registration, document_no, location_id,
  /// loaded`. There is NO slip_id, NO DIBT_V2/IBT_V2, NO
  /// undoDispatchDelivery (those came from the reconstructed v3 app's
  /// MOCK schema). The document_no carries the stream — the app-05
  /// contract — and offload is `loaded: 0`. Adding slip_id to the
  /// mutation broke EVERY scan with a FieldUndefined validation error
  /// (device report 2026-12-03).
  static Future<ScanCommitResult> commitScan({
    required String uid,
    required String registration,
    required int personnelId,
    String? documentNo,
    int loaded = 1,
    String screen = 'unknown',
  }) async {
    const mutation = r'''
    mutation MyMutation($uid: String, $registration: String, $personnel_id: Int, $document_no: String, $loaded: Int, $location_id: Int) {
      createDispatchDeliveryINV_V2(createDispatchDeliveryINV_V2: {uid: $uid, registration: $registration, personnel_id: $personnel_id, document_no: $document_no, loaded: $loaded, location_id: $location_id}) {
        successful
        duplicate_scan
        previous_reg
        scan_time
        name
      }
    }
    ''';

    final variables = buildScanPayload(
      uid: uid,
      registration: registration,
      personnelId: personnelId,
      documentNo: documentNo,
      loaded: loaded,
    );

    unawaited(
      ScanLogService.log(
        screen: screen,
        event: 'commit_request',
        uid: uid,
        registration: registration,
        documentNo: documentNo,
        detail: variables,
      ),
    );

    Map<String, dynamic> data;
    try {
      data = await _post(query: mutation, variables: variables);
    } on ScanCommitException catch (e) {
      unawaited(
        DiagnosticsService.record(
          severity: 'error',
          source: 'scan_commit',
          message: 'Scan commit failed: ${e.message}',
          context: {'screen': screen, 'uid': uid, 'document_no': documentNo},
        ),
      );
      unawaited(
        ScanLogService.log(
          screen: screen,
          event: 'commit_exception',
          uid: uid,
          registration: registration,
          documentNo: documentNo,
          detail: e.message,
        ),
      );
      // Flaky-AP self-healing (Sir Kiddow, 2026-12-07): when the
      // connection drops mid-commit the mutation MAY have landed
      // backend-side while the response was lost. Retry ONCE on
      // connection-class failures — a landed commit surfaces as
      // duplicate_scan and the UI reconciles instead of dead-ending.
      // Validation errors are never retried: they fail identically.
      if (IbtScanApi.isConnectionFailure(e.message)) {
        data = await _post(query: mutation, variables: variables);
      } else {
        rethrow;
      }
    }

    final result = parseCommitResponse(data);
    unawaited(
      ScanLogService.log(
        screen: screen,
        event: 'commit_response',
        uid: uid,
        registration: registration,
        documentNo: documentNo,
        detail: {
          'raw': data,
          'verdict': result.runtimeType.toString(),
        },
      ),
    );
    return result;
  }

  /// POST with a self-healing session: on auth-flavoured failures the app
  /// silently re-authenticates once and retries — every query and mutation
  /// goes through this, so nothing ever surfaces a login wall.
  static Future<Map<String, dynamic>> _post({
    required String query,
    Map<String, dynamic> variables = const {},
    String? explicitToken,
  }) async {
    try {
      return await _postOnce(
        query: query,
        variables: variables,
        explicitToken: explicitToken,
      );
    } on ScanCommitException catch (e) {
      final isAuth = e.message.contains('401') ||
          e.message.contains('Unauthorized') ||
          e.message.contains('token');
      if (!isAuth || explicitToken != null) rethrow;

      final fresh = await AwsAutoLoginService.login();
      if (fresh == null || fresh.isEmpty) rethrow;
      return await _postOnce(
        query: query,
        variables: variables,
        explicitToken: fresh,
      );
    }
  }

  static Future<Map<String, dynamic>> _postOnce({
    required String query,
    Map<String, dynamic> variables = const {},
    String? explicitToken,
  }) async {
    final idToken =
        explicitToken ?? await AppSyncManifestService.getValidIdToken();
    if (idToken == null || idToken.isEmpty) {
      throw const ScanCommitException('No session');
    }

    final http.Client client = http.Client();
    try {
      final res = await client
          .post(
            Uri.parse(_endpoint),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $idToken',
            },
            body: jsonEncode({'query': query, 'variables': variables}),
          )
          .timeout(const Duration(seconds: 20));

      if (res.statusCode != 200) {
        throw ScanCommitException(
          'AppSync error (${res.statusCode}): ${res.body}',
        );
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (body['errors'] != null && (body['errors'] as List).isNotEmpty) {
        throw ScanCommitException(
          'AppSync GraphQL Error: ${body['errors'][0]['message']}',
        );
      }
      return body['data'] as Map<String, dynamic>? ?? const {};
    } on ScanCommitException {
      rethrow;
    } catch (e) {
      throw ScanCommitException('Connection failed: $e');
    } finally {
      client.close();
    }
  }
}

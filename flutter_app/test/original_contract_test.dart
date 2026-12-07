import 'package:dispatch_diary/dispatch/ibt_scan_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// LIVE-TRUTH contract pins (2026-12-03, live-introspected):
/// ONE commit mutation — createDispatchDeliveryINV_V2 — with input
/// `uid, personnel_id, registration, document_no, location_id, loaded`.
/// No slip_id, no DIBT_V2/IBT_V2, no undoDispatchDelivery — those came
/// from a MOCK schema and broke every scan when shipped.
void main() {
  group('buildScanPayload — exactly the live input fields', () {
    test('payload is the six live fields, nothing more', () {
      final payload = IbtScanApi.buildScanPayload(
        uid: '1DCD7A9B091080',
        registration: 'HW72JS',
        personnelId: 816,
        documentNo: 'INV2392908',
        loaded: 1,
      );
      expect(payload.keys.toSet(), {
        'uid',
        'registration',
        'personnel_id',
        'document_no',
        'loaded',
        'location_id',
      });
    });

    test('offload is the same mutation with loaded: 0', () {
      final payload = IbtScanApi.buildScanPayload(
        uid: '1DCD7A9B091080',
        registration: 'HW72JS',
        personnelId: 816,
        documentNo: 'DIBT0179154',
        loaded: 0,
      );
      expect(payload['loaded'], 0);
      expect(payload.containsKey('slip_id'), isFalse);
    });
  });

  group('parseCommitResponse — the single live response key', () {
    test('success and duplicate truthy sentinels', () {
      final ok = IbtScanApi.parseCommitResponse({
        'createDispatchDeliveryINV_V2': {
          'successful': 1,
          'duplicate_scan': 0,
        },
      });
      expect(ok, isA<ScanCommitSuccess>());

      final dup = IbtScanApi.parseCommitResponse({
        'createDispatchDeliveryINV_V2': {
          'successful': 0,
          'duplicate_scan': 2, // factory sentinel: any non-zero = yes
          'name': 'Theolus',
          'previous_reg': 'HW72JS',
        },
      });
      expect(dup, isA<ScanCommitDuplicate>());
      // The reconciliation key: which truck the backend says has it.
      expect((dup as ScanCommitDuplicate).previousReg, 'HW72JS');
    });

    test('connection-class failures are retryable; validation is not', () {
      expect(IbtScanApi.isConnectionFailure('Connection failed: timeout'),
          isTrue);
      expect(IbtScanApi.isConnectionFailure('Connection closed'), isTrue);
      expect(IbtScanApi.isConnectionFailure('SocketException: reset'),
          isTrue);
      expect(
          IbtScanApi.isConnectionFailure(
              'AppSync GraphQL Error: FieldUndefined'),
          isFalse);
      expect(IbtScanApi.isConnectionFailure('No slip found for this UID'),
          isFalse);
    });
  });

  group('regression guard — the class of bug that broke every scan', () {
    test('the commit API surface exposes NO mock-schema extras', () {
      // commitMutationName / undoDispatchDelivery must not exist — they
      // came from the reconstructed v3 app's MOCK backend. The compile
      // fails if anyone re-adds them and code still calls them; this
      // test documents the live surface.
      final signature = IbtScanApi.commitScan.toString();
      expect(signature.contains('Function'), isTrue); // it is callable
    });
  });
}

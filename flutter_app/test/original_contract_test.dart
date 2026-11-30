import 'package:dispatch_diary/dispatch/dispatch_api.dart';
import 'package:dispatch_diary/dispatch/domain/document_number.dart';
import 'package:dispatch_diary/dispatch/ibt_scan_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// RV5-RV8 — the original scanner's backend contracts adopted:
/// per-stream commits, slip_id in the payload, undoDispatchDelivery,
/// and getTruckLoad hydration.
void main() {
  group('commitMutationName — one mutation per stream (RV5)', () {
    test('invoice/AMS/rejects ride the INV mutation', () {
      expect(
        IbtScanApi.commitMutationName(DocumentStream.inv),
        'createDispatchDeliveryINV_V2',
      );
      expect(
        IbtScanApi.commitMutationName(DocumentStream.amsInv),
        'createDispatchDeliveryINV_V2',
      );
      expect(
        IbtScanApi.commitMutationName(DocumentStream.rejects),
        'createDispatchDeliveryINV_V2',
      );
    });

    test('dibt and ibt get their own mutations', () {
      expect(
        IbtScanApi.commitMutationName(DocumentStream.dibt),
        'createDispatchDeliveryDIBT_V2',
      );
      expect(
        IbtScanApi.commitMutationName(DocumentStream.ibt),
        'createDispatchDeliveryIBT_V2',
      );
    });
  });

  group('buildScanPayload — slip_id rides the v3 input shape', () {
    test('absent by default (backward compatible)', () {
      final payload = IbtScanApi.buildScanPayload(
        uid: '1DCD7A9B091080',
        registration: 'HW72JS',
        personnelId: 816,
        documentNo: 'INV2392908',
      );
      expect(payload.containsKey('slip_id'), isFalse);
    });

    test('included when known', () {
      final payload = IbtScanApi.buildScanPayload(
        uid: '1DCD7A9B091080',
        registration: 'HW72JS',
        personnelId: 816,
        documentNo: 'DIBT0179154',
        slipId: 1060772,
      );
      expect(payload['slip_id'], 1060772);
    });
  });

  group('parseCommitResponse — stream-keyed', () {
    test('reads a DIBT mutation response under its own key', () {
      final result = IbtScanApi.parseCommitResponse(
        {
          'createDispatchDeliveryDIBT_V2': {
            'successful': 1,
            'duplicate_scan': 0,
          },
        },
        key: 'createDispatchDeliveryDIBT_V2',
      );
      expect(result, isA<ScanCommitSuccess>());
    });

    test('defaults to the INV key (existing behaviour)', () {
      final result = IbtScanApi.parseCommitResponse({
        'createDispatchDeliveryINV_V2': {
          'successful': 0,
          'duplicate_scan': 2,
          'name': 'Theolus',
        },
      });
      expect(result, isA<ScanCommitDuplicate>());
    });
  });

  group('TruckLoadManifest — getTruckLoad hydration (RV7)', () {
    test('parses invoices, dibts and IBT line tyres with loaded state',
        () {
      final manifest = TruckLoadManifest.parse({
        'getTruckLoad': {
          'registration': 'HW72JS',
          'invoices': [
            {
              'customerName': 'EPS',
              'document_no': 'INV2392908',
              'total': 2,
              'slips': [
                {
                  'idSlip': 1,
                  'uid': 'AAAA',
                  'slip_number': 1001,
                  'loaded': 1,
                  'make': 'GOOD YEAR',
                },
                {
                  'idSlip': 2,
                  'uid': 'BBBB',
                  'slip_number': 1002,
                  'loaded': 0,
                },
              ],
            },
          ],
          'dibts': [
            {
              'customerName': 'EPS',
              'document_no': 'DIBT0179154',
              'total': 1,
              'slips': [
                {
                  'idSlip': 3,
                  'uid': 'CCCC',
                  'slip_number': 1003,
                  'loaded': 1,
                },
              ],
            },
          ],
          'ibts': [
            {
              'description': 'IBT122773',
              'total': 2,
              'lineItems': [
                {
                  'description': '315/80R22.5 M90L',
                  'rcs_code': 'RCS317',
                  'size_id': 70,
                  'rubber_id': 36,
                  'total': 2,
                  'tyres': [
                    {
                      'idSlip': 4,
                      'uid': 'DDDD',
                      'slip_number': 1004,
                      'loaded': 1,
                    },
                  ],
                },
              ],
            },
          ],
        },
      });

      expect(manifest.registration, 'HW72JS');
      expect(manifest.invoiceSlips.length, 2);
      expect(manifest.dibtSlips.length, 1);
      expect(manifest.ibtLines.length, 1);
      expect(manifest.ibtLines.single.rcsCode, 'RCS317');
      expect(manifest.ibtLines.single.tyres.single.isLoaded, isTrue);
      // loadedCount spans every manifest: 1 inv + 1 dibt + 1 ibt tyre.
      expect(manifest.loadedCount, 3);
    });

    test('empty truck parses cleanly', () {
      final manifest = TruckLoadManifest.parse({
        'getTruckLoad': {
          'registration': 'NEWREG',
          'invoices': <dynamic>[],
          'dibts': <dynamic>[],
          'ibts': <dynamic>[],
        },
      });
      expect(manifest.registration, 'NEWREG');
      expect(manifest.loadedCount, 0);
    });
  });
}

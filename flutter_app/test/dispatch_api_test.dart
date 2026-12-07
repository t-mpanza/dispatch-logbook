import 'package:dispatch_diary/dispatch/dispatch_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// Country Loads' block-level invoice fetch — the CUSTOMER and TOTAL
/// live on the inv object (live-verified shape), not on the slips.
void main() {
  group('DeliveryDocumentBlock.fromJson', () {
    test('parses the block-level customer + total + slips', () {
      final block = DeliveryDocumentBlock.fromJson('INV2392908', {
        'customerName': 'EPS COURIERS SERVICES',
        'customerCode': 'EPS01',
        'total': '3',
        'slips': [
          {
            'slip_number': 96975621,
            'uid': '1DCD7A9B091080',
            'size': '295/80R22.5',
            'make': 'AEOLUS',
            'loaded': 0,
          },
          {
            'slip_number': 96975622,
            'uid': '1DCD7A9B091081',
            'loaded': 1,
          },
          {'slip_number': '96975623', 'uid': '1DCD7A9B091082'},
        ],
      });

      expect(block.documentNo, 'INV2392908');
      expect(block.customerName, 'EPS COURIERS SERVICES');
      expect(block.customerCode, 'EPS01');
      expect(block.total, 3); // number-as-string tolerated
      expect(block.slips.length, 3);
      expect(block.slips.first.slipNumber, 96975621);
      expect(block.slips.first.size, '295/80R22.5');
      expect(block.slips[1].isLoaded, isTrue);
      expect(block.slips[2].isLoaded, isFalse);
    });

    test('tolerates a minimal / missing block', () {
      final block = DeliveryDocumentBlock.fromJson('INV1', {});
      expect(block.customerName, isNull);
      expect(block.total, isNull);
      expect(block.slips, isEmpty);
    });
  });
}

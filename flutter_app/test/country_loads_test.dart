import 'package:dispatch_diary/dispatch/domain/country_loads.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:flutter_test/flutter_test.dart';

/// Country Loads — 1 customer to many INVs; the customer name is the
/// identifier; scans map back to the customer through the INV slips.
void main() {
  group('CountryLoadAggregator', () {
    test('merges one customer across multiple INVs', () {
      final rows = CountryLoadAggregator.aggregate([
        CountryInvoice(
          documentNo: 'INV2392908',
          customerName: 'EPS COURIERS SERVICES',
          total: 3,
          slips: [
            SlipTyre(uid: 'AAA', slipNumber: 1, loaded: 1),
            SlipTyre(uid: 'BBB', slipNumber: 2, loaded: 1),
            SlipTyre(uid: 'CCC', slipNumber: 3),
          ],
        ),
        CountryInvoice(
          documentNo: 'INV2393100',
          customerName: 'EPS COURIERS SERVICES',
          total: 2,
          slips: [
            SlipTyre(uid: 'DDD', slipNumber: 4),
            SlipTyre(uid: 'EEE', slipNumber: 5),
          ],
        ),
        CountryInvoice(
          documentNo: 'INV2393200',
          customerName: 'KANYI ILANGA TRADING',
          total: 1,
          slips: [SlipTyre(uid: 'FFF', slipNumber: 6)],
        ),
      ]);

      expect(rows.length, 2);
      final eps = rows.firstWhere(
        (r) => r.customerName == 'EPS COURIERS SERVICES',
      );
      expect(eps.invoices.length, 2);
      expect(eps.totalTyres, 5);
      expect(eps.loadedTyres, 2);
      expect(eps.isComplete, isFalse);
    });

    test('invoices without a customer are skipped', () {
      final rows = CountryLoadAggregator.aggregate([
        CountryInvoice(documentNo: 'INV1', customerName: '   '),
        CountryInvoice(
          documentNo: 'INV2',
          customerName: 'CUSTOMER A',
          total: 1,
          slips: [SlipTyre(uid: 'A1', slipNumber: 1)],
        ),
      ]);
      expect(rows.length, 1);
      expect(rows.single.customerName, 'CUSTOMER A');
    });

    test('rowForUid maps a scanned tyre to its customer', () {
      final rows = CountryLoadAggregator.aggregate([
        CountryInvoice(
          documentNo: 'INV2392908',
          customerName: 'EPS',
          slips: [SlipTyre(uid: '1DCD7A9B091080', slipNumber: 96975621)],
        ),
        CountryInvoice(
          documentNo: 'INV2393200',
          customerName: 'KANYI',
          slips: [SlipTyre(uid: '1DBA0297021080', slipNumber: 98962067)],
        ),
      ]);
      final row = CountryLoadAggregator.rowForUid(rows, '1DCD7A9B091080');
      expect(row, isNotNull);
      expect(row!.customerName, 'EPS');
      expect(CountryLoadAggregator.rowForUid(rows, 'FFFFFFFFFFFFFFFF'), isNull);

      final inv = CountryLoadAggregator.invoiceForUid(rows, '1DBA0297021080');
      expect(inv, isNotNull);
      expect(inv!.documentNo, 'INV2393200');
    });

    test('a customer is complete only when ALL its tyres are loaded', () {
      final rows = CountryLoadAggregator.aggregate([
        CountryInvoice(
          documentNo: 'INV1',
          customerName: 'CUSTOMER 2',
          total: 2,
          slips: [
            SlipTyre(uid: 'A', slipNumber: 1, loaded: 1),
            SlipTyre(uid: 'B', slipNumber: 2, loaded: 1),
          ],
        ),
        CountryInvoice(
          documentNo: 'INV2',
          customerName: 'CUSTOMER 7',
          total: 3,
          slips: [
            SlipTyre(uid: 'C', slipNumber: 3, loaded: 1),
            SlipTyre(uid: 'D', slipNumber: 4),
            SlipTyre(uid: 'E', slipNumber: 5),
          ],
        ),
      ]);
      final two = rows.firstWhere((r) => r.customerName == 'CUSTOMER 2');
      final seven = rows.firstWhere((r) => r.customerName == 'CUSTOMER 7');
      expect(two.isComplete, isTrue);
      expect(seven.isComplete, isFalse);
      expect(seven.loadedTyres, 1);
    });
  });

  group('CountryLoadSheet persistence shape', () {
    test('sheet + rows + invoices round-trip through JSON', () {
      final sheet = CountryLoadSheet(
        dayKey: '2026-12-07',
        despatchedBy: 'Theolus',
        receivedBy: 'Bheki',
        updatedAt: 1700000000000,
        rows: [
          CountryLoadRow(customerName: 'EPS')
            ..markNumber = '2'
            ..reg = 'HW72JS'
            ..driver = 'Thabo'
            ..invoices.add(
              CountryInvoice(
                documentNo: 'INV2392908',
                customerName: 'EPS',
                total: 2,
                slips: [
                  SlipTyre(
                    uid: '1DCD7A9B091080',
                    slipNumber: 96975621,
                    loaded: 1,
                    previousReg: 'HW72JS',
                  ),
                ],
              ),
            ),
        ],
      );

      final restored = CountryLoadSheet.fromJson(sheet.toJson());
      expect(restored.dayKey, '2026-12-07');
      expect(restored.despatchedBy, 'Theolus');
      expect(restored.receivedBy, 'Bheki');
      expect(restored.rows.length, 1);
      final row = restored.rows.single;
      expect(row.markNumber, '2');
      expect(row.reg, 'HW72JS');
      expect(row.driver, 'Thabo');
      expect(row.invoices.single.documentNo, 'INV2392908');
      expect(row.invoices.single.slips.single.isLoaded, isTrue);
      expect(row.invoices.single.slips.single.previousReg, 'HW72JS');
      expect(restored.loadedTyres, 1);
    });
  });
}

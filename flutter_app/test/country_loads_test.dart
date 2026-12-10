import 'package:dispatch_diary/dispatch/domain/country_loads.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:flutter_test/flutter_test.dart';

/// Country Loads — REG == TRUCK: one sheet per truck; 1 customer to many
/// INVs; the mark number is a pure identifier, never the order.
void main() {
  group('CountryLoadAggregator', () {
    test('one row per INV — no customer grouping (per-INV numbering)', () {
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

      // Same customer across two INVs = TWO separate rows.
      expect(rows.length, 3);
      // Biggest quantity first (default scan order).
      expect(
        [for (final r in rows) r.totalTyres],
        [3, 2, 1],
      );
      final epsBig = rows[0];
      expect(epsBig.customerName, 'EPS COURIERS SERVICES');
      expect(epsBig.invoices.length, 1);
      expect(epsBig.invoices.single.documentNo, 'INV2392908');
      expect(epsBig.loadedTyres, 2);
      expect(epsBig.isComplete, isFalse);
    });

    test('invoices without a customer still get their own row', () {
      final rows = CountryLoadAggregator.aggregate([
        CountryInvoice(documentNo: 'INV1', customerName: '   '),
        CountryInvoice(
          documentNo: 'INV2',
          customerName: 'CUSTOMER A',
          total: 1,
          slips: [SlipTyre(uid: 'A1', slipNumber: 1)],
        ),
      ]);
      expect(rows.length, 2);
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

  group('CountryTruckSheet — REG owns the sheet', () {
    test('sheet + rows + invoices round-trip through JSON', () {
      final sheet = CountryTruckSheet(
        reg: 'HW72JS',
        driver: 'Thabo',
        despatchedBy: 'Theolus',
        receivedBy: 'Bheki',
        updatedAt: 1700000000000,
        rows: [
          CountryLoadRow(customerName: 'EPS')
            ..markNumber = '2'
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

      final restored = CountryTruckSheet.fromJson(sheet.toJson());
      expect(restored.reg, 'HW72JS');
      expect(restored.driver, 'Thabo');
      expect(restored.despatchedBy, 'Theolus');
      expect(restored.receivedBy, 'Bheki');
      expect(restored.rows.length, 1);
      final row = restored.rows.single;
      expect(row.markNumber, '2');
      expect(row.invoices.single.documentNo, 'INV2392908');
      expect(row.invoices.single.slips.single.isLoaded, isTrue);
      expect(row.invoices.single.slips.single.previousReg, 'HW72JS');
      expect(restored.loadedTyres, 1);
      expect(restored.totalTyres, 2);
      // What's still left (Sir Kiddow, 2026-12-09).
      expect(restored.remainingTyres, 1);
      expect(restored.rows.single.remainingTyres, 1);
      expect(restored.rows.single.invoices.single.remainingCount, 1);
      expect(restored.invoicesDone, 0);
      expect(restored.invoicesTotal, 1);
    });
    test('nextUp follows scan order — first incomplete row, top to bottom',
        () {
      final sheet = CountryTruckSheet(
        reg: 'HW72JS',
        rows: [
          CountryLoadRow(customerName: 'CUSTOMER 2')
            ..markNumber = '2'
            ..invoices.add(
              CountryInvoice(
                documentNo: 'INV1',
                customerName: 'CUSTOMER 2',
                total: 1,
                slips: [SlipTyre(uid: 'A', slipNumber: 1, loaded: 1)],
              ),
            ),
          CountryLoadRow(customerName: 'CUSTOMER 7')
            ..markNumber = '7'
            ..invoices.add(
              CountryInvoice(
                documentNo: 'INV2',
                customerName: 'CUSTOMER 7',
                total: 1,
                slips: [SlipTyre(uid: 'B', slipNumber: 2)],
              ),
            ),
        ],
      );
      // Customer 2 is complete → next up is customer 7.
      expect(sheet.nextUp!.customerName, 'CUSTOMER 7');
    });

    test('mark number is a pure identifier — rows keep list order', () {
      final sheet = CountryTruckSheet(
        reg: 'HW72JS',
        rows: [
          CountryLoadRow(customerName: 'CUSTOMER 7')..markNumber = '7',
          CountryLoadRow(customerName: 'CUSTOMER 2')..markNumber = '2',
          CountryLoadRow(customerName: 'CUSTOMER 1')..markNumber = '1',
        ],
      );
      // List order is the scan order, NOT the mark numbers.
      expect(
        [for (final r in sheet.rows) r.customerName],
        ['CUSTOMER 7', 'CUSTOMER 2', 'CUSTOMER 1'],
      );
    });
  });
}

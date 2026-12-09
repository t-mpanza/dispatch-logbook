import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../core/utils/formatters.dart';
import '../../dispatch/domain/country_loads.dart';
import '../models/entry.dart';

/// Selectable columns on the printed country-loads sheet.
enum CountryLoadColumn {
  number('NUMBER'),
  customer('CUSTOMER'),
  total('TOTAL'),
  loaded('LOADED'),
  remaining('LEFT'),
  reg('REG'),
  driver('DRIVER');

  const CountryLoadColumn(this.label);
  final String label;
}

/// Everything the printed country-loads sheet needs — the column set, the
/// customer-row subset and the sign-off names (Sir Kiddow, 2026-12-07).
/// REG == TRUCK (Sir Kiddow, 2026-12-08): one sheet per truck.
class CountryLoadPrintOptions {
  const CountryLoadPrintOptions({
    required this.reg,
    this.driver = '',
    this.dayKey = '',
    required this.despatchedBy,
    required this.receivedBy,
    required this.columns,
    required this.customerNames,
    required this.rows,
  });

  final String reg;
  final String driver;
  final String dayKey;
  final String despatchedBy;
  final String receivedBy;
  final List<CountryLoadColumn> columns;
  final Set<String> customerNames;
  final List<CountryLoadRow> rows;

  List<CountryLoadRow> get selectedRows =>
      rows.where((r) => customerNames.contains(r.customerName)).toList();
}

class PdfExportService {
  static Future<Uint8List> generateLoadingSheetPdf(
    Entry entry,
    String despatcherName,
  ) async {
    final pdf = pw.Document();
    final trips = entry.loadingSheetTrips ?? [];

    int totalTyres = 0;
    int totalMinutes = 0;

    for (final t in trips) {
      totalTyres += t.quantityLoaded;
      totalMinutes += t.effectiveDurationMinutes ?? 0;
    }

    final hours = totalMinutes ~/ 60;
    final mins = totalMinutes % 60;
    final timeFormatted = totalMinutes > 0
        ? (hours > 0
              ? '${hours}h ${mins}m (${totalMinutes}m)'
              : '$totalMinutes mins')
        : '0 mins';

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        build: (pw.Context context) {
          return [
            // Header
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'DESPATCH LOADING SHEET',
                  style: pw.TextStyle(
                    fontSize: 18,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.blue900,
                  ),
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'DATE: ${entry.dayKey}',
                      style: pw.TextStyle(
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'DESPATCHER: $despatcherName',
                      style: const pw.TextStyle(
                        fontSize: 10,
                        color: PdfColors.grey800,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 12),
            pw.Divider(thickness: 1.5, color: PdfColors.blue800),
            pw.SizedBox(height: 10),

            // Summary KPI
            pw.Container(
              padding: const pw.EdgeInsets.all(8),
              decoration: pw.BoxDecoration(
                color: PdfColors.grey100,
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
                border: pw.Border.all(color: PdfColors.grey300),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                children: [
                  _buildKpiItem('TOTAL TRUCKS', '${trips.length}'),
                  _buildKpiItem('TOTAL DURATION', timeFormatted),
                  _buildKpiItem('TOTAL TYRES LOADED', '$totalTyres'),
                ],
              ),
            ),
            pw.SizedBox(height: 14),

            // Main Trips Table
            pw.TableHelper.fromTextArray(
              headers: [
                '#',
                'TRIP / IBT',
                'REG',
                'DRIVER',
                'TYRES',
                'START',
                'FINISH',
                'DURATION',
              ],
              data: trips.asMap().entries.map((item) {
                final idx = item.key + 1;
                final t = item.value;
                final ibtTag = t.hasIbtDocuments
                    ? '\n(${t.ibtDocuments!.map((d) => d.documentNo).join(", ")})'
                    : '';
                final tripLabel =
                    (t.tripId.isEmpty ? 'TRIP $idx' : t.tripId) + ibtTag;

                return [
                  '$idx',
                  tripLabel,
                  t.reg.isEmpty ? '' : t.reg,
                  t.driverName.isEmpty ? '' : t.driverName,
                  '${t.quantityLoaded}',
                  AppFormatters.formatTimeHHmm(t.startTime),
                  AppFormatters.formatTimeHHmm(t.finishTime),
                  t.durationMinutes != null && t.durationMinutes! > 0
                      ? '${t.durationMinutes}m'
                      : '',
                ];
              }).toList(),
              headerStyle: pw.TextStyle(
                fontSize: 8,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
              ),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.blue800,
              ),
              rowDecoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
                ),
              ),
              cellStyle: const pw.TextStyle(fontSize: 9),
              cellAlignment: pw.Alignment.center,
              columnWidths: {
                0: const pw.FixedColumnWidth(24),
                1: const pw.FlexColumnWidth(3.2),
                2: const pw.FlexColumnWidth(2.2),
                3: const pw.FlexColumnWidth(2.2),
                4: const pw.FixedColumnWidth(44),
                5: const pw.FixedColumnWidth(44),
                6: const pw.FixedColumnWidth(44),
                7: const pw.FixedColumnWidth(48),
              },
            ),

            // (Itemized IBT manifest breakdown intentionally omitted —
            //  the loading sheet is a compliance document, not a manifest
            //  ledger. IBT detail lives in-app.)

            pw.SizedBox(height: 20),

            // (No signature blocks — the sheet is filled in by hand where
            //  needed after printing.)

            pw.Text(
              'Generated via Dispatch Diary on ${DateTime.now().toLocal()}',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey500),
            ),
          ];
        },
      ),
    );

    return pdf.save();
  }

  static pw.Widget _buildKpiItem(String label, String value) {
    return pw.Column(
      children: [
        pw.Text(
          label,
          style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: 12,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.blue900,
          ),
        ),
      ],
    );
  }

  static Future<void> printOrSharePdf(
    Entry entry,
    String despatcherName,
  ) async {
    final bytes = await generateLoadingSheetPdf(entry, despatcherName);
    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => bytes,
      name: 'LoadingSheet_${entry.dayKey}.pdf',
    );
  }

  // ── Country Loads sheet (landscape, selectable columns + rows) ─────────

  /// The printed country-loads sheet: landscape A4, the selected columns
  /// for the selected customer rows, DESPATCHED BY / RECEIVED BY sign-off
  /// blocks. Rows keep their chalk number so the yard matches chalk to
  /// customer.
  static Future<Uint8List> generateCountryLoadsPdf(
    CountryLoadPrintOptions options,
  ) async {
    final pdf = pw.Document();
    final rows = options.selectedRows;
    final columns = options.columns;

    final headers = [
      for (final c in columns) c.label,
      'INV NUMBERS',
    ];
    final data = <List<String>>[
      for (final row in rows)
        [
          for (final c in columns) _countryCell(row, c, options),
          row.invoices.map((i) => i.documentNo).join(', '),
        ],
    ];

    // Column widths: customer flexes, the rest are fixed-ish.
    final widths = <int, pw.TableColumnWidth>{};
    for (var i = 0; i < columns.length; i++) {
      widths[i] = switch (columns[i]) {
        CountryLoadColumn.customer => const pw.FlexColumnWidth(3.4),
        CountryLoadColumn.driver => const pw.FlexColumnWidth(2.4),
        _ => const pw.FlexColumnWidth(1.4),
      };
    }
    widths[columns.length] = const pw.FlexColumnWidth(3.2);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(26),
        build: (pw.Context context) {
          return [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'COUNTRY LOADS',
                  style: pw.TextStyle(
                    fontSize: 18,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.blue900,
                  ),
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'TRUCK: ${options.reg.isEmpty ? '___________' : options.reg}'
                      '${options.driver.isEmpty ? '' : '  ·  DRIVER: ${options.driver}'}',
                      style: pw.TextStyle(
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    if (options.dayKey.isNotEmpty) ...[
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'DATE: ${options.dayKey}',
                        style: pw.TextStyle(
                          fontSize: 10,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    ],
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'DESPATCHED BY: ${options.despatchedBy.isEmpty ? '___________' : options.despatchedBy}',
                      style: const pw.TextStyle(
                        fontSize: 10,
                        color: PdfColors.grey800,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'RECEIVED BY: ${options.receivedBy.isEmpty ? '___________' : options.receivedBy}',
                      style: const pw.TextStyle(
                        fontSize: 10,
                        color: PdfColors.grey800,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 10),
            pw.Divider(thickness: 1.5, color: PdfColors.blue800),
            pw.SizedBox(height: 10),
            pw.TableHelper.fromTextArray(
              headers: headers,
              data: data,
              headerStyle: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
              ),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.blue800,
              ),
              rowDecoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
                ),
              ),
              cellStyle: const pw.TextStyle(fontSize: 10),
              cellAlignment: pw.Alignment.center,
              columnWidths: widths,
            ),
            pw.SizedBox(height: 24),
            // Sign-off blocks (print-time; also filled by hand when empty).
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.SizedBox(
                  width: 250,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Divider(thickness: 0.7, color: PdfColors.black),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'DESPATCHED BY (signature)',
                        style: const pw.TextStyle(
                          fontSize: 8,
                          color: PdfColors.grey700,
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(
                  width: 250,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Divider(thickness: 0.7, color: PdfColors.black),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'RECEIVED BY (signature)',
                        style: const pw.TextStyle(
                          fontSize: 8,
                          color: PdfColors.grey700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Generated via Dispatch Diary on ${DateTime.now().toLocal()}',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey500),
            ),
          ];
        },
      ),
    );

    return pdf.save();
  }

  static String _countryCell(
    CountryLoadRow row,
    CountryLoadColumn c,
    CountryLoadPrintOptions options,
  ) {
    return switch (c) {
      CountryLoadColumn.number => row.markNumber ?? '',
      CountryLoadColumn.customer => row.customerName,
      CountryLoadColumn.total => '${row.totalTyres}',
      CountryLoadColumn.loaded => '${row.loadedTyres}',
      CountryLoadColumn.remaining => '${row.remainingTyres}',
      CountryLoadColumn.reg => options.reg,
      CountryLoadColumn.driver => options.driver,
    };
  }

  static Future<void> printCountryLoadsPdf(
    CountryLoadPrintOptions options,
  ) async {
    final bytes = await generateCountryLoadsPdf(options);
    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => bytes,
      name: 'CountryLoads_${options.dayKey}.pdf',
    );
  }
}

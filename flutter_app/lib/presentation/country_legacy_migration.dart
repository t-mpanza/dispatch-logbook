import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/utils/id_generator.dart';
import '../data/models/entry.dart';
import '../data/models/loading_sheet_trip.dart';
import '../data/repositories/entry_repository.dart';
import '../data/services/database_service.dart';
import '../dispatch/domain/country_loads.dart';

/// Shared legacy migration: old per-CUSTOMER country sheets (one JSON
/// day-sheet in the v11 table) split into PER-INV rows on per-REG
/// entries (Sir Kiddow, 2026-12-10/11: NO invoice grouping, ever).
///
/// Runs from BOTH the country home and the country truck screen, so an
/// old grouped sheet is expanded no matter which screen opens first.
Future<void> migrateLegacyCountrySheet(
  BuildContext context,
  String dayKey,
) async {
  final raw = await DatabaseService.getCountryLoadsData(dayKey);
  if (raw == null) return;
  final existing = (await DatabaseService.getEntriesByDay(dayKey))
      .where((e) => e.tags.any((t) => t.toLowerCase() == 'country'));
  if (existing.isNotEmpty) return;
  Map<String, dynamic> old;
  try {
    old = jsonDecode(raw) as Map<String, dynamic>;
  } catch (_) {
    return;
  }
  final byReg = <String, List<Map<String, dynamic>>>{};
  final despatched = old['despatchedBy']?.toString() ?? '';
  final received = old['receivedBy']?.toString() ?? '';
  for (final r in (old['rows'] as List? ?? const [])) {
    if (r is! Map<String, dynamic>) continue;
    final reg = (r['reg']?.toString() ?? '').trim().toUpperCase();
    byReg.putIfAbsent(reg.isEmpty ? 'UNASSIGNED' : reg, () => []).add(r);
  }
  if (!context.mounted) return;
  final repo = context.read<EntryRepository>();
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final entry in byReg.entries) {
    final reg = entry.key;
    final rows = <CountryLoadRow>[];
    var driver = '';
    for (final r in entry.value) {
      driver = r['driver']?.toString() ?? driver;
      final customer = r['customerName']?.toString() ?? '';
      // Every invoice becomes its OWN row — the old customer-level chalk
      // number is dropped (new per-INV numbers are assigned on staging).
      for (final inv in (r['invoices'] as List? ?? const [])) {
        if (inv is! Map<String, dynamic>) continue;
        final invoice = CountryInvoice.fromJson(inv);
        final row = CountryLoadRow(
          customerName: invoice.customerName?.isNotEmpty == true
              ? invoice.customerName!
              : customer,
        );
        row.invoices.add(invoice);
        rows.add(row);
      }
    }
    rows.sort((a, b) => b.totalTyres.compareTo(a.totalTyres));
    if (rows.isEmpty) continue;
    final sheet = CountryTruckSheet(
      reg: reg == 'UNASSIGNED' ? '' : reg,
      driver: driver,
      despatchedBy: despatched,
      receivedBy: received,
      rows: rows,
    );
    final trip = LoadingSheetTrip(
      id: IdGenerator.generate(),
      reg: sheet.reg,
      driverName: driver,
      tripId: 'COUNTRY',
      quantityLoaded: sheet.loadedTyres,
      targetQuantity: sheet.totalTyres > 0 ? sheet.totalTyres : null,
      startTime: now,
      createdAt: now,
      countrySheetJson: jsonEncode(sheet.toJson()),
    );
    await repo.saveEntry(Entry(
      id: IdGenerator.generate(),
      title: sheet.reg.isEmpty ? 'COUNTRY' : 'COUNTRY · ${sheet.reg}',
      tags: const ['country'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [trip],
      expectedTotal: sheet.totalTyres > 0 ? sheet.totalTyres : null,
      createdAt: now,
      updatedAt: now,
      dayKey: dayKey,
      monthKey: dayKey.length >= 7 ? dayKey.substring(0, 7) : '',
      yearKey: dayKey.length >= 4 ? dayKey.substring(0, 4) : '',
    ));
  }
  await DatabaseService.deleteCountryLoadsData(dayKey);
}

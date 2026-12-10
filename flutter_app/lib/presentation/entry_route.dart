import 'package:flutter/material.dart';

import '../data/models/entry.dart';
import 'screens/entry_detail_screen.dart';
import 'screens/scraps_screen.dart';
import 'screens/stocks_entry_detail_screen.dart';
import 'screens/truck_screen.dart';
import 'screens/country_truck_screen.dart';

/// Smart entry detection: STOCKS (IBT) entries get their dedicated screen,
/// SCRAPS entries get the scrap run-out screen, everything else uses the
/// standard entry detail flow.
///
/// A truck carrying an IBT ALONGSIDE INV/DIBT docs is still a truck
/// (Sir Kiddow, 2026-12-10: staging an IBT with other documents made the
/// entry flip to stocks and lose the docs).
bool isStocksEntry(Entry entry) {
  final title = entry.title.trim().toUpperCase();
  if (title.startsWith('STOCKS')) return true;
  if (entry.tags.any((t) => t.toLowerCase() == 'stocks')) return true;
  // Truck markers win: a truck-tagged entry or one carrying INV/DIBT
  // manifest docs or a country sheet is NOT a stocks entry, even with
  // IBT documents riding along.
  if (entry.tags.any((t) => t.toLowerCase() == 'truck')) return false;
  final trips = entry.loadingSheetTrips ?? const [];
  if (trips.any((t) => (t.manifestJson ?? '').isNotEmpty)) return false;
  if (trips.any((t) => t.countrySheetJson != null)) return false;
  final hasIbt = trips.any((t) => t.hasIbtDocuments);
  return hasIbt;
}

bool isScrapsEntry(Entry entry) {
  if (entry.title.trim().toUpperCase() == 'SCRAPS') return true;
  return entry.tags.any((t) => t.toLowerCase() == 'scraps');
}

/// COUNTRY LOADS entries — REG == TRUCK (Sir Kiddow, 2026-12-08): each
/// entry is one country truck, tagged 'country'.
bool isCountryEntry(Entry entry) {
  if (entry.tags.any((t) => t.toLowerCase() == 'country')) return true;
  return entry.loadingSheetTrips?.any((t) => t.countrySheetJson != null) ??
      false;
}

/// Route an entry to the correct detail screen without the flicker of
/// opening the standard screen first.
bool isStandaloneTripEntry(Entry entry) {
  // DBN / NLS / PLK / BLOEM / TIREPOINT / NLH — the DIBT routes. They
  // open the truck screen so documents can be staged and scanned there
  // (Sir Kiddow, 2026-12-07: "i cant add a dibt inside dbn or plk").
  final trips = entry.loadingSheetTrips ?? const [];
  if (trips.isEmpty) return false;
  final title = entry.title.trim().toUpperCase();
  if (title.startsWith('STOCKS') || title == 'SCRAPS') return false;
  if (entry.tags.any((t) =>
      t.toLowerCase() == 'stocks' || t.toLowerCase() == 'scraps')) {
    return false;
  }
  return trips.any((t) => !t.isManual);
}

void openEntryDetail(BuildContext context, Entry entry) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => isScrapsEntry(entry)
          ? ScrapsScreen(entryId: entry.id)
          : isCountryEntry(entry)
              ? CountryTruckScreen(entryId: entry.id)
              : isStocksEntry(entry)
                  ? StocksEntryDetailScreen(entryId: entry.id)
                  : isStandaloneTripEntry(entry)
                      ? TruckScreen(entryId: entry.id)
                      : EntryDetailScreen(entryId: entry.id),
    ),
  );
}

/// Same smart routing, but replaces the current route (used after creating
/// a brand-new entry so the back button does not return to the composer).
void openEntryDetailReplacing(BuildContext context, Entry entry) {
  Navigator.pushReplacement(
    context,
    MaterialPageRoute(
      builder: (_) => isScrapsEntry(entry)
          ? ScrapsScreen(entryId: entry.id)
          : isCountryEntry(entry)
              ? CountryTruckScreen(entryId: entry.id)
              : isStocksEntry(entry)
                  ? StocksEntryDetailScreen(entryId: entry.id)
                  : isStandaloneTripEntry(entry)
                      ? TruckScreen(entryId: entry.id)
                      : EntryDetailScreen(entryId: entry.id),
    ),
  );
}

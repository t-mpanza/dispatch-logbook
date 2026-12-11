import '../../dispatch/models/slip_tyre.dart';

/// One fetched invoice block — the multi-doc recon's live-verified shape:
/// the CUSTOMER lives at the block level, not per slip.
class CountryInvoice {
  CountryInvoice({
    required this.documentNo,
    this.customerName,
    this.total,
    List<SlipTyre> slips = const [],
  }) : slips = List<SlipTyre>.of(slips);

  final String documentNo;
  final String? customerName;
  final int? total;
  List<SlipTyre> slips;

  int get loadedCount => slips.where((s) => s.isLoaded).length;

  /// Total per this INV — backend `total` when present (the live truth),
  /// otherwise the fetched slip count.
  int get totalTyres => total ?? slips.length;

  /// What's still left to scan on this INV (Sir Kiddow, 2026-12-09).
  int get remainingCount => totalTyres - loadedCount;

  Map<String, dynamic> toJson() => {
    'documentNo': documentNo,
    'customerName': customerName,
    'total': total,
    'slips': [for (final s in slips) s.toJson()],
  };

  factory CountryInvoice.fromJson(Map<String, dynamic> m) => CountryInvoice(
    documentNo: m['documentNo'] as String? ?? '',
    customerName: m['customerName'] as String?,
    total: (m['total'] as num?)?.toInt(),
    slips: [
      for (final s in (m['slips'] as List? ?? const []))
        if (s is Map<String, dynamic>) SlipTyre.fromJson(s),
    ],
  );
}

/// One CUSTOMER row on a truck's country-loads sheet — 1 customer to
/// many INVs (Sir Kiddow, 2026-12-07: the customer name is the
/// identifier; the chalk number GROUPS the tyres — completeness per
/// customer, free order between customers).
class CountryLoadRow {
  CountryLoadRow({required this.customerName});

  final String customerName;
  final List<CountryInvoice> invoices = [];

  /// The chalk/marking number — one per customer per day, NOT used for
  /// ordering (Sir Kiddow, 2026-12-08: it is a pure identifier).
  String? markNumber;

  int get totalTyres => invoices.fold(0, (s, i) => s + i.totalTyres);
  int get loadedTyres => invoices.fold(0, (s, i) => s + i.loadedCount);

  /// Tyres still left for this customer (Sir Kiddow, 2026-12-09).
  int get remainingTyres => totalTyres - loadedTyres;
  bool get isComplete => totalTyres > 0 && loadedTyres >= totalTyres;

  Map<String, dynamic> toJson() => {
    'customerName': customerName,
    'markNumber': markNumber,
    'invoices': [for (final i in invoices) i.toJson()],
  };

  factory CountryLoadRow.fromJson(Map<String, dynamic> m) {
    final row = CountryLoadRow(customerName: m['customerName'] as String? ?? '')
      ..markNumber = m['markNumber'] as String?;
    for (final inv in (m['invoices'] as List? ?? const [])) {
      if (inv is Map<String, dynamic>) {
        row.invoices.add(CountryInvoice.fromJson(inv));
      }
    }
    return row;
  }
}

/// ONE TRUCK's country-loads sheet. REG == TRUCK: the REG owns the
/// entry (Sir Kiddow, 2026-12-08) — entries represent trucks, so each
/// REG is its own sheet, persisted on its own entry.
///
/// Row order = the SCAN ORDER (top to bottom). The list order is the
/// only ordering signal; mark numbers never reorder anything.
class CountryTruckSheet {
  CountryTruckSheet({
    required this.reg,
    this.driver = '',
    this.despatchedBy = '',
    this.receivedBy = '',
    List<CountryLoadRow> rows = const [],
    this.manualTarget,
    List<SlipTyre> manualSlips = const [],
    this.updatedAt,
  }) : rows = List<CountryLoadRow>.of(rows),
       manualSlips = List<SlipTyre>.of(manualSlips);

  final String reg;
  String driver;
  String despatchedBy;
  String receivedBy;
  final List<CountryLoadRow> rows;

  /// MANUAL free-scan block (Sir Kiddow, 2026-12-10): the target count
  /// and the appended tyre info. TOGGLED (2026-12-11): scans only enter
  /// MANUAL while [manualActive] is ON.
  int? manualTarget;
  final List<SlipTyre> manualSlips;
  bool manualActive = true;
  int? updatedAt;

  bool get hasManual => manualTarget != null && manualTarget! > 0;

  int get totalTyres => rows.fold(0, (s, r) => s + r.totalTyres);
  int get loadedTyres => rows.fold(0, (s, r) => s + r.loadedTyres);

  /// Tyres still left on this truck (Sir Kiddow, 2026-12-09).
  int get remainingTyres => totalTyres - loadedTyres;

  /// INVs fully loaded vs total — per-INV rows (Sir Kiddow, 2026-12-10:
  /// numbering is INV-based, no customer grouping).
  int get invoicesDone => rows.where((r) => r.isComplete).length;
  int get invoicesTotal => rows.length;

  /// The next row to load — the first incomplete row in scan order.
  CountryLoadRow? get nextUp {
    for (final row in rows) {
      if (!row.isComplete) return row;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'reg': reg,
    'driver': driver,
    'despatchedBy': despatchedBy,
    'receivedBy': receivedBy,
    'updatedAt': updatedAt,
    'manualTarget': manualTarget,
    'manualActive': manualActive,
    'manualSlips': [for (final s in manualSlips) s.toJson()],
    'rows': [for (final r in rows) r.toJson()],
  };

  factory CountryTruckSheet.fromJson(Map<String, dynamic> m) {
    final sheet = CountryTruckSheet(
      reg: m['reg'] as String? ?? '',
      driver: m['driver'] as String? ?? '',
      despatchedBy: m['despatchedBy'] as String? ?? '',
      receivedBy: m['receivedBy'] as String? ?? '',
      updatedAt: (m['updatedAt'] as num?)?.toInt(),
      manualTarget: (m['manualTarget'] as num?)?.toInt(),
      manualSlips: [
        for (final s in (m['manualSlips'] as List? ?? const []))
          if (s is Map<String, dynamic>) SlipTyre.fromJson(s),
      ],
      rows: [
        for (final r in (m['rows'] as List? ?? const []))
          if (r is Map<String, dynamic>) CountryLoadRow.fromJson(r),
      ],
    );
    sheet.manualActive = m['manualActive'] != false; // absent = ON
    return sheet;
  }
}

/// An INV fetched during the PLAN phase, not yet dedicated to a REG.
class PlannedInvoice {
  PlannedInvoice({required this.invoice, this.assignedReg, this.markNumber});

  final CountryInvoice invoice;
  String? assignedReg;

  /// The per-INV chalk number — assigned on the STAGING screen, before
  /// the truck (Sir Kiddow, 2026-12-10).
  String? markNumber;
}

/// Pure aggregation: INVs → rows. PER-INV (Sir Kiddow, 2026-12-10):
/// every invoice is its own row — no customer grouping. Deterministic
/// and testable.
class CountryLoadAggregator {
  CountryLoadAggregator._();

  static List<CountryLoadRow> aggregate(List<CountryInvoice> invoices) {
    final rows = <CountryLoadRow>[];
    for (final inv in invoices) {
      final row = CountryLoadRow(customerName: (inv.customerName ?? '').trim());
      row.invoices.add(inv);
      rows.add(row);
    }
    // Default order: biggest quantity first.
    rows.sort((a, b) => b.totalTyres.compareTo(a.totalTyres));
    return rows;
  }

  /// A scanned tyre's uid → the customer row it belongs to (via its
  /// INV's slips — the "sheet IS the scanner" flow).
  static CountryLoadRow? rowForUid(List<CountryLoadRow> rows, String uid) {
    for (final row in rows) {
      for (final inv in row.invoices) {
        for (final s in inv.slips) {
          if (s.uid == uid) return row;
        }
      }
    }
    return null;
  }

  /// uid → the invoice it belongs to (the commit's document_no).
  static CountryInvoice? invoiceForUid(List<CountryLoadRow> rows, String uid) {
    for (final row in rows) {
      for (final inv in row.invoices) {
        if (inv.slips.any((s) => s.uid == uid)) return inv;
      }
    }
    return null;
  }

  /// uid → the slip itself.
  static SlipTyre? slipForUid(List<CountryLoadRow> rows, String uid) {
    for (final row in rows) {
      for (final inv in row.invoices) {
        for (final s in inv.slips) {
          if (s.uid == uid) return s;
        }
      }
    }
    return null;
  }
}

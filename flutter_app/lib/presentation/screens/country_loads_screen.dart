import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/id_generator.dart';
import '../../data/models/entry.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/services/database_service.dart';
import '../../dispatch/dispatch_api.dart';
import '../../dispatch/domain/country_loads.dart';
import 'country_truck_screen.dart';

/// COUNTRY LOADS home — the day's country trucks + the PLAN phase.
///
/// REG == TRUCK (Sir Kiddow, 2026-12-08): every country truck is its own
/// entry. The PLAN phase lets you PRELOAD INVs — fetch them and dedicate
/// each to a REG before scanning starts. Entries feed the day's sheet,
/// history and cross-device sync like every other entry.
class CountryLoadsScreen extends StatefulWidget {
  const CountryLoadsScreen({super.key});

  @override
  State<CountryLoadsScreen> createState() => _CountryLoadsScreenState();
}

class _CountryLoadsScreenState extends State<CountryLoadsScreen> {
  final TextEditingController _invController = TextEditingController();

  String _dayKey = AppFormatters.dayKey(DateTime.now());
  List<Entry> _trucks = [];
  final List<String> _pendingInvs = [];
  final List<PlannedInvoice> _fetched = [];
  final Set<String> _fetching = {};
  final Map<String, String> _fetchErrors = {};
  final Set<String> _selectedDocs = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _isToday => _dayKey == AppFormatters.dayKey(DateTime.now());

  Future<void> _load() async {
    setState(() => _loading = true);
    await _migrateLegacy(_dayKey);
    final entries = await DatabaseService.getEntriesByDay(_dayKey);
    if (!mounted) return;
    final plan = await _loadPlan();
    if (!mounted) return;
    setState(() {
      _trucks = [
        for (final e in entries)
          if (e.tags.any((t) => t.toLowerCase() == 'country')) e,
      ];
      _fetched
        ..clear()
        ..addAll(plan);
      _loading = false;
    });
  }

  void _shiftDay(int days) {
    AppHaptics.light();
    final current = DateTime.tryParse(_dayKey) ?? DateTime.now();
    final shifted = current.add(Duration(days: days));
    if (shifted.isAfter(DateTime.now())) return;
    final next = AppFormatters.dayKey(shifted);
    if (next == _dayKey) return;
    setState(() => _dayKey = next);
    _load();
  }

  // ── Legacy migration: one v11 day sheet → per-REG entries ─────────────

  Future<void> _migrateLegacy(String dayKey) async {
    // Capture the repo before any await — the context must not cross gaps.
    final repo = context.read<EntryRepository>();
    final raw = await DatabaseService.getCountryLoadsData(dayKey);
    if (raw == null || !mounted) return;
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
    String despatched = '';
    String received = '';
    despatched = old['despatchedBy']?.toString() ?? '';
    received = old['receivedBy']?.toString() ?? '';
    for (final r in (old['rows'] as List? ?? const [])) {
      if (r is! Map<String, dynamic>) continue;
      final reg = (r['reg']?.toString() ?? '').trim().toUpperCase();
      byReg.putIfAbsent(reg.isEmpty ? 'UNASSIGNED' : reg, () => []).add(r);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final entry in byReg.entries) {
      final reg = entry.key;
      final rows = <CountryLoadRow>[];
      var driver = '';
      for (final r in entry.value) {
        driver = r['driver']?.toString() ?? driver;
        final customer = r['customerName']?.toString() ?? '';
        // PER-INV (Sir Kiddow, 2026-12-10): every legacy customer row
        // expands into one row per invoice. The old customer-level chalk
        // number is dropped — new per-INV numbers are assigned on
        // staging.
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
        monthKey: AppFormatters.monthKey(DateTime.tryParse(dayKey) ?? DateTime.now()),
        yearKey: AppFormatters.yearKey(DateTime.tryParse(dayKey) ?? DateTime.now()),
      ));
    }
    await DatabaseService.deleteCountryLoadsData(dayKey);
  }

  // ── PLAN phase: fetch INVs, dedicate each to a REG ────────────────────

  Future<List<PlannedInvoice>> _loadPlan() async {
    final raw = await DatabaseService.getCountryPlanData(_dayKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return [
        for (final item in (m['invoices'] as List? ?? const []))
          if (item is Map<String, dynamic>)
            PlannedInvoice(
              invoice: CountryInvoice.fromJson(
                Map<String, dynamic>.from(item['invoice'] ?? const {}),
              ),
              assignedReg: item['assignedReg']?.toString(),
              markNumber: item['markNumber']?.toString(),
            ),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _savePlan() async {
    // Dedupe by document number — an INV must never linger in the pool
    // twice (Sir Kiddow, 2026-12-10).
    final seen = <String>{};
    final unique = <PlannedInvoice>[];
    for (final p in _fetched) {
      if (seen.add(p.invoice.documentNo)) unique.add(p);
    }
    _fetched
      ..clear()
      ..addAll(unique);
    if (_fetched.isEmpty) {
      await DatabaseService.deleteCountryPlanData(_dayKey);
      return;
    }
    await DatabaseService.saveCountryPlanData(
      _dayKey,
      jsonEncode({
        'invoices': [
          for (final p in _fetched)
            {
              'invoice': p.invoice.toJson(),
              'assignedReg': p.assignedReg,
              'markNumber': p.markNumber,
            },
        ],
      }),
    );
  }

  /// All INV numbers already on this day's trucks (exact match).
  Set<String> _onTruckInvs() {
    final set = <String>{};
    for (final e in _trucks) {
      for (final t in e.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
        final raw = t.countrySheetJson;
        if (raw == null || raw.isEmpty) continue;
        try {
          final m = jsonDecode(raw) as Map<String, dynamic>;
          for (final r in (m['rows'] as List? ?? const [])) {
            if (r is! Map<String, dynamic>) continue;
            for (final inv in (r['invoices'] as List? ?? const [])) {
              if (inv is Map<String, dynamic> &&
                  inv['documentNo'] is String) {
                set.add(inv['documentNo'] as String);
              }
            }
          }
        } catch (_) {}
      }
    }
    return set;
  }

  void _addInvs(String raw) {
    final onTruck = _onTruckInvs();
    final found = <String>[];
    for (final line in raw.split(RegExp(r'[\n,;]+'))) {
      final t = line.trim().toUpperCase();
      if (t.isEmpty) continue;
      final norm = t.startsWith('INV') ? t : 'INV$t';
      if (_pendingInvs.contains(norm)) continue;
      if (_fetching.contains(norm)) continue;
      if (_fetched.any((p) => p.invoice.documentNo == norm)) continue;
      if (onTruck.contains(norm)) continue;
      found.add(norm);
    }
    if (found.isEmpty) return;
    setState(() {
      _pendingInvs.addAll(found);
      _invController.clear();
    });
    AppHaptics.light();
  }

  Future<void> _fetchAll() async {
    final batch = List<String>.from(_pendingInvs);
    if (batch.isEmpty) return;
    AppHaptics.medium();
    setState(() => _fetching.addAll(batch));
    await Future.wait([
      for (final inv in batch)
        () async {
          try {
            // Never fetch an INV the pool already has (dedupe —
            // Sir Kiddow, 2026-12-10).
            if (_fetched.any((p) => p.invoice.documentNo == inv)) {
              setState(() => _pendingInvs.remove(inv));
              return;
            }
            final block = await DispatchApi.fetchDeliveryDocument(inv);
            if (!mounted) return;
            if (block == null) {
              setState(() => _fetchErrors[inv] = 'not found');
              return;
            }
            if (_fetched.any((p) => p.invoice.documentNo == inv) ||
                _onTruckInvs().contains(inv)) {
              setState(() => _pendingInvs.remove(inv));
              return;
            }
            setState(() {
              _fetched.add(
                PlannedInvoice(
                  invoice: CountryInvoice(
                    documentNo: block.documentNo,
                    customerName: block.customerName,
                    total: block.total,
                    slips: block.slips,
                  ),
                ),
              );
              _pendingInvs.remove(inv);
            });
            await _savePlan();
          } catch (e) {
            if (!mounted) return;
            setState(() => _fetchErrors[inv] = e.toString());
          } finally {
            if (mounted) setState(() => _fetching.remove(inv));
          }
        }(),
    ]);
    if (mounted) setState(() {});
  }

  void _removePending(String inv) {
    setState(() {
      _pendingInvs.remove(inv);
      _fetchErrors.remove(inv);
    });
  }

  Future<void> _removeFetched(PlannedInvoice planned) async {
    setState(() => _fetched.remove(planned));
    await _savePlan();
    AppHaptics.medium();
  }

  /// Dedicate one fetched INV to a REG (creating the truck entry if this
  /// is the REG's first load).
  Future<void> _assign(PlannedInvoice planned, String regRaw) async {
    final reg = regRaw.trim().toUpperCase();
    if (reg.isEmpty) return;
    final repo = context.read<EntryRepository>();
    final now = DateTime.now().millisecondsSinceEpoch;

    Entry? entry;
    for (final e in _trucks) {
      final trips = e.loadingSheetTrips ?? const <LoadingSheetTrip>[];
      for (final t in trips) {
        if (!t.isManual && t.reg == reg) {
          entry = e;
          break;
        }
      }
      if (entry != null) break;
    }

    CountryTruckSheet sheet;
    LoadingSheetTrip base;
    if (entry == null) {
      sheet = CountryTruckSheet(reg: reg);
      base = LoadingSheetTrip(
        id: IdGenerator.generate(),
        reg: reg,
        driverName: '',
        tripId: 'COUNTRY',
        quantityLoaded: 0,
        startTime: now,
        createdAt: now,
      );
    } else {
      final trips = [...?entry.loadingSheetTrips];
      final idx = trips.indexWhere((t) => !t.isManual);
      base = idx >= 0
          ? trips[idx]
          : LoadingSheetTrip(
              id: IdGenerator.generate(),
              reg: reg,
              driverName: '',
              tripId: 'COUNTRY',
              quantityLoaded: 0,
              startTime: now,
              createdAt: now,
            );
      final raw = base.countrySheetJson;
      if (raw != null && raw.isNotEmpty) {
        try {
          sheet = CountryTruckSheet.fromJson(
            jsonDecode(raw) as Map<String, dynamic>,
          );
        } catch (_) {
          sheet = CountryTruckSheet(reg: reg);
        }
      } else {
        sheet = CountryTruckSheet(reg: reg);
      }
    }

    // Merge the INV into its own row, carrying the staging-assigned
    // chalk number (per-INV — Sir Kiddow, 2026-12-10).
    _mergeInvoice(sheet, planned.invoice, planned.markNumber);

    final updated = base.copyWith(
      entryId: entry?.id,
      reg: reg,
      driverName: sheet.driver,
      tripId: 'COUNTRY',
      quantityLoaded: sheet.loadedTyres,
      targetQuantity: sheet.totalTyres > 0 ? sheet.totalTyres : null,
      countrySheetJson: jsonEncode(sheet.toJson()),
    );
    final id = entry?.id ?? IdGenerator.generate();
    final saved = entry == null
        ? Entry(
            id: id,
            title: 'COUNTRY · $reg',
            tags: const ['country'],
            notes: const [],
            attachments: const [],
            loadingSheetTrips: [updated],
            expectedTotal: sheet.totalTyres > 0 ? sheet.totalTyres : null,
            createdAt: now,
            updatedAt: now,
            dayKey: _dayKey,
            monthKey: AppFormatters.monthKey(DateTime.tryParse(_dayKey) ?? DateTime.now()),
            yearKey: AppFormatters.yearKey(DateTime.tryParse(_dayKey) ?? DateTime.now()),
          )
        : entry.copyWith(
            title: 'COUNTRY · $reg',
            loadingSheetTrips: [
              for (final t in [...?entry.loadingSheetTrips])
                t.id == base.id ? updated : t,
            ],
            expectedTotal: sheet.totalTyres > 0 ? sheet.totalTyres : null,
          );
    await repo.saveEntry(saved);

    // Remove by document number — never by identity — so the pool can
    // never keep a stale copy (Sir Kiddow, 2026-12-10).
    setState(() {
      _fetched.removeWhere(
        (p) => p.invoice.documentNo == planned.invoice.documentNo,
      );
    });
    await _savePlan();
    await _load();
    AppHaptics.success();
  }

  void _mergeInvoice(CountryTruckSheet sheet, CountryInvoice inv, String? markNumber) {
    // PER-INV (Sir Kiddow, 2026-12-10): one row per invoice. If the same
    // document number is already on the sheet, refresh it in place;
    // otherwise insert a new row by quantity, biggest first.
    for (final row in sheet.rows) {
      if (row.invoices.any((i) => i.documentNo == inv.documentNo)) {
        final idx = row.invoices.indexWhere((i) => i.documentNo == inv.documentNo);
        row.invoices[idx] = inv;
        if (markNumber != null && markNumber.isNotEmpty) {
          row.markNumber = markNumber;
        }
        return;
      }
    }
    final row = CountryLoadRow(customerName: (inv.customerName ?? '').trim())
      ..markNumber = (markNumber != null && markNumber.isNotEmpty)
          ? markNumber
          : null;
    row.invoices.add(inv);
    final idx = sheet.rows.indexWhere((r) => r.totalTyres < row.totalTyres);
    if (idx < 0) {
      sheet.rows.add(row);
    } else {
      sheet.rows.insert(idx, row);
    }
  }

  /// Bottom-sheet truck picker: assign docs to an EXISTING truck with one
  /// tap, or create a new REG (Sir Kiddow, 2026-12-08: never type 50
  /// REGs by hand).
  Future<void> _pickTruck(List<PlannedInvoice> docs) async {
    if (docs.isEmpty) return;
    final regs = <String>{
      for (final e in _trucks)
        for (final t in e.loadingSheetTrips ?? const <LoadingSheetTrip>[])
          if (!t.isManual && t.reg.isNotEmpty) t.reg,
    }.toList();
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.dynamicSurfaceRaised(context),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(
                  'ASSIGN ${docs.length} TO…',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              for (final reg in regs)
                ListTile(
                  dense: true,
                  leading: Icon(
                    Icons.local_shipping_rounded,
                    color: AppColors.infoStrong(context),
                  ),
                  title: Text(
                    reg,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                    ),
                  ),
                  onTap: () => Navigator.pop(context, reg),
                ),
              ListTile(
                dense: true,
                leading: Icon(
                  Icons.add_rounded,
                  color: AppColors.successStrong(context),
                ),
                title: Text(
                  'NEW TRUCK (type the REG)',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppColors.successStrong(context),
                  ),
                ),
                onTap: () => Navigator.pop(context, '__new__'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;

    if (choice == '__new__') {
      final reg = await _promptNewReg();
      if (reg == null || reg.isEmpty || !mounted) return;
      for (final doc in docs) {
        await _assign(doc, reg);
      }
    } else {
      for (final doc in docs) {
        await _assign(doc, choice);
      }
    }
  }

  Future<String?> _promptNewReg() async {
    return showDialog<String>(
      context: context,
      builder: (context) => const _RegPromptDialog(),
    );
  }

  Future<void> _newTruck() async {
    final reg = await _promptNewReg();
    if (reg == null || reg.isEmpty || !mounted) return;
    final repo = context.read<EntryRepository>();
    final now = DateTime.now().millisecondsSinceEpoch;
    final trip = LoadingSheetTrip(
      id: IdGenerator.generate(),
      reg: reg,
      driverName: '',
      tripId: 'COUNTRY',
      quantityLoaded: 0,
      startTime: now,
      createdAt: now,
      countrySheetJson: jsonEncode(CountryTruckSheet(reg: reg).toJson()),
    );
    final entry = Entry(
      id: IdGenerator.generate(),
      title: 'COUNTRY · $reg',
      tags: const ['country'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [trip],
      createdAt: now,
      updatedAt: now,
      dayKey: _dayKey,
      monthKey: AppFormatters.monthKey(DateTime.tryParse(_dayKey) ?? DateTime.now()),
      yearKey: AppFormatters.yearKey(DateTime.tryParse(_dayKey) ?? DateTime.now()),
    );
    await repo.saveEntry(entry);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CountryTruckScreen(entryId: entry.id)),
    );
    _load();
  }

  void _open(Entry entry) {
    AppHaptics.light();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CountryTruckScreen(entryId: entry.id)),
    ).then((_) => _load());
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    context.watch<EntryRepository>();
    final day = DateTime.tryParse(_dayKey) ?? DateTime.now();
    var loaded = 0, total = 0;
    for (final e in _trucks) {
      for (final t in e.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
        if (t.isManual) continue;
        loaded += t.quantityLoaded;
        total += (t.targetQuantity ?? 0);
      }
    }
    return Scaffold(
      appBar: AppBar(title: const Text('COUNTRY LOADS')),
      floatingActionButton: FloatingActionButton(
        onPressed: _newTruck,
        tooltip: 'New country truck',
        child: const Icon(Icons.add_rounded),
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  onPressed: () => _shiftDay(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Previous day',
                ),
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        AppFormatters.formatDayLabel(
                          day.millisecondsSinceEpoch,
                        ),
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        _isToday
                            ? 'TODAY'
                            : AppFormatters.formatShortDay(day),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isToday ? null : () => _shiftDay(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Next day',
                ),
              ],
            ),
          ),
          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 100),
                children: [
                  _StatsStrip(trucks: _trucks.length, loaded: loaded, total: total),
                  const SizedBox(height: 8),
                  _buildPlanCard(context),
                  const SizedBox(height: 12),
                  Text(
                    'TRUCKS · ${_trucks.length}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                      color: AppColors.dynamicTextMuted(context),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (_trucks.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'No country trucks yet.\n'
                        'Preload INVs above and dedicate each to a REG, '
                        'or tap + for a truck.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                    )
                  else
                    for (final entry in _trucks) _TruckCard(entry: entry, onTap: () => _open(entry)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlanCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'PRELOAD INVS',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.2,
              color: AppColors.dynamicTextMuted(context),
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _invController,
            maxLines: 2,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              fontFamily: 'monospace',
            ),
            decoration: InputDecoration(
              hintText: 'Paste INV numbers — one per line',
              hintStyle: TextStyle(
                fontSize: 11.5,
                color: AppColors.dynamicTextMuted(context),
              ),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _addInvs(_invController.text),
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('ADD'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _pendingInvs.isEmpty || _fetching.isNotEmpty
                      ? null
                      : _fetchAll,
                  icon: const Icon(Icons.cloud_download_rounded, size: 16),
                  label: const Text('FETCH'),
                ),
              ),
            ],
          ),
          if (_pendingInvs.isNotEmpty || _fetchErrors.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final inv in [..._pendingInvs, ..._fetchErrors.keys])
                  _PlanChip(
                    label: inv,
                    busy: _fetching.contains(inv),
                    failed: _fetchErrors[inv] != null,
                    onRemove: _fetching.contains(inv)
                        ? null
                        : () => _removePending(inv),
                  ),
              ],
            ),
          ],
          if (_fetched.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  'DEDICATE TO REG',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                ),
                const Spacer(),
                Text(
                  '${_fetched.length} INVs · ${_fetched.fold<int>(0, (s, p) => s + p.invoice.totalTyres)} tyres',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    fontFamily: 'monospace',
                    color: AppColors.infoStrong(context),
                  ),
                ),
                if (_selectedDocs.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _selectedDocs.clear()),
                    child: Text(
                      'CLEAR (${_selectedDocs.length})',
                      style: const TextStyle(fontSize: 10.5),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (final planned in _fetched)
              _AssignRow(
                planned: planned,
                selected: _selectedDocs.contains(planned.invoice.documentNo),
                onToggleSelect: () => setState(() {
                  _selectedDocs.contains(planned.invoice.documentNo)
                      ? _selectedDocs.remove(planned.invoice.documentNo)
                      : _selectedDocs.add(planned.invoice.documentNo);
                }),
                onNumberChanged: (v) {
                  planned.markNumber = v.trim();
                  unawaited(_savePlan());
                },
                onAssign: () => _pickTruck([planned]),
                onRemove: () => _removeFetched(planned),
              ),
            if (_selectedDocs.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _pickTruck([
                    for (final p in _fetched)
                      if (_selectedDocs.contains(p.invoice.documentNo)) p,
                  ]),
                  icon: const Icon(Icons.local_shipping_rounded, size: 16),
                  label: Text('ASSIGN ${_selectedDocs.length} TO A TRUCK'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _RegPromptDialog extends StatefulWidget {
  const _RegPromptDialog();

  @override
  State<_RegPromptDialog> createState() => _RegPromptDialogState();
}

class _RegPromptDialogState extends State<_RegPromptDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('NEW COUNTRY TRUCK'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        decoration: const InputDecoration(
          labelText: 'REG NUMBER (REG == TRUCK)',
          isDense: true,
        ),
        onSubmitted: (v) => Navigator.pop(context, v.trim().toUpperCase()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('CANCEL'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.pop(context, _controller.text.trim().toUpperCase()),
          child: const Text('CREATE'),
        ),
      ],
    );
  }
}

class _StatsStrip extends StatelessWidget {
  const _StatsStrip({
    required this.trucks,
    required this.loaded,
    required this.total,
  });

  final int trucks;
  final int loaded;
  final int total;

  @override
  Widget build(BuildContext context) {
    final left = total - loaded;
    final done = total > 0 && left <= 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: done
              ? [
                  AppColors.successStrong(context).withValues(alpha: 0.18),
                  AppColors.successStrong(context).withValues(alpha: 0.05),
                ]
              : [
                  AppColors.infoStrong(context).withValues(alpha: 0.16),
                  AppColors.infoStrong(context).withValues(alpha: 0.05),
                ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (done
                  ? AppColors.successStrong(context)
                  : AppColors.infoStrong(context))
              .withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.local_shipping_rounded,
                size: 22,
                color: done
                    ? AppColors.successStrong(context)
                    : AppColors.infoStrong(context),
              ),
              const SizedBox(width: 10),
              Text(
                '$trucks TRUCKS',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                ),
              ),
              const Spacer(),
              Text(
                total > 0 ? '$loaded/$total' : '$loaded',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(width: 6),
              Text(
                done
                    ? 'ALL DONE'
                    : total > 0
                        ? '$left LEFT'
                        : 'NO TYRES',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: done
                      ? AppColors.successStrong(context)
                      : AppColors.warningStrong(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
              value: total > 0 ? loaded / total : 0,
              minHeight: 7,
              backgroundColor: AppColors.dynamicSurfaceSunk(context),
              color: done
                  ? AppColors.successStrong(context)
                  : AppColors.infoStrong(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanChip extends StatelessWidget {
  const _PlanChip({
    required this.label,
    required this.busy,
    required this.failed,
    this.onRemove,
  });

  final String label;
  final bool busy;
  final bool failed;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final color = failed
        ? AppColors.errorStrong(context)
        : AppColors.infoStrong(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(strokeWidth: 1.6),
            )
          else
            Icon(
              failed ? Icons.error_outline_rounded : Icons.pending_rounded,
              size: 12,
              color: color,
            ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              fontFamily: 'monospace',
              color: color,
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: onRemove,
              child: Icon(
                Icons.close_rounded,
                size: 13,
                color: AppColors.dynamicTextMuted(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AssignRow extends StatelessWidget {
  const _AssignRow({
    required this.planned,
    required this.selected,
    required this.onToggleSelect,
    required this.onNumberChanged,
    required this.onAssign,
    required this.onRemove,
  });

  final PlannedInvoice planned;
  final bool selected;
  final VoidCallback onToggleSelect;
  final void Function(String) onNumberChanged;
  final VoidCallback onAssign;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final inv = planned.invoice;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: selected
            ? AppColors.infoStrong(context).withValues(alpha: 0.1)
            : AppColors.dynamicSurfaceSunk(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected
              ? AppColors.infoStrong(context)
              : AppColors.dynamicBorder(context),
        ),
      ),
      child: Row(
        children: [
          Checkbox(
            value: selected,
            onChanged: (_) => onToggleSelect(),
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The CUSTOMER is the identifier — front and centre.
                Text(
                  inv.customerName?.isNotEmpty == true
                      ? inv.customerName!
                      : '— UNKNOWN CUSTOMER —',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${inv.documentNo} · ${inv.totalTyres} tyres',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    color: AppColors.dynamicTextMuted(context),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          // The per-INV chalk number — assigned BEFORE the truck.
          SizedBox(
            width: 64,
            child: TextFormField(
              initialValue: planned.markNumber ?? '',
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
              ),
              decoration: InputDecoration(
                hintText: '#',
                hintStyle: TextStyle(
                  fontSize: 11,
                  color: AppColors.dynamicTextMuted(context),
                ),
                isDense: true,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 8,
                ),
              ),
              onChanged: onNumberChanged,
            ),
          ),
          IconButton(
            onPressed: onAssign,
            icon: Icon(
              Icons.add_box_rounded,
              color: AppColors.infoStrong(context),
            ),
            tooltip: 'Assign to a truck',
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            onPressed: onRemove,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: AppColors.dynamicTextMuted(context),
            ),
            visualDensity: VisualDensity.compact,
            tooltip: 'Discard',
          ),
        ],
      ),
    );
  }
}

class _TruckCard extends StatelessWidget {
  const _TruckCard({required this.entry, required this.onTap});

  final Entry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    LoadingSheetTrip? trip;
    for (final t in entry.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
      if (!t.isManual) {
        trip = t;
        break;
      }
    }
    final reg = trip?.reg ?? '';
    final loaded = trip?.quantityLoaded ?? 0;
    final total = trip?.targetQuantity ?? entry.expectedTotal ?? 0;
    final left = total - loaded;
    final complete = total > 0 && loaded >= total;
    final sheet = trip?.countrySheetJson != null
        ? _sheetFromJson(trip!.countrySheetJson!)
        : null;
    final invDone = sheet?.invoicesDone ?? 0;
    final invTotal = sheet?.invoicesTotal ?? 0;
    final customerNames = sheet == null
        ? const <String>[]
        : {for (final r in sheet.rows) if (r.customerName.isNotEmpty) r.customerName}
            .toList();
    return Material(
      color: AppColors.dynamicSurfaceRaised(context),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: complete
                      ? AppColors.successStrong(context).withValues(alpha: 0.16)
                      : AppColors.infoStrong(context).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: Text(
                    reg.isEmpty ? '–' : reg,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                      color: complete
                          ? AppColors.successStrong(context)
                          : AppColors.infoStrong(context),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '$invDone/$invTotal INVs done'
                      '${trip?.driverName.isNotEmpty == true ? ' · ${trip!.driverName}' : ''}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.dynamicTextMuted(context),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (customerNames.isNotEmpty)
                      Text(
                        customerNames.take(2).join(' · ') +
                            (customerNames.length > 2
                                ? ' +${customerNames.length - 2}'
                                : ''),
                        style: TextStyle(
                          fontSize: 10,
                          color: AppColors.infoStrong(context),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: total > 0 ? loaded / total : 0,
                        minHeight: 5,
                        backgroundColor:
                            AppColors.dynamicSurfaceSunk(context),
                        color: complete
                            ? AppColors.successStrong(context)
                            : AppColors.infoStrong(context),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    total > 0 ? '$loaded/$total' : '$loaded',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                      color: complete
                          ? AppColors.successStrong(context)
                          : AppColors.dynamicTextPrimary(context),
                    ),
                  ),
                  if (!complete && total > 0)
                    Text(
                      '$left LEFT',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                        color: AppColors.warningStrong(context),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: AppColors.dynamicTextMuted(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  CountryTruckSheet? _sheetFromJson(String raw) {
    try {
      return CountryTruckSheet.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }
}

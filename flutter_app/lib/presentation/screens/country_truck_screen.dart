import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/scan_sounds.dart';
import '../../data/models/entry.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/services/database_service.dart';
import '../../data/services/pdf_export_service.dart';
import '../../dispatch/dispatch_api.dart';
import '../../dispatch/domain/country_loads.dart';
import '../../dispatch/hardware/nfc_scan_service.dart';
import '../../dispatch/ibt_scan_api.dart';
import '../../dispatch/models/slip_tyre.dart';

/// ONE country truck's sheet — REG == TRUCK (Sir Kiddow, 2026-12-08).
///
/// The sheet IS the scanner: tyres map uid → INV → customer row. Rows are
/// loaded ONE CUSTOMER AT A TIME in scan order (top to bottom); the
/// order is set by drag-and-drop or the ↑↓ arrows. The chalk/mark number
/// is a pure identifier — it never reorders anything.
class CountryTruckScreen extends StatefulWidget {
  const CountryTruckScreen({super.key, required this.entryId});

  final String entryId;

  @override
  State<CountryTruckScreen> createState() => _CountryTruckScreenState();
}

class _CountryTruckScreenState extends State<CountryTruckScreen> {
  final NfcScanService _nfc = NfcScanService();
  final TextEditingController _manualController = TextEditingController();
  final TextEditingController _regController = TextEditingController();
  final TextEditingController _driverController = TextEditingController();
  StreamSubscription<String>? _scanSub;

  Entry? _entry;
  CountryTruckSheet? _sheet;
  bool _loading = true;
  String? _activeName;
  final Set<String> _open = {};

  bool _scanArmed = false;
  bool _scanBusy = false;
  String? _pendingUid;
  String? _banner;
  bool _bannerOk = false;
  Timer? _bannerTimer;
  int? _operatorId;
  String? _operatorFailure;
  String? _operatorName;

  @override
  void initState() {
    super.initState();
    _scanSub = _nfc.scans.listen(_handleScan);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_armScan(announceFailure: false));
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    unawaited(_nfc.stop());
    unawaited(_scanSub?.cancel());
    _manualController.dispose();
    _regController.dispose();
    _driverController.dispose();
    super.dispose();
  }

  // ── Load / persist (the entry owns the sheet) ─────────────────────────

  Future<void> _load() async {
    final repo = context.read<EntryRepository>();
    final entry = await repo.getEntryById(widget.entryId);
    if (!mounted) return;
    CountryTruckSheet? sheet;
    LoadingSheetTrip? trip;
    if (entry != null) {
      for (final t in entry.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
        if (!t.isManual) {
          trip = t;
          break;
        }
      }
      final raw = trip?.countrySheetJson;
      if (raw != null && raw.isNotEmpty) {
        try {
          sheet = CountryTruckSheet.fromJson(
            jsonDecode(raw) as Map<String, dynamic>,
          );
        } catch (_) {}
      }
      sheet ??= CountryTruckSheet(reg: trip?.reg ?? '');
      if (sheet.reg.isEmpty) sheet = _sheetWithReg(sheet, trip?.reg ?? '');
    }
    setState(() {
      _entry = entry;
      _sheet = sheet;
      _regController.text = sheet?.reg ?? '';
      _driverController.text = sheet?.driver ?? '';
      _loading = false;
    });
    _ensureActive(announce: false);
  }

  CountryTruckSheet _sheetWithReg(CountryTruckSheet s, String reg) {
    final rows = s.rows;
    return CountryTruckSheet(
      reg: reg,
      driver: s.driver,
      despatchedBy: s.despatchedBy,
      receivedBy: s.receivedBy,
      rows: rows,
    );
  }

  Future<void> _persist() async {
    final sheet = _sheet;
    final entry = _entry;
    if (sheet == null || entry == null) return;
    final trips = [...?entry.loadingSheetTrips];
    final idx = trips.indexWhere((t) => !t.isManual);
    final base = idx >= 0
        ? trips[idx]
        : LoadingSheetTrip(
            id: 'country-${entry.id}',
            entryId: entry.id,
            reg: sheet.reg,
            driverName: sheet.driver,
            tripId: 'COUNTRY',
            quantityLoaded: 0,
            startTime: DateTime.now().millisecondsSinceEpoch,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          );
    final updated = base.copyWith(
      entryId: entry.id,
      reg: sheet.reg,
      driverName: sheet.driver,
      tripId: 'COUNTRY',
      quantityLoaded: sheet.loadedTyres,
      targetQuantity: sheet.totalTyres > 0 ? sheet.totalTyres : null,
      countrySheetJson: jsonEncode(sheet.toJson()),
    );
    if (idx >= 0) {
      trips[idx] = updated;
    } else {
      trips.add(updated);
    }
    _entry = entry.copyWith(
      title: sheet.reg.isEmpty ? 'COUNTRY' : 'COUNTRY · ${sheet.reg}',
      loadingSheetTrips: trips,
      expectedTotal: sheet.totalTyres > 0 ? sheet.totalTyres : null,
    );
    try {
      await context.read<EntryRepository>().saveEntry(_entry!);
    } catch (_) {}
  }

  void _touch() => unawaited(_persist());

  // ── Active customer (one at a time, top to bottom) ────────────────────

  CountryLoadRow? get _activeRow {
    final sheet = _sheet;
    if (sheet == null) return null;
    for (final r in sheet.rows) {
      if (r.customerName == _activeName) return r;
    }
    return null;
  }

  /// The active row is the next incomplete row in scan order. When the
  /// active row completes, focus auto-advances down the list.
  void _ensureActive({bool announce = true}) {
    final sheet = _sheet;
    if (sheet == null) return;
    final active = _activeRow;
    if (active == null || active.isComplete) {
      final next = sheet.nextUp;
      final name = next?.customerName;
      if (name != _activeName) {
        setState(() => _activeName = name);
        if (announce && name != null && active != null && active.isComplete) {
          final nextRow = next!;
          _showBanner(
            'Next up — ${nextRow.markNumber ?? ''} $name',
            true,
          );
        }
      }
    }
  }

  void _nextCustomer() {
    final sheet = _sheet;
    if (sheet == null) return;
    final current = _activeName;
    final names = [for (final r in sheet.rows) r.customerName];
    final idx = current == null ? -1 : names.indexOf(current);
    for (var i = idx + 1; i < names.length; i++) {
      final r = sheet.rows[i];
      if (!r.isComplete) {
        AppHaptics.light();
        setState(() => _activeName = r.customerName);
        _showBanner('Now loading ${r.markNumber ?? ''} ${r.customerName}', true);
        return;
      }
    }
    _showBanner('Sheet complete', true);
  }

  void _setActive(String name) {
    AppHaptics.light();
    setState(() => _activeName = name);
  }

  // ── Row order (drag & drop + arrows; mark numbers never order) ────────

  void _moveRow(int from, int to) {
    final sheet = _sheet;
    if (sheet == null) return;
    setState(() {
      final row = sheet.rows.removeAt(from);
      sheet.rows.insert(to, row);
    });
    AppHaptics.light();
    _touch();
  }

  void _onReorder(int oldIndex, int newIndex) {
    final sheet = _sheet;
    if (sheet == null) return;
    setState(() {
      final row = sheet.rows.removeAt(oldIndex);
      sheet.rows.insert(newIndex, row);
    });
    AppHaptics.medium();
    _touch();
  }

  // ── Mark number / REG / driver ────────────────────────────────────────

  Future<void> _editMarkNumber(CountryLoadRow row) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => _MarkNumberDialog(customerName: row.customerName, initial: row.markNumber ?? ''),
    );
    if (result == null || !mounted) return;
    setState(() => row.markNumber = result.isEmpty ? null : result);
    AppHaptics.light();
    _touch();
  }

  void _setReg(String v) {
    final sheet = _sheet;
    if (sheet == null) return;
    setState(() => _sheet = _sheetWithReg(sheet, v.trim().toUpperCase()));
    _touch();
  }

  void _setDriver(String v) {
    final sheet = _sheet;
    if (sheet == null) return;
    sheet.driver = v.trim();
    _touch();
  }

  // ── Scanning: one customer at a time ──────────────────────────────────

  Future<void> _armScan({bool announceFailure = true}) async {
    final settings = SettingsRepository();
    await settings.loadSettings();
    if (!settings.nfcEnabled) {
      if (announceFailure) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('NFC scanning is turned off in Settings', false);
      }
      return;
    }
    try {
      await _nfc.start();
      if (mounted) setState(() => _scanArmed = true);
    } catch (_) {
      if (mounted && announceFailure) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('NFC not available on this device', false);
      }
    }
  }

  String get _operatorBanner => switch (_operatorFailure) {
    'missing' => 'Set the despatcher name in Settings',
    'network' => 'Connection failed — operator lookup',
    _ => 'Operator $_operatorName not found',
  };

  Future<int?> _resolveOperator() async {
    if (_operatorId != null) return _operatorId;
    final settings = SettingsRepository();
    await settings.loadSettings();
    final name = settings.despatcherName.trim();
    if (name.isEmpty) {
      _operatorFailure = 'missing';
      return null;
    }
    _operatorName = name;
    try {
      final id = await IbtScanApi.resolveOperatorId(operatorName: name);
      if (id != null) {
        _operatorId = id;
        _operatorFailure = null;
        return id;
      }
      _operatorFailure = 'notFound';
      return null;
    } on Exception {
      _operatorFailure = 'network';
      return null;
    }
  }

  Future<void> _handleScan(String uid) async {
    if (!RegExp(r'^[0-9A-Fa-f]{14}$').hasMatch(uid)) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Personnel badge — scan a tyre tag', false);
      return;
    }
    if (_scanBusy) {
      _pendingUid = uid;
      return;
    }
    if (!mounted) return;
    setState(() {
      _scanBusy = true;
      _banner = null;
    });
    try {
      await _processUid(uid);
    } catch (e) {
      debugPrint('Country scan pipeline error: $e');
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Scan failed — try again', false);
    } finally {
      if (mounted) setState(() => _scanBusy = false);
      final next = _pendingUid;
      _pendingUid = null;
      if (next != null && mounted) {
        unawaited(_handleScan(next));
      }
    }
  }

  Future<void> _processUid(String uid) async {
    final sheet = _sheet;
    if (sheet == null) return;
    final slip = CountryLoadAggregator.slipForUid(sheet.rows, uid);
    if (slip == null) {
      // MANUAL (Sir Kiddow, 2026-12-10): a tyre NOT in any loaded INV
      // is accepted by the manual block until the count fills.
      if (sheet.hasManual) {
        await _commitManual(uid);
        return;
      }
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Not on this truck', false);
      return;
    }
    final row = CountryLoadAggregator.rowForUid(sheet.rows, uid)!;
    final inv = CountryLoadAggregator.invoiceForUid(sheet.rows, uid)!;

    // ONE CUSTOMER AT A TIME: a tyre that belongs to a row we are not
    // currently loading gets a loud switch offer — never a silent load.
    if (row.customerName != _activeName) {
      if (slip.isLoaded) {
        await _promptUnload(slip, row, inv);
        return;
      }
      final switchTo = await _offerSwitch(row);
      if (switchTo != true || !mounted) return;
      setState(() => _activeName = row.customerName);
      _showBanner('Now loading ${row.markNumber ?? ''} ${row.customerName}',
          true);
    }

    if (slip.isLoaded) {
      await _promptUnload(slip, row, inv);
      return;
    }
    // Loaded on ANOTHER truck per the backend → never silently load.
    final foreign = (slip.previousReg ?? '').trim().toUpperCase();
    if (foreign.isNotEmpty && foreign != sheet.reg) {
      ScanSounds.error();
      AppHaptics.error();
      await _promptUnload(slip, row, inv);
      return;
    }

    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_operatorBanner, false);
      return;
    }

    final ScanCommitResult result;
    try {
      result = await IbtScanApi.commitScan(
        uid: uid,
        registration: sheet.reg,
        personnelId: operatorId,
        documentNo: inv.documentNo,
        screen: 'country_truck',
      );
    } on ScanCommitException {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Connection failed — try again', false);
      return;
    }

    switch (result) {
      case ScanCommitSuccess():
        _markLoaded(slip, row);
        ScanSounds.success();
        AppHaptics.success();
        _showBanner(
          'LOADED — ${slip.slipNumber ?? uid} · ${row.customerName}',
          true,
        );
        _touch();
      case ScanCommitDuplicate(:final previousReg):
        // RECONCILIATION (flaky-AP self-healing): the backend already
        // has this tyre — mark it loaded locally; offer the offload
        // window only when it is another truck's.
        final dupReg = (previousReg ?? '').trim().toUpperCase();
        if (dupReg.isNotEmpty && dupReg != sheet.reg) {
          ScanSounds.error();
          AppHaptics.error();
          await _promptUnload(slip, row, inv);
        } else {
          _markLoaded(slip, row);
          ScanSounds.success();
          AppHaptics.success();
          _showBanner(
            'Already loaded — reconciled ${slip.slipNumber ?? uid}',
            true,
          );
          _touch();
        }
      case ScanCommitRejected():
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Scan rejected by system', false);
    }
  }

  /// MANUAL scan in the country truck — the tyre is NOT in any loaded
  /// INV. Fetch its info and append; commit WITHOUT document_no
  /// (nullable on the live input — introspected 2026-12-10).
  Future<void> _commitManual(String uid) async {
    final sheet = _sheet;
    if (sheet == null) return;
    if (sheet.manualSlips.length >= (sheet.manualTarget ?? 0)) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(
        'MANUAL complete — ${sheet.manualSlips.length}/${sheet.manualTarget}',
        false,
      );
      return;
    }
    if (sheet.manualSlips.any((s) => s.uid == uid)) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Already in MANUAL', false);
      return;
    }

    SlipTyre? tyre;
    try {
      tyre = await DispatchApi.fetchTyreByUid(uid);
    } catch (_) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Connection failed — try again', false);
      return;
    }
    if (tyre == null || tyre.uid == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Tyre Not Found', false);
      return;
    }

    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_operatorBanner, false);
      return;
    }

    final ScanCommitResult result;
    try {
      result = await IbtScanApi.commitScan(
        uid: uid,
        registration: sheet.reg,
        personnelId: operatorId,
        documentNo: null,
        screen: 'country_manual',
      );
    } on ScanCommitException {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Connection failed — try again', false);
      return;
    }

    switch (result) {
      case ScanCommitSuccess():
      case ScanCommitDuplicate():
        setState(() {
          sheet.manualSlips.add(
            tyre!.copyWith(loaded: 1, previousReg: sheet.reg),
          );
        });
        ScanSounds.success();
        AppHaptics.success();
        final count = sheet.manualSlips.length;
        _showBanner(
          count >= (sheet.manualTarget ?? 0)
              ? 'MANUAL COMPLETE — $count/${sheet.manualTarget}'
              : 'MANUAL — $count/${sheet.manualTarget}',
          true,
        );
        _touch();
      case ScanCommitRejected():
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Scan rejected by system', false);
    }
  }

  // ── MANUAL (free scan — Sir Kiddow, 2026-12-10) ───────────────────────

  Future<void> _addManual() async {
    final count = await showDialog<int>(
      context: context,
      builder: (context) => const _CountryManualDialog(),
    );
    final sheet = _sheet;
    if (count == null || count <= 0 || sheet == null || !mounted) return;
    setState(() {
      sheet.manualTarget = count;
      sheet.manualSlips.clear();
    });
    AppHaptics.medium();
    _showBanner('MANUAL added — 0/$count', true);
    _touch();
  }

  Widget _buildManualSection(BuildContext context, CountryTruckSheet sheet) {
    final count = sheet.manualSlips.length;
    final target = sheet.manualTarget ?? 0;
    final done = count >= target;
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: done
              ? AppColors.successStrong(context)
              : AppColors.warningStrong(context).withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.bolt_rounded,
                size: 16,
                color: done
                    ? AppColors.successStrong(context)
                    : AppColors.warningStrong(context),
              ),
              const SizedBox(width: 6),
              const Text(
                'MANUAL',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                ),
              ),
              const Spacer(),
              Text(
                '$count/$target',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: done
                      ? AppColors.successStrong(context)
                      : AppColors.warningStrong(context),
                ),
              ),
              IconButton(
                onPressed: () {
                  setState(() {
                    sheet.manualTarget = null;
                    sheet.manualSlips.clear();
                  });
                  AppHaptics.medium();
                  _touch();
                },
                icon: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: AppColors.dynamicTextMuted(context),
                ),
                visualDensity: VisualDensity.compact,
                tooltip: 'Remove MANUAL',
              ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: target > 0 ? count / target : 0,
              minHeight: 5,
              backgroundColor: AppColors.dynamicSurfaceSunk(context),
              color: done
                  ? AppColors.successStrong(context)
                  : AppColors.warningStrong(context),
            ),
          ),
          const SizedBox(height: 8),
          for (final s in sheet.manualSlips)
            InkWell(
              onTap: () => _promptUnloadManual(s),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: AppColors.successStrong(context),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        [
                          if (s.size != null && s.size!.isNotEmpty) s.size!,
                          if (s.slipNumber != null) '${s.slipNumber}',
                          s.displayLabel,
                        ].where((t) => t.isNotEmpty).join(' · '),
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          fontFamily: 'monospace',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _promptUnloadManual(SlipTyre slip) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('OFFLOAD MANUAL TYRE?'),
        content: Text(
          '${slip.slipNumber ?? slip.uid} leaves the MANUAL block.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'OFFLOAD',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: AppColors.warningStrong(context),
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_operatorBanner, false);
      return;
    }
    try {
      final result = await IbtScanApi.commitScan(
        uid: slip.uid!,
        registration: _sheet?.reg ?? '',
        personnelId: operatorId,
        documentNo: null,
        loaded: 0,
        screen: 'country_manual',
      );
      if (result is! ScanCommitSuccess) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Offload failed — try again', false);
        return;
      }
    } on ScanCommitException {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Offload failed — connection', false);
      return;
    }
    setState(() => _sheet?.manualSlips.removeWhere((s) => s.uid == slip.uid));
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('OFFLOADED — ${slip.slipNumber ?? slip.uid}', true);
    _touch();
  }

  Future<bool> _offerSwitch(CountryLoadRow row) async {
    ScanSounds.error();
    AppHaptics.error();
    final active = _activeRow;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('WRONG CUSTOMER?'),
        content: Text(
          'That tyre belongs to ${row.markNumber ?? ''} ${row.customerName}.'
          '\n\nYou are loading '
          '${active == null ? 'no one' : '${active.markNumber ?? ''} ${active.customerName}'}.'
          '\n\nSwitch to ${row.customerName}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP SCANNING'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('SWITCH'),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _markLoaded(SlipTyre slip, CountryLoadRow row) {
    for (final inv in row.invoices) {
      final i = inv.slips.indexWhere((s) => s.uid == slip.uid);
      if (i >= 0) {
        inv.slips[i] = inv.slips[i].copyWith(
          loaded: 1,
          previousReg: _sheet?.reg ?? '',
        );
        if (row.isComplete) {
          // INV finished — announce and auto-advance to the next INV
          // block in scan order (Sir Kiddow, 2026-12-10).
          ScanSounds.success();
          AppHaptics.success();
          final invNo = row.invoices.map((i) => i.documentNo).join(' · ');
          _showBanner(
            'INV done — ${row.markNumber ?? ''} $invNo',
            true,
          );
          _ensureActive();
        }
        return;
      }
    }
  }

  void _markUnloaded(SlipTyre slip) {
    final sheet = _sheet;
    if (sheet == null) return;
    for (final row in sheet.rows) {
      for (final inv in row.invoices) {
        final i = inv.slips.indexWhere((s) => s.uid == slip.uid);
        if (i >= 0) {
          inv.slips[i] = inv.slips[i].copyWith(loaded: 0, previousReg: '');
          return;
        }
      }
    }
  }

  Future<void> _promptUnload(
    SlipTyre slip,
    CountryLoadRow row,
    CountryInvoice inv,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('OFFLOAD?'),
        content: Text(
          '${slip.slipNumber ?? slip.uid} is already loaded'
          '${(slip.previousReg ?? '').trim().isNotEmpty ? ' on ${slip.previousReg}' : ''}.\n\n'
          'Offload it (loaded: 0) or keep scanning?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CONTINUE SCANNING'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'OFFLOAD',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: AppColors.warningStrong(context),
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_operatorBanner, false);
      return;
    }
    try {
      final result = await IbtScanApi.commitScan(
        uid: slip.uid!,
        registration: _sheet?.reg ?? slip.previousReg ?? '',
        personnelId: operatorId,
        documentNo: inv.documentNo,
        loaded: 0,
        screen: 'country_truck',
      );
      if (result is! ScanCommitSuccess) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Offload failed — try again', false);
        return;
      }
    } on ScanCommitException {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Offload failed — connection', false);
      return;
    }
    setState(() => _markUnloaded(slip));
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('OFFLOADED — ${slip.slipNumber ?? slip.uid}', true);
    _touch();
  }

  // ── Manual slip entry (no tag) ────────────────────────────────────────

  /// Smart suggestions as you type — the first matching slips from the
  /// CURRENT customer being loaded come first, then the rest of the
  /// truck (Sir Kiddow, 2026-12-08). UNSCANNED tyres rank first within
  /// each group (2026-12-10).
  List<SlipTyre> _slipSuggestions(String query) {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final activeName = _activeRow?.customerName;
    final active = <SlipTyre>[];
    final rest = <SlipTyre>[];
    for (final row in _sheet?.rows ?? const <CountryLoadRow>[]) {
      for (final inv in row.invoices) {
        for (final s in inv.slips) {
          final slip = s.slipNumber?.toString() ?? '';
          if (!slip.contains(q)) continue;
          (row.customerName == activeName ? active : rest).add(s);
        }
      }
    }
    int rank(SlipTyre s) {
      var r = 0;
      if (s.isLoaded) r += 10; // scanned sink below unscanned
      if (s.slipNumber?.toString().startsWith(q) ?? false) return r;
      return r + 1;
    }

    active.sort((a, b) => rank(a).compareTo(rank(b)));
    rest.sort((a, b) => rank(a).compareTo(rank(b)));
    return [...active, ...rest].take(6).toList();
  }

  Future<void> _submitManual() async {
    final raw = _manualController.text.trim();
    if (raw.isEmpty) return;
    final slipNo = int.tryParse(raw);
    SlipTyre? slip;
    for (final row in _sheet?.rows ?? const <CountryLoadRow>[]) {
      for (final inv in row.invoices) {
        for (final s in inv.slips) {
          if (s.slipNumber == slipNo) {
            slip = s;
            break;
          }
        }
      }
    }
    if (slip == null || slip.uid == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Slip not on this truck', false);
      return;
    }
    _manualController.clear();
    await _processUid(slip.uid!);
  }

  // ── Remove invoice (CRUD): back to STAGING, never deleted ─────────────

  Future<void> _removeInvoice(String inv) async {
    final sheet = _sheet;
    if (sheet == null) return;
    // Find the invoice first — it goes back to the day's staging pool
    // (Sir Kiddow, 2026-12-08: removing a staged doc must NOT delete it
    // and force a re-stage).
    CountryInvoice? invoice;
    for (final row in sheet.rows) {
      for (final i in row.invoices) {
        if (i.documentNo == inv) {
          invoice = i;
          break;
        }
      }
      if (invoice != null) break;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('REMOVE FROM TRUCK?'),
        content: Text(
          '$inv goes back to the staging pool — nothing is deleted.\n\n'
          'Reassign it from the COUNTRY screen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'REMOVE',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: AppColors.errorStrong(context),
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      for (final row in List.of(sheet.rows)) {
        row.invoices.removeWhere((i) => i.documentNo == inv);
        if (row.invoices.isEmpty) sheet.rows.remove(row);
      }
    });
    if (invoice != null) {
      await _returnToPlan(invoice);
    }
    AppHaptics.medium();
    _ensureActive();
    _touch();
  }

  /// Put an invoice back into the day's staging pool (country_plan).
  Future<void> _returnToPlan(CountryInvoice invoice) async {
    final dayKey = _entry?.dayKey;
    if (dayKey == null || dayKey.isEmpty) return;
    Map<String, dynamic> m;
    final raw = await DatabaseService.getCountryPlanData(dayKey);
    try {
      m = raw != null && raw.isNotEmpty
          ? jsonDecode(raw) as Map<String, dynamic>
          : <String, dynamic>{};
    } catch (_) {
      m = <String, dynamic>{};
    }
    final list = [
      for (final item in (m['invoices'] as List? ?? const []))
        if (item is Map<String, dynamic>) item,
    ];
    // Dedupe by document number — a returned INV must never linger twice
    // (Sir Kiddow, 2026-12-10).
    list.removeWhere((item) {
      final inv = item['invoice'];
      return inv is Map<String, dynamic> &&
          inv['documentNo'] == invoice.documentNo;
    });
    list.insert(0, {'invoice': invoice.toJson(), 'assignedReg': null});
    await DatabaseService.saveCountryPlanData(
      dayKey,
      jsonEncode({'invoices': list}),
    );
  }

  // ── Banner ────────────────────────────────────────────────────────────

  void _showBanner(String message, bool ok) {
    _bannerTimer?.cancel();
    setState(() {
      _banner = message;
      _bannerOk = ok;
    });
    _bannerTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _banner = null);
    });
  }

  // ── Print ─────────────────────────────────────────────────────────────

  Future<void> _openPrintDialog() async {
    final sheet = _sheet;
    if (sheet == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.dynamicSurfaceRaised(context),
      builder: (context) => _CountryPrintSheet(
        sheet: sheet,
        dayKey: _entry?.dayKey ?? '',
        onSaved: (despatched, received) {
          sheet.despatchedBy = despatched;
          sheet.receivedBy = received;
          _touch();
        },
      ),
    );
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final sheet = _sheet;
    final total = sheet?.totalTyres ?? 0;
    final loaded = sheet?.loadedTyres ?? 0;
    final active = _activeRow;
    final allDone = sheet != null && total > 0 && loaded >= total;
    return Scaffold(
      appBar: AppBar(
        title: Text(sheet == null || sheet.reg.isEmpty
            ? 'COUNTRY TRUCK'
            : 'COUNTRY · ${sheet.reg}'),
        actions: [
          TextButton(
            onPressed: _addManual,
            child: const Text('MANUAL'),
          ),
          if (sheet != null && sheet.rows.isNotEmpty)
            TextButton.icon(
              onPressed: _openPrintDialog,
              icon: const Icon(Icons.print_rounded, size: 18),
              label: const Text('PRINT'),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _ScanStatusBar(
                  armed: _scanArmed,
                  loaded: loaded,
                  total: total,
                ),
                if (_banner != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    color: _bannerOk
                        ? AppColors.successStrong(
                            context,
                          ).withValues(alpha: 0.12)
                        : AppColors.errorStrong(
                            context,
                          ).withValues(alpha: 0.12),
                    child: Text(
                      _banner!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: _bannerOk
                            ? AppColors.successStrong(context)
                            : AppColors.errorStrong(context),
                      ),
                    ),
                  ),
                Expanded(
                  child: sheet == null
                      ? const SizedBox.shrink()
                      : Column(
                          children: [
                            _buildHeader(context, sheet, loaded, total),
                            _buildNowLoading(context, active, allDone),
                            if (sheet.hasManual)
                              _buildManualSection(context, sheet),
                            Expanded(
                              child: sheet.rows.isEmpty
                                  ? Center(
                                      child: Text(
                                        'No customers assigned yet.\n'
                                        'Add INVs to this truck from the '
                                        'COUNTRY screen.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: AppColors
                                              .dynamicTextMuted(context),
                                        ),
                                      ),
                                    )
                                  : _buildRows(context, sheet),
                            ),
                            _buildManualCard(context),
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    CountryTruckSheet sheet,
    int loaded,
    int total,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 118,
            child: TextField(
              controller: _regController,
              onChanged: _setReg,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                fontFamily: 'monospace',
                letterSpacing: 1,
              ),
              decoration: const InputDecoration(
                labelText: 'REG (TRUCK)',
                labelStyle: TextStyle(fontSize: 9.5),
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _driverController,
              onChanged: _setDriver,
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                labelText: 'DRIVER',
                labelStyle: TextStyle(fontSize: 9.5),
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '$loaded/$total',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: total > 0 && loaded >= total
                      ? AppColors.successStrong(context)
                      : AppColors.dynamicTextPrimary(context),
                ),
              ),
              SizedBox(
                width: 62,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: total > 0 ? loaded / total : 0,
                    minHeight: 5,
                    backgroundColor: AppColors.dynamicSurfaceSunk(context),
                    color: total > 0 && loaded >= total
                        ? AppColors.successStrong(context)
                        : AppColors.infoStrong(context),
                  ),
                ),
              ),
              if (total > 0 && loaded < total)
                Text(
                  '${total - loaded} LEFT',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                    color: AppColors.warningStrong(context),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNowLoading(
    BuildContext context,
    CountryLoadRow? active,
    bool allDone,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: allDone
              ? [
                  AppColors.successStrong(context).withValues(alpha: 0.18),
                  AppColors.successStrong(context).withValues(alpha: 0.08),
                ]
              : [
                  AppColors.infoStrong(context).withValues(alpha: 0.16),
                  AppColors.infoStrong(context).withValues(alpha: 0.06),
                ],
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: allDone
              ? AppColors.successStrong(context).withValues(alpha: 0.5)
              : AppColors.infoStrong(context).withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          Icon(
            allDone
                ? Icons.emoji_events_rounded
                : Icons.flash_on_rounded,
            size: 18,
            color: allDone
                ? AppColors.successStrong(context)
                : AppColors.infoStrong(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: allDone
                ? const Text(
                    'SHEET COMPLETE',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                    ),
                  )
                : active == null
                    ? Text(
                        'NO CUSTOMERS YET',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'NOW LOADING — ${active.markNumber ?? ''} ${active.customerName}',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w900,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '${active.loadedTyres}/${active.totalTyres} done'
                            ' · ${active.remainingTyres} left',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: active.remainingTyres > 0
                                  ? AppColors.warningStrong(context)
                                  : AppColors.successStrong(context),
                            ),
                          ),
                        ],
                      ),
          ),
          if (!allDone && active != null)
            TextButton.icon(
              onPressed: _nextCustomer,
              icon: const Icon(Icons.skip_next_rounded, size: 16),
              label: const Text('NEXT'),
            ),
        ],
      ),
    );
  }

  Widget _buildRows(BuildContext context, CountryTruckSheet sheet) {
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 90),
      itemCount: sheet.rows.length,
      onReorderItem: _onReorder,
      itemBuilder: (context, index) {
        final row = sheet.rows[index];
        return _CountryRowCard(
          key: ValueKey('country-row-${row.customerName}'),
          index: index,
          row: row,
          rowCount: sheet.rows.length,
          isActive: row.customerName == _activeName,
          isOpen: _open.contains(row.customerName),
          onDragStart: () => _setActive(row.customerName),
          onMoveUp: index > 0 ? () => _moveRow(index, index - 1) : null,
          onMoveDown: index < sheet.rows.length - 1
              ? () => _moveRow(index, index + 1)
              : null,
          onTap: () {
            AppHaptics.light();
            _setActive(row.customerName);
            setState(() {
              _open.contains(row.customerName)
                  ? _open.remove(row.customerName)
                  : _open.add(row.customerName);
            });
          },
          onEditMark: () => _editMarkNumber(row),
          onUnload: (slip, inv) => _promptUnload(slip, row, inv),
          onRemoveInv: (inv) => _removeInvoice(inv),
        );
      },
    );
  }

  Widget _buildManualCard(BuildContext context) {
    final suggestions = _slipSuggestions(_manualController.text);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _manualController,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    fontFamily: 'monospace',
                  ),
                  decoration: InputDecoration(
                    hintText: 'TYPE SLIP NUMBER — NO TAG?',
                    hintStyle: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.dynamicTextMuted(context),
                    ),
                    isDense: true,
                    border: InputBorder.none,
                  ),
                  onChanged: (v) => setState(() {}),
                  onSubmitted: (_) => _submitManual(),
                ),
              ),
              TextButton(
                onPressed: _scanBusy ? null : _submitManual,
                child: const Text('SCAN'),
              ),
            ],
          ),
          if (suggestions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 5,
                runSpacing: 5,
                children: [
                  for (final s in suggestions)
                    GestureDetector(
                      onTap: () {
                        AppHaptics.light();
                        _manualController.text = s.slipNumber?.toString() ?? '';
                        setState(() {});
                        _submitManual();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.infoStrong(
                            context,
                          ).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: AppColors.infoStrong(
                              context,
                            ).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          '${s.slipNumber ?? ''} · ${s.displayLabel}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            fontFamily: 'monospace',
                            color: AppColors.infoStrong(context),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MarkNumberDialog extends StatefulWidget {
  const _MarkNumberDialog({required this.customerName, required this.initial});

  final String customerName;
  final String initial;

  @override
  State<_MarkNumberDialog> createState() => _MarkNumberDialogState();
}

class _MarkNumberDialogState extends State<_MarkNumberDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Mark number — ${widget.customerName}'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(
          labelText: 'CHALK NUMBER (identifier only — never the order)',
          isDense: true,
        ),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('CANCEL'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('SAVE'),
        ),
      ],
    );
  }
}

class _CountryRowCard extends StatelessWidget {
  const _CountryRowCard({
    super.key,
    required this.index,
    required this.row,
    required this.rowCount,
    required this.isActive,
    required this.isOpen,
    required this.onDragStart,
    this.onMoveUp,
    this.onMoveDown,
    required this.onTap,
    required this.onEditMark,
    required this.onUnload,
    required this.onRemoveInv,
  });

  final int index;
  final CountryLoadRow row;
  final int rowCount;
  final bool isActive;
  final bool isOpen;
  final VoidCallback onDragStart;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback onTap;
  final VoidCallback onEditMark;
  final void Function(SlipTyre, CountryInvoice) onUnload;
  final void Function(String) onRemoveInv;

  @override
  Widget build(BuildContext context) {
    final complete = row.isComplete;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: complete
              ? AppColors.successStrong(context)
              : isActive
                  ? AppColors.infoStrong(context)
                  : AppColors.dynamicBorder(context),
          width: isActive && !complete ? 2 : 1,
        ),
        boxShadow: isActive && !complete
            ? [
                BoxShadow(
                  color: AppColors.infoStrong(
                    context,
                  ).withValues(alpha: 0.18),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 2, 0),
                  child: Icon(
                    Icons.drag_handle_rounded,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                ),
              ),
              GestureDetector(
                onTap: onEditMark,
                child: Container(
                  width: 42,
                  height: 42,
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: complete
                        ? AppColors.successStrong(
                            context,
                          ).withValues(alpha: 0.16)
                        : isActive
                            ? AppColors.infoStrong(
                                context,
                              ).withValues(alpha: 0.16)
                            : AppColors.dynamicSurfaceSunk(context),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: complete
                          ? AppColors.successStrong(context)
                          : isActive
                              ? AppColors.infoStrong(context)
                              : AppColors.dynamicBorder(context),
                    ),
                  ),
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: complete
                          ? Icon(
                              Icons.check_rounded,
                              key: const ValueKey('done'),
                              size: 20,
                              color: AppColors.successStrong(context),
                            )
                          : Text(
                              row.markNumber ?? '–',
                              key: ValueKey('mark-${row.markNumber}'),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                                color: isActive
                                    ? AppColors.infoStrong(context)
                                    : AppColors.dynamicTextPrimary(context),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: onTap,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              row.customerName,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w900,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${row.loadedTyres}/${row.totalTyres}',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w900,
                              fontFamily: 'monospace',
                              color: complete
                                  ? AppColors.successStrong(context)
                                  : AppColors.dynamicTextPrimary(context),
                            ),
                          ),
                          if (!complete && row.totalTyres > 0)
                            Text(
                              '${row.remainingTyres} left',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                color: AppColors.warningStrong(context),
                              ),
                            ),
                          const SizedBox(width: 2),
                          Icon(
                            isOpen
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 20,
                            color: AppColors.dynamicTextMuted(context),
                          ),
                        ],
                      ),
                      Text(
                        row.invoices.map((i) => i.documentNo).join(' · '),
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
              ),
              Column(
                children: [
                  _arrowButton(
                    context,
                    Icons.keyboard_arrow_up_rounded,
                    onMoveUp,
                  ),
                  _arrowButton(
                    context,
                    Icons.keyboard_arrow_down_rounded,
                    onMoveDown,
                  ),
                ],
              ),
              if (isActive && !complete)
                Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.infoStrong(
                      context,
                    ).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'LOADING',
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                      color: AppColors.infoStrong(context),
                    ),
                  ),
                ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: row.totalTyres > 0
                  ? row.loadedTyres / row.totalTyres
                  : 0,
              minHeight: 4,
              backgroundColor: AppColors.dynamicSurfaceSunk(context),
              color: complete
                  ? AppColors.successStrong(context)
                  : AppColors.infoStrong(context),
            ),
          ),
          if (isOpen)
            Container(
              margin: const EdgeInsets.fromLTRB(8, 6, 8, 10),
              decoration: BoxDecoration(
                color: AppColors.dynamicSurfaceSunk(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  for (final inv in row.invoices) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
                      child: Row(
                        children: [
                          Text(
                            '${inv.documentNo} · ${inv.loadedCount}/${inv.totalTyres}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              fontFamily: 'monospace',
                              letterSpacing: 0.8,
                              color: AppColors.dynamicTextMuted(context),
                            ),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: () => onRemoveInv(inv.documentNo),
                            child: Icon(
                              Icons.delete_outline_rounded,
                              size: 15,
                              color: AppColors.errorStrong(
                                context,
                              ).withValues(alpha: 0.8),
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final t in inv.slips)
                      InkWell(
                        onTap: t.isLoaded
                            ? () => onUnload(t, inv)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                t.isLoaded
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                size: 16,
                                color: t.isLoaded
                                    ? AppColors.successStrong(context)
                                    : AppColors.dynamicTextMuted(context),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${t.slipNumber ?? '—'} · ${t.displayLabel}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontFamily: 'monospace',
                                    color: t.isLoaded
                                        ? AppColors.dynamicTextMuted(context)
                                        : AppColors.dynamicTextPrimary(
                                            context,
                                          ),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _arrowButton(BuildContext context, IconData icon, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Icon(
          icon,
          size: 20,
          color: onTap != null
              ? AppColors.dynamicTextSecondary(context)
              : AppColors.dynamicBorder(context),
        ),
      ),
    );
  }
}

class _ScanStatusBar extends StatelessWidget {
  const _ScanStatusBar({
    required this.armed,
    required this.loaded,
    required this.total,
  });

  final bool armed;
  final int loaded;
  final int total;

  @override
  Widget build(BuildContext context) {
    final left = total - loaded;
    final done = total > 0 && left <= 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: AppColors.dynamicSurfaceSunk(context),
      child: Row(
        children: [
          Icon(
            Icons.nfc_rounded,
            size: 16,
            color: armed
                ? AppColors.successStrong(context)
                : AppColors.dynamicTextMuted(context),
          ),
          const SizedBox(width: 6),
          Text(
            armed ? 'SCAN READY' : 'NFC OFF',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 1,
              color: armed
                  ? AppColors.successStrong(context)
                  : AppColors.dynamicTextMuted(context),
            ),
          ),
          const Spacer(),
          if (total > 0) ...[
            Text(
              '$loaded/$total',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                fontFamily: 'monospace',
                color: done
                    ? AppColors.successStrong(context)
                    : AppColors.dynamicTextPrimary(context),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              done ? 'ALL DONE' : '$left LEFT',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: done
                    ? AppColors.successStrong(context)
                    : AppColors.warningStrong(context),
              ),
            ),
          ] else
            Text(
              'NO SHEET YET',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                fontFamily: 'monospace',
                color: AppColors.dynamicTextPrimary(context),
              ),
            ),
        ],
      ),
    );
  }
}

/// Print dialog for ONE truck: columns, customer rows, sign-off names.
class _CountryPrintSheet extends StatefulWidget {
  const _CountryPrintSheet({
    required this.sheet,
    required this.dayKey,
    required this.onSaved,
  });

  final CountryTruckSheet sheet;
  final String dayKey;
  final void Function(String despatched, String received) onSaved;

  @override
  State<_CountryPrintSheet> createState() => _CountryPrintSheetState();
}

class _CountryPrintSheetState extends State<_CountryPrintSheet> {
  late final Set<CountryLoadColumn> _columns = {
    CountryLoadColumn.number,
    CountryLoadColumn.customer,
    CountryLoadColumn.total,
    CountryLoadColumn.loaded,
    CountryLoadColumn.remaining,
    CountryLoadColumn.driver,
  };
  late final Set<String> _rows = {
    for (final r in widget.sheet.rows) r.customerName,
  };
  late final TextEditingController _despatched =
      TextEditingController(text: widget.sheet.despatchedBy);
  late final TextEditingController _received =
      TextEditingController(text: widget.sheet.receivedBy);

  @override
  void dispose() {
    _despatched.dispose();
    _received.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        14,
        14,
        14,
        MediaQuery.of(context).viewInsets.bottom + 14,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'PRINT — ${widget.sheet.reg}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w900,
                color: AppColors.dynamicTextPrimary(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Landscape PDF for this truck only. Pick the columns and the '
              'customer rows.',
              style: TextStyle(
                fontSize: 11,
                color: AppColors.dynamicTextMuted(context),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _despatched,
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                      labelText: 'DESPATCHED BY',
                      labelStyle: TextStyle(fontSize: 9.5),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _received,
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                      labelText: 'RECEIVED BY',
                      labelStyle: TextStyle(fontSize: 9.5),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'COLUMNS',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.1,
                color: AppColors.dynamicTextMuted(context),
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 2,
              children: [
                for (final col in CountryLoadColumn.values)
                  _toggleChip(
                    col.label,
                    _columns.contains(col),
                    () => setState(() {
                      _columns.contains(col)
                          ? _columns.remove(col)
                          : _columns.add(col);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  'CUSTOMER ROWS',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(() {
                    _rows.isEmpty
                        ? _rows.addAll([
                            for (final r in widget.sheet.rows) r.customerName,
                          ])
                        : _rows.clear();
                  }),
                  child: Text(
                    _rows.length == widget.sheet.rows.length ? 'NONE' : 'ALL',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 2,
              children: [
                for (final row in widget.sheet.rows)
                  _toggleChip(
                    '${row.markNumber ?? '–'} ${row.customerName}',
                    _rows.contains(row.customerName),
                    () => setState(() {
                      _rows.contains(row.customerName)
                          ? _rows.remove(row.customerName)
                          : _rows.add(row.customerName);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _rows.isEmpty
                    ? null
                    : () {
                        final orderedColumns = [
                          for (final col in CountryLoadColumn.values)
                            if (_columns.contains(col)) col,
                        ];
                        widget.onSaved(
                          _despatched.text.trim(),
                          _received.text.trim(),
                        );
                        Navigator.pop(context);
                        PdfExportService.printCountryLoadsPdf(
                          CountryLoadPrintOptions(
                            reg: widget.sheet.reg,
                            driver: widget.sheet.driver,
                            dayKey: widget.dayKey,
                            despatchedBy: _despatched.text.trim(),
                            receivedBy: _received.text.trim(),
                            columns: orderedColumns,
                            customerNames: Set<String>.from(_rows),
                            rows: widget.sheet.rows,
                          ),
                        );
                      },
                icon: const Icon(Icons.print_rounded, size: 17),
                label: const Text('PRINT'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggleChip(String label, bool on, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: on
              ? AppColors.infoStrong(context).withValues(alpha: 0.14)
              : AppColors.dynamicSurfaceSunk(context),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: on
                ? AppColors.infoStrong(context)
                : AppColors.dynamicBorder(context),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: on
                ? AppColors.infoStrong(context)
                : AppColors.dynamicTextMuted(context),
          ),
        ),
      ),
    );
  }
}

/// "HOW MANY TYRES?" — the country MANUAL block's target count.
class _CountryManualDialog extends StatefulWidget {
  const _CountryManualDialog();

  @override
  State<_CountryManualDialog> createState() => _CountryManualDialogState();
}

class _CountryManualDialogState extends State<_CountryManualDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('MANUAL LOAD'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'How many tyres? Scans append blocks until the count is '
            'reached — tyres already in a loaded INV are NOT accepted here.',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              fontFamily: 'monospace',
            ),
            textAlign: TextAlign.center,
            decoration: const InputDecoration(
              labelText: 'TYRE COUNT',
              isDense: true,
            ),
            onSubmitted: (v) =>
                Navigator.pop(context, int.tryParse(v.trim()) ?? 0),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('CANCEL'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(
            context,
            int.tryParse(_controller.text.trim()) ?? 0,
          ),
          child: const Text('START'),
        ),
      ],
    );
  }
}

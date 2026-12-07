import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/scan_sounds.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/services/database_service.dart';
import '../../data/services/pdf_export_service.dart';
import '../../dispatch/dispatch_api.dart';
import '../../dispatch/domain/country_loads.dart';
import '../../dispatch/hardware/nfc_scan_service.dart';
import '../../dispatch/ibt_scan_api.dart';
import '../../dispatch/models/slip_tyre.dart';

/// COUNTRY LOADS — the separate UI for the day-shift's delegated
/// nightshift loading (Sir Kiddow, 2026-12-07).
///
/// Flow: paste INV numbers → the app fetches each invoice BLOCK (the
/// customer lives there) → one row per customer (1 to many INVs) → the
/// chalk/marking number, REG and driver are entered per customer → the
/// SHEET IS THE SCANNER: each scanned tyre maps uid → INV → customer row
/// and the row ticks up loaded/total. Backend commits are the normal
/// per-INV commits; only the categorization is internal.
///
/// Persists per day (SQLite v11) — reopenable, printable (landscape
/// PDF with column + row selection, Despatched by / Received by).
class CountryLoadsScreen extends StatefulWidget {
  const CountryLoadsScreen({super.key});

  @override
  State<CountryLoadsScreen> createState() => _CountryLoadsScreenState();
}

class _CountryLoadsScreenState extends State<CountryLoadsScreen> {
  final NfcScanService _nfc = NfcScanService();
  final TextEditingController _invController = TextEditingController();
  final TextEditingController _manualController = TextEditingController();
  StreamSubscription<String>? _scanSub;

  String _dayKey = '';
  List<CountryLoadRow> _rows = [];
  final List<String> _pendingInvs = [];
  final Set<String> _fetching = {};
  final Map<String, String> _fetchErrors = {};
  final Set<String> _open = {};
  final Set<String> _complete = {}; // customers finished this session

  bool _loading = true;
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
    _dayKey = AppFormatters.dayKey(DateTime.now());
    unawaited(_loadPersisted());
    _scanSub = _nfc.scans.listen(_handleScan);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_armScan(announceFailure: false));
    });
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    unawaited(_nfc.stop());
    unawaited(_scanSub?.cancel());
    _invController.dispose();
    _manualController.dispose();
    super.dispose();
  }

  // ── Persistence (one sheet per day) ────────────────────────────────────

  CountryLoadSheet get _sheet => CountryLoadSheet(
    dayKey: _dayKey,
    rows: _rows,
    despatchedBy: _despatchedByController.text.trim(),
    receivedBy: _receivedByController.text.trim(),
    updatedAt: DateTime.now().millisecondsSinceEpoch,
  );

  late final TextEditingController _despatchedByController =
      TextEditingController();
  late final TextEditingController _receivedByController =
      TextEditingController();

  Future<void> _loadPersisted() async {
    String? data;
    try {
      data = await DatabaseService.getCountryLoadsData(_dayKey);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (data != null) {
        try {
          final sheet = CountryLoadSheet.fromJson(
            jsonDecode(data) as Map<String, dynamic>,
          );
          _rows = List.of(sheet.rows);
          _despatchedByController.text = sheet.despatchedBy;
          _receivedByController.text = sheet.receivedBy;
          for (final row in _rows) {
            for (final inv in row.invoices) {
              _pendingInvs.remove(inv.documentNo);
            }
          }
        } catch (_) {}
      }
      _loading = false;
    });
  }

  Future<void> _persist() async {
    final sheet = _sheet;
    try {
      await DatabaseService.saveCountryLoadsData(
        _dayKey,
        jsonEncode(sheet.toJson()),
      );
    } catch (_) {}
  }

  // ── INV entry + fetch ──────────────────────────────────────────────────

  void _addInvs(String raw) {
    final found = <String>[];
    for (final line in raw.split(RegExp(r'[\n,;]+'))) {
      final t = line.trim().toUpperCase();
      if (t.isEmpty) continue;
      final norm = t.startsWith('INV') ? t : 'INV$t';
      if (_pendingInvs.contains(norm)) continue;
      final already = _rows.any(
        (r) => r.invoices.any((i) => i.documentNo == norm),
      );
      if (already || _fetching.contains(norm)) continue;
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
            final block = await DispatchApi.fetchDeliveryDocument(inv);
            if (!mounted) return;
            if (block == null) {
              setState(() => _fetchErrors[inv] = 'not found');
              return;
            }
            setState(() {
              _mergeInvoice(
                CountryInvoice(
                  documentNo: block.documentNo,
                  customerName: block.customerName,
                  total: block.total,
                  slips: block.slips,
                ),
              );
              _pendingInvs.remove(inv);
            });
            unawaited(_persist());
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

  /// Add one fetched invoice to the right customer row (or create it).
  void _mergeInvoice(CountryInvoice inv) {
    for (final row in _rows) {
      if (row.customerName == (inv.customerName ?? '').trim()) {
        if (!row.invoices.any((i) => i.documentNo == inv.documentNo)) {
          row.invoices.add(inv);
        }
        return;
      }
    }
    final row = CountryLoadRow(customerName: (inv.customerName ?? '').trim());
    row.invoices.add(inv);
    _rows.add(row);
    _rows.sort((a, b) => a.customerName.compareTo(b.customerName));
  }

  void _removePending(String inv) {
    setState(() {
      _pendingInvs.remove(inv);
      _fetchErrors.remove(inv);
    });
  }

  Future<void> _removeInvoice(String inv) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('REMOVE INVOICE?'),
        content: Text(
          '$inv\n\nIts tyres leave this sheet. The backend is untouched — '
          'only this day\'s sheet changes.',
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
      for (final row in List.of(_rows)) {
        row.invoices.removeWhere((i) => i.documentNo == inv);
        if (row.invoices.isEmpty) _rows.remove(row);
      }
      _fetchErrors.remove(inv);
    });
    AppHaptics.medium();
    unawaited(_persist());
  }

  // ── Row edits (number / REG / driver) ──────────────────────────────────

  Future<void> _editMarkNumber(CountryLoadRow row) async {
    final controller = TextEditingController(text: row.markNumber ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Mark number — ${row.customerName}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'CHALK NUMBER (per day, not permanent)',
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
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('SAVE'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    setState(() => row.markNumber = result.isEmpty ? null : result);
    AppHaptics.light();
    unawaited(_persist());
  }

  void _setReg(CountryLoadRow row, String v) {
    row.reg = v.trim().toUpperCase();
    unawaited(_persist());
  }

  void _setDriver(CountryLoadRow row, String v) {
    row.driver = v.trim();
    unawaited(_persist());
  }

  // ── Scanning: the sheet IS the scanner ─────────────────────────────────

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
    final slip = CountryLoadAggregator.slipForUid(_rows, uid);
    if (slip == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Not on this sheet', false);
      return;
    }
    final row = CountryLoadAggregator.rowForUid(_rows, uid)!;
    final inv = CountryLoadAggregator.invoiceForUid(_rows, uid)!;

    // Already loaded → offload path (same rule as the truck screen).
    if (slip.isLoaded) {
      await _promptUnload(slip, row, inv);
      return;
    }
    // Loaded on ANOTHER truck per the backend → never silently load.
    final foreign = (slip.previousReg ?? '').trim().toUpperCase();
    if (foreign.isNotEmpty && foreign != row.reg) {
      ScanSounds.error();
      AppHaptics.error();
      await _promptUnload(slip, row, inv);
      return;
    }

    if (row.reg.isEmpty) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Set the REG for ${row.customerName} first', false);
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
        registration: row.reg,
        personnelId: operatorId,
        documentNo: inv.documentNo,
        screen: 'country_loads',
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
        unawaited(_persist());
      case ScanCommitDuplicate(:final previousReg):
        // RECONCILIATION (flaky-AP self-healing): the backend already
        // has this tyre — an earlier commit landed but its response was
        // lost. Mark it loaded locally; open the offload window only
        // when it is another truck's.
        final dupReg = (previousReg ?? '').trim().toUpperCase();
        if (dupReg.isNotEmpty && dupReg != row.reg) {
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
          unawaited(_persist());
        }
      case ScanCommitRejected():
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Scan rejected by system', false);
    }
  }

  void _markLoaded(SlipTyre slip, CountryLoadRow row) {
    for (final inv in row.invoices) {
      final i = inv.slips.indexWhere((s) => s.uid == slip.uid);
      if (i >= 0) {
        inv.slips[i] = inv.slips[i].copyWith(loaded: 1, previousReg: row.reg);
        if (row.isComplete) {
          _complete.add(row.customerName);
          _announceComplete(row);
        }
        return;
      }
    }
  }

  void _markUnloaded(SlipTyre slip) {
    for (final row in _rows) {
      for (final inv in row.invoices) {
        final i = inv.slips.indexWhere((s) => s.uid == slip.uid);
        if (i >= 0) {
          inv.slips[i] = inv.slips[i].copyWith(loaded: 0, previousReg: '');
          _complete.remove(row.customerName);
          return;
        }
      }
    }
  }

  void _announceComplete(CountryLoadRow row) {
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('${row.customerName} FULLY LOADED', true);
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
        registration: row.reg.isEmpty ? _regFromSlip(slip) : row.reg,
        personnelId: operatorId,
        documentNo: inv.documentNo,
        loaded: 0,
        screen: 'country_loads',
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
    unawaited(_persist());
  }

  String _regFromSlip(SlipTyre slip) => slip.previousReg ?? '';

  // ── Manual slip entry (no tag) ─────────────────────────────────────────

  Future<void> _submitManual() async {
    final raw = _manualController.text.trim();
    if (raw.isEmpty) return;
    final slipNo = int.tryParse(raw);
    SlipTyre? slip;
    for (final row in _rows) {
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
      _showBanner('Slip not on this sheet', false);
      return;
    }
    _manualController.clear();
    await _processUid(slip.uid!);
  }

  // ── Banner ─────────────────────────────────────────────────────────────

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

  // ── Print ──────────────────────────────────────────────────────────────

  Future<void> _openPrintDialog() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.dynamicSurfaceRaised(context),
      builder: (context) => _PrintSheet(
        sheet: _sheet,
        onPrint: (options) async {
          Navigator.pop(context);
          await PdfExportService.printCountryLoadsPdf(options);
        },
      ),
    );
  }

  // ── UI ─────────────────────────────────────────────────────────────────

  (int, int) get _totals {
    var loaded = 0, total = 0;
    for (final row in _rows) {
      loaded += row.loadedTyres;
      total += row.totalTyres;
    }
    return (loaded, total);
  }

  @override
  Widget build(BuildContext context) {
    final (loaded, total) = _totals;
    return Scaffold(
      appBar: AppBar(
        title: const Text('COUNTRY LOADS'),
        actions: [
          TextButton.icon(
            onPressed: _rows.isEmpty ? null : _openPrintDialog,
            icon: const Icon(Icons.print_rounded, size: 18),
            label: const Text('PRINT'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _ScanStatusBar(armed: _scanArmed, loaded: loaded, total: total),
                if (_banner != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    color: _bannerOk
                        ? AppColors.successStrong(context).withValues(alpha: 0.12)
                        : AppColors.errorStrong(context).withValues(alpha: 0.12),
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
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 100),
                    children: [
                      _buildInvCard(context),
                      const SizedBox(height: 8),
                      _buildManualCard(context),
                      const SizedBox(height: 10),
                      Text(
                        'CUSTOMERS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (_rows.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            'Add INV numbers above and tap FETCH.\n'
                            'Tyres group by customer — 1 to many.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AppColors.dynamicTextMuted(context),
                            ),
                          ),
                        )
                      else
                        for (final row in _rows) _buildRow(context, row),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildInvCard(BuildContext context) {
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
            'INV NUMBERS',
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
                  onPressed: _pendingInvs.isEmpty && _fetching.isEmpty
                      ? () => _addInvs(_invController.text)
                      : null,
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
                  _InvChip(
                    inv: inv,
                    busy: _fetching.contains(inv),
                    failed: _fetchErrors[inv] != null,
                    onRemove: _fetching.contains(inv)
                        ? null
                        : () => _removePending(inv),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildManualCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Row(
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
              onSubmitted: (_) => _submitManual(),
            ),
          ),
          TextButton(
            onPressed: _scanBusy ? null : _submitManual,
            child: const Text('SCAN'),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, CountryLoadRow row) {
    final complete = row.isComplete;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: complete
              ? AppColors.successStrong(context)
              : AppColors.dynamicBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            onTap: () {
              AppHaptics.light();
              setState(() {
                _open.contains(row.customerName)
                    ? _open.remove(row.customerName)
                    : _open.add(row.customerName);
              });
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => _editMarkNumber(row),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: complete
                            ? AppColors.successStrong(
                                context,
                              ).withValues(alpha: 0.16)
                            : AppColors.infoStrong(
                                context,
                              ).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: complete
                              ? AppColors.successStrong(context)
                              : AppColors.infoStrong(
                                  context,
                                ).withValues(alpha: 0.5),
                        ),
                      ),
                      child: Center(
                        child: Text(
                          row.markNumber ?? '–',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: complete
                                ? AppColors.successStrong(context)
                                : AppColors.infoStrong(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          row.customerName,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w900,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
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
                  const SizedBox(width: 8),
                  Text(
                    '${row.loadedTyres}/${row.totalTyres}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                      color: complete
                          ? AppColors.successStrong(context)
                          : AppColors.dynamicTextPrimary(context),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _open.contains(row.customerName)
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                SizedBox(
                  width: 108,
                  child: TextField(
                    onChanged: (v) => _setReg(row, v),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      fontFamily: 'monospace',
                    ),
                    decoration: const InputDecoration(
                      labelText: 'REG',
                      labelStyle: TextStyle(fontSize: 9.5),
                      isDense: true,
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    onChanged: (v) => _setDriver(row, v),
                    style: const TextStyle(fontSize: 12),
                    decoration: const InputDecoration(
                      labelText: 'DRIVER',
                      labelStyle: TextStyle(fontSize: 9.5),
                      isDense: true,
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_open.contains(row.customerName)) _buildTyres(context, row),
        ],
      ),
    );
  }

  Widget _buildTyres(BuildContext context, CountryLoadRow row) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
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
                    inv.documentNo,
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
                    onTap: () => _removeInvoice(inv.documentNo),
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
                    ? () => _promptUnload(t, row, inv)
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
                                : AppColors.dynamicTextPrimary(context),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: AppColors.dynamicSurfaceSunk(context),
      child: Row(
        children: [
          Icon(
            armed ? Icons.nfc_rounded : Icons.nfc_rounded,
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
          Text(
            total > 0 ? '$loaded/$total LOADED' : 'NO SHEET YET',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w900,
              fontFamily: 'monospace',
              color: total > 0 && loaded >= total
                  ? AppColors.successStrong(context)
                  : AppColors.dynamicTextPrimary(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _InvChip extends StatelessWidget {
  const _InvChip({
    required this.inv,
    required this.busy,
    required this.failed,
    this.onRemove,
  });

  final String inv;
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
              failed
                  ? Icons.error_outline_rounded
                  : Icons.pending_rounded,
              size: 12,
              color: color,
            ),
          const SizedBox(width: 5),
          Text(
            inv,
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

class _PrintSheet extends StatefulWidget {
  const _PrintSheet({required this.sheet, required this.onPrint});

  final CountryLoadSheet sheet;
  final void Function(CountryLoadPrintOptions options) onPrint;

  @override
  State<_PrintSheet> createState() => _PrintSheetState();
}

class _PrintSheetState extends State<_PrintSheet> {
  late final Set<CountryLoadColumn> _columns = {
    CountryLoadColumn.number,
    CountryLoadColumn.customer,
    CountryLoadColumn.total,
    CountryLoadColumn.loaded,
    CountryLoadColumn.reg,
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
              'PRINT SHEET',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w900,
                color: AppColors.dynamicTextPrimary(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Landscape PDF. Pick the columns and the customer rows '
              '(e.g. only what is on the truck).',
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
                    _rows.length == widget.sheet.rows.length
                        ? 'NONE'
                        : 'ALL',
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
                        widget.onPrint(
                          CountryLoadPrintOptions(
                            dayKey: widget.sheet.dayKey,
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

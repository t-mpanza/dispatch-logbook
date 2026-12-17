import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/scan_sounds.dart';
import '../../data/models/entry.dart';
import '../../data/models/ibt_manifest.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/id_generator.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/services/database_service.dart';
import '../../data/services/diagnostics_service.dart';
import '../../data/services/scan_log_service.dart';
import '../../data/services/appsync_manifest_service.dart';
import '../../data/repositories/settings_repository.dart';
import '../../dispatch/dispatch_api.dart';
import '../../dispatch/domain/document_number.dart';
import '../../dispatch/domain/ibt_scan_engine.dart';
import '../../dispatch/domain/manifest_codec.dart';
import '../../dispatch/hardware/nfc_scan_service.dart';
import '../../dispatch/ibt_scan_api.dart';
import '../../dispatch/models/dispatch_models.dart';
import '../../dispatch/models/slip_tyre.dart';
import '../widgets/tyre_block.dart';
import '../widgets/ui_kit.dart';

/// THE truck screen — invoice scope (no cash), built to the reviewed
/// HTML prototype (design/truck-screen-prototype.html). Accordions are
/// the organization; invoices/DIBTs are tyre blocks, IBTs are capacity
/// lines; the truck total is always visible; scanning routes silently
/// across the truck's documents (rules v2 RV1-RV9).
class TruckScreen extends StatefulWidget {
  const TruckScreen({super.key, this.entryId, this.initialDocs = const []});

  /// The persisted truck entry — the truck survives restarts and feeds
  /// the day's loading sheet (Sir Kiddow, 2026-12-03).
  final String? entryId;

  /// Test seam only — pre-staged documents for widget tests.
  final List<StagedDoc> initialDocs;

  /// Today's persisted truck entry, if one exists.
  static Future<String?> findTodaysTruckEntryId() async {
    final today = AppFormatters.dayKey(DateTime.now());
    final entries = await DatabaseService.getEntriesByDay(today);
    for (final e in entries) {
      if (e.tags.any((t) => t.toLowerCase() == 'truck')) return e.id;
    }
    return null;
  }

  @override
  State<TruckScreen> createState() => _TruckScreenState();
}

/// One in-memory staged document (RV: the backend is the source of
/// truth — no persistent cache layer).
class StagedDoc {
  StagedDoc({
    required this.stream,
    required this.documentNo,
    this.customer,
    this.slips = const [],
    this.lines = const [],
    this.target,
  });

  final DocumentStream stream;
  final String documentNo;
  String? customer;
  List<SlipTyre> slips;
  List<IbtLineItem> lines;

  /// MANUAL target — "ask for the amount of tyres, then populate until
  /// the number" (Sir Kiddow, 2026-12-10).
  final int? target;

  /// MANUAL is a TOGGLE (Sir Kiddow, 2026-12-11): scans only enter the
  /// manual block while this is ON.
  bool manualActive = true;

  bool get isIbt => stream == DocumentStream.ibt;
  bool get isManual => stream == DocumentStream.manual;
  int get loaded => isIbt
      ? lines.fold(0, (s, l) => s + l.loadedQuantity)
      : slips.where((s) => s.isLoaded).length;
  int get total => isIbt
      ? lines.fold(0, (s, l) => s + l.targetTotal)
      : isManual
          ? (target ?? slips.length)
          : slips.length;
}

class _TruckScreenState extends State<TruckScreen>
    with WidgetsBindingObserver {
  final NfcScanService _nfc = NfcScanService();
  final TextEditingController _slipController = TextEditingController();
  StreamSubscription<String>? _scanSub;

  final List<_DocRow> _docRows = [_DocRow()];
  List<StagedDoc> _docs = [];
  final Set<String> _open = {};
  bool _stageOpen = true;
  final Map<String, String> _filters = {};
  final List<String> _recent = [];
  final List<_StageResult> _results = [];
  final Set<String> _sessionUids = {};
  String? _pendingUid;

  String _reg = '';
  String _driver = '';
  String _tripId = 'TRUCK';
  int _target = 0;
  String? _entryId;
  String _title = '';

  bool _resolving = false;
  bool _scanArmed = false;
  bool _scanBusy = false;
  String? _banner;
  bool _bannerOk = false;
  Timer? _bannerTimer;
  int? _operatorId;
  String? _operatorName;

  /// The location code of the last scanned tyre — suggestions prefer
  /// tyres near it (Sir Kiddow, 2026-12-14: scan order = yard path).
  String? _lastLocation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _docs = List.of(widget.initialDocs);
    // Staging collapses once documents exist — the docs get the screen
    // (Sir Kiddow, 2026-12-17).
    _stageOpen = _docs.isEmpty;
    for (final d in _docs) {
      _recent.add(d.documentNo);
    }
    _entryId = widget.entryId;
    if (_entryId != null) {
      // The restore future gates _persist: a persist firing before the
      // restore lands would write an EMPTY manifest over the stored one
      // (Sir Kiddow, 2026-12-08 — the "INV docs vanish" bug class).
      _restoreFuture = _loadPersisted();
    }
    _scanSub = _nfc.scans.listen(_handleScan);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_armScan(announceFailure: false));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _scanArmed) {
      _disarmScan();
    }
    if (state == AppLifecycleState.resumed && !_scanArmed && mounted) {
      unawaited(_armScan(announceFailure: false));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bannerTimer?.cancel();
    _scanSub?.cancel();
    _nfc.stop();
    _nfc.dispose();
    _slipController.dispose();
    for (final row in _docRows) {
      row.controller.dispose();
    }
    super.dispose();
  }

  // ── Persistence (the stocks screen's lifecycle) ────────────────────────

  /// Set when [initState] starts the persisted-restore; [_persist] waits
  /// on it so an early persist can never clobber stored documents.
  Future<void>? _restoreFuture;

  Future<void> _loadPersisted() async {
    final id = _entryId;
    if (id == null) return;
    final entry = await context.read<EntryRepository>().getEntryById(id);
    if (entry == null || !mounted) return;
    final trip = _primaryTrip(entry);
    final restored = <StagedDoc>[];
    for (final ibt in trip?.ibtDocuments ?? const <IbtDocument>[]) {
      restored.add(StagedDoc(
        stream: DocumentStream.ibt,
        documentNo: ibt.documentNo,
        lines: ibt.lineItems,
      ));
    }
    final manifest = trip?.manifestJson;
    if (manifest != null && manifest.isNotEmpty) {
      final skipped = <String>[];
      final docs = ManifestCodec.decode(manifest, skipped: skipped);
      for (final doc in docs) {
        if (doc.documentNo.isEmpty) continue;
        restored.add(StagedDoc(
          stream: DocumentStream.values.firstWhere(
            (st) => st.name == doc.stream,
            orElse: () => DocumentStream.inv,
          ),
          documentNo: doc.documentNo,
          customer: doc.customer,
          slips: doc.slips,
          target: doc.target,
        )..manualActive = doc.active);
      }
      if (skipped.isNotEmpty) {
        // PER-ITEM RESILIENCE (Sir Kiddow, 2026-12-08): one bad document
        // must never silently erase the whole manifest. Report it so the
        // failure surfaces instead of vanishing.
        unawaited(
          DiagnosticsService.record(
            severity: 'error',
            source: 'truck_restore',
            message: 'Manifest items skipped: ${skipped.join(', ')}',
            context: {'entryId': id},
          ),
        );
        unawaited(
          ScanLogService.log(
            screen: 'truck_screen',
            event: 'manifest_restore_partial',
            detail: '${skipped.length} item(s) skipped',
          ),
        );
      }
    }
    setState(() {
      _docs = restored;
      _reg = (trip?.reg ?? '').trim().toUpperCase();
      _driver = (trip?.driverName ?? '').trim();
      _tripId = (trip?.tripId ?? entry.title).trim().toUpperCase();
      _target = trip?.targetQuantity ?? 0;
      _title = entry.title;
      for (final d in restored) {
        _recent.add(d.documentNo);
      }
    });
    final total = _truckTotals();
    _showBanner('Truck resumed — ${total.$1} loaded', true);
  }

  LoadingSheetTrip? _primaryTrip(Entry? entry) {
    for (final t in entry?.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
      if (!t.isManual) return t;
    }
    return null;
  }

  /// Persist the whole truck: reg/driver/trip/target + the staged
  /// documents + the running tally — the sheet shows it for the day.
  Future<void> _persist() async {
    // Never write before the persisted state has been restored — an
    // empty in-memory state must not overwrite stored documents.
    final restore = _restoreFuture;
    if (restore != null) await restore;
    if (!mounted) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final repo = context.read<EntryRepository>();
      Entry? entry;
      if (_entryId != null) {
        entry = await repo.getEntryById(_entryId!);
      }
      final (loaded, total, _) = _truckTotals();

      final ibtDocs = <IbtDocument>[
        for (final d in _docs.where((d) => d.isIbt))
          IbtDocument(documentNo: d.documentNo, total: d.total, lineItems: d.lines),
      ];
      final manifest = jsonEncode([
        for (final d in _docs.where((d) => !d.isIbt))
          {
            'stream': d.stream.name,
            'documentNo': d.documentNo,
            'customer': d.customer,
            if (d.target != null) 'target': d.target,
            'active': d.manualActive,
            'slips': d.slips.map((sl) => sl.toJson()).toList(),
          },
      ]);

      final tripId = _tripId.isNotEmpty ? _tripId : 'TRUCK';
      final title = _title.isNotEmpty ? _title : tripId;

      if (entry == null) {
        final trip = LoadingSheetTrip(
          id: IdGenerator.generate(),
          reg: _reg,
          driverName: _driver,
          tripId: tripId,
          quantityLoaded: loaded,
          targetQuantity: _target > 0 ? _target : null,
          ibtDocuments: ibtDocs.isEmpty ? null : ibtDocs,
          manifestJson: manifest,
          startTime: now,
          finishTime: now,
          createdAt: now,
        );
        entry = Entry(
          id: IdGenerator.generate(),
          title: title,
          tags: const ['truck'],
          notes: const [],
          attachments: const [],
          loadingSheetTrips: [trip],
          expectedTotal: total > 0 ? total : null,
          createdAt: now,
          updatedAt: now,
          dayKey: AppFormatters.dayKey(DateTime.now()),
          monthKey: AppFormatters.monthKey(DateTime.now()),
          yearKey: AppFormatters.yearKey(DateTime.now()),
        );
        _entryId = entry.id;
        _title = title;
      } else {
        final trips = [...?entry.loadingSheetTrips];
        final idx = trips.indexWhere((t) => !t.isManual);
        final base = idx >= 0
            ? trips[idx]
            : LoadingSheetTrip(
                id: IdGenerator.generate(),
                entryId: entry.id,
                reg: _reg,
                driverName: _driver,
                tripId: tripId,
                quantityLoaded: 0,
                startTime: now,
                createdAt: now,
              );
        final updated = base.copyWith(
          entryId: entry.id,
          reg: _reg,
          driverName: _driver,
          tripId: tripId,
          quantityLoaded: loaded,
          targetQuantity: _target > 0 ? _target : null,
          ibtDocuments: ibtDocs.isEmpty ? null : ibtDocs,
          manifestJson: manifest,
          startTime: base.startTime ?? now,
          finishTime: now,
        );
        if (idx >= 0) {
          trips[idx] = updated;
        } else {
          trips.add(updated);
        }
        entry = entry.copyWith(
          title: title,
          loadingSheetTrips: trips,
          expectedTotal: total > 0 ? total : entry.expectedTotal,
        );
      }
      await repo.saveEntry(entry);
    } catch (e) {
      debugPrint('Truck persist failed: $e');
    }
  }

  // ── Banner ────────────────────────────────────────────────────────────

  String _shortError(String message) =>
      message.length > 90 ? '${message.substring(0, 90)}…' : message;

  void _showBanner(String message, bool ok) {
    if (!mounted) return;
    _bannerTimer?.cancel();
    setState(() {
      _banner = message;
      _bannerOk = ok;
    });
    if (ok) {
      _bannerTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _banner = null);
      });
    } else {
      _bannerTimer = null; // error banners persist until next scan/tap
    }
  }

  // ── Staging ───────────────────────────────────────────────────────────

  /// MANUAL — the free-scan document (Sir Kiddow, 2026-12-10): asks for
  /// the tyre count, then accepts anything NOT already in a loaded
  /// document, appending a block per scan until the count fills.
  Future<void> _addManual() async {
    final count = await showDialog<int>(
      context: context,
      builder: (context) => const _ManualCountDialog(),
    );
    if (count == null || count <= 0 || !mounted) return;
    setState(() {
      _docs.removeWhere((d) => d.isManual); // one manual block at a time
      _docs.add(StagedDoc(
        stream: DocumentStream.manual,
        documentNo: 'MANUAL',
        target: count,
      ));
    });
    AppHaptics.medium();
    _showBanner('MANUAL added — 0/$count', true);
    unawaited(_persist());
  }

  Future<void> _stageAll() async {
    final specs = <(DocumentStream, String)>[];
    for (final row in _docRows) {
      final digits = row.controller.text.trim();
      if (digits.isEmpty) continue;
      specs.add((row.type, '${row.type.code}$digits'));
    }
    if (specs.isEmpty || _resolving) return;
    setState(() => _resolving = true);
    final results = <_StageResult>[];
    final staged = <StagedDoc>[];
    await Future.wait([
      for (final (stream, no) in specs) _stageOne(stream, no, results, staged),
    ]);
    if (!mounted) return;
    setState(() {
      _results
        ..clear()
        ..addAll(results);
      // All mutations happen here, once — no mid-build list races.
      _docs.addAll(staged);
      _resolving = false;
      for (final row in _docRows) {
        row.controller.clear();
      }
    });
    final ok = results.where((r) => r.ok).length;
    final failed = results.length - ok;
    final already = results
        .where((r) => (r.loaded ?? 0) > 0)
        .fold<int>(0, (sum, r) => sum + r.loaded!);
    _showBanner(
      already > 0
          ? 'Staged $ok · $already tyres already loaded elsewhere'
          : failed == 0
              ? 'Staged ${results.length} document${results.length == 1 ? '' : 's'}'
              : 'Staged $ok · $failed failed — check the chips',
      failed == 0,
    );
    if (ok > 0) unawaited(_persist());
  }

  Future<void> _stageOne(
    DocumentStream stream,
    String documentNo,
    List<_StageResult> results,
    List<StagedDoc> staged,
  ) async {
    try {
      if (stream == DocumentStream.ibt) {
        final doc = await AppSyncManifestService.fetchIbtDocument(documentNo);
        staged.add(StagedDoc(
          stream: stream,
          documentNo: doc.documentNo,
          lines: doc.lineItems,
        ));
        _recent.insert(0, doc.documentNo);
        results.add(_StageResult(documentNo, ok: true));
      } else {
        // Block-level fetch — the CUSTOMER lives on the inv/dibt object,
        // not the slips (live-verified). Staging carries it so the
        // accordion shows the CUSTOMER NAME over the doc number
        // (Sir Kiddow, 2026-12-11).
        final block = await DispatchApi.fetchDeliveryBlock(
          inv: (stream == DocumentStream.inv ||
                  stream == DocumentStream.amsInv)
              ? documentNo
              : '',
          dibt: stream == DocumentStream.dibt ? documentNo : '',
        );
        final slips = block == null
            ? const <SlipTyre>[]
            : await DispatchApi.enrichSlips(block.slips);
        final alreadyLoaded =
            slips.where((sl) => sl.isLoaded).length;
        final regs = <String>{
          for (final sl in slips)
            if ((sl.previousReg ?? '').trim().isNotEmpty)
              sl.previousReg!.trim().toUpperCase(),
        }.toList()..sort();
        staged.add(StagedDoc(
          stream: stream,
          documentNo: documentNo,
          customer: block?.customerName,
          slips: slips,
        ));
        _recent.insert(0, documentNo);
        results.add(_StageResult(
          documentNo,
          ok: true,
          customer: block?.customerName,
          loaded: alreadyLoaded,
          total: slips.length,
          previousRegs: regs,
        ));
      }
    } on Exception catch (e) {
      final m = e.toString().toLowerCase();
      final notFound = m.contains('not found') || m.contains('no document');
      results.add(_StageResult(
        documentNo,
        ok: false,
        notFound: notFound,
      ));
    }
  }

  void _removeDocument(StagedDoc doc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('REMOVE DOCUMENT',
            style: TextStyle(fontWeight: FontWeight.w900)),
        content: Text('Remove ${doc.documentNo} from this truck?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('KEEP')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('REMOVE',
                style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: AppColors.errorStrong(context))),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _docs.removeWhere((d) => identical(d, doc));
      _open.remove(doc.documentNo);
    });
    AppHaptics.medium();
    _showBanner('Removed ${doc.documentNo}', true);
    unawaited(_persist());
  }

  // ── Scanning ──────────────────────────────────────────────────────────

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

  Future<void> _disarmScan() async {
    await _nfc.stop();
    if (mounted) setState(() => _scanArmed = false);
  }

  String? _operatorFailure;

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
      // M5: never cache a network failure — retry on the next scan.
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
      if (_reg.isEmpty) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Set the truck REG first', false);
        return;
      }
      final operatorId = await _resolveOperator();
      if (operatorId == null) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner(_operatorBanner, false);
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
      await _processTyre(tyre, operatorId);
    } catch (e) {
      debugPrint('Scan pipeline error: $e');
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

  /// The routing core (RV2): a tyre on ANY document of this truck scans
  /// silently under the right one — no switch dialogue.
  Future<void> _processTyre(SlipTyre tyre, int operatorId) async {
    final uid = tyre.uid!;

    // Already loaded (anywhere) → the unload dialogue (RV4).
    if (_sessionUids.contains(uid)) {
      await _promptUnload(tyre, operatorId);
      return;
    }
    for (final doc in _docs) {
      SlipTyre? found;
      for (final s in doc.slips) {
        if (s.uid == uid) {
          found = s;
          break;
        }
      }
      if (found != null && found.isLoaded) {
        await _promptUnload(tyre, operatorId);
        return;
      }
    }

    if (tyre.isDump) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('This tyre is dumped', false);
      return;
    }

    // C3/RV3 + the offload-anywhere field rule: a tyre already loaded on
    // ANOTHER truck must never silently load — fail loud and offer the
    // offload window instead.
    final foreignReg = (tyre.previousReg ?? '').trim().toUpperCase();
    if (tyre.isLoaded && foreignReg.isNotEmpty && foreignReg != _reg) {
      ScanSounds.error();
      AppHaptics.error();
      await _promptUnload(tyre, operatorId);
      return;
    }

    // MANUAL TOGGLE (Sir Kiddow, 2026-12-11): while a MANUAL block is
    // switched ON, every scan belongs to MANUAL — a tyre already in a
    // document is rejected loudly (never loaded, never absorbed).
    final manualOn = _docs
        .where((d) => d.isManual && d.manualActive)
        .firstOrNull;
    if (manualOn != null) {
      for (final doc in _docs.where((d) => !d.isIbt && !d.isManual)) {
        if (doc.slips.any((s) => s.uid == uid)) {
          // CAUTION TO SWITCH (Sir Kiddow, 2026-12-17): the tyre is on a
          // staged doc while MANUAL is ON — offer to switch MANUAL off
          // and load it into its document.
          ScanSounds.error();
          AppHaptics.error();
          final switchOff = await _offerSwitchManualOff(doc);
          if (switchOff != true || !mounted) return;
          setState(() => manualOn.manualActive = false);
          unawaited(_persist());
          _showBanner('MANUAL OFF', true);
          // Fall through — the membership routing below loads the tyre
          // into its document normally.
          break;
        }
      }
      if (manualOn.manualActive) {
        if (manualOn.slips.length >= (manualOn.target ?? 0)) {
          ScanSounds.error();
          AppHaptics.error();
          _showBanner(
            'MANUAL complete — ${manualOn.slips.length}/${manualOn.target}',
            false,
          );
          return;
        }
        await _commitManual(tyre, manualOn, operatorId);
        return;
      }
      // MANUAL was just switched OFF — fall through to normal routing.
    }

    // Membership routing — invoices/DIBTs first (exact uid), then IBT
    // lines by size+rubber with capacity.
    for (final doc in _docs.where((d) => !d.isIbt && !d.isManual)) {
      if (doc.slips.any((s) => s.uid == uid)) {
        await _commitLoad(tyre, doc, operatorId);
        return;
      }
    }
    // C4: the reference IBT contract's hard gate — only Client Retread
    // tyres may ever commit to an IBT line.
    if (IbtScanEngine.isStocksJob(tyre.job)) {
      for (final doc in _docs.where((d) => d.isIbt)) {
        for (final line in doc.lines) {
          final fits = line.sizeId != null &&
              line.rubberId != null &&
              line.sizeId == tyre.sizeId &&
              line.rubberId == tyre.rubberId;
          if (fits && line.loadedQuantity < line.targetTotal) {
            await _commitLoad(tyre, doc, operatorId);
            return;
          }
        }
      }
    }

    ScanSounds.error();
    AppHaptics.error();
    _showBanner('Not on this truck', false);
  }

  /// The caution-to-switch: the scanned tyre belongs to a staged doc
  /// while MANUAL is ON (Sir Kiddow, 2026-12-17).
  Future<bool> _offerSwitchManualOff(StagedDoc doc) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('ON A DOCUMENT'),
        content: Text(
          'This tyre is on ${doc.documentNo} — MANUAL is ON.\n\n'
          'Switch MANUAL off and load it into its document?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP MANUAL ON'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('SWITCH OFF'),
          ),
        ],
      ),
    );
    return result == true;
  }

  /// Commit a MANUAL scan — document_no is 'MANUAL' (the resolver
  /// rejects null — Sir Kiddow, 2026-12-17). MANUAL works exactly like
  /// SCRAPS: accept anything not in a staged document.
  Future<void> _commitManual(
    SlipTyre tyre,
    StagedDoc manual,
    int operatorId,
  ) async {
    final uid = tyre.uid!;
    final ScanCommitResult result;
    try {
      result = await IbtScanApi.commitScan(
        uid: uid,
        registration: _reg,
        personnelId: operatorId,
        documentNo: 'MANUAL',
        screen: 'truck_manual',
      );
    } on ScanCommitException catch (e) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_shortError('MANUAL — ${e.message}'), false);
      return;
    }
    final count = manual.slips.length + 1;
    switch (result) {
      case ScanCommitSuccess():
        if (manual.slips.any((s) => s.uid == uid)) {
          ScanSounds.error();
          AppHaptics.error();
          _showBanner('Already in MANUAL', false);
          return;
        }
        setState(() {
          _sessionUids.add(uid);
          manual.slips.add(tyre.copyWith(loaded: 1, previousReg: _reg));
        });
        ScanSounds.success();
        AppHaptics.success();
        _showBanner(
          count >= (manual.target ?? 0)
              ? 'MANUAL COMPLETE — $count/${manual.target}'
              : 'MANUAL — $count/${manual.target}',
          true,
        );
        unawaited(_persist());
      // MANUAL works exactly like SCRAPS (Sir Kiddow, 2026-12-17): a
      // duplicate is an error with the loader's name, never an append.
      case ScanCommitDuplicate(:final name, :final scanTime):
        ScanSounds.error();
        AppHaptics.error();
        _showBanner(
          'Previously loaded by ${name ?? 'someone'}'
          '${scanTime != null ? ' on $scanTime' : ''}',
          false,
        );
      case ScanCommitRejected():
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Scan rejected by system', false);
    }
  }

  Future<void> _commitLoad(
    SlipTyre tyre,
    StagedDoc doc,
    int operatorId,
  ) async {
    final uid = tyre.uid!;
    final ScanCommitResult result;
    try {
      result = await IbtScanApi.commitScan(
        uid: uid,
        registration: _reg,
        personnelId: operatorId,
        documentNo: doc.documentNo,
        screen: 'truck_screen',
      );
    } on ScanCommitException {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Connection failed — try again', false);
      return;
    }
    switch (result) {
      case ScanCommitSuccess():
        setState(() {
          _sessionUids.add(uid);
          _lastLocation = tyre.locationCode;
          if (doc.isIbt) {
            _markLineLoaded(doc, tyre);
          } else {
            _markSlipLoaded(doc, tyre);
          }
        });
        ScanSounds.success();
        AppHaptics.success();
        _showBanner(
          'LOADED — ${tyre.slipNumber ?? uid} · ${doc.documentNo}',
          true,
        );
        unawaited(_persist());
      case ScanCommitDuplicate(:final previousReg):
        // RECONCILIATION (flaky-AP self-healing, Sir Kiddow 2026-12-07):
        // the backend says the tyre is ALREADY loaded — usually because
        // an earlier commit landed but its response was lost on a slow
        // access-point switch. The backend is the truth: mark it loaded
        // locally so the operator sees it green and can offload it —
        // never leave the UI out of sync as a dead end.
        final dupReg = (previousReg ?? '').trim().toUpperCase();
        if (dupReg.isNotEmpty && dupReg != _reg) {
          // Loaded on ANOTHER truck → the offload window (RV3).
          ScanSounds.error();
          AppHaptics.error();
          await _promptUnload(tyre, operatorId);
        } else {
          setState(() {
            _sessionUids.add(uid);
            if (doc.isIbt) {
              _markLineLoaded(doc, tyre);
            } else {
              _markSlipLoaded(doc, tyre);
            }
          });
          ScanSounds.success();
          AppHaptics.success();
          _showBanner(
            'Already loaded — reconciled ${tyre.slipNumber ?? uid}',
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

  void _markSlipLoaded(StagedDoc doc, SlipTyre rich) {
    for (final s in doc.slips) {
      if (s.uid == rich.uid) {
        final i = doc.slips.indexOf(s);
        doc.slips[i] = s.copyWith(
          loaded: 1,
          previousReg: _reg,
          // Carry the rich lookup's scrap/claim markers onto the
          // persisted block (Sir Kiddow, 2026-12-14).
          dump: rich.dump,
          job: rich.job,
          rejectAccepted: rich.rejectAccepted,
        );
        return;
      }
    }
  }

  void _markLineLoaded(StagedDoc doc, SlipTyre tyre) {
    for (final line in doc.lines) {
      final fits = line.sizeId == tyre.sizeId && line.rubberId == tyre.rubberId;
      if (fits) {
        final i = doc.lines.indexOf(line);
        doc.lines[i] = line.copyWith(loadedQuantity: line.loadedQuantity + 1);
        return;
      }
    }
  }

  Future<void> _promptUnload(SlipTyre tyre, int operatorId) async {
    ScanSounds.error();
    AppHaptics.error();
    final doc = _findDocContaining(tyre.uid!);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('OFFLOAD?',
            style: TextStyle(fontWeight: FontWeight.w900)),
        content: Text(
          'This tyre is already on this truck.\n\n'
          '${tyre.slipNumber ?? tyre.uid} · ${doc?.documentNo ?? ''}\n\n'
          'Offload it (remove from the truck) or keep scanning?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CONTINUE SCANNING'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('OFFLOAD',
                style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: AppColors.warningStrong(context))),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    // LIVE TRUTH (2026-12-03): the only unload the backend has is
    // `loaded: 0` on createDispatchDeliveryINV_V2 (the app-05 contract).
    // undoDispatchDelivery does not exist on production.
    var undone = false;
    if (doc != null) {
      final result = await IbtScanApi.commitScan(
        uid: tyre.uid!,
        registration: _reg,
        personnelId: operatorId,
        // MANUAL tyres commit under the MANUAL document number — the
        // resolver rejects a null document_no (Sir Kiddow, 2026-12-17).
        documentNo: doc.isManual ? 'MANUAL' : doc.documentNo,
        loaded: 0,
        screen: 'truck_screen',
      );
      undone = result is ScanCommitSuccess;
    }
    if (!undone) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Offload failed — try again', false);
      return;
    }
    setState(() {
      _sessionUids.remove(tyre.uid!);
      for (final d in _docs) {
        if (d.isIbt) {
          // M3: the matching capacity line goes back down too.
          for (final l in d.lines) {
            if (l.sizeId == tyre.sizeId && l.rubberId == tyre.rubberId) {
              d.lines[d.lines.indexOf(l)] = l.copyWith(
                loadedQuantity:
                    l.loadedQuantity > 0 ? l.loadedQuantity - 1 : 0,
              );
            }
          }
          continue;
        }
        for (final s in d.slips) {
          if (s.uid == tyre.uid) {
            if (d.isManual) {
              // MANUAL: an offloaded tyre leaves the block entirely —
              // the count goes back down (Sir Kiddow, 2026-12-10).
              d.slips.removeWhere((x) => x.uid == tyre.uid);
            } else {
              d.slips[d.slips.indexOf(s)] = s.copyWith(loaded: 0);
            }
          }
        }
      }
    });
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('OFFLOADED — ${doc?.documentNo ?? ''}', true);
    unawaited(_persist());
  }

  StagedDoc? _findDocContaining(String uid) {
    for (final d in _docs) {
      if (d.slips.any((s) => s.uid == uid)) return d;
    }
    return null;
  }

  // ── Truck totals ──────────────────────────────────────────────────────

  (int, int, int) _truckTotals() {
    var loaded = 0, total = 0;
    for (final d in _docs) {
      loaded += d.loaded;
      total += d.total;
    }
    return (loaded, total, (total - loaded).clamp(0, total));
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final (loaded, total, left) = _truckTotals();
    final done = total > 0 && left == 0;
    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(
          onTap: _editTruck,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_tripId,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w900)),
                  Text(
                    '${_reg.isEmpty ? 'no REG' : _reg} · $_driver',
                    style: TextStyle(
                        fontSize: 11,
                        color: AppColors.dynamicTextMuted(context)),
                  ),
                ],
              ),
              const SizedBox(width: 6),
              Icon(Icons.edit_rounded,
                  size: 15, color: AppColors.dynamicTextMuted(context)),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 90),
            children: [
              _totalCard(context, loaded, total, left, done),
              const SizedBox(height: 8),
              _stageCard(context),
              if (_reg.isEmpty) ...[
                const SizedBox(height: 8),
                _regWarning(context),
              ],
              const SizedBox(height: 8),
              _scanCard(context),
              const SizedBox(height: 10),
              for (final doc in _docs) ...[
                _documentSection(context, doc),
                const SizedBox(height: 8),
              ],
              if (_docs.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    'No documents staged.\nPick a type and add the digits above.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        color: AppColors.dynamicTextMuted(context)),
                  ),
                ),
            ],
          ),
          // The banner floats above the list — the verdict is ALWAYS
          // visible, no scrolling (Sir Kiddow, 2026-12-03).
          if (_banner != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: _bannerCard(context),
            ),
        ],
      ),
    );
  }

  Widget _totalCard(
      BuildContext context, int loaded, int total, int left, bool done) {
    final color = done
        ? AppColors.successStrong(context)
        : AppColors.infoStrong(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppSpacing.radiusInner,
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Text('$loaded',
              style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  height: 1,
                  fontFamily: 'monospace',
                  color: AppColors.dynamicTextPrimary(context))),
          Padding(
            padding: const EdgeInsets.only(left: 6, top: 4),
            child: Text(
              total > 0
                  ? '/ $total${_target > 0 ? ' · target $_target' : ''}'
                  : (_target > 0 ? '/ $_target target' : ''),
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: AppColors.dynamicTextMuted(context)),
            ),
          ),
          const Spacer(),
          Text('$left LEFT',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: color)),
        ],
      ),
    );
  }

  Widget _stageCard(BuildContext context) {
    final (loaded, total, _) = _truckTotals();
    final stageOpen = _stageOpen;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: AppSpacing.radiusInner,
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Collapsible header — staging must never hog the screen once
          // documents exist (Sir Kiddow, 2026-12-17).
          GestureDetector(
            onTap: () {
              AppHaptics.light();
              setState(() => _stageOpen = !_stageOpen);
            },
            child: Row(
              children: [
                Text('STAGE DOCUMENTS',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                        color: AppColors.dynamicTextMuted(context))),
                const Spacer(),
                if (_docs.isNotEmpty)
                  Text(
                    '${_docs.length} docs · $loaded/$total',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      fontFamily: 'monospace',
                      color: AppColors.dynamicTextSecondary(context),
                    ),
                  ),
                const SizedBox(width: 4),
                Icon(
                  stageOpen
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 20,
                  color: AppColors.dynamicTextMuted(context),
                ),
              ],
            ),
          ),
          if (stageOpen) ...[
          const SizedBox(height: 8),
          for (var i = 0; i < _docRows.length; i++) ...[
            _docRow(context, i),
            if (i < _docRows.length - 1) const SizedBox(height: 10),
          ],
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                AppHaptics.light();
                setState(() => _docRows.add(_DocRow()));
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('ADD DOCUMENT'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.dynamicTextMuted(context),
                textStyle: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          if (_recent.isNotEmpty && !_resolving)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final no in _recent.take(6))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: () {
                          AppHaptics.light();
                          _stageRecent(no);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.dynamicSurfaceSunk(context),
                            borderRadius: AppSpacing.radiusPill,
                            border: Border.all(
                                color: AppColors.dynamicBorder(context)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.history_rounded,
                                  size: 12,
                                  color: AppColors.dynamicTextMuted(context)),
                              const SizedBox(width: 5),
                              Text(no,
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      fontFamily: 'monospace',
                                      color: AppColors
                                          .dynamicTextPrimary(context))),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _resolving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final r in _results) _resultChip(context, r),
                        ],
                      ),
              ),
              // MANUAL — the free-scan document (Sir Kiddow, 2026-12-10):
              // asks for the tyre count, then accepts anything not already
              // in a loaded document.
              TextButton(
                onPressed: _resolving ? null : _addManual,
                child: const Text('MANUAL'),
              ),
              TextButton(
                onPressed: _resolving ? null : _stageAll,
                child: const Text('STAGE ALL'),
              ),
            ],
          ),
          ],
        ],
      ),
    );
  }

  Future<void> _stageRecent(String no) async {
    setState(() => _resolving = true);
    final results = <_StageResult>[];
    final staged = <StagedDoc>[];
    StagedDoc? doc;
    for (final d in _docs) {
      if (d.documentNo == no) {
        doc = d;
        break;
      }
    }
    if (doc == null) {
      final stream = DocumentStream.values.firstWhere(
        (s) => no.startsWith(s.code),
        orElse: () => DocumentStream.inv,
      );
      await _stageOne(stream, no, results, staged);
    } else {
      results.add(_StageResult(no, ok: false, notFound: false, duplicate: true));
    }
    if (!mounted) return;
    setState(() {
      _results
        ..clear()
        ..addAll(results);
      _docs.addAll(staged);
      _resolving = false;
    });
  }

  Widget _resultChip(BuildContext context, _StageResult r) {
    final (color, label) = r.ok
        ? (
            AppColors.successStrong(context),
            r.customer != null && r.customer!.isNotEmpty
                ? '${r.documentNo} · ${_short(r.customer!)}'
                : r.documentNo
          )
        : r.duplicate
            ? (AppColors.warningStrong(context), '${r.documentNo} dup')
            : (AppColors.errorStrong(context),
                '${r.documentNo} ${r.notFound ? '?' : 'offline'}');
    final already = r.loaded ?? 0;
    final regs = r.previousRegs ?? const <String>[];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppSpacing.radiusPill,
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w800, color: color)),
          // Staging intelligence (Sir Kiddow, 2026-12-14): how much of
          // this document is already loaded elsewhere.
          if (r.ok && already > 0)
            Text(
              '$already/${r.total ?? already} already loaded'
              '${regs.isEmpty ? '' : ' — ${regs.join(', ')}'}',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.warningStrong(context),
              ),
            ),
        ],
      ),
    );
  }

  String _short(String s) => s.length > 18 ? '${s.substring(0, 18)}…' : s;

  Widget _docRow(BuildContext context, int index) {
    final row = _docRows[index];
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceSunk(context),
        borderRadius: AppSpacing.radiusInner,
        border: Border.all(color: AppColors.dynamicBorderLight(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (final type in const [
                DocumentStream.inv,
                DocumentStream.dibt,
                DocumentStream.ibt,
              ]) ...[
                _typeChip(context, row, type),
                const SizedBox(width: 6),
              ],
              const Spacer(),
              if (_docRows.length > 1)
                GestureDetector(
                  onTap: () {
                    AppHaptics.light();
                    final removed = _docRows.removeAt(index);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      removed.controller.dispose();
                    });
                    setState(() {});
                  },
                  child: Icon(Icons.close_rounded,
                      size: 18, color: AppColors.dynamicTextMuted(context)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: row.controller,
            keyboardType: TextInputType.number,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w900,
                fontFamily: 'monospace',
                letterSpacing: 1,
                color: AppColors.dynamicTextPrimary(context)),
            onSubmitted: (_) => _stageAll(),
            decoration: InputDecoration(
              prefixText: '${row.type.code} ',
              prefixStyle: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: AppColors.dynamicTextMuted(context)),
              hintText: 'digits only',
              hintStyle: TextStyle(
                  fontSize: 12, color: AppColors.dynamicTextMuted(context)),
              isDense: true,
              border: InputBorder.none,
            ),
          ),
        ],
      ),
    );
  }

  Widget _typeChip(BuildContext context, _DocRow row, DocumentStream type) {
    final selected = row.type == type;
    final color = selected
        ? AppColors.infoStrong(context)
        : AppColors.dynamicTextMuted(context);
    return GestureDetector(
      onTap: () {
        AppHaptics.light();
        setState(() => row.type = type);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.infoStrong(context).withValues(alpha: 0.16)
              : AppColors.dynamicSurfaceRaised(context),
          borderRadius: AppSpacing.radiusPill,
          border: Border.all(
            color: selected
                ? AppColors.infoStrong(context).withValues(alpha: 0.7)
                : AppColors.dynamicBorder(context),
          ),
        ),
        child: Text(type.code,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.8,
                color: color)),
      ),
    );
  }

  Widget _regWarning(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors.warningStrong(context).withValues(alpha: 0.14),
        borderRadius: AppSpacing.radiusInner,
        border: Border.all(
            color: AppColors.warningStrong(context).withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              size: 17, color: AppColors.warningStrong(context)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'No REG set — tap the header to edit it before scanning',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.warningStrong(context)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _scanCard(BuildContext context) {
    final color = _scanArmed
        ? AppColors.successStrong(context)
        : AppColors.errorStrong(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: AppSpacing.radiusCard,
        border: Border.all(
          color: _scanArmed
              ? color.withValues(alpha: 0.5)
              : AppColors.dynamicBorder(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: AppSpacing.radiusInner,
                ),
                child: Icon(Icons.nfc_rounded, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SCAN',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                            color: AppColors.dynamicTextPrimary(context))),
                    Text(
                      _scanArmed
                          ? 'WAITING FOR TAG — hold the tyre to the reader'
                          : 'Scanner off',
                      style: TextStyle(
                          fontSize: 11,
                          color: _scanArmed
                              ? AppColors.successStrong(context)
                              : AppColors.dynamicTextMuted(context)),
                    ),
                  ],
                ),
              ),
              if (_scanBusy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton(
                  onPressed: _reg.isEmpty
                      ? null
                      : (_scanArmed ? _disarmScan : () => _armScan()),
                  child: Text(_scanArmed ? 'Stop' : 'Arm'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _slipController,
                  keyboardType: TextInputType.number,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      fontFamily: 'monospace',
                      letterSpacing: 1,
                      color: AppColors.dynamicTextPrimary(context)),
                  decoration: InputDecoration(
                    hintText: 'TYPE SLIP NUMBER — NO TAG?',
                    hintStyle: TextStyle(
                        fontSize: 10.5,
                        color: AppColors.dynamicTextMuted(context),
                        letterSpacing: 0.6),
                    isDense: true,
                    border: InputBorder.none,
                  ),
                  onChanged: (v) => setState(() {}),
                  onSubmitted: (_) => _submitManualSlip(),
                ),
              ),
              TextButton(
                onPressed: _scanBusy ? null : _submitManualSlip,
                child: const Text('SCAN'),
              ),
            ],
          ),
          if (_slipSuggestions().isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final c in _slipSuggestions())
                  GestureDetector(
                    onTap: () {
                      AppHaptics.light();
                      setState(() => _slipController.text = c.slipNumber.toString());
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.infoStrong(context).withValues(alpha: 0.12),
                        borderRadius: AppSpacing.radiusPill,
                        border: Border.all(
                            color: AppColors.infoStrong(context)
                                .withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        '${c.slipNumber} · ${c.make ?? ''}',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            fontFamily: 'monospace',
                            color: AppColors.infoStrong(context)),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// Slip-number autocomplete: while typing in the manual entry field,
  /// suggest matching slips from THIS truck's documents — optimized for
  /// the LAST DIGITS (suffix match first), UNSCANNED tyres first
  /// (Sir Kiddow, 2026-12-14).
  List<SlipTyre> _slipSuggestions() {
    final q = _slipController.text.trim();
    if (q.isEmpty) return const [];
    final unscanned = <SlipTyre>[];
    final scanned = <SlipTyre>[];
    for (final doc in _docs.where((d) => !d.isIbt)) {
      for (final sl in doc.slips) {
        final slip = sl.slipNumber?.toString() ?? '';
        final serial = (sl.serial ?? '').toUpperCase();
        if (slip.endsWith(q) ||
            slip.startsWith(q) ||
            serial.endsWith(q.toUpperCase()) ||
            serial.startsWith(q.toUpperCase())) {
          (sl.isLoaded ? scanned : unscanned).add(sl);
        }
      }
    }
    int rank(SlipTyre t) {
      var r = 0;
      // The next tyre should be NEAR the last one (yard path).
      if (_lastLocation != null &&
          t.locationCode == _lastLocation) {
        r -= 5;
      }
      final slip = t.slipNumber?.toString() ?? '';
      if (slip.endsWith(q)) return r;
      if (slip.startsWith(q)) return r + 1;
      return r + 2;
    }
    unscanned.sort((a, b) => rank(a).compareTo(rank(b)));
    scanned.sort((a, b) => rank(a).compareTo(rank(b)));
    return [...unscanned, ...scanned].take(5).toList();
  }

  Future<void> _submitManualSlip() async {
    // N5: manual entry respects the REG guard exactly like the Arm button.
    if (_reg.isEmpty) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Set the truck REG first', false);
      return;
    }
    final slip = int.tryParse(_slipController.text.trim());
    _slipController.clear();
    if (slip == null || _scanBusy) return;
    setState(() => _scanBusy = true);
    try {
      final operatorId = await _resolveOperator();
      if (operatorId == null) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner(_operatorBanner, false);
        return;
      }
      SlipTyre? tyre;
      try {
        tyre = await DispatchApi.fetchTyreBySlipNumber(slip);
      } catch (_) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Connection failed — try again', false);
        return;
      }
      if (tyre == null) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Tyre Not Found', false);
        return;
      }
      try {
        await _processTyre(tyre, operatorId);
      } catch (e) {
        debugPrint('Manual slip pipeline error: $e');
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Scan failed — try again', false);
      }
    } finally {
      if (mounted) setState(() => _scanBusy = false);
    }
  }

  Widget _bannerCard(BuildContext context) {
    final color = _bannerOk
        ? AppColors.successStrong(context)
        : AppColors.errorStrong(context);
    return GestureDetector(
      onTap: () {
        AppHaptics.light();
        setState(() => _banner = null);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: AppSpacing.radiusCard,
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(
          children: [
            Icon(
                _bannerOk
                    ? Icons.check_circle_rounded
                    : Icons.error_rounded,
                size: 20,
                color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _banner!,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                    color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _documentSection(BuildContext context, StagedDoc doc) {
    final open = _open.contains(doc.documentNo);
    final color = doc.isIbt
        ? AppColors.infoStrong(context)
        : AppColors.successStrong(context);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: AppSpacing.radiusCard,
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Column(
        children: [
          GestureDetector(
            onTap: () {
              AppHaptics.light();
              setState(() {
                if (open) {
                  _open.remove(doc.documentNo);
                } else {
                  _open.add(doc.documentNo);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 30,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: AppSpacing.radiusPill,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // CUSTOMER NAME is the headline — the biggest
                        // reference on every document (Sir Kiddow,
                        // 2026-12-10); the doc number is the sub-line.
                        Text(
                          doc.customer != null && doc.customer!.isNotEmpty
                              ? doc.customer!
                              : doc.documentNo,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                              color: AppColors.dynamicTextPrimary(context)),
                        ),
                        if (doc.customer != null && doc.customer!.isNotEmpty)
                          Text(
                            doc.documentNo,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                fontFamily: 'monospace',
                                color: AppColors.dynamicTextMuted(context)),
                          ),
                      ],
                    ),
                  ),
                  if (doc.isManual)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Switch(
                        value: doc.manualActive,
                        onChanged: (v) {
                          AppHaptics.light();
                          setState(() => doc.manualActive = v);
                          _showBanner(
                            v ? 'MANUAL ON — scans go to MANUAL' : 'MANUAL OFF',
                            true,
                          );
                          unawaited(_persist());
                        },
                      ),
                    ),
                  Text('${doc.loaded}/${doc.total}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          fontFamily: 'monospace',
                          color: color)),
                  const SizedBox(width: 6),
                  Icon(
                      open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 20,
                      color: AppColors.dynamicTextMuted(context)),
                ],
              ),
            ),
          ),
          if (open) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(10),
              child: doc.isIbt ? _ibtLines(context, doc) : _slipBlocks(context, doc),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _removeDocument(doc),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.errorStrong(context),
                    side: BorderSide(
                      color: AppColors.errorStrong(
                        context,
                      ).withValues(alpha: 0.35),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                        borderRadius: AppSpacing.radiusPill),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 15),
                  label: const Text('REMOVE DOCUMENT',
                      style: TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w800)),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _ibtLines(BuildContext context, StagedDoc doc) {
    return Column(
      children: [
        for (final line in doc.lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(line.description,
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.dynamicTextPrimary(context))),
                    ),
                    Text('${line.loadedQuantity}/${line.targetTotal}',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w900,
                            fontFamily: 'monospace',
                            color: AppColors.infoStrong(context))),
                  ],
                ),
                if (line.rcsCode != null) ...[
                  const SizedBox(height: 2),
                  Text('${line.rcsCode} · capacity ${line.targetTotal}',
                      style: TextStyle(
                          fontSize: 11,
                          color: AppColors.dynamicTextMuted(context))),
                ],
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: AppSpacing.radiusPill,
                  child: LinearProgressIndicator(
                    value: line.targetTotal > 0
                        ? (line.loadedQuantity / line.targetTotal).clamp(0.0, 1.0)
                        : 0,
                    minHeight: 5,
                    backgroundColor: AppColors.dynamicSurfaceSunk(context),
                    valueColor: AlwaysStoppedAnimation<Color>(
                        AppColors.infoStrong(context)),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _slipBlocks(BuildContext context, StagedDoc doc) {
    final filter = (_filters[doc.documentNo] ?? '').trim().toLowerCase();
    final matching = [
      for (final s in doc.slips)
        if (filter.isEmpty ||
            s.slipNumber.toString().endsWith(filter) ||
            s.slipNumber.toString().contains(filter) ||
            (s.serial ?? '').toLowerCase().endsWith(filter) ||
            (s.serial ?? '').toLowerCase().contains(filter) ||
            (s.pattern ?? '').toLowerCase().contains(filter) ||
            (s.make ?? '').toLowerCase().contains(filter) ||
            (s.size ?? '').toLowerCase().contains(filter))
          s,
    ];
    // Smarter search: UNSCANNED tyres first (you're hunting the next one
    // to scan — Sir Kiddow, 2026-12-10), then EXACT, then the LAST
    // DIGITS (suffix — 2026-12-14: the search is optimized for the last
    // 4 digits), then prefix, then the rest.
    final slips = [...matching]..sort((a, b) {
      int rank(SlipTyre t) {
        final slip = t.slipNumber.toString();
        var r = 0;
        if (t.isLoaded) r += 10; // scanned tyres sink to the bottom
        if (slip == filter) return r;
        if (slip.endsWith(filter)) return r + 1;
        if (slip.startsWith(filter)) return r + 2;
        return r + 3;
      }
      return rank(a).compareTo(rank(b));
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          onChanged: (v) => setState(() => _filters[doc.documentNo] = v),
          decoration: InputDecoration(
            hintText: 'Search slip / serial / pattern…',
            hintStyle: TextStyle(
                fontSize: 12, color: AppColors.dynamicTextMuted(context)),
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 16),
            border: InputBorder.none,
          ),
        ),
        if (filter.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 6),
            child: Text('${slips.length} match${slips.length == 1 ? '' : 'es'}',
                style: TextStyle(
                    fontSize: 10.5,
                    color: AppColors.dynamicTextMuted(context))),
          ),
        const SizedBox(height: 4),
        if (slips.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text('No tyres match',
                style: TextStyle(
                    fontSize: 12, color: AppColors.dynamicTextMuted(context))),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 10.0;
              final width = (constraints.maxWidth - spacing) / 2;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final s in slips)
                    SizedBox(
                      width: width,
                      child: _tyreBlock(context, doc, s),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _tyreBlock(BuildContext context, StagedDoc doc, SlipTyre tyre) {
    // THE tyre display — one shape everywhere, with the SCRAP/CLAIM
    // flags built in (Sir Kiddow, 2026-12-14). LONG-PRESS = the tyre's
    // full story (investigation view).
    return GestureDetector(
      onTap: () => _blockAction(doc, tyre),
      onLongPress: () => _showTyreHistory(tyre),
      child: TyreBlock(tyre: tyre),
    );
  }

  Future<void> _showTyreHistory(SlipTyre tyre) async {
    AppHaptics.medium();
    final uid = tyre.uid;
    if (uid == null || uid.isEmpty) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('No tag uid for this slip', false);
      return;
    }
    var rich = tyre;
    var history = <TyreHistoryEntry>[];
    try {
      final fetched = await DispatchApi.fetchTyreByUid(uid);
      if (fetched != null) {
        rich = fetched;
        if (fetched.idSlip != null) {
          history = await DispatchApi.fetchTyreHistory(fetched.idSlip!);
        }
      } else if (tyre.idSlip != null) {
        history = await DispatchApi.fetchTyreHistory(tyre.idSlip!);
      }
    } catch (_) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Connection failed — tyre history', false);
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.dynamicSurfaceRaised(context),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'TYRE ${rich.slipNumber ?? uid}',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const Spacer(),
                  if (rich.isScrap)
                    CountBadge(label: 'SCRAP', tone: PillTone.error),
                  if (rich.isClaim) ...[
                    const SizedBox(width: 6),
                    CountBadge(label: 'CLAIM', tone: PillTone.warning),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if (rich.size != null && rich.size!.isNotEmpty) rich.size!,
                  if (rich.pattern != null && rich.pattern!.isNotEmpty)
                    rich.pattern!,
                  if (rich.make != null && rich.make!.isNotEmpty) rich.make!,
                ].join(' · '),
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.dynamicTextMuted(context),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (rich.serial != null && rich.serial!.isNotEmpty)
                    CountBadge(label: 'S/N ${rich.serial}', tone: PillTone.neutral),
                  if (rich.locationCode != null &&
                      rich.locationCode!.isNotEmpty)
                    CountBadge(
                      label: 'LOC ${rich.locationCode}',
                      tone: PillTone.info,
                    ),
                  if ((rich.previousReg ?? '').trim().isNotEmpty)
                    CountBadge(
                      label: 'ON ${rich.previousReg}',
                      tone: PillTone.info,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'HISTORY',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                  color: AppColors.dynamicTextMuted(context),
                ),
              ),
              const SizedBox(height: 6),
              if (history.isEmpty)
                Text(
                  'No history rows for this tyre.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final h in history)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.timeline_rounded,
                                size: 15,
                                color: AppColors.dynamicTextMuted(context),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      h.workCellName ?? 'Work cell',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      '${h.operatorName}'
                                      '${h.scanInTime != null ? ' · in ${h.scanInTime}' : ''}'
                                      '${h.scanOutTime != null ? ' · out ${h.scanOutTime}' : ''}',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: AppColors.dynamicTextMuted(
                                          context,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _blockAction(StagedDoc doc, SlipTyre tyre) async {
    AppHaptics.medium();
    final uid = tyre.uid;
    if (uid == null || uid.isEmpty) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('No tag uid for this slip', false);
      return;
    }
    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner(_operatorBanner, false);
      return;
    }
    if (!mounted) return;
    // M4: the manual path runs the same guards as a scan.
    if (tyre.isDump) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('This tyre is dumped', false);
      return;
    }
    final foreignReg = (tyre.previousReg ?? '').trim().toUpperCase();
    if (tyre.isLoaded && foreignReg.isNotEmpty && foreignReg != _reg) {
      ScanSounds.error();
      AppHaptics.error();
      await _promptUnload(tyre, operatorId);
      return;
    }
    if (tyre.isLoaded) {
      await _promptUnload(tyre, operatorId);
      return;
    }
    if (doc.isIbt && !IbtScanEngine.isStocksJob(tyre.job)) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Not a stocks tyre — cannot load to IBT', false);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('LOAD TYRE',
            style: TextStyle(fontWeight: FontWeight.w900)),
        content: Text(
            'Load ${tyre.slipNumber ?? uid} under ${doc.documentNo}?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('CANCEL')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('LOAD',
                style: TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _commitLoad(tyre, doc, operatorId);
  }

  // ── Truck details ─────────────────────────────────────────────────────

  Future<void> _editTruck() async {
    AppHaptics.medium();
    final reg = TextEditingController(text: _reg);
    final driver = TextEditingController(text: _driver);
    final tripId = TextEditingController(text: _tripId);
    final title = TextEditingController(text: _title);
    final target = TextEditingController(
        text: _target > 0 ? '$_target' : '');
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        padding: EdgeInsets.fromLTRB(
            20, 12, 20, 20 + MediaQuery.of(sheetContext).viewInsets.bottom),
        decoration: BoxDecoration(
          color: AppColors.dynamicSurfaceRaised(sheetContext),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          border: Border.all(color: AppColors.dynamicBorder(sheetContext)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('TRUCK DETAILS',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                      color: AppColors.dynamicTextMuted(sheetContext))),
              const SizedBox(height: 10),
              TextField(
                  controller: reg,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                      labelText: 'REG NUMBER', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                  controller: driver,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                      labelText: 'DRIVER', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                  controller: tripId,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                      labelText: 'TRIP ID', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                  controller: target,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'TARGET (0 = none)', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                  controller: title,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                      labelText: 'ENTRY TITLE', isDense: true)),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton(
                  onPressed: () => Navigator.pop(sheetContext, true),
                  style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: AppSpacing.radiusCard)),
                  child: const Text('SAVE',
                      style: TextStyle(fontWeight: FontWeight.w900)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true || !mounted) return;
    setState(() {
      _reg = reg.text.trim().toUpperCase();
      _driver = driver.text.trim();
      _tripId = tripId.text.trim().isEmpty ? 'TRUCK' : tripId.text.trim();
      _target = int.tryParse(target.text.trim()) ?? 0;
      _title = title.text.trim();
    });
    reg.dispose();
    driver.dispose();
    tripId.dispose();
    target.dispose();
    title.dispose();
    AppHaptics.success();
    _showBanner('Truck updated — $_reg · $_driver', true);
    unawaited(_persist());
  }
}

class _DocRow {
  _DocRow();

  DocumentStream type = DocumentStream.inv;
  final TextEditingController controller = TextEditingController();
}

class _StageResult {
  _StageResult(
    this.documentNo, {
    required this.ok,
    this.notFound = false,
    this.duplicate = false,
    this.customer,
    this.loaded,
    this.total,
    this.previousRegs,
  });

  final String documentNo;
  final bool ok;
  final bool notFound;
  final bool duplicate;
  final String? customer;

  /// How much of this document is ALREADY loaded elsewhere — staging
  /// intelligence (Sir Kiddow, 2026-12-14).
  final int? loaded;
  final int? total;
  final List<String>? previousRegs;
}

/// "HOW MANY TYRES?" — the MANUAL block's target count.
class _ManualCountDialog extends StatefulWidget {
  const _ManualCountDialog();

  @override
  State<_ManualCountDialog> createState() => _ManualCountDialogState();
}

class _ManualCountDialogState extends State<_ManualCountDialog> {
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
            'reached — tyres already in a document are NOT accepted here.',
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

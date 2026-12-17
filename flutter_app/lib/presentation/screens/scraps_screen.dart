import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/glass_decorations.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/id_generator.dart';
import '../../core/utils/scan_sounds.dart';
import '../../data/models/entry.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../data/models/trip.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../dispatch/dispatch_api.dart';
import '../../dispatch/hardware/nfc_scan_service.dart';
import '../../dispatch/ibt_scan_api.dart';
import '../../dispatch/domain/manifest_codec.dart';
import '../../dispatch/models/slip_tyre.dart';
import '../widgets/number_pad.dart';
import '../widgets/tyre_block.dart';
import '../widgets/ui_kit.dart';

/// THE scrap run-out screen — dedicated, not the generic counter.
///
/// No target exists. Whatever valid scrap scans, counts; wrong scans are
/// removed. Fixed truck KH58XD / driver RICHMORE (still editable). The
/// same hardened NFC pipeline as stocks: continuous session, typed-UID
/// fallback, binary sounds, precise banners.
class ScrapsScreen extends StatefulWidget {
  final String entryId;

  const ScrapsScreen({super.key, required this.entryId});

  @override
  State<ScrapsScreen> createState() => _ScrapsScreenState();
}

class _ScrapsScreenState extends State<ScrapsScreen>
    with WidgetsBindingObserver {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _regController = TextEditingController();
  final TextEditingController _driverController = TextEditingController();

  final NfcScanService _nfc = NfcScanService();
  StreamSubscription<String>? _scanSub;
  bool _scanArmed = false;
  bool _scanBusy = false;

  /// Re-arm silently when the app returns to the foreground after being
  /// backgrounded mid-session (another NFC app may have taken the reader).
  bool _autoRearm = false;

  /// A tag read while a commit was still in flight — processed next,
  /// never dropped (production pace is ~5s per tyre).
  String? _pendingUid;

  String? _scanBanner;
  bool _scanBannerOk = false;
  Timer? _bannerTimer;
  final Set<String> _sessionUids = {};
  int? _operatorId;

  Entry? _cachedEntry;
  bool _loaded = false;

  /// The blended tally — real scanned tyres AND untagged units — every
  /// unit its own block, offloadable (Sir Kiddow, 2026-12-17: scraps
  /// works like MANUAL).
  final List<SlipTyre> _blocks = [];

  List<SlipTyre> get _scannedBlocks => [
    for (final b in _blocks)
      if (!(b.uid ?? '').startsWith('untagged:')) b,
  ];

  int get _untaggedCount =>
      _blocks.where((b) => (b.uid ?? '').startsWith('untagged:')).length;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scanSub = _nfc.scans.listen(_handleScan);
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_armScan(announceFailure: false));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _scanArmed) {
      _autoRearm = true;
      _disarmScan();
    } else if (state == AppLifecycleState.resumed && _autoRearm) {
      _autoRearm = false;
      if (mounted) unawaited(_armScan(announceFailure: false));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bannerTimer?.cancel();
    _scanSub?.cancel();
    _nfc.stop();
    _nfc.dispose();
    _titleController.dispose();
    _regController.dispose();
    _driverController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repo = context.read<EntryRepository>();
    final entry = await repo.getEntryById(widget.entryId);
    if (!mounted) return;
    if (entry != null) {
      final trip = _primaryTrip(entry);
      final raw = trip?.manifestJson;
      if (raw != null && raw.isNotEmpty) {
        for (final doc in ManifestCodec.decode(raw)) {
          if (doc.stream == 'scraps') {
            _blocks
              ..clear()
              ..addAll(doc.slips);
          }
        }
      }
    }
    setState(() {
      _cachedEntry = entry;
      _loaded = true;
    });
    _syncControllersFromEntry(entry);
  }

  void _syncControllersFromEntry(Entry? entry) {
    if (entry == null) return;
    final trip = _primaryTrip(entry);
    if (_titleController.text.isEmpty) {
      _titleController.text = entry.title;
    }
    if (_regController.text.isEmpty) {
      _regController.text = trip?.reg ?? 'KH58XD';
    }
    if (_driverController.text.isEmpty) {
      _driverController.text = trip?.driverName ?? 'RICHMORE';
    }
  }

  LoadingSheetTrip? _primaryTrip(Entry entry) {
    for (final t in entry.loadingSheetTrips ?? const <LoadingSheetTrip>[]) {
      if (!t.isManual) return t;
    }
    return null;
  }

  /// Every counter change is mirrored onto the SCRAPS sheet row so the
  /// Sheet/Today totals and the reg/driver stay truthful.
  Entry _withSyncedSheetTrip(Entry entry, List<Trip> trips) {
    final total = _blocks.length;
    final now = DateTime.now().millisecondsSinceEpoch;
    final current = [...?entry.loadingSheetTrips];
    final idx = current.indexWhere((t) => !t.isManual);
    final trip = (idx >= 0 ? current[idx] : null) ??
        LoadingSheetTrip(
          id: IdGenerator.generate(),
          entryId: entry.id,
          reg: _regController.text.trim().toUpperCase(),
          driverName: _driverController.text.trim(),
          tripId: 'SCRAPS',
          quantityLoaded: 0,
          startTime: now,
          createdAt: now,
        );

    final updated = trip.copyWith(
      entryId: entry.id,
      reg: _regController.text.trim().toUpperCase(),
      driverName: _driverController.text.trim(),
      tripId: 'SCRAPS',
      quantityLoaded: total,
      manifestJson: ManifestCodec.encode([
        ManifestDoc(stream: 'scraps', documentNo: 'SCRAPS', slips: _blocks),
      ]),
      startTime: trip.startTime ?? now,
      finishTime: total > 0 ? now : trip.finishTime,
    );

    if (idx >= 0) {
      current[idx] = updated;
    } else {
      current.add(updated);
    }
    return entry.copyWith(trips: trips, loadingSheetTrips: current);
  }

  Future<void> _saveEntry(Entry entry) async {
    final repo = context.read<EntryRepository>();
    await repo.saveEntry(entry);
    if (mounted) setState(() => _cachedEntry = entry);
  }

  void _showBanner(String message, bool ok) {
    _bannerTimer?.cancel();
    setState(() {
      _scanBanner = message;
      _scanBannerOk = ok;
    });
    _bannerTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _scanBanner = null);
    });
  }

  Future<void> _armScan({bool announceFailure = true}) async {
    final settings = context.read<SettingsRepository>();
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

  Future<int?> _resolveOperator() async {
    if (_operatorId != null) return _operatorId;
    try {
      final id = await IbtScanApi.resolveOperatorId();
      _operatorId = id;
      return id;
    } on ScanCommitException {
      return null;
    }
  }

  /// The scrap scan pipeline: look up → commit → count +1.
  ///
  /// This screen is the MANUAL scan-out fallback (used when invoice
  /// numbers don't work), NOT a scrap gate: any tyre on the system passes.
  /// Dedupe per session only; the backend decides everything else.
  Future<void> _handleScan(String uid) async {
    if (_scanBusy || !mounted) {
      if (mounted) _pendingUid = uid;
      return;
    }

    setState(() {
      _scanBusy = true;
      _scanBanner = null;
    });

    try {
      final repo = context.read<EntryRepository>();
      final entry = _cachedEntry ?? await repo.getEntryById(widget.entryId);
      if (entry == null) return;

      final operatorId = await _resolveOperator();
      if (operatorId == null) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Operator Theolus Mpanza not found', false);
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

      final reg = _regController.text.trim().toUpperCase();
      if (reg.isEmpty) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Set the truck REG first', false);
        return;
      }
      if (_sessionUids.contains(tyre.uid!)) {
        ScanSounds.error();
        AppHaptics.error();
        _showBanner('Already counted this session', false);
        return;
      }

      final ScanCommitResult result;
      try {
        result = await IbtScanApi.commitScan(
          uid: tyre.uid!,
          registration: reg,
          personnelId: operatorId,
          documentNo: 'SCRAPS',
          screen: 'scraps',
        );
      } on ScanCommitException catch (e) {
        ScanSounds.error();
        AppHaptics.error();
        final message = e.message.toLowerCase();
        _showBanner(
          message.contains('no slip found') || message.contains('not found')
              ? 'Tyre Not Found'
              : 'Connection failed — try again',
          false,
        );
        return;
      }

      switch (result) {
        case ScanCommitSuccess():
          await _countScan(entry, tyre);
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
    } finally {
      if (mounted) {
        setState(() => _scanBusy = false);
        final pending = _pendingUid;
        _pendingUid = null;
        if (pending != null) {
          unawaited(_handleScan(pending));
        }
      }
    }
  }

  /// Count one confirmed scan — the tyre appends as a BLOCK with its
  /// full info (slip, make, size, pattern, serial — never the uid),
  /// exactly like MANUAL (Sir Kiddow, 2026-12-17).
  Future<void> _countScan(Entry entry, SlipTyre tyre) async {
    _sessionUids.add(tyre.uid!);
    _blocks.add(tyre.copyWith(loaded: 1));
    await _saveEntry(_withSyncedSheetTrip(entry, entry.trips ?? []));
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('LOADED — SCRAPS · ${_blocks.length} so far', true);
  }

  Future<void> _removeOne() async {
    if (_blocks.isEmpty) {
      AppHaptics.error();
      _showBanner('Nothing to remove', false);
      return;
    }
    AppHaptics.medium();
    await _offloadBlock(_blocks.last);
  }

  /// Offload one block — a scanned tyre commits loaded:0 under SCRAPS;
  /// an untagged unit simply leaves the tally (Sir Kiddow, 2026-12-17).
  Future<void> _offloadBlock(SlipTyre block) async {
    final repo = context.read<EntryRepository>();
    final entry = _cachedEntry ?? await repo.getEntryById(widget.entryId);
    if (entry == null || !mounted) return;
    final uid = block.uid ?? '';
    if (uid.startsWith('untagged:')) {
      setState(() => _blocks.remove(block));
      await _saveEntry(_withSyncedSheetTrip(entry, entry.trips ?? []));
      ScanSounds.success();
      AppHaptics.success();
      _showBanner('Untagged unit removed — ${_blocks.length} so far', true);
      return;
    }
    final operatorId = await _resolveOperator();
    if (operatorId == null) {
      ScanSounds.error();
      AppHaptics.error();
      _showBanner('Operator not found', false);
      return;
    }
    try {
      final result = await IbtScanApi.commitScan(
        uid: uid,
        registration: _regController.text.trim().toUpperCase(),
        personnelId: operatorId,
        documentNo: 'SCRAPS',
        loaded: 0,
        screen: 'scraps',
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
    setState(() => _blocks.remove(block));
    await _saveEntry(_withSyncedSheetTrip(entry, entry.trips ?? []));
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('OFFLOADED — ${_blocks.length} so far', true);
  }

  /// Manual +1 — the tag-less tyre path (dual system).
  Future<void> _addOne() async {
    AppHaptics.medium();
    await _addManualCount(1);
  }

  /// Manual ADD N via the number pad (no cap — no target exists).
  Future<void> _addCount() async {
    AppHaptics.medium();
    final n = await BatchPad.show(
      context,
      remaining: 0,
      title: 'ADD TO REJECTS/SCRAPS',
    );
    if (n == null || n <= 0) return;
    await _addManualCount(n);
  }

  Future<void> _addManualCount(int count) async {
    final repo = context.read<EntryRepository>();
    final entry = _cachedEntry ?? await repo.getEntryById(widget.entryId);
    if (entry == null) return;
    // Untagged dump tyres — one sentinel block per unit, offloadable
    // (Sir Kiddow, 2026-12-17: no satisficing — full tally, per unit).
    for (var i = 0; i < count; i++) {
      _blocks.add(SlipTyre(
        uid: 'untagged:${DateTime.now().microsecondsSinceEpoch}:$i',
        serial: 'UNTAGGED',
        loaded: 1,
      ));
    }
    await _saveEntry(_withSyncedSheetTrip(entry, entry.trips ?? []));
    ScanSounds.success();
    AppHaptics.success();
    _showBanner('Added $count — ${_blocks.length} so far', true);
  }

  @override
  Widget build(BuildContext context) {
    final entry = _cachedEntry;
    final total = _blocks.length;

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _titleController,
          textCapitalization: TextCapitalization.characters,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.5,
          ),
          decoration: const InputDecoration(border: InputBorder.none),
          onSubmitted: (val) async {
            if (val.trim().isNotEmpty && entry != null) {
              await _saveEntry(entry.copyWith(title: val.trim()));
            }
          },
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () {
            AppHaptics.light();
            Navigator.pop(context);
          },
        ),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
              children: [
                // ── HERO: the count. No target — none exists. ──
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                  decoration: GlassDecorations.glassCard(
                    context: context,
                    borderRadius: 22,
                  ),
                  child: Column(
                    children: [
                      Text(
                        'SCRAP RUN-OUT',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.5,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$total',
                        style: TextStyle(
                          fontSize: 64,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -2,
                          height: 1,
                          color: AppColors.errorStrong(context),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'NO TARGET — WHATEVER SCANS, COUNTS',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // ── Truck ──
                AppCard(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _regController,
                          textCapitalization: TextCapitalization.characters,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1,
                            color: AppColors.dynamicTextPrimary(context),
                          ),
                          decoration: const InputDecoration(
                            labelText: 'REG NUMBER',
                            isDense: true,
                          ),
                          onChanged: (val) {
                            if (entry != null) {
                              _saveEntry(
                                _withSyncedSheetTrip(entry, entry.trips ?? []),
                              );
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _driverController,
                          textCapitalization: TextCapitalization.words,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: AppColors.dynamicTextPrimary(context),
                          ),
                          decoration: const InputDecoration(
                            labelText: 'DRIVER',
                            isDense: true,
                          ),
                          onChanged: (val) {
                            if (entry != null) {
                              _saveEntry(
                                _withSyncedSheetTrip(entry, entry.trips ?? []),
                              );
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // ── SCAN (continuous + typed fallback) ──
                _scanCard(context),
                if (_scanBanner != null) ...[
                  const SizedBox(height: 10),
                  _ScanBanner(message: _scanBanner!, ok: _scanBannerOk),
                ],
                const SizedBox(height: 12),

                // ── Manual add (dual system: pad entry OR NFC scan) ──
                Row(
                  children: [
                    Expanded(
                      child: _ActionTile(
                        icon: Icons.remove_circle_outline_rounded,
                        label: 'REMOVE ONE',
                        color: AppColors.warningStrong(context),
                        onTap: _removeOne,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ActionTile(
                        icon: Icons.add_circle_outline_rounded,
                        label: 'ADD ONE',
                        color: AppColors.successStrong(context),
                        onTap: _addOne,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ActionTile(
                        icon: Icons.dialpad_rounded,
                        label: 'ADD N',
                        color: AppColors.infoStrong(context),
                        onTap: _addCount,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // THE BLOCK TALLY (Sir Kiddow, 2026-12-17): scraps works like MANUAL —
                // scanned blocks + untagged units, each offloadable.
                Text(
                  'BLOCKS · ${_blocks.length}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.4,
                    color: AppColors.dynamicTextMuted(context),
                  ),
                ),
                const SizedBox(height: 8),
                if (_blocks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No scraps counted yet.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.dynamicTextMuted(context),
                      ),
                    ),
                  )
                else ...[
                  for (final b in _scannedBlocks.reversed)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: TyreBlock(
                        tyre: b,
                        loaded: true,
                        onTap: () => _offloadBlock(b),
                      ),
                    ),
                  if (_untaggedCount > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.error.withValues(alpha: 0.08),
                          borderRadius: AppSpacing.radiusInner,
                          border: Border.all(
                            color: AppColors.error.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.delete_outline_rounded,
                              size: 16,
                              color: AppColors.error,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'UNTAGGED ×$_untaggedCount',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            GestureDetector(
                              onTap: () => _offloadBlock(
                                _blocks.firstWhere(
                                  (b) =>
                                      (b.uid ?? '').startsWith('untagged:'),
                                ),
                              ),
                              child: const Icon(
                                Icons.undo_rounded,
                                size: 16,
                                color: AppColors.warning,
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

  Widget _scanCard(BuildContext context) {
    final color = _scanArmed
        ? AppColors.successStrong(context)
        : AppColors.errorStrong(context);

    return AppCard(
      padding: const EdgeInsets.all(14),
      borderColor: _scanArmed ? color.withValues(alpha: 0.5) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: AppSpacing.radiusCard,
                ),
                child: Icon(Icons.nfc_rounded, color: color, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'SCAN SCRAP',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.0,
                        color: AppColors.dynamicTextPrimary(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _scanArmed
                          ? 'WAITING FOR TAG — hold the tyre tag to the reader'
                          : 'Scan the tag — every valid scrap counts',
                      style: TextStyle(
                        fontSize: 11,
                        color: _scanArmed
                            ? AppColors.successStrong(context)
                            : AppColors.dynamicTextMuted(context),
                      ),
                    ),
                  ],
                ),
              ),
              if (_scanBusy)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton(
                  onPressed: _scanArmed
                      ? () {
                          _autoRearm = false;
                          _disarmScan();
                        }
                      : () => _armScan(),
                  child: Text(_scanArmed ? 'Stop' : 'Arm'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: AppSpacing.radiusCard,
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScanBanner extends StatelessWidget {
  final String message;
  final bool ok;

  const _ScanBanner({required this.message, required this.ok});

  @override
  Widget build(BuildContext context) {
    final color = ok
        ? AppColors.successStrong(context)
        : AppColors.errorStrong(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppSpacing.radiusCard,
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 20,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.4,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:convert';

import '../../dispatch/models/slip_tyre.dart';

/// One document inside a trip's manifestJson — an INV, DIBT or MANUAL
/// block staged on the truck (IBTs live in ibtDocuments, not the
/// manifest).
class ManifestDoc {
  const ManifestDoc({
    required this.stream,
    required this.documentNo,
    this.customer,
    this.slips = const [],
    this.target,
    this.active = true,
  });

  final String stream;
  final String documentNo;
  final String? customer;
  final List<SlipTyre> slips;

  /// MANUAL target count — "populate until the number".
  final int? target;

  /// MANUAL is a TOGGLE (Sir Kiddow, 2026-12-11): scans only enter the
  /// manual block while it is switched ON.
  final bool active;

  int get loaded => slips.where((s) => s.isLoaded).length;
  int get total => target ?? slips.length;
}

/// Shared decode for `LoadingSheetTrip.manifestJson` — used by the truck
/// screen (restore) and the entry detail + loading sheet (render), so
/// every screen agrees on the shape.
///
/// PER-ITEM RESILIENCE (Sir Kiddow, 2026-12-08): one bad document must
/// never silently erase the whole manifest — malformed items are skipped
/// and reported through [skipped] so callers can log them.
class ManifestCodec {
  ManifestCodec._();

  static List<ManifestDoc> decode(
    String? json, {
    List<String>? skipped,
  }) {
    if (json == null || json.isEmpty) return const [];
    final docs = <ManifestDoc>[];
    List<dynamic> list;
    try {
      list = jsonDecode(json) as List<dynamic>;
    } catch (_) {
      skipped?.add('top-level');
      return docs;
    }
    for (final item in list) {
      try {
        final m = item as Map<String, dynamic>;
        docs.add(
          ManifestDoc(
            stream: (m['stream'] as String?) ?? 'inv',
            documentNo: (m['documentNo'] as String?) ?? '',
            customer: m['customer'] as String?,
            target: (m['target'] as num?)?.toInt(),
            active: m['active'] != false, // absent = ON (legacy)
            slips: (m['slips'] as List<dynamic>? ?? const [])
                .whereType<Map<String, dynamic>>()
                .map(SlipTyre.fromJson)
                .toList(),
          ),
        );
      } catch (_) {
        skipped?.add(item is Map ? '${item['documentNo']}' : 'item');
      }
    }
    return docs;
  }

  static String encode(List<ManifestDoc> docs) => jsonEncode([
    for (final d in docs)
      {
        'stream': d.stream,
        'documentNo': d.documentNo,
        'customer': d.customer,
        if (d.target != null) 'target': d.target,
        'active': d.active,
        'slips': d.slips.map((sl) => sl.toJson()).toList(),
      },
  ]);
}

import 'dart:convert';

import 'package:dispatch_diary/dispatch/domain/manifest_codec.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:flutter_test/flutter_test.dart';

/// The shared manifest codec — the truck screen, entry detail and the
/// loading sheet all read INV/DIBT documents through it.
void main() {
  group('ManifestCodec.decode', () {
    test('decodes documents with slips and loaded state', () {
      final docs = ManifestCodec.decode(jsonEncode([
        {
          'stream': 'inv',
          'documentNo': 'INV2392908',
          'customer': 'EPS COURIERS SERVICES',
          'slips': [
            {'uid': 'AAA', 'slip_number': 1, 'loaded': 1},
            {'uid': 'BBB', 'slip_number': 2, 'loaded': 0},
          ],
        },
        {
          'stream': 'dibt',
          'documentNo': 'DIBT0179154',
          'customer': null,
          'slips': [],
        },
      ]));

      expect(docs.length, 2);
      expect(docs.first.documentNo, 'INV2392908');
      expect(docs.first.customer, 'EPS COURIERS SERVICES');
      expect(docs.first.loaded, 1);
      expect(docs.first.total, 2);
      expect(docs.last.stream, 'dibt');
    });

    test('one malformed item never erases the good ones', () {
      final skipped = <String>[];
      final docs = ManifestCodec.decode(
        jsonEncode([
          {
            'stream': 'inv',
            'documentNo': 'INV2392908',
            'slips': [
              {'uid': 'AAA', 'slip_number': 1, 'loaded': 1},
            ],
          },
          'GARBAGE ITEM', // not a map
          {
            'stream': 'dibt',
            'documentNo': 'DIBT0179154',
            'slips': ['also-garbage'], // non-map slips are skipped
          },
        ]),
        skipped: skipped,
      );

      expect(docs.length, 2);
      expect(docs[0].documentNo, 'INV2392908');
      expect(docs[0].slips.length, 1);
      expect(docs[1].documentNo, 'DIBT0179154');
      expect(docs[1].slips, isEmpty);
      // One skipped item (the non-map 'GARBAGE ITEM'); non-map slips are
      // silently dropped per-slip, which is the desired resilience.
      expect(skipped.length, 1);
    });

    test('null / empty / garbage top-level yields empty, not a crash', () {
      expect(ManifestCodec.decode(null), isEmpty);
      expect(ManifestCodec.decode(''), isEmpty);
      expect(ManifestCodec.decode('not json at all'), isEmpty);
      expect(ManifestCodec.decode('{"a":1}'), isEmpty);
    });

    test('encode → decode round trip preserves everything', () {
      const docs = [
        ManifestDoc(
          stream: 'inv',
          documentNo: 'INV2392908',
          customer: 'EPS',
          slips: [
            SlipTyre(uid: 'AAA', slipNumber: 96975621, loaded: 1),
            SlipTyre(uid: 'BBB', slipNumber: 96975622),
          ],
        ),
      ];
      final restored = ManifestCodec.decode(ManifestCodec.encode(docs));
      expect(restored.length, 1);
      expect(restored.single.documentNo, 'INV2392908');
      expect(restored.single.slips.first.isLoaded, isTrue);
      expect(restored.single.slips.last.isLoaded, isFalse);
      expect(restored.single.loaded, 1);
      expect(restored.single.total, 2);
    });

    test('MANUAL blocks carry the target count through JSON', () {
      const manual = ManifestDoc(
        stream: 'manual',
        documentNo: 'MANUAL',
        target: 5,
        slips: [
          SlipTyre(uid: 'AAA', slipNumber: 1, loaded: 1),
          SlipTyre(uid: 'BBB', slipNumber: 2, loaded: 1),
        ],
      );
      final restored = ManifestCodec.decode(
        ManifestCodec.encode(const [manual]),
      ).single;
      expect(restored.stream, 'manual');
      expect(restored.target, 5);
      expect(restored.loaded, 2);
      expect(restored.total, 5); // target, not slips length
    });
  });
}

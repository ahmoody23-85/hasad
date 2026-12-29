import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/offline_scan.dart';

Uint8List solid(int r, int g, int b, {int pixels = 100}) {
  final bytes = Uint8List(pixels * 4);
  for (var i = 0; i < pixels; i++) {
    bytes[i * 4] = r;
    bytes[i * 4 + 1] = g;
    bytes[i * 4 + 2] = b;
    bytes[i * 4 + 3] = 255;
  }
  return bytes;
}

void main() {
  test('identical colors match fully, different colors rank lower', () {
    final orange = histogramFromRgba(solid(230, 110, 20));
    final green = histogramFromRgba(solid(40, 140, 60));
    expect(cosineSimilarity(orange, orange), closeTo(1, 0.001));
    final ranked = rankCandidates(orange, [
      ('نبات أخضر', green),
      ('قطيفة برتقالية', orange),
    ]);
    expect(ranked.first.plantName, 'قطيفة برتقالية');
    expect(ranked.first.similarity, greaterThan(ranked.last.similarity));
  });

  test('best image per plant wins and limit applies', () {
    final query = histogramFromRgba(solid(200, 30, 30));
    final ranked = rankCandidates(
      query,
      [
        ('ورد', histogramFromRgba(solid(30, 30, 200))),
        ('ورد', query),
        ('نعناع', histogramFromRgba(solid(30, 200, 30))),
      ],
      limit: 1,
    );
    expect(ranked, hasLength(1));
    expect(ranked.single.plantName, 'ورد');
    expect(ranked.single.similarity, closeTo(1, 0.001));
  });
}

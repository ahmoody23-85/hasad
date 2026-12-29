// فحص تقريبي من غير نت: مطابقة لونية محلية بين صورة المستخدم وصور
// مكتبة النباتات المدمجة في التطبيق. دي مش شبكة عصبية ولا تشخيص مرض؛
// النتيجة أقرب نباتات شبهًا في الألوان، ولازم تتأكد بالفحص الكامل بالنت.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'plant_images.dart';

class OfflineCandidate {
  final String plantName;

  /// نسبة الشبه اللوني من 0 إلى 1 — ليست درجة ثقة ولا دقة تعرف.
  final double similarity;

  const OfflineCandidate(this.plantName, this.similarity);
}

class _Reference {
  final String plantName;
  final List<double> histogram;
  const _Reference(this.plantName, this.histogram);
}

/// بصمة لونية HSV: 12 درجة لون × 3 تشبع × 3 إضاءة = 108 خانة.
/// البكسلات المشبعة (الزهرة والورقة) وزنها أعلى من الخلفية الباهتة
/// (تربة وسماء) حتى لا تطغى الخلفية على المطابقة.
List<double> histogramFromRgba(Uint8List rgba) {
  final bins = List<double>.filled(108, 0);
  var total = 0.0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final a = rgba[i + 3];
    if (a < 128) continue;
    final r = rgba[i] / 255.0;
    final g = rgba[i + 1] / 255.0;
    final b = rgba[i + 2] / 255.0;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    final delta = mx - mn;
    final saturation = mx == 0 ? 0.0 : delta / mx;
    var hue = 0.0;
    if (delta > 0) {
      if (mx == r) {
        hue = 60 * (((g - b) / delta) % 6);
      } else if (mx == g) {
        hue = 60 * ((b - r) / delta + 2);
      } else {
        hue = 60 * ((r - g) / delta + 4);
      }
      if (hue < 0) hue += 360;
    }
    final hueBin = saturation < 0.12 ? 0 : (hue / 30).floor().clamp(0, 11);
    final satBin = saturation < 0.12
        ? 0
        : saturation < 0.45
            ? 1
            : 2;
    final valBin = mx < 0.33
        ? 0
        : mx < 0.66
            ? 1
            : 2;
    final weight = 0.35 + saturation;
    bins[hueBin * 9 + satBin * 3 + valBin] += weight;
    total += weight;
  }
  if (total > 0) {
    for (var i = 0; i < bins.length; i++) {
      bins[i] /= total;
    }
  }
  return bins;
}

double cosineSimilarity(List<double> a, List<double> b) {
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0 || normB == 0) return 0;
  return (dot / (math.sqrt(normA) * math.sqrt(normB))).clamp(0.0, 1.0);
}

/// ترتيب النباتات حسب أعلى شبه لوني لأي صورة من صورها في المكتبة.
List<OfflineCandidate> rankCandidates(
  List<double> query,
  List<(String, List<double>)> references, {
  int limit = 5,
}) {
  final best = <String, double>{};
  for (final (name, histogram) in references) {
    final score = cosineSimilarity(query, histogram);
    if (score > (best[name] ?? -1)) best[name] = score;
  }
  final ranked = best.entries
      .map((e) => OfflineCandidate(e.key, e.value))
      .toList()
    ..sort((a, b) => b.similarity.compareTo(a.similarity));
  return ranked.take(limit).toList();
}

Future<List<double>?> _histogramOfBytes(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 64,
      targetHeight: 64,
    );
    final frame = await codec.getNextFrame();
    final data =
        await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    frame.image.dispose();
    codec.dispose();
    if (data == null) return null;
    return histogramFromRgba(data.buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

Future<List<_Reference>>? _referencesFuture;

/// بصمات صور المكتبة تُحسب مرة واحدة في الجلسة وتُعاد استخدامها.
Future<List<_Reference>> _references() {
  return _referencesFuture ??= () async {
    final refs = <_Reference>[];
    for (final image in plantImages) {
      final histogram = await _histogramOfBytes(image.bytes);
      if (histogram != null) refs.add(_Reference(image.plant, histogram));
    }
    return refs;
  }();
}

/// أقرب نباتات المكتبة شبهًا لونيًا لصورة المستخدم، من غير أي اتصال.
Future<List<OfflineCandidate>> analyzeOffline(File image) async {
  final query = await _histogramOfBytes(await image.readAsBytes());
  if (query == null) return const [];
  final refs = await _references();
  return rankCandidates(
    query,
    refs.map((r) => (r.plantName, r.histogram)).toList(),
  );
}

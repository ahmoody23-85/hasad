import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/tinyasr_voice.dart';

void main() {
  group('pcm16ToFloat', () {
    test('converts little-endian PCM16 to [-1, 1]', () {
      final bytes = Uint8List(8);
      final view = ByteData.sublistView(bytes);
      view.setInt16(0, 0, Endian.little);
      view.setInt16(2, 16384, Endian.little);
      view.setInt16(4, -32768, Endian.little);
      view.setInt16(6, 32767, Endian.little);
      final samples = pcm16ToFloat(bytes);
      expect(samples.length, 4);
      expect(samples[0], 0);
      expect(samples[1], closeTo(0.5, 0.001));
      expect(samples[2], closeTo(-1.0, 0.001));
      expect(samples[3], closeTo(1.0, 0.001));
    });

    test('ignores a trailing odd byte', () {
      expect(pcm16ToFloat(Uint8List(3)).length, 1);
    });
  });

  group('joinTinyAsrWords', () {
    test('joins words and attaches Arabic punctuation', () {
      const json =
          '[{"text":"عندي","start":0.1,"end":0.4},'
          '{"text":"قصب","start":0.4,"end":0.7},'
          '{"text":"السكر","start":0.7,"end":1.0},'
          '{"text":"،","start":1.0,"end":1.0},'
          '{"text":"ورقه","start":1.1,"end":1.4},'
          '{"text":"بيصفر","start":1.4,"end":1.8},'
          '{"text":"؟","start":1.8,"end":1.8}]';
      expect(joinTinyAsrWords(json), 'عندي قصب السكر، ورقه بيصفر؟');
    });

    test('empty and malformed shapes give empty text', () {
      expect(joinTinyAsrWords('[]'), '');
      expect(joinTinyAsrWords('{"text":"x"}'), '');
    });
  });

  test('download size label states the real measured size', () {
    // 31,288,180 + 1,936,861 بايت مقاسة من المصدر الرسمي 2026-12-31.
    expect(tinyAsrDownloadBytes, 33225041);
    expect(tinyAsrSizeLabel(), contains('32'));
  });
}

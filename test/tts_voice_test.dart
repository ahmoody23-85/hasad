import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/tts_voice.dart';

void main() {
  test('النبرة الافتراضية مهندس زراعي والمرشدة اختيار إضافي', () {
    expect(VoicePersona.fromId(null), VoicePersona.engineer);
    expect(VoicePersona.fromId('engineer'), VoicePersona.engineer);
    expect(VoicePersona.fromId('guide'), VoicePersona.guide);
    expect(VoicePersona.engineer.label, 'مهندس زراعي');
    expect(VoicePersona.guide.label, 'مرشدة زراعية');
  });

  test('سرعات القراءة الثلاث بمعاملات مرتبة', () {
    expect(SpeechSpeed.fromId(null), SpeechSpeed.medium);
    expect(SpeechSpeed.slow.rate, lessThan(SpeechSpeed.medium.rate));
    expect(SpeechSpeed.fast.rate, greaterThan(SpeechSpeed.medium.rate));
    expect(SpeechSpeed.values.map((s) => s.label),
        containsAll(['بطيء', 'متوسط', 'سريع']));
  });

  test('التشكيل التلقائي يشكّل الكلمات الزراعية والشمسية', () {
    final out = addAutomaticTashkeel('الاصفرار في الورق والشجر تعبان');
    expect(out, contains('الِاصْفِرَار'));
    expect(out, contains('الْوَرَق'));
    expect(out, contains('الشَّجَر'));
  });

  test('التشكيل لا يمس كلمة مشكّلة ولا يغيّر الترقيم', () {
    const text = 'أَهْلًا بيك. اسقي الزرع؟';
    final out = addAutomaticTashkeel(text);
    expect(out, startsWith('أَهْلًا بيك.'));
    expect(out, contains('اسْقِي'));
    expect(out, endsWith('؟'));
  });
}

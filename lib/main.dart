import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:flutter/services.dart';

import 'app_icons.dart';
import 'plant_images.dart';
import 'plant_guide_data.dart';
import 'market_listing.dart';
import 'roadmap_pages.dart';
import 'core_enhancements.dart';
import 'special_farms.dart';
import 'local_completion.dart';
import 'privacy_policy.dart';
import 'tts_voice.dart';

const green = Color(0xFF1B5E20);
const deepGreen = Color(0xFF0D3B16);
const freshGreen = Color(0xFF2E9E4F);
const gold = Color(0xFFD4AF37);
const warmGold = Color(0xFFF2C94C);
const bg = Color(0xFFF5F7F5);
const ink = Color(0xFF17251A);
const muted = Color(0xFF526158);
// مفتاح Gemini لا يدخل نسخة النشر إطلاقًا: طلبات الذكاء تمر بخادم وسيط
// (Supabase Edge Function باسم gemini-proxy) يحمل المفتاح سرًا على الخادم.
// لا يوجد أي مسار مباشر بمفتاح داخل التطبيق؛ المفتاح العام الوحيد عند
// البناء هو مفتاح Supabase العام (anon/publishable).
const _aiProxyUrlEnv = String.fromEnvironment('HASAD_AI_PROXY_URL');
String get aiProxyUrl => _aiProxyUrlEnv.trim().isNotEmpty
    ? _aiProxyUrlEnv.trim()
    : '$supabaseUrl/functions/v1/gemini-proxy';
bool get aiServiceConfigured => true;
// Ordered from fastest/cheapest to stronger multimodal models.
const geminiModels = <String>[
  'gemini-3.5-flash-lite',
  'gemini-3.1-flash-lite',
  'gemini-3.8-flash',
  'gemini-3.6-flash',
  'gemini-4-hydrogen',
];

Future<void> copyHasadText(BuildContext context, String text) async {
  if (text.trim().isEmpty) return;
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('اتنسخ'), duration: Duration(seconds: 2)),
    );
  }
}

/// يجهّز الرد للنطق بلغة سهلة على المزارع.
///
/// يزيل علامات التنسيق والكلمات الإنجليزية الشائعة، ويحوّل النسب
/// والاختصارات إلى كلمات مفهومة، ويضيف وقفات بين الجمل والخطوات.
String simpleSpokenArabic(String text) {
  var clean = text
      .replaceAll(RegExp(r'[*#>`_~]'), '')
      .replaceAll(RegExp(r'\[(.*?)\]\(.*?\)'), r'$1')
      .replaceAll('%', ' في المية')
      .replaceAll('٪', ' في المية')
      .replaceAll(RegExp(r'\bGemini\b', caseSensitive: false), 'خدمة الذكاء')
      .replaceAll(RegExp(r'\bAPI\b', caseSensitive: false), 'الخدمة')
      .replaceAll(RegExp(r'\bNPK\b', caseSensitive: false),
          'النيتروجين والفوسفور والبوتاسيوم')
      .replaceAll(RegExp(r'\bkg\b', caseSensitive: false), 'كيلو')
      .replaceAll(RegExp(r'\bg\b', caseSensitive: false), 'جرام')
      .replaceAll(RegExp(r'\bcm\b', caseSensitive: false), 'سنتيمتر')
      .replaceAll(RegExp(r'\bmm\b', caseSensitive: false), 'مليمتر')
      .replaceAll(RegExp(r'[A-Za-z]+'), '')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .trim();

  // كل خطوة مرقمة تبدأ بعد وقفة واضحة، من غير نطق الرقم كجزء ملتصق.
  clean = clean.replaceAllMapped(
    RegExp(r'(^|\n)\s*(\d+)[\).\-]\s*'),
    (m) => '\nالخطوة ${m.group(2)}. ',
  );
  clean = clean
      .replaceAll(RegExp(r'\s*\n+\s*'), '. ')
      .replaceAllMapped(
        RegExp(r'([.!؟?])\s*'),
        (m) => '${m.group(1)} ',
      )
      .replaceAll(RegExp(r'\.{2,}'), '.')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isNotEmpty && !RegExp(r'[.!؟?]$').hasMatch(clean)) {
    clean = '$clean.';
  }
  return clean;
}

class GeminiException implements Exception {
  GeminiException(this.message,
      {this.isConnectivity = false, this.statusCode, this.code});
  final String message;
  final bool isConnectivity;
  final int? statusCode;
  final String? code;
  bool get isAuth => statusCode == 401 || code == 'unauthorized';
  bool get isBusy =>
      statusCode == 429 || statusCode == 502 || statusCode == 503;
  @override
  String toString() => message;
}

String geminiErrorMessage(http.Response response) {
  var detail = '';
  try {
    final data = jsonDecode(response.body);
    if (data is Map<String, dynamic>) {
      final error = data['error'];
      if (error is Map<String, dynamic>) {
        final status = error['status']?.toString().trim() ?? '';
        final message = error['message']?.toString().trim() ?? '';
        detail = [status, message].where((e) => e.isNotEmpty).join(': ');
      } else {
        // صيغة الخادم الوسيط: {code, message}
        detail = data['message']?.toString().trim() ?? '';
      }
    }
  } catch (_) {
    detail = '';
  }
  if (detail.length > 220) detail = '${detail.substring(0, 220)}…';
  final hint = switch (response.statusCode) {
    400 => 'طلب غير صالح.',
    401 => 'بنجهّز وضع الضيف تلقائيًا. حاول مرة تانية.',
    403 => 'الخدمة مش مسموحة للحساب ده دلوقتي.',
    404 => 'النموذج غير متاح لهذا المشروع.',
    429 => 'وصلنا لحد الاستخدام المؤقت. استنى دقيقة وجرّب تاني.',
    502 || 503 => 'خدمة الذكاء مشغولة دلوقتي. استنى شوية وجرّب تاني.',
    _ => 'حاول مرة أخرى بعد قليل.',
  };
  return 'خطأ Gemini (${response.statusCode}): $hint${detail.isEmpty ? '' : '\n$detail'}';
}

String geminiText(http.Response response) {
  if (response.statusCode != 200) {
    throw GeminiException(geminiErrorMessage(response));
  }
  final decoded = jsonDecode(response.body);
  if (decoded is! Map<String, dynamic>) {
    throw GeminiException('رجع Gemini باستجابة غير مفهومة. حاول مرة أخرى.');
  }
  final candidates = decoded['candidates'];
  if (candidates is! List || candidates.isEmpty) {
    throw GeminiException('لم يرجع Gemini بنتيجة. جرّب صورة أو سؤالًا أوضح.');
  }
  final first = candidates.first;
  final content = first is Map<String, dynamic> ? first['content'] : null;
  final parts = content is Map<String, dynamic> ? content['parts'] : null;
  if (parts is! List || parts.isEmpty) {
    throw GeminiException('لم يرجع Gemini بنص نتيجة.');
  }
  final texts = parts
      .whereType<Map<String, dynamic>>()
      .map((part) => part['text']?.toString() ?? '')
      .where((text) => text.trim().isNotEmpty)
      .toList();
  if (texts.isEmpty) throw GeminiException('لم يرجع Gemini بنص نتيجة.');
  return texts.join('\n').trim();
}

Future<String> geminiGenerate(Map<String, dynamic> body) async {
  // وضع الضيف دائمًا: جلسة إيميل إن وجدت، وإلا دخول مجهول تلقائي،
  // وإلا مسار ضيف في الخادم بالمفتاح العام ومعرّف جهاز. لا رسالة
  // انتهاء جلسة ولا طلب تسجيل دخول أبدًا.
  final service = SupabaseService();
  var token = await service.accessToken();
  token ??= await service.anonymousToken();
  final guestId = await service.guestId();
  var bearer = (token != null && token.isNotEmpty)
      ? token
      : supabaseAnonKey;
  GeminiException? lastError;
  for (var attempt = 0; attempt < 3; attempt++) {
    if (attempt > 0) {
      await Future<void>.delayed(Duration(seconds: attempt * 3));
    }
    try {
      final response = await http
          .post(
            Uri.parse(aiProxyUrl.trim()),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $bearer',
              'x-hasad-guest-id': guestId,
              if (supabaseAnonKey.isNotEmpty) 'apikey': supabaseAnonKey,
            },
            body: jsonEncode({'request': body}),
          )
          .timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) {
        String? code;
        try {
          final d = jsonDecode(response.body);
          if (d is Map<String, dynamic>) code = d['code']?.toString();
        } catch (_) {}
        if (response.statusCode == 401 && bearer != supabaseAnonKey) {
          // جلسة منتهية: تحوّل لضيف تلقائيًا من غير ما المستخدم يحس.
          bearer = supabaseAnonKey;
          continue;
        }
        throw GeminiException(geminiErrorMessage(response),
            statusCode: response.statusCode, code: code);
      }
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final text = decoded['text']?.toString().trim() ?? '';
        if (text.isNotEmpty) return text;
        if (decoded['candidates'] is List) return geminiText(response);
      }
      throw GeminiException('رجعت خدمة الذكاء باستجابة غير مفهومة.');
    } on GeminiException catch (e) {
      lastError = e;
      // أعد المحاولة تلقائيًا عند الانشغال أو حد المعدل فقط.
      if (!e.isBusy) rethrow;
    } on SocketException {
      throw GeminiException(
        'تعذر الاتصال بالإنترنت. تأكد من الشبكة ثم حاول مرة أخرى.',
        isConnectivity: true,
      );
    } on http.ClientException {
      throw GeminiException(
        'تعذر الاتصال بخدمة الذكاء. تأكد من الإنترنت ثم حاول مرة أخرى.',
        isConnectivity: true,
      );
    } on TimeoutException {
      lastError = GeminiException(
        'انتهت مهلة الاتصال بخدمة الذكاء. حاول مرة أخرى.',
        isConnectivity: true,
        statusCode: 503,
      );
    }
  }
  throw lastError ??
      GeminiException('خدمة الذكاء مشغولة دلوقتي. استنى شوية وجرّب تاني.',
          statusCode: 503);
}


/// صوت عالي الجودة من الخادم (Gemini TTS عبر gemini-proxy) بالنبرة
/// المختارة (مهندس زراعي ذكر افتراضيًا أو مرشدة زراعية) وسرعة القراءة.
/// يرجع مسار ملف WAV جاهز للتشغيل، أو null عند أي فشل ليستخدم
/// التطبيق صوت الجهاز بديلًا.
Future<String?> cloudVoiceFile(
  String text,
  String dialect, {
  VoicePersona persona = VoicePersona.engineer,
  SpeechSpeed speed = SpeechSpeed.medium,
}) async {
  try {
    final service = SupabaseService();
    var token = await service.accessToken();
    token ??= await service.anonymousToken();
    final guestId = await service.guestId();
    var bearer = (token != null && token.isNotEmpty) ? token : supabaseAnonKey;
    for (var attempt = 0; attempt < 2; attempt++) {
      final response = await http
          .post(
            Uri.parse(aiProxyUrl.trim()),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $bearer',
              'x-hasad-guest-id': guestId,
              if (supabaseAnonKey.isNotEmpty) 'apikey': supabaseAnonKey,
            },
            body: jsonEncode({
              'mode': 'tts',
              'text': text,
              'dialect': dialect,
              'persona': persona.id,
              'speed': speed.id,
            }),
          )
          .timeout(const Duration(seconds: 45));
      if (response.statusCode == 401 && bearer != supabaseAnonKey) {
        bearer = supabaseAnonKey;
        continue;
      }
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final audio64 = decoded['audioBase64']?.toString() ?? '';
      if (audio64.isEmpty) return null;
      final audio = base64Decode(audio64);
      if (audio.length < 1000) return null;
      final mime = decoded['mimeType']?.toString().toLowerCase() ?? '';
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      // بعض النماذج ترجع WAV جاهزًا، وبعضها PCM خامًا يحتاج ترويسة.
      final isWav = mime.contains('wav') ||
          (audio.length > 4 && String.fromCharCodes(audio.take(4)) == 'RIFF');
      final file = File(
          '${dir.path}/hasad_voice_$stamp.${isWav ? 'wav' : 'wav'}');
      await file.writeAsBytes(isWav ? audio : _wavFromPcm24k(audio),
          flush: true);
      return file.path;
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// يلف صوت PCM الخام (24kHz أحادي 16 بت) بترويسة WAV للتشغيل.
List<int> _wavFromPcm24k(List<int> pcm) {
  const sampleRate = 24000;
  final dataSize = pcm.length;
  final header = <int>[];
  void ascii(String v) => header.addAll(v.codeUnits);
  void u32(int v) =>
      header.addAll([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
  void u16(int v) => header.addAll([v & 255, (v >> 8) & 255]);
  ascii('RIFF');
  u32(36 + dataSize);
  ascii('WAVEfmt ');
  u32(16);
  u16(1);
  u16(1);
  u32(sampleRate);
  u32(sampleRate * 2);
  u16(2);
  u16(16);
  ascii('data');
  u32(dataSize);
  return [...header, ...pcm];
}

const supabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://snujberpivddlplutgsz.supabase.co',
);
const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

void main() => runApp(const HasadApp());

class HasadApp extends StatelessWidget {
  const HasadApp({super.key});

  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: green,
        primary: green,
        secondary: gold,
        surface: Colors.white,
      ),
    );
    return MaterialApp(
      title: 'حصاد',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: base.copyWith(
        // خط النظام العربي في أندرويد؛ لا جلب خطوط من الشبكة عند التشغيل.
        textTheme: base.textTheme.apply(
          bodyColor: ink,
          displayColor: ink,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: deepGreen,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: false,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: Color(0xFFDCE7DA)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: Color(0xFFDCE7DA)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: green, width: 1.6),
          ),
        ),
        cardTheme: CardTheme(
          elevation: 7,
          shadowColor: const Color(0x590D3B16),
          surfaceTintColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFFE3D9B8)),
          ),
        ),
        chipTheme: ChipThemeData(
          elevation: 4,
          shadowColor: const Color(0x400D3B16),
          labelStyle: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: ink,
            height: 1.3,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: green,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 18),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            textStyle: const TextStyle(
              fontFamily: 'Cairo',
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: media.textScaler.clamp(
              minScaleFactor: 0.9,
              maxScaleFactor: 1.35,
            ),
          ),
          child: SelectionArea(child: child ?? const SizedBox.shrink()),
        );
      },
      home: const Shell(),
    );
  }
}

class CropInfo {
  final String name;
  final String category;
  final String season;
  final String summary;
  final IconData icon;
  final List<Color> colors;

  const CropInfo(
    this.name,
    this.category,
    this.season,
    this.summary,
    this.icon,
    this.colors,
  );
}

const cropInfos = [
  CropInfo(
      'قصب السكر',
      'محاصيل سكرية',
      'محصول معمّر',
      'متابعة الري والتسميد والحصاد والتوريد في جنوب المنيا.',
      Icons.grass,
      [Color(0xFF1B5E20), Color(0xFF66BB6A)]),
  CropInfo(
      'بنجر السكر',
      'محاصيل سكرية',
      'شتوي',
      'الزراعة والري والتسميد وموعد التقليع والتوريد.',
      Icons.eco,
      [Color(0xFF6A1B4D), Color(0xFFAD4778)]),
  CropInfo('القمح', 'حبوب', 'شتوي', 'مواعيد الزراعة والريات والتسميد والحصاد.',
      Icons.agriculture, [Color(0xFFB7791F), Color(0xFFF2C94C)]),
  CropInfo('الذرة', 'حبوب', 'صيفي', 'الخدمة والري والتسميد ومكافحة الآفات.',
      Icons.spa, [Color(0xFF2E7D32), Color(0xFFF9A825)]),
  CropInfo('البرسيم', 'أعلاف', 'شتوي', 'الحشات والري والتسميد وإنتاج التقاوي.',
      Icons.local_florist, [Color(0xFF00796B), Color(0xFF4DB6AC)]),
  CropInfo('البصل', 'خضروات', 'شتوي', 'الشتل والري والتسميد وعلاج الأعفان.',
      Icons.circle_outlined, [Color(0xFF7B4B2A), Color(0xFFD7A86E)]),
  CropInfo('الثوم', 'خضروات', 'شتوي', 'التقاوي والري والتسميد وموعد القلع.',
      Icons.spa_outlined, [Color(0xFF8E7CC3), Color(0xFFD9D2E9)]),
  CropInfo(
      'الطماطم',
      'خضروات',
      'عروات متعددة',
      'الشتل والري والتسميد والأمراض الشائعة.',
      Icons.local_pizza_outlined,
      [Color(0xFFB71C1C), Color(0xFFEF5350)]),
  CropInfo(
      'البطاطس',
      'خضروات',
      'شتوي وصيفي',
      'التقاوي والري والتسميد والندوة المتأخرة.',
      Icons.egg_outlined,
      [Color(0xFF8D6E63), Color(0xFFD7CCC8)]),
  CropInfo('الموالح', 'فاكهة', 'معمّرة', 'التقليم والري والتسميد والآفات.',
      Icons.brightness_5_outlined, [Color(0xFFEF6C00), Color(0xFFFFB74D)]),
];

class DiseaseInfo {
  final String name;
  final String crops;
  final String signs;
  final String prevention;
  final IconData icon;
  final List<Color> colors;

  const DiseaseInfo(
    this.name,
    this.crops,
    this.signs,
    this.prevention,
    this.icon,
    this.colors,
  );
}

const diseaseInfos = [
  DiseaseInfo(
      'البياض الدقيقي (Powdery Mildew)',
      'الطماطم والعنب والقرعيات',
      'مسحوق أبيض على سطح الورقة مع اصفرار وضعف النمو.',
      'التهوية، تجنب البلل الزائد، وإزالة الأوراق شديدة الإصابة.',
      Icons.cloud_outlined,
      [Color(0xFF546E7A), Color(0xFFB0BEC5)]),
  DiseaseInfo(
      'البياض الزغبي (Downy Mildew)',
      'البصل والعنب والقرعيات',
      'بقع صفراء أعلى الورقة ونمو زغبي أسفلها.',
      'تقليل الرطوبة، الري في الصباح، وتباعد النباتات.',
      Icons.water_drop_outlined,
      [Color(0xFF1565C0), Color(0xFF64B5F6)]),
  DiseaseInfo(
      'الندوة المتأخرة (Late Blight)',
      'البطاطس والطماطم',
      'بقع مائية داكنة سريعة الانتشار في الجو الرطب.',
      'تقاوي سليمة، صرف جيد، وفحص الحقل بعد المطر أو الندى.',
      Icons.thunderstorm_outlined,
      [Color(0xFF37474F), Color(0xFF78909C)]),
  DiseaseInfo(
      'العفن الأسود (الأنثراكنوز)',
      'المانجو والفاصوليا والقرعيات',
      'بقع غائرة داكنة على الأوراق والثمار.',
      'نظافة الحقل، تقليم الأجزاء المصابة، وتجنب الري العلوي.',
      Icons.bug_report_outlined,
      [Color(0xFF6D4C41), Color(0xFFA1887F)]),
  DiseaseInfo(
      'العفن الرمادي (Botrytis cinerea)',
      'العنب والفراولة والطماطم',
      'عفن رمادي قطني على الثمار والأزهار.',
      'التهوية، خفض الرطوبة، وإزالة الثمار المصابة.',
      Icons.grain,
      [Color(0xFF616161), Color(0xFFBDBDBD)]),
  DiseaseInfo(
      'العناكب الحمراء (Tetranychus urticae)',
      'القطن والخضروات والفاكهة',
      'نقط صفراء وخيوط دقيقة أسفل الورقة.',
      'فحص ظهر الورقة، تقليل الإجهاد، والحفاظ على الأعداء الحيوية.',
      Icons.pest_control_outlined,
      [Color(0xFFAD1457), Color(0xFFF06292)]),
];

class PlantInfo {
  final String name;
  final String category;
  final String season;
  final String summary;
  final String irrigation;
  final String fertilization;
  final String harvest;
  final String problems;
  final String prevention;
  final IconData icon;

  const PlantInfo(
    this.name,
    this.category,
    this.season,
    this.summary,
    this.irrigation,
    this.fertilization,
    this.harvest,
    this.problems,
    this.prevention,
    this.icon,
  );
}

const plantCategories = <String>[
  'محاصيل حقلية',
  'خضر',
  'فواكه',
  'نباتات زينة',
  'أعشاب عطرية وطبية',
  'حشائش',
];

// General advisory library for common plants in Egypt and Minya.
// Guidance is qualitative on purpose: exact quantities depend on soil
// analysis, variety, weather, and irrigation method.
const plantLibrary = <PlantInfo>[
  // محاصيل حقلية
  PlantInfo(
      'قصب السكر',
      'محاصيل حقلية',
      'معمّر، غرس ربيعي أو خريفي',
      'محصول سكري أساسي في جنوب المنيا، يحتاج موسم نمو طويل وحرارة وماء منتظم.',
      'ري منتظم دون تغريق، وتقليل الري تدريجيًا قبل الحصاد حتى لا تنخفض نسبة السكر.',
      'تسميد متوازن على دفعات حسب تحليل التربة، مع الاهتمام بالنيتروجين في النمو الخضري والبوتاسيوم قبل النضج.',
      'يُحصد عند اكتمال النضج وارتفاع السكر، ويُورَّد للمصنع أو العصارات سريعًا بعد القطع.',
      'الثاقبات، الحشرة القشرية، العفن الأحمر، والتفحم.',
      'تقاوي سليمة من مصدر موثوق، إزالة النباتات المصابة، وتدوير المحاصيل وعدم الإفراط في النيتروجين.',
      Icons.grass),
  PlantInfo(
      'بنجر السكر',
      'محاصيل حقلية',
      'شتوي',
      'محصول سكري شتوي مهم في المنيا، يتحمل قدرًا من الملوحة أكثر من محاصيل كثيرة.',
      'ري خفيف منتظم خاصة بعد الزراعة وعند تكوين الجذر، وتجنب العطش الشديد ثم الري الغزير.',
      'يحتاج بوتاسيوم وعناصر صغرى حسب التحليل، والإفراط في النيتروجين يقلل جودة السكر.',
      'يُقلع عند اصفرار الأوراق الخارجية واكتمال حجم الجذر، حسب موعد التوريد المتفق عليه.',
      'دودة ورق القطن، المن، البياض الدقيقي، وأعفان الجذور.',
      'زراعة في الموعد المناسب، خفّ الشتلات، صرف جيد، وفحص الأوراق أولًا بأول.',
      Icons.eco),
  PlantInfo(
      'القمح',
      'محاصيل حقلية',
      'شتوي',
      'محصول الحبوب الشتوي الأول، ينجح في الأراضي الطينية والصفراء جيدة الصرف.',
      'ريات منتظمة في مراحل التفريع وطرد السنابل وامتلاء الحبوب، وتجنب الري وقت الرياح الشديدة حتى لا يرقد.',
      'نيتروجين على دفعات مع الريات الأولى، وفوسفور عند الزراعة حسب تحليل التربة.',
      'يُحصد عند اصفرار النبات وجفاف الحبوب وصلابتها.',
      'الأصداء، التفحم، المن، والحشائش.',
      'تقاوي معاملة ومعتمدة، زراعة في الموعد، ومكافحة الحشائش مبكرًا.',
      Icons.agriculture),
  PlantInfo(
      'الذرة الشامية',
      'محاصيل حقلية',
      'صيفي',
      'محصول صيفي للحبوب والسيلاج، سريع النمو ومحب للحرارة والشمس.',
      'ري منتظم خاصة عند التزهير وامتلاء الكيزان، فالعطش وقت التلقيح يقلل المحصول بشدة.',
      'نيتروجين على دفعات قبل الري، مع فوسفور وبوتاسيوم حسب التحليل.',
      'للحبوب عند جفاف الكوز وصلابة الحبوب، وللسيلاج قبل اكتمال الجفاف.',
      'دودة الحشد الخريفية، ثاقبة الساق، والمن.',
      'فحص قلب النبات مبكرًا، زراعة مبكرة قدر الإمكان، وإزالة النباتات شديدة الإصابة.',
      Icons.spa),
  PlantInfo(
      'البرسيم المصري',
      'محاصيل حقلية',
      'شتوي',
      'محصول علف أخضر أساسي، يثبّت النيتروجين في التربة ويحسّنها للمحصول التالي.',
      'ري بعد كل حشة بانتظام، وتجنب التغريق حتى لا تعفن الجذور.',
      'فوسفور عند الزراعة، ولا يحتاج نيتروجينًا كثيرًا لأنه بقولي.',
      'يُحش عند بداية التزهير للحصول على علف جيد، ويترك جزء لإنتاج التقاوي عند الحاجة.',
      'دودة ورق القطن، المن، والبياض الدقيقي.',
      'حش في الموعد، صرف جيد، وعدم ترك الحشائش تنافسه في البداية.',
      Icons.local_florist),
  PlantInfo(
      'القطن',
      'محاصيل حقلية',
      'صيفي',
      'محصول ألياف صيفي يحتاج موسمًا طويلًا وشمسًا قوية وخدمة دقيقة.',
      'ري منتظم دون إفراط، فالماء الزائد يشجع النمو الخضري على حساب اللوز.',
      'تسميد متوازن على دفعات، وتجنب النيتروجين الزائد آخر الموسم.',
      'يُجنى على دفعات عند تفتح اللوز وجفافه.',
      'دودة اللوز، دودة ورق القطن، المن، والعناكب.',
      'مصائد وفحص دوري، إزالة اللوز المصاب، وعدم التأخر في الجني.',
      Icons.cloud_outlined),
  PlantInfo(
      'الأرز',
      'محاصيل حقلية',
      'صيفي',
      'محصول صيفي يحتاج ماء كثيرًا، وزراعته مقيدة بمناطق ومساحات محددة.',
      'غمر أو ري متقارب حسب الطريقة المعتمدة في المنطقة، مع صرف قبل الحصاد.',
      'نيتروجين على دفعات، والاهتمام بالزنك في الأراضي التي يظهر فيها نقصه.',
      'يُحصد عند اصفرار معظم السنابل وامتلاء الحبوب.',
      'اللفحة، ثاقبة الساق، والحشائش المائية.',
      'شتلات سليمة، تسوية جيدة للأرض، وعدم الإفراط في النيتروجين.',
      Icons.water_drop_outlined),
  PlantInfo(
      'الفول البلدي',
      'محاصيل حقلية',
      'شتوي',
      'محصول بقولي شتوي للغذاء، يفيد التربة بتثبيت النيتروجين.',
      'ري خفيف منتظم، وتجنب التغريق خاصة وقت التزهير.',
      'فوسفور وبوتاسيوم حسب التحليل، ونيتروجين قليل عند الحاجة فقط.',
      'يُحصد أخضر للاستهلاك أو جافًا عند اسوداد القرون وجفافها.',
      'المن الأسود، التبقع البني، والصدأ، والهالوك.',
      'تقاوي نظيفة، زراعة مبكرة، وإزالة نباتات الهالوك قبل تكوين بذورها.',
      Icons.eco_outlined),
  PlantInfo(
      'العدس',
      'محاصيل حقلية',
      'شتوي',
      'بقول شتوي قصير الموسم نسبيًا، يناسب الأراضي الخفيفة والمتوسطة.',
      'ريات خفيفة متباعدة، فهو حساس لزيادة الماء.',
      'فوسفور عند الزراعة غالبًا، حسب تحليل التربة.',
      'يُحصد عند اصفرار القرون وقبل تفتحها وفقد البذور.',
      'الذبول، أعفان الجذور، والمن.',
      'صرف جيد، دورة زراعية، وعدم تكراره في نفس الأرض كل عام.',
      Icons.grain),
  PlantInfo(
      'الفول السوداني',
      'محاصيل حقلية',
      'صيفي',
      'محصول زيتي صيفي يفضل التربة الرملية الخفيفة حتى تتكون القرون تحت الأرض.',
      'ري منتظم خاصة وقت التزهير وتكوين القرون، وتقليله قرب الحصاد.',
      'يحتاج كالسيوم في منطقة القرون وبوتاسيوم حسب التحليل.',
      'يُقلع عند اصفرار الأوراق ونضج القرون وتلون قشرتها الداخلية.',
      'تبقع الأوراق، أعفان القرون، والعناكب.',
      'تربة خفيفة جيدة الصرف، دورة زراعية، وتجفيف المحصول جيدًا بعد القلع.',
      Icons.egg_outlined),
  PlantInfo(
      'السمسم',
      'محاصيل حقلية',
      'صيفي',
      'محصول زيتي صيفي يتحمل الحرارة والجفاف النسبي.',
      'ري خفيف متباعد، فالإفراط في الماء يضره.',
      'تسميد معتدل حسب التحليل، دون إفراط في النيتروجين.',
      'يُحصد عند اصفرار القرون السفلية وقبل تفتحها وفقد البذور.',
      'ذبول الفيوزاريوم، المن، ودودة القرون.',
      'تقاوي سليمة، صرف جيد، وحصاد في الموعد المناسب.',
      Icons.spa_outlined),
  PlantInfo(
      'دوار الشمس',
      'محاصيل حقلية',
      'صيفي',
      'محصول زيتي صيفي سريع النمو، أزهاره تجذب النحل.',
      'ري منتظم خاصة عند تكوين القرص وامتلاء البذور.',
      'نيتروجين وبوتاسيوم متوازنان، والاهتمام بالبورون عند ظهور نقصه.',
      'يُحصد عند اصفرار ظهر القرص وجفاف البذور.',
      'البياض الزغبي، عفن القرص، والطيور.',
      'زراعة في موعد مناسب، تباعد كافٍ، وحماية الأقراص الناضجة من الطيور.',
      Icons.wb_sunny_outlined),
  PlantInfo(
      'الشعير',
      'محاصيل حقلية',
      'شتوي',
      'حبوب شتوية تتحمل الملوحة والجفاف أكثر من القمح، للغذاء والعلف.',
      'ريات أقل من القمح عادة، مع انتظام في المراحل الحساسة.',
      'تسميد معتدل حسب الغرض وتحليل التربة.',
      'يُحصد عند اصفرار النبات وصلابة الحبوب.',
      'الأصداء، التفحم، والمن.',
      'تقاوي معتمدة وزراعة في الموعد ومكافحة الحشائش مبكرًا.',
      Icons.grass_outlined),
  // خضر
  PlantInfo(
      'الطماطم',
      'خضر',
      'عروات متعددة',
      'من أهم الخضر، تزرع بالشتل في عروات متعددة حسب المنطقة والصنف.',
      'ري منتظم دون تذبذب شديد حتى لا تتشقق الثمار أو يظهر عفن الطرف الزهري.',
      'تسميد متوازن، وكالسيوم وبوتاسيوم مهمان لجودة الثمرة.',
      'تُقطف عند بدء التلوين أو اكتماله حسب التسويق.',
      'الندوة المبكرة والمتأخرة، الذبول، حفار الطماطم، والذبابة البيضاء.',
      'شتلات سليمة، تهوية وتباعد، ري أرضي لا علوي، وفحص ظهر الورقة.',
      Icons.circle),
  PlantInfo(
      'البطاطس',
      'خضر',
      'شتوي وصيفي',
      'محصول درني مهم، نجاحه يبدأ من تقاوي سليمة معتمدة.',
      'ري منتظم خاصة عند تكوين الدرنات، وتقليله قبل الحصاد.',
      'بوتاسيوم مهم لحجم الدرنات وجودتها، مع نيتروجين وفوسفور حسب التحليل.',
      'تُقلع عند اصفرار المجموع الخضري واكتمال قشرة الدرنة.',
      'الندوة المتأخرة، الجرب، ودودة درنات البطاطس.',
      'تقاوي معتمدة، دورة زراعية، وتغطية الدرنات بالتربة حتى لا تخضر.',
      Icons.egg_outlined),
  PlantInfo(
      'البصل',
      'خضر',
      'شتوي',
      'يزرع بالشتل أو البذرة، ويحتاج نهارًا طويلًا لتكوين الأبصال حسب الصنف.',
      'ري منتظم في النمو، ويُمنع أو يقلل قبل القلع حتى تجف الأبصال.',
      'نيتروجين على دفعات مبكرة، وبوتاسيوم لتحسين الحجم والتخزين.',
      'يُقلع عند رقاد العرش وجفاف العنق، ثم يُجفف في الظل والهواء.',
      'البياض الزغبي، التربس، وأعفان الأبصال.',
      'شتلات سليمة، تهوية، وعدم الإفراط في النيتروجين آخر الموسم.',
      Icons.circle_outlined),
  PlantInfo(
      'الثوم',
      'خضر',
      'شتوي',
      'يزرع بالفصوص، ويفضل الجو البارد في بدايته ثم الدفء عند النضج.',
      'ري منتظم خفيف، ويقلل قبل القلع حتى لا تتعفن الرؤوس.',
      'تسميد متوازن، والكبريت عنصر مهم له حسب تحليل التربة.',
      'يُقلع عند اصفرار الأوراق السفلية، ويجفف بعرشه في مكان مظلل مهوى.',
      'الصدأ، البياض الزغبي، وأعفان الجذور.',
      'فصوص سليمة كبيرة، دورة زراعية، وصرف جيد.',
      Icons.spa_outlined),
  PlantInfo(
      'الخيار',
      'خضر',
      'صيفي وعروات محمية',
      'خضار سريع النمو محب للدفء، يزرع مكشوفًا أو تحت صوب وأنفاق.',
      'ري متقارب منتظم، فالعطش يسبب مرارة وتشوه الثمار.',
      'تسميد متوازن متكرر بكميات صغيرة، خاصة مع الري بالتنقيط.',
      'يُقطف صغيرًا ومتكررًا حتى يستمر الإنتاج.',
      'البياض الدقيقي والزغبي، المن، والذبابة البيضاء.',
      'تهوية جيدة، إزالة الأوراق المصابة، وعدم بلل الأوراق مساءً.',
      Icons.eco_outlined),
  PlantInfo(
      'الكوسة',
      'خضر',
      'صيفي وربيعي',
      'خضار سريع الإنتاج، أزهاره وثماره حساسة للبرد.',
      'ري منتظم دون تغريق حول الساق.',
      'تسميد متوازن، والاهتمام بالكالسيوم والبورون عند ظهور تشوهات.',
      'تُقطف صغيرة طرية وبشكل متكرر.',
      'البياض الدقيقي، فيروسات الاصفرار، والذبابة البيضاء.',
      'مكافحة الحشرات الناقلة مبكرًا، وإزالة النباتات المصابة بالفيروس.',
      Icons.eco),
  PlantInfo(
      'الباذنجان',
      'خضر',
      'صيفي وعروات متعددة',
      'خضار محب للحرارة وطويل الموسم نسبيًا، يزرع بالشتل.',
      'ري منتظم، وتجنب تعطيشه وقت التزهير والعقد.',
      'تسميد متوازن على دفعات طوال الموسم.',
      'يُقطف عند اكتمال الحجم ولمعان القشرة وقبل تصلب البذور.',
      'الذبول، العناكب، حفار الساق والثمرة.',
      'شتلات سليمة، دورة زراعية، وجمع الثمار المصابة وإتلافها.',
      Icons.circle),
  PlantInfo(
      'الفلفل',
      'خضر',
      'صيفي وعروات محمية',
      'يشمل الفلفل الحلو والحار، حساس للبرد والصقيع.',
      'ري منتظم معتدل، فزيادة الماء تسبب أعفان الجذور.',
      'بوتاسيوم وكالسيوم مهمان لجودة الثمرة وسمك جدارها.',
      'يُقطف أخضر أو ملونًا حسب الصنف والسوق.',
      'الذبول، عفن الطرف الزهري، التربس، والمن.',
      'صرف جيد، كالسيوم كافٍ، وفحص الأزهار والثمار الصغيرة.',
      Icons.local_fire_department_outlined),
  PlantInfo(
      'الفاصوليا',
      'خضر',
      'ربيعي وخريفي',
      'بقول خضري حساس للبرد والحرارة الشديدة وقت التزهير.',
      'ري خفيف منتظم، وتجنب الري العلوي وقت التزهير.',
      'فوسفور وبوتاسيوم، ونيتروجين قليل لأنها بقولية.',
      'تُقطف القرون طرية قبل امتلاء البذور، أو جافة للبذور.',
      'الصدأ، العفن الأسود، والعناكب.',
      'بذور سليمة، تهوية، وعدم العمل في الحقل والأوراق مبللة.',
      Icons.eco_outlined),
  PlantInfo(
      'البسلة',
      'خضر',
      'شتوي',
      'خضار بقولي شتوي، يفضل الجو المعتدل البارد.',
      'ري خفيف منتظم خاصة وقت التزهير وامتلاء القرون.',
      'فوسفور وبوتاسيوم حسب التحليل.',
      'تُقطف القرون عند امتلائها وقبل قساوة البذور.',
      'البياض الدقيقي، الذبول، والمن.',
      'زراعة في الموعد، تهوية، ودعامات للأصناف الطويلة.',
      Icons.grain),
  PlantInfo(
      'الجزر',
      'خضر',
      'شتوي',
      'خضار جذري يحتاج تربة خفيفة عميقة خالية من الأحجار حتى يستقيم الجذر.',
      'ري منتظم خفيف، فالتذبذب يسبب تشقق الجذور.',
      'بوتاسيوم مهم، والإفراط في النيتروجين يشوه الجذور.',
      'يُقلع عند وصول الجذر للحجم واللون المناسبين للصنف.',
      'البياض الدقيقي، أعفان الجذور، وذبابة الجزر.',
      'تربة مفككة، خفّ النباتات، ودورة زراعية.',
      Icons.eco),
  PlantInfo(
      'الخس',
      'خضر',
      'شتوي',
      'خضار ورقي سريع، يفضل الجو المعتدل ويتأثر بالحرارة.',
      'ري خفيف متقارب دون تغريق قلب النبات.',
      'نيتروجين معتدل لنمو الأوراق، وكالسيوم لمنع احتراق الحواف.',
      'يُحصد عند اكتمال الرأس أو الأوراق وقبل الإزهار والمرارة.',
      'أعفان القلب، البياض الزغبي، والمن.',
      'تهوية، ري صباحي، وعدم زراعته متتاليًا في نفس المكان.',
      Icons.local_florist_outlined),
  PlantInfo(
      'الكرنب',
      'خضر',
      'شتوي',
      'خضار ورقي كبير الرأس، يحتاج تربة خصبة وماء منتظمًا.',
      'ري منتظم خاصة عند تكوين الرأس.',
      'نيتروجين وبوتاسيوم على دفعات حسب التحليل.',
      'يُحصد عند صلابة الرأس واكتمال حجمها.',
      'دودة ورق الكرنب، المن، والعفن الطري.',
      'فحص ظهر الورقة، شبك أو تغطية عند الحاجة، ونظافة الحقل.',
      Icons.circle_outlined),
  PlantInfo(
      'البامية',
      'خضر',
      'صيفي',
      'خضار صيفي محب للحرارة، ثماره سريعة النمو.',
      'ري منتظم، وتقليله نسبيًا عند بدء الإثمار حتى لا يزيد النمو الخضري.',
      'تسميد متوازن معتدل.',
      'تُقطف القرون صغيرة طرية كل يومين تقريبًا في ذروة الإنتاج.',
      'البياض الدقيقي، المن، ودودة اللوز الشوكية.',
      'جمع متكرر، إزالة القرون المصابة، وتهوية النباتات.',
      Icons.eco_outlined),
  PlantInfo(
      'الملوخية',
      'خضر',
      'صيفي',
      'خضار ورقي صيفي سريع، يزرع على دفعات متتالية.',
      'ري متقارب خفيف للحفاظ على طراوة الأوراق.',
      'نيتروجين معتدل بعد كل حشة حسب حالة النبات.',
      'تُحش الأوراق والفروع الطرية قبل الإزهار وخشونة الساق.',
      'المن، البياض الدقيقي، وأعفان الجذور.',
      'بذور نظيفة، صرف جيد، وحش في الموعد.',
      Icons.grass_outlined),
  // فواكه
  PlantInfo(
      'الموالح',
      'فواكه',
      'أشجار معمّرة',
      'تشمل البرتقال واليوسفي والليمون، من أهم أشجار الفاكهة في مصر.',
      'ري منتظم حسب العمر والتربة، وتجنب العطش وقت التزهير والعقد.',
      'تسميد متوازن على دفعات، والاهتمام بالعناصر الصغرى عند ظهور اصفرار.',
      'تُقطف عند اكتمال اللون والطعم حسب الصنف، دون شد الثمرة بعنف.',
      'المن، الذبابة البيضاء، الحشرات القشرية، وذبابة الفاكهة.',
      'تقليم للتهوية، جمع الثمار المتساقطة، ومصائد لذبابة الفاكهة.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'المانجو',
      'فواكه',
      'أشجار معمّرة',
      'شجرة فاكهة استوائية محبة للدفء، حساسة للصقيع خاصة وهي صغيرة.',
      'ري منتظم في النمو والإثمار، وتقليله قبل التزهير حسب إرشاد المنطقة.',
      'تسميد متوازن بعد الحصاد وخلال النمو، دون إفراط في النيتروجين وقت التزهير.',
      'تُقطف عند اكتمال الحجم وتغير لون القشرة واللب حسب الصنف.',
      'البياض الدقيقي على الشماريخ، العفن الأسود، وذبابة الفاكهة.',
      'تقليم وتهوية، إزالة الشماريخ المصابة، وجمع الثمار المتساقطة.',
      Icons.eco),
  PlantInfo(
      'العنب',
      'فواكه',
      'متساقط الأوراق',
      'كرمة متسلقة تحتاج تقليمًا سنويًا وتدعيمًا جيدًا.',
      'ري منتظم وقت النمو ونمو الحبات، وتقليله عند النضج.',
      'بوتاسيوم مهم للسكر واللون، مع تسميد متوازن حسب التحليل.',
      'يُقطف عند اكتمال السكر واللون والطعم، فهو لا ينضج بعد القطف.',
      'البياض الدقيقي والزغبي، العفن الرمادي، ودودة ثمار العنب.',
      'تقليم وتهوية العناقيد، إزالة الأوراق حولها باعتدال، ونظافة الكرم.',
      Icons.grain),
  PlantInfo(
      'الرمان',
      'فواكه',
      'أشجار معمّرة',
      'شجرة تتحمل الحرارة والجفاف النسبي، ثمارها غنية ومطلوبة.',
      'ري منتظم خاصة وقت نمو الثمرة، فتذبذب الماء يسبب تشققها.',
      'تسميد متوازن، وبوتاسيوم وكالسيوم لجودة الثمرة.',
      'يُقطف عند اكتمال اللون وصوت الثمرة المعدني عند النقر الخفيف.',
      'دودة ثمار الرمان، المن، وتشقق الثمار.',
      'تكييس الثمار عند الإمكان، جمع المصاب والمتساقط، وري منتظم.',
      Icons.circle),
  PlantInfo(
      'التين',
      'فواكه',
      'أشجار معمّرة',
      'شجرة تتحمل الحرارة، ثمارها سريعة التلف بعد النضج.',
      'ري معتدل منتظم، فالإفراط يقلل حلاوة الثمرة.',
      'تسميد معتدل متوازن حسب عمر الشجرة وتحليل التربة.',
      'يُقطف ناضجًا طريًا على دفعات متقاربة.',
      'ذبابة الفاكهة، الحشرات القشرية، وأعفان الثمار.',
      'جمع الثمار الناضجة والمتساقطة أولًا بأول، وتقليم للتهوية.',
      Icons.eco_outlined),
  PlantInfo(
      'الزيتون',
      'فواكه',
      'أشجار معمّرة',
      'شجرة معمّرة تتحمل الجفاف والملوحة النسبية، للزيت والتخليل.',
      'ري تكميلي منتظم خاصة وقت التزهير ونمو الثمرة، رغم تحمله للعطش.',
      'تسميد متوازن، والبورون مهم عند ظهور نقصه على الأوراق والثمار.',
      'للتخليل قبل اكتمال السواد، وللزيت عند بدء تلون معظم الثمار.',
      'ذبابة ثمار الزيتون، عين الطاووس، وحفار الساق.',
      'مصائد للذبابة، تقليم للتهوية، وجمع الثمار المتساقطة.',
      Icons.eco),
  PlantInfo(
      'نخيل البلح',
      'فواكه',
      'أشجار معمّرة',
      'شجرة الواحات والوادي، تحتاج تلقيحًا يدويًا وخدمة للعذوق.',
      'ري منتظم عميق حسب التربة والعمر، وتقليله عند نضج الثمار.',
      'تسميد عضوي ومعدني متوازن سنويًا حسب التحليل.',
      'يُجنى عند اكتمال النضج حسب الصنف: بسر أو رطب أو تمر.',
      'سوسة النخيل الحمراء، الحشرة القشرية، وعفن الثمار.',
      'فحص جذوع النخيل دوريًا، تنظيف التاج، وعدم جرح الجذع، والإبلاغ عن أي اشتباه بالسوسة.',
      Icons.park_outlined),
  PlantInfo(
      'الموز',
      'فواكه',
      'معمّر عشبي',
      'نبات كبير الأوراق محب للدفء والماء، حساس للرياح والبرد.',
      'ري متقارب منتظم، فهو من أكثر الفاكهة احتياجًا للماء.',
      'تسميد متكرر متوازن، والبوتاسيوم مهم جدًا لحجم السباطة.',
      'تُقطع السباطة عند اكتمال امتلاء الأصابع وقبل اصفرارها على النبات.',
      'الذبول، النيماتودا، والمن الناقل للفيروسات.',
      'خلفات سليمة، مصدات رياح، وإزالة الأوراق الجافة والمصابة.',
      Icons.spa),
  PlantInfo(
      'الجوافة',
      'فواكه',
      'أشجار معمّرة',
      'شجرة سريعة الإثمار نسبيًا، ثمارها غنية بفيتامين ج.',
      'ري منتظم خاصة وقت نمو الثمرة.',
      'تسميد متوازن على دفعات حسب العمر والتحليل.',
      'تُقطف عند تغير اللون للأصفر المخضر وبدء الليونة.',
      'ذبابة الفاكهة، المن، والحشرات القشرية.',
      'تكييس الثمار، جمع المتساقط، وتقليم للتهوية.',
      Icons.circle_outlined),
  PlantInfo(
      'الخوخ',
      'فواكه',
      'متساقط الأوراق',
      'شجرة تحتاج ساعات برودة شتوية تختلف حسب الصنف.',
      'ري منتظم وقت نمو الثمرة، وتجنب التغريق حول الجذع.',
      'تسميد متوازن، وحديد عند ظهور اصفرار في الأراضي الجيرية.',
      'يُقطف عند اكتمال اللون والرائحة وقبل الليونة الزائدة.',
      'ذبابة الفاكهة، المن، والعفن البني.',
      'خفّ الثمار، جمع المتساقط، وتقليم سنوي منتظم.',
      Icons.eco_outlined),
  PlantInfo(
      'المشمش',
      'فواكه',
      'متساقط الأوراق',
      'شجرة مبكرة التزهير، أزهارها حساسة للصقيع الربيعي.',
      'ري منتظم في الربيع والصيف حتى الحصاد.',
      'تسميد متوازن معتدل حسب التحليل.',
      'يُقطف عند اكتمال اللون والطعم، فهو سريع التلف.',
      'المن، ذبابة الفاكهة، والعفن البني.',
      'تقليم للتهوية، جمع الثمار المصابة، وحماية الأزهار من الصقيع قدر الإمكان.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'الكمثرى',
      'فواكه',
      'متساقط الأوراق',
      'شجرة تحتاج تقليمًا وتدريبًا جيدًا، أصنافها تختلف في احتياج البرودة.',
      'ري منتظم خاصة وقت نمو الثمرة.',
      'تسميد متوازن، وكالسيوم لجودة الثمرة وتخزينها.',
      'تُقطف قبل اكتمال الليونة ثم تنضج بعد القطف.',
      'اللفحة النارية، المن، ودودة الثمار.',
      'تقليم الأفرع المصابة وحرقها بعيدًا، وتعقيم أدوات التقليم.',
      Icons.eco),
  PlantInfo(
      'الفراولة',
      'فواكه',
      'شتوي',
      'نبات عشبي يزرع بالشتلات، ثماره حساسة وسريعة التلف.',
      'ري خفيف منتظم، ويفضل التنقيط وتغطية التربة حتى لا تلامس الثمار التراب.',
      'تسميد متوازن متكرر، وبوتاسيوم وكالسيوم لجودة الثمرة.',
      'تُقطف حمراء ناضجة على دفعات متقاربة صباحًا.',
      'العفن الرمادي، العناكب، والمن.',
      'شتلات سليمة، تهوية، إزالة الثمار المصابة، وتغطية المصاطب.',
      Icons.local_florist_outlined),
  // نباتات زينة
  PlantInfo(
      'الورد البلدي',
      'نباتات زينة',
      'معمّر مزهر',
      'شجيرة مزهرة محبة للشمس، تزهر على دفعات مع التقليم والتسميد.',
      'ري عند جفاف سطح التربة، على قاعدة النبات لا على الأوراق.',
      'سماد متوازن في موسم النمو، وتقليل التسميد في الشتاء.',
      'تُقطف الأزهار صباحًا، ويُقلم النبات بعد موجات الإزهار.',
      'البياض الدقيقي، المن، والعناكب، والبقعة السوداء.',
      'شمس وتهوية، إزالة الأوراق المصابة، وري صباحي أرضي.',
      Icons.local_florist),
  PlantInfo(
      'الياسمين',
      'نباتات زينة',
      'معمّر مزهر',
      'شجيرة أو متسلق عطري الأزهار، يحب الشمس والدفء.',
      'ري منتظم معتدل، وتقليله في الشتاء.',
      'سماد متوازن خفيف في الربيع والصيف.',
      'يُقلم بعد الإزهار لتشجيع نموات جديدة مزهرة.',
      'المن، الذبابة البيضاء، والعناكب.',
      'تهوية وشمس، وفحص ظهر الورقة، وغسل النبات بالماء عند الإصابة الخفيفة.',
      Icons.local_florist_outlined),
  PlantInfo(
      'الفل',
      'نباتات زينة',
      'معمّر مزهر',
      'شجيرة صغيرة عطرية الأزهار البيضاء، محبة للدفء.',
      'ري منتظم دون تغريق، فجذوره حساسة لزيادة الماء.',
      'سماد متوازن خفيف في موسم النمو، وحديد عند اصفرار الأوراق.',
      'يُقلم تقليمًا خفيفًا بعد الإزهار.',
      'المن، العناكب، واصفرار نقص الحديد.',
      'شمس صباحية وظل خفيف ظهرًا في الحر الشديد، وصرف جيد.',
      Icons.local_florist_outlined),
  PlantInfo(
      'الجهنمية',
      'نباتات زينة',
      'متسلق معمّر',
      'متسلق قوي ملون القنابات، يتحمل الحرارة والجفاف بعد تأسيسه.',
      'ري متباعد، فالعطش النسبي يشجع الإزهار على حساب الأوراق.',
      'تسميد خفيف، والإفراط في النيتروجين يقلل الإزهار.',
      'تُقلم بعد موجة الإزهار وتُوجَّه على سور أو تعريشة.',
      'المن والعناكب أحيانًا، وأعفان الجذور مع زيادة الماء.',
      'شمس كاملة، صرف ممتاز، وري عند الحاجة فقط.',
      Icons.local_florist),
  PlantInfo(
      'الهيبسكس',
      'نباتات زينة',
      'شجيرة معمّرة',
      'شجيرة مزهرة كبيرة الأزهار، تحب الشمس والدفء.',
      'ري منتظم في الصيف، وتقليله في الشتاء.',
      'سماد متوازن خفيف في موسم النمو.',
      'تقليم خفيف في آخر الشتاء لتشجيع التفرع والإزهار.',
      'المن، الذبابة البيضاء، والعناكب.',
      'فحص البراعم وظهر الورقة، وتهوية جيدة.',
      Icons.local_florist_outlined),
  PlantInfo(
      'البوتس',
      'نباتات زينة',
      'نبات داخلي',
      'نبات داخلي متسلق سهل العناية، يتحمل الإضاءة المتوسطة.',
      'ري عند جفاف الجزء العلوي من التربة، دون ترك ماء راكد في الصحن.',
      'سماد سائل خفيف في الربيع والصيف فقط.',
      'تُقص الأطراف الطويلة وتُجذَّر العقل في الماء أو التربة.',
      'أعفان الجذور من زيادة الري، والعناكب في الجو الجاف.',
      'إضاءة ساطعة غير مباشرة، وصرف جيد، ومسح الأوراق من الغبار.',
      Icons.eco_outlined),
  PlantInfo(
      'فيكس بنجامين',
      'نباتات زينة',
      'شجيرة داخلية وخارجية',
      'شجيرة زينة كثيفة الأوراق، تتأثر بتغيير المكان والتيارات الهوائية.',
      'ري معتدل منتظم، وتجنب التذبذب الشديد بين العطش والتغريق.',
      'سماد متوازن خفيف في موسم النمو.',
      'تقليم خفيف للحفاظ على الشكل، وتثبيت مكانه قدر الإمكان.',
      'تساقط الأوراق من تغير البيئة، والعناكب والحشرات القشرية.',
      'إضاءة ساطعة غير مباشرة، وبعد عن التكييف المباشر.',
      Icons.park_outlined),
  PlantInfo(
      'جلد النمر (سانسيفيريا)',
      'نباتات زينة',
      'نبات داخلي',
      'نبات عصاري قوي يتحمل قلة الماء والإضاءة الضعيفة نسبيًا.',
      'ري قليل متباعد، ولا يُروى إلا بعد جفاف التربة تمامًا.',
      'تسميد نادر خفيف في الربيع والصيف.',
      'يُكاثر بتقسيم الخلفات من القاعدة.',
      'عفن الجذور والقاعدة من زيادة الري.',
      'تربة خفيفة سريعة الصرف، وأصيص بفتحات تصريف.',
      Icons.grass_outlined),
  PlantInfo(
      'الصبار',
      'نباتات زينة',
      'نبات عصاري',
      'نباتات عصارية متنوعة تتحمل الشمس وقلة الماء.',
      'ري قليل جدًا، ويقلل أكثر في الشتاء.',
      'تسميد نادر خفيف في موسم النمو.',
      'يُكاثر بالخلفات أو العقل بعد تجفيف موضع القطع.',
      'عفن القاعدة من زيادة الماء، والبق الدقيقي.',
      'شمس قوية، تربة رملية سريعة الصرف، وحذر من الأشواك عند التعامل.',
      Icons.eco_outlined),
  PlantInfo(
      'الأرولا (الكريزانتيم)',
      'نباتات زينة',
      'مزهر موسمي',
      'نبات مزهر خريفي غالبًا، ألوانه كثيرة ويزرع في أصص وأحواض.',
      'ري منتظم على القاعدة، دون بلل الأزهار والأوراق مساءً.',
      'سماد متوازن في النمو، وبوتاسيوم عند تكوين البراعم.',
      'إزالة الأزهار الذابلة تشجع استمرار الإزهار.',
      'المن، العناكب، والبياض الدقيقي.',
      'شمس وتهوية، وتباعد النباتات، وري صباحي.',
      Icons.local_florist),
  PlantInfo(
      'الريحان للزينة',
      'نباتات زينة',
      'حولي صيفي',
      'نبات عطري يزرع للزينة والرائحة، وأيضًا للاستخدام الغذائي.',
      'ري منتظم خفيف، فهو يذبل سريعًا عند العطش.',
      'سماد خفيف متوازن، وقطف القمم يشجع التفرع.',
      'قطف الأوراق والقمم باستمرار وقبل الإزهار الكامل.',
      'البياض الزغبي، المن، وذبابة الأوراق.',
      'شمس جيدة، تهوية، وعدم بلل الأوراق ليلًا.',
      Icons.spa_outlined),
  PlantInfo(
      'النعناع للزينة',
      'نباتات زينة',
      'معمّر عشبي',
      'نبات عطري سريع الانتشار، يفضل زراعته في أصيص حتى لا يغزو الحوض.',
      'ري متقارب، فهو محب للرطوبة.',
      'سماد خفيف بعد القص.',
      'قص الفروع الطرية باستمرار، وتجديد النبات عند تفرع سيقانه وقلة أوراقه.',
      'الصدأ، المن، والعناكب.',
      'تهوية، قص الأجزاء المصابة، وعدم ترك التربة تجف تمامًا.',
      Icons.spa),
  // أعشاب
  PlantInfo(
      'النعناع',
      'أعشاب عطرية وطبية',
      'معمّر عشبي',
      'عشب عطري سريع النمو، يزرع في أحواض وأصص.',
      'ري متقارب منتظم دون تغريق.',
      'سماد خفيف بعد كل قص.',
      'يُقص عند اكتمال النمو وقبل الإزهار لرائحة أقوى.',
      'الصدأ والمن والعناكب.',
      'تهوية وقص المصاب، وتجديد الزراعة عند ضعف النمو.',
      Icons.spa),
  PlantInfo(
      'الريحان',
      'أعشاب عطرية وطبية',
      'حولي صيفي',
      'عشب عطري صيفي، أوراقه تستخدم طازجة ومجففة.',
      'ري منتظم خفيف صباحًا.',
      'سماد متوازن خفيف.',
      'قطف القمم والأوراق باستمرار وقبل الإزهار.',
      'البياض الزغبي والمن.',
      'شمس وتهوية وري أرضي.',
      Icons.spa_outlined),
  PlantInfo(
      'الزعتر',
      'أعشاب عطرية وطبية',
      'معمّر عشبي',
      'عشب عطري يتحمل الجفاف والتربة الفقيرة نسبيًا.',
      'ري متباعد، فزيادة الماء تضره.',
      'تسميد خفيف جدًا عند الحاجة.',
      'قص الأطراف الخضراء قبل الإزهار الكامل.',
      'أعفان الجذور من زيادة الري.',
      'تربة خفيفة سريعة الصرف وشمس كاملة.',
      Icons.eco_outlined),
  PlantInfo(
      'الروزماري (إكليل الجبل)',
      'أعشاب عطرية وطبية',
      'شجيرة معمّرة',
      'شجيرة عطرية تتحمل الجفاف بعد تأسيسها.',
      'ري متباعد، وتجنب التغريق.',
      'تسميد خفيف في الربيع.',
      'قص الأطراف بانتظام للحفاظ على الشكل وتشجيع النمو.',
      'البياض الدقيقي في الرطوبة والتهوية الضعيفة.',
      'شمس وتهوية وصرف ممتاز.',
      Icons.grass_outlined),
  PlantInfo(
      'الكمون',
      'أعشاب عطرية وطبية',
      'شتوي',
      'محصول بذور عطرية شتوي، حساس لزيادة الرطوبة.',
      'ري خفيف متباعد، وتجنب الري وقت الإزهار في الجو الرطب.',
      'تسميد معتدل حسب التحليل.',
      'يُحصد عند اصفرار النبات وقبل تناثر البذور.',
      'الذبول والبياض الدقيقي والمن.',
      'صرف جيد ودورة زراعية وبذور نظيفة.',
      Icons.grain),
  PlantInfo(
      'الكزبرة',
      'أعشاب عطرية وطبية',
      'شتوي',
      'تزرع للأوراق الخضراء أو للبذور الجافة.',
      'ري خفيف منتظم.',
      'سماد خفيف متوازن.',
      'للأوراق تُحش خضراء، وللبذور تُترك حتى تجف النورات.',
      'البياض الدقيقي والمن.',
      'زراعة على دفعات وتهوية جيدة.',
      Icons.eco_outlined),
  PlantInfo(
      'الشبت',
      'أعشاب عطرية وطبية',
      'شتوي وربيعي',
      'عشب ورقي سريع، أوراقه وبذوره عطرية.',
      'ري خفيف منتظم دون تغريق.',
      'سماد خفيف.',
      'يُحش أخضر قبل الإزهار، أو يُترك للبذور.',
      'المن والبياض الدقيقي.',
      'شمس جيدة وزراعة متتابعة على دفعات.',
      Icons.grass_outlined),
  PlantInfo(
      'البقدونس',
      'أعشاب عطرية وطبية',
      'شتوي',
      'خضار ورقي عطري بطيء الإنبات نسبيًا.',
      'ري خفيف متقارب حتى الإنبات ثم بانتظام.',
      'سماد خفيف بعد كل حشة.',
      'حش الأوراق الخارجية أولًا وترك القلب للنمو.',
      'تبقع الأوراق والمن.',
      'بذور جيدة وتربة رطبة دون تغريق وتهوية.',
      Icons.local_florist_outlined),
  PlantInfo(
      'حبة البركة',
      'أعشاب عطرية وطبية',
      'شتوي',
      'محصول بذور شتوي، كبسولاته تحتوي البذور السوداء.',
      'ري خفيف متباعد، وتقليله عند النضج.',
      'تسميد معتدل حسب التحليل.',
      'تُحصد عند اصفرار الكبسولات وقبل تفتحها.',
      'الذبول وأعفان الجذور والمن.',
      'صرف جيد ودورة زراعية وحصاد في الموعد.',
      Icons.grain),
  // محاصيل مصرية إضافية من فهرس مكتبة الصور
  PlantInfo(
      'الذرة الرفيعة',
      'محاصيل حقلية',
      'صيفي',
      'محصول حبوب وعلف يتحمل الحرارة والجفاف النسبي.',
      'ري منتظم في النمو والتزهير وامتلاء الحبوب.',
      'تسميد متوازن حسب تحليل التربة.',
      'تُحصد عند جفاف الحبوب وتصلبها.',
      'العفن الأسود، التفحم، والمن.',
      'تقاوي سليمة ودورة زراعية وفحص مبكر.',
      Icons.grass),
  PlantInfo(
      'الحمص',
      'محاصيل حقلية',
      'شتوي',
      'بقول شتوي حساس لزيادة الرطوبة.',
      'ري خفيف متباعد وصرف جيد.',
      'فوسفور وبوتاسيوم حسب التحليل.',
      'يُحصد عند اصفرار القرون وجفافها.',
      'لفحة الأسكوكيتا والذبول.',
      'بذور سليمة وعدم تكرار الزراعة في نفس الأرض.',
      Icons.grain),
  PlantInfo(
      'اللوبيا',
      'خضر',
      'صيفي',
      'بقول خضري صيفي للقرون الخضراء أو البذور الجافة.',
      'ري منتظم دون تغريق.',
      'تسميد معتدل، فهي بقولية.',
      'تُقطف القرون طرية أو تُترك للبذور.',
      'تبقع الأوراق وفيروس الموزايك والمن.',
      'بذور سليمة ومكافحة الحشرات الناقلة مبكرًا.',
      Icons.eco_outlined),
  PlantInfo(
      'فول الصويا',
      'محاصيل حقلية',
      'صيفي',
      'محصول بقولي زيتي يحتاج تلقيحًا بكتيريًا مناسبًا.',
      'ري منتظم خاصة عند التزهير وامتلاء القرون.',
      'فوسفور وبوتاسيوم حسب التحليل.',
      'يُحصد عند اصفرار القرون وتساقط الأوراق.',
      'صدأ الصويا وتبقع الأوراق.',
      'تقاوي معاملة ودورة زراعية.',
      Icons.eco),
  PlantInfo(
      'الكانولا',
      'محاصيل حقلية',
      'شتوي',
      'محصول زيتي شتوي من العائلة الصليبية.',
      'ري منتظم في النمو والتزهير.',
      'نيتروجين وكبريت حسب تحليل التربة.',
      'تُحصد عند اصفرار القرون وقبل تناثر البذور.',
      'الساق السوداء والعفن الأبيض.',
      'دورة زراعية وتهوية وصرف جيد.',
      Icons.local_florist_outlined),
  PlantInfo(
      'الكتان',
      'محاصيل حقلية',
      'شتوي',
      'محصول ألياف وبذور زيتية شتوي.',
      'ري خفيف منتظم دون تغريق.',
      'تسميد معتدل حسب الغرض والتحليل.',
      'يُقلع للألياف قبل تمام النضج، وللبذور عند جفاف الكبسولات.',
      'صدأ الكتان والذبول.',
      'تقاوي نظيفة ودورة زراعية.',
      Icons.grass_outlined),
  PlantInfo(
      'القرنبيط',
      'خضر',
      'شتوي',
      'خضار شتوي يحتاج تربة خصبة وجوًا معتدلًا.',
      'ري منتظم خاصة عند تكوين القرص.',
      'نيتروجين وبوتاسيوم وبورون حسب التحليل.',
      'يُحصد عند اكتمال القرص وصلابته وقبل تفتحه.',
      'العفن الأسود والبياض الزغبي ودودة ورق الكرنب.',
      'شتلات سليمة وفحص ظهر الورقة.',
      Icons.circle_outlined),
  PlantInfo(
      'السبانخ',
      'خضر',
      'شتوي',
      'خضار ورقي سريع يفضل الجو البارد.',
      'ري خفيف متقارب.',
      'نيتروجين معتدل لنمو الأوراق.',
      'تُحش الأوراق قبل الإزهار.',
      'البياض الزغبي وتبقع الأوراق والمن.',
      'تهوية وري صباحي ودورة زراعية.',
      Icons.local_florist_outlined),
  PlantInfo(
      'البطيخ',
      'خضر',
      'صيفي',
      'محصول قرعي صيفي يحتاج حرارة ومساحة واسعة.',
      'ري منتظم وتقليله قرب النضج.',
      'بوتاسيوم مهم لحلاوة الثمرة وجودتها.',
      'يُحصد عند جفاف المحلاق المقابل للثمرة وتغير صوتها.',
      'العفن الأسود والبياض الدقيقي وذبابة القرعيات.',
      'دورة زراعية وجمع الثمار المصابة.',
      Icons.circle),
  PlantInfo(
      'الشمام',
      'خضر',
      'صيفي',
      'محصول قرعي صيفي عطري الثمار.',
      'ري منتظم دون بلل زائد للأوراق.',
      'تسميد متوازن وبوتاسيوم عند نمو الثمرة.',
      'يُحصد عند اكتمال الرائحة وسهولة انفصال العنق حسب الصنف.',
      'البياض الدقيقي والزغبي والمن.',
      'تهوية وفحص ظهر الورقة.',
      Icons.circle_outlined),
  PlantInfo(
      'البرقوق',
      'فواكه',
      'متساقط الأوراق',
      'شجرة فاكهة تحتاج برودة شتوية حسب الصنف.',
      'ري منتظم وقت نمو الثمرة.',
      'تسميد متوازن حسب التحليل.',
      'يُقطف عند اكتمال اللون والطعم.',
      'جيب البرقوق والعفن البني وذبابة الفاكهة.',
      'تقليم وجمع الثمار المتساقطة.',
      Icons.eco_outlined),
  PlantInfo(
      'التفاح',
      'فواكه',
      'متساقط الأوراق',
      'شجرة تحتاج ساعات برودة تختلف حسب الصنف والمنطقة.',
      'ري منتظم خاصة عند نمو الثمرة.',
      'تسميد متوازن وكالسيوم لجودة الثمرة.',
      'يُقطف عند اكتمال الحجم واللون والطعم.',
      'جرب التفاح والبياض الدقيقي ودودة الثمار.',
      'تقليم وتهوية وجمع الأوراق والثمار المصابة.',
      Icons.circle),
  PlantInfo(
      'البرتقال',
      'فواكه',
      'أشجار معمّرة',
      'من أهم الموالح، يحتاج شمسًا وصرفًا جيدًا.',
      'ري منتظم وتجنب العطش وقت التزهير والعقد.',
      'تسميد متوازن وعناصر صغرى عند الحاجة.',
      'يُقطف عند اكتمال اللون والطعم حسب الصنف.',
      'تقرح الموالح والتصمغ والحشرات القشرية.',
      'تقليم للتهوية وعدم جرح الجذع.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'اليوسفي',
      'فواكه',
      'أشجار معمّرة',
      'موالح سهلة التقشير، حساسة لتذبذب الري.',
      'ري منتظم دون تغريق.',
      'تسميد متوازن على دفعات.',
      'يُقطف عند اكتمال اللون والطعم.',
      'تقرح الموالح والبقعة الدهنية والمن.',
      'تهوية وجمع الثمار المتساقطة.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'الليمون',
      'فواكه',
      'أشجار معمّرة',
      'موالح حساسة للصقيع والملوحة الزائدة.',
      'ري منتظم خاصة وقت التزهير ونمو الثمرة.',
      'تسميد متوازن وحديد عند الاصفرار.',
      'يُقطف عند اكتمال الحجم وبدء الاصفرار.',
      'تقرح الموالح ومالسيكو الليمون.',
      'تقليم الأفرع المصابة وتعقيم الأدوات.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'الجريب فروت',
      'فواكه',
      'أشجار معمّرة',
      'موالح كبيرة الثمار محبة للدفء.',
      'ري منتظم وصرف جيد.',
      'تسميد متوازن حسب العمر والتحليل.',
      'يُقطف عند اكتمال الحجم والطعم.',
      'تقرح الموالح والبقعة السوداء.',
      'تهوية وجمع الثمار المتساقطة.',
      Icons.brightness_5_outlined),
  PlantInfo(
      'البرسيم الحجازي',
      'محاصيل حقلية',
      'معمّر علفي',
      'علف معمّر عميق الجذور يتحمل الجفاف النسبي بعد تأسيسه.',
      'ري بعد الحشات بانتظام.',
      'فوسفور وبوتاسيوم حسب التحليل.',
      'يُحش عند بداية التزهير.',
      'تبقع الأوراق والصدأ والمن.',
      'حش في الموعد وصرف جيد.',
      Icons.local_florist),
  PlantInfo(
      'السودان جراس',
      'محاصيل حقلية',
      'صيفي علفي',
      'علف صيفي سريع النمو يتحمل الحرارة.',
      'ري منتظم بعد كل حشة.',
      'نيتروجين على دفعات حسب النمو.',
      'يُحش قبل اشتداد الساق واكتمال الإزهار.',
      'العفن الأسود والصدأ.',
      'بذور سليمة وعدم الحش الجائر المتكرر.',
      Icons.grass),
  PlantInfo(
      'الشمر',
      'أعشاب عطرية وطبية',
      'شتوي',
      'نبات عطري للبذور والأوراق.',
      'ري خفيف منتظم.',
      'تسميد معتدل حسب التحليل.',
      'تُحصد النورات عند بدء اصفرار البذور.',
      'البياض الدقيقي وتبقع الأوراق.',
      'تهوية وصرف جيد.',
      Icons.eco_outlined),
  PlantInfo(
      'الينسون',
      'أعشاب عطرية وطبية',
      'شتوي',
      'محصول بذور عطرية شتوي.',
      'ري خفيف متباعد.',
      'تسميد معتدل حسب التحليل.',
      'يُحصد عند اصفرار النورات وقبل تناثر البذور.',
      'صدأ الينسون والبياض الدقيقي.',
      'بذور نظيفة ودورة زراعية.',
      Icons.grain),
  PlantInfo(
      'الكركديه',
      'أعشاب عطرية وطبية',
      'صيفي',
      'محصول صيفي تُستخدم سبلاته الحمراء في المشروبات.',
      'ري منتظم في النمو وتقليله عند النضج.',
      'تسميد معتدل حسب التحليل.',
      'تُجمع الكؤوس بعد سقوط البتلات واكتمال احمرارها.',
      'تبقع الأوراق والذبول والمن.',
      'بذور سليمة وصرف جيد.',
      Icons.local_florist),
  PlantInfo(
      'البابونج',
      'أعشاب عطرية وطبية',
      'شتوي',
      'نبات طبي مزهر يفضل الجو المعتدل.',
      'ري خفيف منتظم.',
      'تسميد خفيف عند الحاجة.',
      'تُجمع الأزهار عند اكتمال تفتحها صباحًا.',
      'البياض الدقيقي والصدأ.',
      'تهوية وحصاد متكرر نظيف.',
      Icons.local_florist_outlined),
  PlantInfo(
      'القلقاس',
      'خضر',
      'صيفي',
      'محصول درني يحتاج ماءً ورطوبة عالية نسبيًا.',
      'ري متقارب دون ركود ماء طويل.',
      'تسميد متوازن وبوتاسيوم لنمو الدرنات.',
      'يُقلع عند اصفرار الأوراق واكتمال الدرنات.',
      'لفحة الأوراق وعفن الدرنات.',
      'تقاوي سليمة وصرف جيد عند النضج.',
      Icons.eco),
  PlantInfo(
      'البطاطا الحلوة',
      'خضر',
      'صيفي',
      'محصول جذري صيفي يفضل التربة الخفيفة.',
      'ري منتظم وتقليله قبل الحصاد.',
      'بوتاسيوم مهم، وتجنب النيتروجين الزائد.',
      'تُقلع عند اكتمال حجم الجذور واصفرار المجموع الخضري.',
      'تبقع الأوراق والعفن الأسود وسوسة البطاطا.',
      'عقل سليمة ودورة زراعية وتغطية الجذور.',
      Icons.egg_outlined),
  PlantInfo(
      'الخرشوف',
      'خضر',
      'شتوي',
      'خضار شتوي كبير النبات تؤكل نوراته قبل التفتح.',
      'ري منتظم خاصة عند تكوين النورات.',
      'تسميد متوازن على دفعات.',
      'يُحصد عند اكتمال النورة وقبل تفتح الحراشيف.',
      'البياض الدقيقي وتبقع الأوراق والمن.',
      'تهوية وإزالة الأوراق المصابة.',
      Icons.local_florist_outlined),
  // حشائش حقول شائعة في مصر — مكافحة عامة آمنة دون جرعات مبيدات
  PlantInfo(
      'الزمير (الشوفان البري)',
      'حشائش',
      'شتوي',
      'حشيشة نجيلية شتوية تشبه القمح والشعير في بدايتها وتنافسهما بشدة.',
      'تظهر في القمح والشعير والبرسيم.',
      'لا تسميد لها؛ تقليل النيتروجين الزائد يحد من نشاطها.',
      'تُقلع يدويًا قبل تكوين السنابل والبذور.',
      'تنافس المحصول على الماء والغذاء والضوء.',
      'تقاوي نظيفة معتمدة، عزيق مبكر، وقلع النباتات قبل بذرها وحرقها خارج الحقل.',
      Icons.grass),
  PlantInfo(
      'أبو ركبة (الفلارس)',
      'حشائش',
      'شتوي',
      'حشيشة نجيلية شتوية في القمح والبرسيم، سريعة الانتشار بالبذور.',
      'تظهر في القمح والشعير والبرسيم.',
      '—',
      'تُزال قبل تكوين البذور.',
      'منافسة شديدة في المراحل الأولى.',
      'تقاوي نظيفة، زراعة في الموعد، وعزيق وقلع مبكر.',
      Icons.grass),
  PlantInfo(
      'النجيل البلدي',
      'حشائش',
      'معمّر صيفي',
      'حشيشة معمرة زاحفة بالريزومات، من أصعب حشائش الصيف والخضر والبساتين.',
      'تظهر في الذرة والخضر والموالح والحدائق.',
      '—',
      'يُجمع ويُزال بجذوره وريزوماته قدر الإمكان.',
      'تخنق المحصول وتنافسه وتأوي الآفات.',
      'حرث عميق صيفًا وتشميس، إزالة الريزومات، وعدم نقل تربة ملوثة بها.',
      Icons.grass),
  PlantInfo(
      'السعد',
      'حشائش',
      'معمّر',
      'حشيشة معمرة بدرنات تحت الأرض، شائعة في الخضر والبطاطس والأراضي الرطبة.',
      'تظهر في الخضر والبطاطس والذرة.',
      '—',
      'يُقلع بدرناته قبل انتشارها.',
      'منافسة قوية وصعوبة مكافحة بعد الانتشار.',
      'منع دخوله بتقاوي وتربة نظيفة، قلع مبكر متكرر، وتجفيف وتشميس التربة.',
      Icons.grass),
  PlantInfo(
      'رجلة (بقلة)',
      'حشائش',
      'صيفي',
      'حشيشة عريضة الأوراق لحمية سريعة النمو في الخضر الصيفية، تؤكل في بعض المناطق.',
      'تظهر في الطماطم والخيار والذرة.',
      '—',
      'تُقلع قبل الإزهار وتكوين البذور الكثيرة.',
      'تنافس وتغطي الشتلات الصغيرة.',
      'عزيق مبكر ومتكرر وتغطية التربة بالملش.',
      Icons.eco_outlined),
  PlantInfo(
      'عليق (عويجة)',
      'حشائش',
      'معمّر متسلق',
      'حشيشة متسلقة تلتف على المحصول، شائعة في البرسيم والقمح والبساتين.',
      'تظهر في البرسيم والقمح والموالح.',
      '—',
      'تُزال قبل بذرها مع الجزء الملتف.',
      'تخنق النبات وتعيق الحصاد.',
      'تقاوي برسيم نظيفة خالية من بذورها، وقلع مبكر.',
      Icons.spa),
  PlantInfo(
      'الهالوك',
      'حشائش',
      'شتوي طفيلي',
      'نبات طفيلي بلا كلوروفيل يتطفل على جذور الفول والطماطم وغيرهما، من أخطر الحشائش.',
      'يتطفل على الفول البلدي والطماطم والباذنجان.',
      '—',
      'تُقلع شماريخه قبل بذرها وتُحرق خارج الحقل.',
      'يضعف المحصول بشدة وقد يدمره.',
      'دورة زراعية طويلة، تقاوي نظيفة، قلع الشماريخ قبل البذر وعدم تركها بالحقل.',
      Icons.warning_amber_outlined),
  PlantInfo(
      'الحامول',
      'حشائش',
      'طفيلي متسلق',
      'خيوط صفراء طفيلية تلتف على البرسيم والخضر وتمتص غذاءها.',
      'يتطفل على البرسيم والطماطم والبصل.',
      '—',
      'يُزال مع الجزء المصاب من العائل ويُحرق.',
      'ينتشر بسرعة ويضعف المحصول.',
      'تقاوي نظيفة، عزل البقع المصابة وإزالتها مبكرًا وحرقها.',
      Icons.warning_amber_outlined),
  PlantInfo(
      'الزربيح',
      'حشائش',
      'صيفي',
      'حشيشة نجيلية صيفية في الذرة والخضر، تشبه الذرة صغيرة.',
      'تظهر في الذرة والقطن والخضر.',
      '—',
      'تُعزق قبل تكوين البذور.',
      'منافسة مبكرة شديدة.',
      'عزيق مبكر وزراعة على خطوط لتسهيل العزيق.',
      Icons.grass),
  PlantInfo(
      'أم اللبن (لبينة)',
      'حشائش',
      'شتوي/ربيعي',
      'حشيشة عريضة الأوراق ذات عصارة لبنية في القمح والبرسيم والخضر.',
      'تظهر في القمح والبرسيم والخضر الشتوية.',
      '—',
      'تُقلع قبل البذر.',
      'منافسة وإعاقة للحصاد.',
      'عزيق وقلع مبكر وتقاوي نظيفة.',
      Icons.eco_outlined),
  // نباتات طبية وعطرية إضافية
  PlantInfo(
      'الخلة البلدي',
      'أعشاب عطرية وطبية',
      'شتوي',
      'نبات طبي بذوره تستخدم في مستحضرات طبية، يشبه الشمر والجزر البري.',
      'ري منتظم خفيف.',
      'تسميد معتدل.',
      'تُحصد الخيمات عند النضج.',
      'البياض الدقيقي والمن.',
      'بذور موثوقة المصدر وعدم الخلط بنباتات مشابهة.',
      Icons.local_florist),
  PlantInfo(
      'السنامكي',
      'أعشاب عطرية وطبية',
      'معمّر',
      'نبات طبي صحراوي أوراقه وقرونه تستخدم ملينًا في المستحضرات، يلزم إشراف طبي.',
      'ري قليل، يتحمل الجفاف.',
      'لا يحتاج تسميدًا كثيرًا.',
      'تُجمع الأوراق والقرون الناضجة.',
      'أعفان عند زيادة الرطوبة.',
      'شمس وتربة خفيفة وعدم الاستخدام الطبي دون مختص.',
      Icons.eco_outlined),
  PlantInfo(
      'العرقسوس',
      'أعشاب عطرية وطبية',
      'معمّر',
      'نبات طبي جذوره حلوة تستخدم مشروبًا، يحتاج موسمًا طويلًا.',
      'ري منتظم في التأسيس.',
      'تسميد عضوي.',
      'تُقلع الجذور بعد سنوات من النمو.',
      'أعفان الجذور.',
      'تربة عميقة وصرف جيد.',
      Icons.grass),
  PlantInfo(
      'البردقوش',
      'أعشاب عطرية وطبية',
      'معمّر قصير',
      'عشب عطري قريب من الزعتر والأوريجانو.',
      'ري خفيف منتظم.',
      'تسميد عضوي معتدل.',
      'يُقص قبل الإزهار.',
      'أعفان عند زيادة الماء.',
      'شمس وصرف جيد وقص متكرر.',
      Icons.local_florist),
  PlantInfo(
      'اللافندر (الخزامى)',
      'أعشاب عطرية وطبية',
      'معمّر',
      'نبات عطري أزهاره بنفسجية لاستخلاص الزيت والزينة.',
      'ري متباعد، حساس لزيادة الماء.',
      'تسميد خفيف.',
      'تُقطف السنابل عند بدء التفتح.',
      'أعفان الجذور في التربة الثقيلة.',
      'تربة خفيفة جيدة الصرف وشمس كاملة.',
      Icons.local_florist),
];

Future<void> addHistoryEvent(
    String type, String title, String description) async {
  final prefs = await SharedPreferences.getInstance();
  final events = prefs.getStringList('history_events') ?? [];
  final item = jsonEncode({
    'type': type,
    'title': title,
    'description': description,
    'date': DateTime.now().toIso8601String(),
  });
  await prefs.setStringList(
      'history_events', [item, ...events].take(100).toList());
  try {
    await SupabaseService().queueSync('history_event', {
      'type': type,
      'title': title,
      'description': description,
      'date': DateTime.now().toIso8601String(),
    });
  } catch (_) {}
}

String formatDate(String? value) {
  if (value == null || value.isEmpty) return '';
  final date = DateTime.tryParse(value);
  if (date == null) return value;
  return '${date.day}/${date.month}/${date.year}';
}

String normalizeDigits(String value) {
  const arabicIndic = '٠١٢٣٤٥٦٧٨٩';
  const easternArabic = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    final char = String.fromCharCode(rune);
    final arabicIndex = arabicIndic.indexOf(char);
    final easternIndex = easternArabic.indexOf(char);
    if (arabicIndex >= 0) {
      buffer.write(arabicIndex);
    } else if (easternIndex >= 0) {
      buffer.write(easternIndex);
    } else if (char == '٫') {
      buffer.write('.');
    } else {
      buffer.write(char);
    }
  }
  return buffer.toString();
}

String normalizeArabicSearch(String value) {
  return normalizeDigits(value)
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[إأآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي')
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '');
}

/// مطابقة بحث بالكلمات: تكفي كلمة واحدة دالة من عبارة البحث،
/// فـ«الذرة الصفراء» تجد «الذرة الشامية» و«الذرة الرفيعة».
bool arabicSearchMatches(String query, Iterable<String> fields) {
  final normalizedQuery = normalizeArabicSearch(query);
  if (normalizedQuery.isEmpty) return true;
  final haystack = fields.map(normalizeArabicSearch).join(' ');
  if (haystack.contains(normalizedQuery)) return true;
  final words = normalizedQuery
      .split(RegExp(r'\s+'))
      .where((word) => word.length >= 3)
      .toList();
  if (words.isEmpty) return false;
  return words.any(haystack.contains);
}

class HasadNotifications {
  static const _channel = MethodChannel('hasad/notifications');

  static Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static int stableId(String value) => value.hashCode.abs() % 1000000000 + 1000;

  static Future<bool> scheduleOne({
    required String id,
    required String title,
    required String body,
    required DateTime at,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('notifications') ?? true) ||
        !at.isAfter(DateTime.now())) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('schedule', {
            'id': stableId(id),
            'title': title,
            'body': body,
            'epochMillis': at.millisecondsSinceEpoch,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelOne(String id) async {
    try {
      await _channel.invokeMethod<bool>('cancel', {'id': stableId(id)});
    } catch (_) {}
  }

  static Future<void> cancelFarmReminders() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('farm_log_crops') ?? [];
    for (final item in raw) {
      try {
        final decoded = jsonDecode(item);
        if (decoded is! Map<String, dynamic>) continue;
        final ops = decoded['ops'];
        if (ops is! List) continue;
        for (final op in ops.whereType<Map>()) {
          await cancelOne('${decoded['id']}-${op['id']}');
        }
      } catch (_) {}
    }
    await cancelOne('pending-scan-retry');
    await cancelOne('sync-retry');
    await cancelOne('account-deletion-retry');
  }

  static Future<void> scheduleFarmReminders() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('notifications') ?? true)) return;
    final raw = prefs.getStringList('farm_log_crops') ?? [];
    final now = DateTime.now();
    var scheduled = 0;
    for (final item in raw) {
      Map<String, dynamic>? crop;
      try {
        final decoded = jsonDecode(item);
        if (decoded is Map<String, dynamic>) crop = decoded;
      } catch (_) {}
      final ops = crop?['ops'];
      if (ops is! List) continue;
      for (final op in ops.whereType<Map>()) {
        if (op['done'] == true || scheduled >= 60) continue;
        final date = DateTime.tryParse(op['date']?.toString() ?? '');
        if (date == null) continue;
        final remindAt = DateTime(date.year, date.month, date.day, 7);
        if (!remindAt.isAfter(now) ||
            remindAt.isAfter(now.add(const Duration(days: 90)))) {
          continue;
        }
        try {
          final ok = await _channel.invokeMethod<bool>('schedule', {
            'id': stableId('${crop?['id']}-${op['id']}'),
            'title': 'حصاد: ${op['type'] ?? 'مهمة زراعية'}',
            'body':
                '${op['title'] ?? 'عندك مهمة زراعية'} — ${crop?['plant'] ?? ''}. راجع أرضك قبل التنفيذ.',
            'epochMillis': remindAt.millisecondsSinceEpoch,
          });
          if (ok == true) scheduled++;
        } catch (_) {
          return;
        }
      }
    }
  }
}

class SupabaseService {
  static const _secureChannel = MethodChannel('hasad/secure_store');

  bool get isConfigured => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  Future<void> _writeAccessToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    if (Platform.isAndroid) {
      final ok = await _secureChannel.invokeMethod<bool>('write', {
        'key': 'supabase_access_token',
        'value': token,
      });
      if (ok != true) {
        throw const FormatException('تعذر حفظ الجلسة بصورة آمنة على الجهاز.');
      }
      await prefs.remove('supabase_access_token');
      return;
    }
    // بيئات الاختبار/غير أندرويد فقط؛ نسخة أندرويد تستخدم Android Keystore.
    await prefs.setString('supabase_access_token', token);
  }

  Future<String?> _readAccessToken() async {
    final prefs = await SharedPreferences.getInstance();
    if (Platform.isAndroid) {
      try {
        final secure = await _secureChannel.invokeMethod<String>('read', {
          'key': 'supabase_access_token',
        });
        if (secure != null && secure.isNotEmpty) return secure;
      } catch (_) {
        return null;
      }
      final legacy = prefs.getString('supabase_access_token');
      if (legacy != null && legacy.isNotEmpty) {
        try {
          await _writeAccessToken(legacy);
          return legacy;
        } catch (_) {
          await prefs.remove('supabase_access_token');
          return null;
        }
      }
      return null;
    }
    return prefs.getString('supabase_access_token');
  }

  Future<void> _deleteAccessToken() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('supabase_access_token');
    if (Platform.isAndroid) {
      try {
        await _secureChannel.invokeMethod<bool>('delete', {
          'key': 'supabase_access_token',
        });
      } catch (_) {}
    }
  }

  Map<String, String> get _headers => {
        'apikey': supabaseAnonKey,
        'Content-Type': 'application/json',
      };

  Future<Map<String, dynamic>> signUp({
    required String name,
    required String email,
    String? phone,
    required String password,
    required String role,
    required String governorate,
    required String center,
    required String village,
  }) async {
    if (!isConfigured) {
      throw const FormatException(
          'خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
    }
    final response = await http
        .post(
          Uri.parse('$supabaseUrl/auth/v1/signup'),
          headers: _headers,
          body: jsonEncode({
            'email': email,
            'password': password,
            'data': {
              'full_name': name,
              if (phone != null && phone.isNotEmpty) 'phone': phone,
              'role': role,
              'governorate': governorate,
              'center': center,
              'village': village,
            },
          }),
        )
        .timeout(const Duration(seconds: 20));
    final data = _decode(response);
    final user = data['user'] as Map<String, dynamic>?;
    final session = data['session'] as Map<String, dynamic>?;
    final token = session?['access_token'] as String?;
    if (user != null && token != null) {
      await _saveProfile(
        token: token,
        userId: user['id'] as String,
        name: name,
        email: email,
        phone: phone,
        role: role,
        governorate: governorate,
        center: center,
        village: village,
      );
    }
    await _saveSession(data);
    return data;
  }

  Future<Map<String, dynamic>> signIn({
    required String email,
    required String password,
  }) async {
    if (!isConfigured) {
      throw const FormatException(
          'خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
    }
    final response = await http
        .post(
          Uri.parse('$supabaseUrl/auth/v1/token?grant_type=password'),
          headers: _headers,
          body: jsonEncode({'email': email, 'password': password}),
        )
        .timeout(const Duration(seconds: 20));
    final data = _decode(response);
    await _saveSession(data);
    return data;
  }

  Future<void> resetPassword(String email) async {
    if (!isConfigured) {
      throw const FormatException(
          'خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
    }
    final response = await http
        .post(
          Uri.parse('$supabaseUrl/auth/v1/recover'),
          headers: _headers,
          body: jsonEncode({'email': email}),
        )
        .timeout(const Duration(seconds: 20));
    _decode(response);
  }

  Future<void> _saveSession(Map<String, dynamic> data) async {
    final session = data['session'] is Map<String, dynamic>
        ? data['session'] as Map<String, dynamic>
        : data;
    final token = session['access_token']?.toString();
    final user = data['user'] is Map<String, dynamic>
        ? data['user'] as Map<String, dynamic>
        : session['user'] is Map<String, dynamic>
            ? session['user'] as Map<String, dynamic>
            : null;
    if (token == null || token.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await _writeAccessToken(token);
    final expiresAt = session['expires_at'];
    final expiresIn = session['expires_in'];
    final expiry = expiresAt is num
        ? expiresAt.toInt()
        : DateTime.now().millisecondsSinceEpoch ~/ 1000 +
            (expiresIn is num ? expiresIn.toInt() : 3600);
    await prefs.setInt('supabase_expires_at', expiry);
    final refresh = session['refresh_token']?.toString();
    if (refresh != null && refresh.isNotEmpty) {
      await _writeSecure('supabase_refresh_token', refresh);
    }
    final isAnonymous = user?['is_anonymous'] == true;
    await prefs.setBool('supabase_is_anonymous', isAnonymous);
    if (user?['id'] != null && !isAnonymous) {
      await prefs.setString('profile_id', user!['id'].toString());
    }
    // رمز التجديد محفوظ في التخزين الآمن (Keystore) فقط، لا في
    // SharedPreferences، حتى لا تنتهي الجلسة كل ساعة.
  }

  Future<void> _writeSecure(String key, String value) async {
    if (Platform.isAndroid) {
      await _secureChannel
          .invokeMethod<bool>('write', {'key': key, 'value': value});
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    }
  }

  Future<String?> _readSecure(String key) async {
    if (Platform.isAndroid) {
      try {
        return await _secureChannel
            .invokeMethod<String>('read', {'key': key});
      } catch (_) {
        return null;
      }
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  /// معرّف ضيف ثابت على الجهاز لحد المعدل في وضع الضيف.
  Future<String> guestId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('hasad_guest_id') ?? '';
    if (id.isEmpty) {
      final now = DateTime.now().microsecondsSinceEpoch;
      id = 'guest-$now-${now.hashCode.abs()}';
      await prefs.setString('hasad_guest_id', id);
    }
    return id;
  }

  /// دخول مجهول تلقائي (Supabase Anonymous Auth) إن كان مفعّلًا؛
  /// إن لم يكن مفعّلًا يرجع null ويعمل مسار الضيف في الخادم.
  Future<String?> anonymousToken() async {
    if (!isConfigured) return null;
    try {
      final response = await http
          .post(
            Uri.parse('$supabaseUrl/auth/v1/signup'),
            headers: _headers,
            body: jsonEncode({'data': {'guest': true}}),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is Map<String, dynamic> &&
          (data['access_token'] != null || data['session'] != null)) {
        await _saveSession(data);
        return await _readAccessToken();
      }
    } catch (_) {}
    return null;
  }

  Future<String?> accessToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = await _readAccessToken();
    final expiry = prefs.getInt('supabase_expires_at') ?? 0;
    if (token != null &&
        expiry > DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30) {
      return token;
    }
    // الجلسة انتهت: جدّدها تلقائيًا برمز التجديد المحفوظ آمنًا.
    final refresh = await _readSecure('supabase_refresh_token');
    if (refresh == null || refresh.isEmpty || !isConfigured) return null;
    try {
      final response = await http
          .post(
            Uri.parse('$supabaseUrl/auth/v1/token?grant_type=refresh_token'),
            headers: _headers,
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is Map<String, dynamic>) {
        await _saveSession(data);
        return await _readAccessToken();
      }
    } catch (_) {}
    return null;
  }

  Future<bool> get hasSession async => await accessToken() != null;

  Future<void> signOut() async {
    final token = await accessToken();
    if (isConfigured && token != null) {
      try {
        await http.post(
          Uri.parse('$supabaseUrl/auth/v1/logout'),
          headers: {..._headers, 'Authorization': 'Bearer $token'},
        ).timeout(const Duration(seconds: 15));
      } catch (_) {
        // الحذف المحلي للجلسة أهم من نجاح طلب الشبكة.
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await _deleteAccessToken();
    await prefs.remove('supabase_expires_at');
    await prefs.remove('profile_id');
    await prefs.remove('supabase_is_anonymous');
    if (Platform.isAndroid) {
      try {
        await _secureChannel.invokeMethod<bool>(
            'delete', {'key': 'supabase_refresh_token'});
      } catch (_) {}
    } else {
      await prefs.remove('supabase_refresh_token');
    }
  }

  Future<void> queueSync(String kind, Map<String, dynamic> payload) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = <Map<String, dynamic>>[];
    for (final raw in prefs.getStringList('sync_outbox_local') ?? const []) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) existing.add(decoded);
      } catch (_) {}
    }
    final safePayload = sanitizeSensitivePayload(payload);
    existing.add({
      'kind': kind,
      'client_event_id':
          '${DateTime.now().microsecondsSinceEpoch}-${kind.hashCode.abs()}',
      'payload': safePayload is Map<String, dynamic> ? safePayload : {},
      'created_at': DateTime.now().toIso8601String(),
      'attempts': 0,
    });
    final deduped = dedupeSyncQueue(existing);
    final kept =
        deduped.length > 500 ? deduped.sublist(deduped.length - 500) : deduped;
    await prefs.setStringList(
      'sync_outbox_local',
      kept.map(jsonEncode).toList(),
    );
    await flushSync();
  }

  Future<int> flushSync({bool force = false}) async {
    if (!isConfigured) return 0;
    final token = await accessToken();
    final prefs = await SharedPreferences.getInstance();
    final ownerId = prefs.getString('profile_id');
    if (token == null || ownerId == null || ownerId.isEmpty) return 0;
    final queue = <Map<String, dynamic>>[];
    for (final raw in prefs.getStringList('sync_outbox_local') ?? const []) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) queue.add(decoded);
      } catch (_) {
        // عنصر تالف لا يجب أن يوقف مزامنة بقية الأحداث.
      }
    }
    if (queue.isEmpty) return 0;
    final remaining = <Map<String, dynamic>>[];
    var sent = 0;
    var processed = 0;
    for (final item in dedupeSyncQueue(queue)) {
      final nextRetry =
          DateTime.tryParse(item['next_retry_at']?.toString() ?? '');
      if (!force && nextRetry != null && nextRetry.isAfter(DateTime.now())) {
        remaining.add(item);
        continue;
      }
      if (processed >= 50) {
        remaining.add(item);
        continue;
      }
      processed++;
      try {
        final response = await http
            .post(
              Uri.parse('$supabaseUrl/rest/v1/sync_outbox'),
              headers: {
                ..._headers,
                'Authorization': 'Bearer $token',
                'Prefer': 'return=minimal',
              },
              body: jsonEncode({
                'owner_id': ownerId,
                'kind': item['kind']?.toString() ?? 'event',
                'client_event_id': item['client_event_id']?.toString(),
                'payload': sanitizeSensitivePayload(item['payload'] ?? {}),
                'client_created_at': item['created_at'],
              }),
            )
            .timeout(const Duration(seconds: 20));
        if (response.statusCode < 400 || response.statusCode == 409) {
          sent++;
        } else {
          final attempts = ((item['attempts'] as num?)?.toInt() ?? 0) + 1;
          remaining.add({
            ...item,
            'attempts': attempts,
            'last_error': 'HTTP ${response.statusCode}',
            'next_retry_at':
                DateTime.now().add(syncBackoff(attempts)).toIso8601String(),
          });
        }
      } catch (_) {
        final attempts = ((item['attempts'] as num?)?.toInt() ?? 0) + 1;
        remaining.add({
          ...item,
          'attempts': attempts,
          'last_error': 'network',
          'next_retry_at':
              DateTime.now().add(syncBackoff(attempts)).toIso8601String(),
        });
      }
    }
    if (remaining.isEmpty) {
      await prefs.remove('sync_outbox_local');
      await HasadNotifications.cancelOne('sync-retry');
    } else {
      await prefs.setStringList(
        'sync_outbox_local',
        remaining.map(jsonEncode).toList(),
      );
      await HasadNotifications.scheduleOne(
        id: 'sync-retry',
        title: 'حصاد: مزامنة معلّقة',
        body: 'افتح حصاد عند عودة الإنترنت لإكمال مزامنة بياناتك.',
        at: DateTime.now().add(const Duration(hours: 2)),
      );
    }
    return sent;
  }

  Future<String> requestAccountDeletion() async {
    final prefs = await SharedPreferences.getInstance();
    final ownerId = prefs.getString('profile_id') ?? '';
    final token = await accessToken();
    if (!isConfigured || token == null || ownerId.isEmpty) {
      await AccountDeletionQueue().enqueue(
        ownerId: ownerId,
        lastError: 'cloud_not_configured_or_no_session',
      );
      return 'queued_local';
    }
    try {
      final response = await http
          .post(
            Uri.parse('$supabaseUrl/rest/v1/account_deletion_requests'),
            headers: {
              ..._headers,
              'Authorization': 'Bearer $token',
              'Prefer': 'return=minimal',
            },
            body: jsonEncode({'owner_id': ownerId, 'status': 'pending'}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode >= 400 && response.statusCode != 409) {
        throw const FormatException('تعذر إرسال طلب حذف الحساب الآن.');
      }
      await AccountDeletionQueue().clear();
      return 'sent';
    } catch (error) {
      await AccountDeletionQueue().enqueue(
        ownerId: ownerId,
        lastError: error.toString(),
      );
      await HasadNotifications.scheduleOne(
        id: 'account-deletion-retry',
        title: 'حصاد: طلب حذف معلّق',
        body: 'افتح حصاد عند عودة الإنترنت لإرسال طلب حذف الحساب.',
        at: DateTime.now().add(const Duration(hours: 2)),
      );
      return 'queued_local';
    }
  }

  Future<bool> flushAccountDeletionRequest() async {
    final queued = await AccountDeletionQueue().load();
    if (queued == null) return true;
    final result = await requestAccountDeletion();
    return result == 'sent';
  }

  Future<void> _saveProfile({
    required String token,
    required String userId,
    required String name,
    required String email,
    String? phone,
    required String role,
    required String governorate,
    required String center,
    required String village,
  }) async {
    final response = await http
        .post(
          Uri.parse('$supabaseUrl/rest/v1/profiles'),
          headers: {
            ..._headers,
            'Authorization': 'Bearer $token',
            'Prefer': 'resolution=merge-duplicates',
          },
          body: jsonEncode({
            'id': userId,
            'full_name': name,
            'email': email,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            'role': role,
            'governorate': governorate,
            'center': center,
            'village': village,
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode >= 400) {
      throw const FormatException(
          'تم إنشاء الحساب، لكن تعذر حفظ بيانات الملف الشخصي.');
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    Object? decoded;
    if (response.body.trim().isNotEmpty) {
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        decoded = null;
      }
    }
    final data =
        decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    if (response.statusCode >= 400) {
      final nested = data['error'];
      final message = data['msg'] ??
          data['message'] ??
          data['error_description'] ??
          (nested is Map ? nested['message'] : nested);
      throw FormatException(_arabicAuthError(message?.toString()));
    }
    return data;
  }

  String _arabicAuthError(String? raw) {
    final text = (raw ?? '').toLowerCase();
    if (text.contains('invalid login credentials')) {
      return 'الإيميل أو كلمة المرور غير صحيحة. راجعهم وحاول تاني.';
    }
    if (text.contains('already registered') ||
        text.contains('already exists') ||
        text.contains('user already')) {
      return 'الإيميل ده مسجل قبل كده. جرّب تسجيل الدخول أو استعادة كلمة المرور.';
    }
    if (text.contains('email not confirmed') ||
        text.contains('not confirmed')) {
      return 'لسه ما أكدتش إيميلك. افتح رسالة التأكيد اللي وصلتك وبعدين سجّل الدخول.';
    }
    if (text.contains('password') &&
        (text.contains('weak') ||
            text.contains('short') ||
            text.contains('at least'))) {
      return 'كلمة المرور ضعيفة أو قصيرة. اختار كلمة مرور أطول.';
    }
    if (text.contains('invalid email') || text.contains('email address')) {
      return 'اكتب إيميل صحيحًا.';
    }
    if (text.contains('rate limit') || text.contains('too many')) {
      return 'محاولات كتير في وقت قصير. استنى شوية وحاول تاني.';
    }
    return 'تعذر الاتصال بخدمة الحسابات. تأكد من الإنترنت وحاول تاني.';
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int index = 0;

  @override
  void initState() {
    super.initState();
    HasadNotifications.scheduleFarmReminders();
    SupabaseService().flushSync();
    SupabaseService().flushAccountDeletionRequest();
  }

  int farmTab = 0;

  void goTo(int value) => setState(() => index = value);

  void goToFarm(int tab) => setState(() {
        farmTab = tab;
        index = 1;
      });

  void openCalculator() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const CalculatorPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(onNavigate: goTo, onCalculator: openCalculator),
      FarmPage(
        key: ValueKey(farmTab),
        initialTab: farmTab,
        onScan: () => goTo(2),
        onCalculator: openCalculator,
      ),
      const ScanPage(),
      AdvisorPage(onScan: () => goTo(2)),
      ProfilePage(
        onNavigate: goTo,
        onHistory: () => goToFarm(2),
        onCalculator: openCalculator,
      ),
    ];
    final titles = ['حصاد', 'مزرعتي', 'فحص النبات', 'مستشار حصاد', 'حسابي'];
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;
    // Never let the camera button cover the advisor field, any keyboard, or
    // page content: hide it while typing and reserve its protruding half.
    final showCameraButton = index != 3 && !keyboardOpen;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [warmGold, gold]),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.eco, color: deepGreen, size: 21),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    titles[index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                  const Text(
                    'دليلك الزراعي الذكي',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.5, color: Color(0xFFDCE7DA), height: 1.1),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'التنبيهات',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                  builder: (_) => const NotificationsCenterPage()),
            ),
            icon: const Icon(Icons.notifications_none),
          ),
        ],
      ),
      body: Padding(
        padding: EdgeInsets.only(bottom: showCameraButton ? 36 : 0),
        child: IndexedStack(index: index, children: pages),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      // Hide the camera button on the advisor page and while the keyboard is
      // open so it never covers the question field.
      floatingActionButton: showCameraButton
          ? FloatingActionButton(
              onPressed: () => goTo(2),
              backgroundColor: warmGold,
              foregroundColor: deepGreen,
              elevation: 14,
              shape: const CircleBorder(
                  side: BorderSide(color: deepGreen, width: 4)),
              child: const Icon(Icons.camera_alt, size: 27),
            )
          : null,
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: index,
        onTap: goTo,
        type: BottomNavigationBarType.fixed,
        backgroundColor: deepGreen,
        selectedItemColor: warmGold,
        unselectedItemColor: Color(0xFFDCE7DA),
        selectedFontSize: 11.5,
        unselectedFontSize: 11.5,
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w900),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
        elevation: 12,
        items: [
          const BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home),
            label: 'الرئيسية',
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.agriculture_outlined),
            activeIcon: Icon(Icons.agriculture),
            label: 'مزرعتي',
          ),
          BottomNavigationBarItem(
            // The floating camera button sits over this slot. When it is
            // hidden for the keyboard/advisor, show the camera here instead.
            icon: Icon(
              Icons.camera_alt,
              size: 27,
              color: showCameraButton ? Colors.transparent : warmGold,
            ),
            label: 'افحص نباتك',
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.chat_bubble_outline),
            activeIcon: Icon(Icons.chat_bubble),
            label: 'مستشار حصاد',
          ),
          const BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            activeIcon: Icon(Icons.person),
            label: 'حسابي',
          ),
        ],
      ),
    );
  }
}

void _showMessage(BuildContext context, String title, String body) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('حسنًا'),
        ),
      ],
    ),
  );
}

class SectionTitle extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool dark;

  const SectionTitle(this.title, {super.key, this.subtitle, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 6,
            height: subtitle == null ? 28 : 44,
            margin: const EdgeInsets.only(top: 2),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [warmGold, gold],
              ),
              borderRadius: BorderRadius.circular(99),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 6,
                    offset: Offset(0, 3)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        color: dark ? Colors.white : ink,
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                        height: 1.25)),
                if (subtitle != null)
                  Text(subtitle!,
                      style: TextStyle(
                          color: dark ? const Color(0xFFDCE7DA) : muted,
                          fontSize: 12.5,
                          height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final ValueChanged<int> onNavigate;
  final VoidCallback onCalculator;

  const HomePage({
    super.key,
    required this.onNavigate,
    required this.onCalculator,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String query = '';
  bool weatherLoading = true;
  String? weatherError;
  double? temperature;
  int? humidity;
  double? windSpeed;
  int? weatherCode;
  String? weatherTime;
  List<Map<String, dynamic>> forecast = [];

  @override
  void initState() {
    super.initState();
    _loadWeather();
  }

  Future<void> _loadWeather() async {
    if (mounted) {
      setState(() {
        weatherLoading = true;
        weatherError = null;
      });
    }
    try {
      final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        // Minya city reference point; the card labels the location as Minya.
        'latitude': '28.1099',
        'longitude': '30.7503',
        'current':
            'temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m',
        'daily':
            'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max',
        'forecast_days': '7',
        'timezone': 'Africa/Cairo',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        throw const FormatException('weather request failed');
      }
      final decoded = jsonDecode(response.body);
      final current =
          decoded is Map<String, dynamic> ? decoded['current'] : null;
      if (current is! Map<String, dynamic>) {
        throw const FormatException('weather response missing current');
      }
      final daily = decoded['daily'];
      final days = <Map<String, dynamic>>[];
      if (daily is Map<String, dynamic>) {
        final dates = daily['time'];
        if (dates is List) {
          for (var i = 0; i < dates.length; i++) {
            num? value(String key) {
              final list = daily[key];
              return list is List && i < list.length && list[i] is num
                  ? list[i] as num
                  : null;
            }

            days.add({
              'date': dates[i].toString(),
              'code': value('weather_code')?.round(),
              'max': value('temperature_2m_max')?.toDouble(),
              'min': value('temperature_2m_min')?.toDouble(),
              'rain': value('precipitation_probability_max')?.round(),
              'wind': value('wind_speed_10m_max')?.toDouble(),
            });
          }
        }
      }
      if (!mounted) return;
      setState(() {
        forecast = days;
        temperature = (current['temperature_2m'] as num?)?.toDouble();
        humidity = (current['relative_humidity_2m'] as num?)?.round();
        windSpeed = (current['wind_speed_10m'] as num?)?.toDouble();
        weatherCode = (current['weather_code'] as num?)?.round();
        weatherTime = current['time']?.toString();
        weatherLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        weatherLoading = false;
        weatherError = 'تعذر تحديث طقس المنيا الآن. تأكد من الإنترنت.';
      });
    }
  }

  String get weatherDescription {
    final code = weatherCode;
    if (code == null) return 'حالة الطقس';
    if (code == 0) return 'سماء صافية';
    if (code <= 3) return 'غائم جزئيًا';
    if (code == 45 || code == 48) return 'ضباب';
    if (code >= 51 && code <= 57) return 'رذاذ';
    if (code >= 61 && code <= 67) return 'مطر';
    if (code >= 80 && code <= 82) return 'زخات مطر';
    if (code >= 95) return 'عواصف رعدية';
    return 'حالة الطقس';
  }

  @override
  Widget build(BuildContext context) {
    final crops = cropInfos.where((crop) {
      return query.isEmpty ||
          normalizeArabicSearch(crop.name).contains(query) ||
          normalizeArabicSearch(crop.category).contains(query);
    }).toList();
    final diseases = diseaseInfos.where((disease) {
      return query.isEmpty ||
          normalizeArabicSearch(disease.name).contains(query) ||
          normalizeArabicSearch(disease.crops).contains(query);
    }).toList();
    // نتائج البحث النصي تظهر فورًا أسفل الحقل من مكتبة النباتات والأمراض.
    final plantResults = query.isEmpty
        ? const <PlantInfo>[]
        : plantLibrary
            .where((plant) => arabicSearchMatches(
                query, [plant.name, plant.category, plant.problems]))
            .take(8)
            .toList();
    final diseaseResults = query.isEmpty
        ? const <DiseaseInfo>[]
        : diseaseInfos
            .where((disease) => arabicSearchMatches(
                query, [disease.name, disease.crops, disease.signs]))
            .take(4)
            .toList();

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [deepGreen, green, Color(0xFF174D22)],
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: [
          // الفكرة الأساسية أولًا: البحث بالصورة على قمة الواجهة،
          // والطقس ودرجات الحرارة في موضع ثانوي أسفل.
          _ScanHeroCard(onScan: () => widget.onNavigate(2)),
          const SizedBox(height: 16),
          Container(
            decoration: _raised3D(radius: 18),
            child: TextField(
              textInputAction: TextInputAction.search,
              onChanged: (value) =>
                  setState(() => query = normalizeArabicSearch(value)),
              onSubmitted: (_) {
                if (plantResults.isNotEmpty) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          PlantDetailPage(plant: plantResults.first),
                    ),
                  );
                }
              },
              decoration: const InputDecoration(
                hintText: 'ابحث عن محصول أو مرض أو آفة',
                prefixIcon: Icon(Icons.search, color: green),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
              ),
            ),
          ),
          if (query.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (plantResults.isEmpty && diseaseResults.isEmpty)
              const _EmptyCard(
                  text:
                      'لا توجد نتائج مطابقة في المكتبة. جرّب كلمة أقصر، زي «ذرة» أو «طماطم» أو «بياض».')
            else
              Container(
                decoration: _raised3D(radius: 18),
                child: Column(
                  children: [
                    for (final plant in plantResults)
                      ListTile(
                        leading: imagesForPlant(plant.name).isEmpty
                            ? CircleAvatar(
                                backgroundColor: const Color(0xFFEAF5EA),
                                child: Icon(plant.icon, color: green),
                              )
                            : ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Image.memory(
                                  imagesForPlant(plant.name).first.bytes,
                                  width: 44,
                                  height: 44,
                                  fit: BoxFit.cover,
                                ),
                              ),
                        title: Text(plant.name,
                            style:
                                const TextStyle(fontWeight: FontWeight.w900)),
                        subtitle: Text('${plant.category} • ${plant.season}'),
                        trailing:
                            const Icon(Icons.arrow_back_ios_new, size: 16),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PlantDetailPage(plant: plant),
                          ),
                        ),
                      ),
                    for (final disease in diseaseResults)
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: const Color(0xFFFFF3E0),
                          child: Icon(disease.icon, color: green),
                        ),
                        title: Text(disease.name,
                            style:
                                const TextStyle(fontWeight: FontWeight.w900)),
                        subtitle: Text('مرض/آفة • ${disease.crops}'),
                        trailing:
                            const Icon(Icons.arrow_back_ios_new, size: 16),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DetailPage(
                              title: disease.name,
                              subtitle: disease.crops,
                              body:
                                  'العلامات:\n${disease.signs}\n\nالوقاية:\n${disease.prevention}\n\nالتشخيص من الصورة استرشادي، أكّده مع مهندس زراعي قبل الرش.',
                              icon: disease.icon,
                              colors: disease.colors,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 24),
          _HomeGroup(
            title: 'افحص واسأل',
            subtitle: 'أهم خدمة أولًا: صوّر، اتكلم، واسأل',
            tiles: [
              (Icons.center_focus_strong, 'افحص نباتك', () => widget.onNavigate(2)),
              (Icons.mic, 'طبيب الحقل الصوتي', () => widget.onNavigate(3)),
              (Icons.support_agent, 'مستشار حصاد', () => widget.onNavigate(3)),
              (
                Icons.menu_book_outlined,
                'مكتبة النباتات',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const LibraryPage()),
                    )
              ),
            ],
          ),
          const SizedBox(height: 24),
          _HomeGroup(
            title: 'مزرعتي',
            subtitle: 'محاصيلك ومواعيدك وحساباتك في مكان واحد',
            tiles: [
              (Icons.agriculture, 'محاصيلي', () => widget.onNavigate(1)),
              (
                Icons.event_note_outlined,
                'سجلّي الزراعي',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const FarmLogPage()),
                    )
              ),
              (
                Icons.water_drop_outlined,
                'جدول الري',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const FarmLogPage()),
                    )
              ),
              (Icons.calculate_outlined, 'التسميد',
                  widget.onCalculator),
            ],
          ),
          const SizedBox(height: 18),
          _FieldStatusStrip(
            humidity: humidity,
            windSpeed: windSpeed,
            onFieldTap: () => widget.onNavigate(1),
            onWaterTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const FarmLogPage()),
            ),
          ),
          const SizedBox(height: 18),
          _WeatherCard(
            compact: true,
            loading: weatherLoading,
            error: weatherError,
            temperature: temperature,
            humidity: humidity,
            windSpeed: windSpeed,
            description: weatherDescription,
            updatedAt: weatherTime,
            forecast: forecast,
            onRefresh: _loadWeather,
          ),
          const SizedBox(height: 24),
          _HomeGroup(
            title: 'السوق والخدمات',
            subtitle: 'أسعار موثقة وبيع وخدمات للمزرعة والحديقة',
            tiles: [
              (
                Icons.price_change_outlined,
                'أسعار المحاصيل',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MarketPricesPage(
                          onAdvisor: () {
                            Navigator.of(context).pop();
                            widget.onNavigate(3);
                          },
                        ),
                      ),
                    )
              ),
              (
                Icons.storefront_outlined,
                'بورصة حصاد',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const ExchangePage()),
                    )
              ),
              (
                Icons.construction_outlined,
                'المعدات والعمالة',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const EquipmentPage()),
                    )
              ),
              (
                Icons.yard_outlined,
                'لاندسكيب وحدائق',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const LandscapingPage()),
                    )
              ),
            ],
          ),
          const SizedBox(height: 24),
          _HomeGroup(
            title: 'أدوات ذكية',
            subtitle: 'تنبيه وتحليل وتخطيط قبل القرار',
            tiles: [
              (
                Icons.map_outlined,
                'خريطة آفات المنطقة',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const PestMapPage()),
                    )
              ),
              (
                Icons.satellite_alt,
                'الاستشعار عن بعد',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const RemoteSensingPage()),
                    )
              ),
              (
                Icons.hub_outlined,
                'التوأم الرقمي',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const DigitalTwinPage()),
                    )
              ),
              (
                Icons.trending_up_outlined,
                'ربحية المحصول',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const ProfitabilityPage()),
                    )
              ),
              (
                Icons.photo_library_outlined,
                'مقارنة النمو',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const GrowthComparisonPage()),
                    )
              ),
              (
                Icons.verified_outlined,
                'التقاوي المعتمدة',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const CertifiedSeedsPage()),
                    )
              ),
              (
                Icons.groups_outlined,
                'مجتمع المزارعين',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CommunityPage(
                            onQueueSync: SupabaseService().queueSync),
                      ),
                    )
              ),
              (
                Icons.cloud_outlined,
                'مكتبة الصور',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const CloudImageLibraryPage()),
                    )
              ),
            ],
          ),
          const SizedBox(height: 24),
          _HomeGroup(
            title: 'استكشاف ومعرفة',
            subtitle: 'أراضٍ جديدة ومزارع خاصة',
            tiles: [
              (
                Icons.landscape_outlined,
                'الأراضي الصحراوية والجديدة',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => DesertLandsPage(
                          onCalculator: widget.onCalculator,
                          onLibrary: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const LibraryPage()),
                          ),
                        ),
                      ),
                    )
              ),
              (
                Icons.park_outlined,
                'مزارع النخيل والعنب',
                () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PalmGrapePage(
                          onCalculator: widget.onCalculator,
                          onLibrary: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const LibraryPage()),
                          ),
                        ),
                      ),
                    )
              ),
            ],
          ),
          const SizedBox(height: 26),
          const SectionTitle('محاصيل الموسم',
              subtitle: 'محاصيل المنيا الأساسية أولًا', dark: true),
          SizedBox(
            height: 172,
            child: crops.isEmpty
                ? const _EmptyCard(text: 'لا توجد محاصيل مطابقة للبحث.')
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    itemCount: crops.length,
                    separatorBuilder: (_, index) => const SizedBox(width: 12),
                    itemBuilder: (context, i) => _CropCard(crop: crops[i]),
                  ),
          ),
          const SizedBox(height: 26),
          const SectionTitle('أمراض وآفات شائعة',
              subtitle: 'تعرّف على العلامات الأولى قبل انتشار الإصابة',
              dark: true),
          if (diseases.isEmpty)
            const _EmptyCard(text: 'لا توجد أمراض مطابقة للبحث.')
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: diseases.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: .68,
              ),
              itemBuilder: (context, i) => _DiseaseCard(disease: diseases[i]),
            ),
          const SizedBox(height: 26),
          const SectionTitle('اقتراحات لك', dark: true),
          _SuggestionCard(
            title: 'صوّر الإصابة بصورة أوضح',
            body:
                'قرّب الكاميرا من الورقة، وصوّر وجهها وظهرها في إضاءة طبيعية دون ظل قوي.',
            icon: Icons.photo_camera_outlined,
            onTap: () => widget.onNavigate(2),
          ),
          const SizedBox(height: 12),
          _SuggestionCard(
            title: 'راجع الري قبل التسميد',
            body:
                'لا تضف السماد على تربة جافة جدًا أو مشبعة بالماء، وراجع احتياج المحصول ومرحلة النمو.',
            icon: Icons.water_outlined,
            onTap: widget.onCalculator,
          ),
        ],
      ),
    );
  }
}


/// قسم الفحص بالصورة البارز على قمة الواجهة: الفكرة الأساسية للتطبيق.
class _ScanHeroCard extends StatelessWidget {
  final VoidCallback onScan;
  const _ScanHeroCard({required this.onScan});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          top: 6,
          left: 5,
          right: -5,
          bottom: -6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [warmGold, green],
              ),
              borderRadius: BorderRadius.circular(24),
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
          decoration: _raised3D(
            radius: 24,
            gradient: const LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [Colors.white, Color(0xFFF1F7EC)],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [Color(0xFFFFF3C4), Color(0xFFDCEEDC)],
                      ),
                      border: Border.all(color: warmGold.withOpacity(.8)),
                      boxShadow: const [
                        BoxShadow(
                            color: Color(0x55000000),
                            blurRadius: 10,
                            offset: Offset(0, 6)),
                      ],
                    ),
                    child: const Icon(Icons.center_focus_strong,
                        color: green, size: 34),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ابحث بالصورة',
                          style: TextStyle(
                            fontSize: 24,
                            height: 1.25,
                            fontWeight: FontWeight.w900,
                            color: ink,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'صوّر النبات أو الإصابة واعرف اسمها وحالتها وعلاجها',
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.45,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF40513F),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: onScan,
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('صوّر الآن'),
                      style: FilledButton.styleFrom(
                        backgroundColor: green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        textStyle: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w900),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onScan,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('اختر صورة'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: green,
                        side: const BorderSide(color: green, width: 1.6),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        textStyle: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w900),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// مجموعة رئيسية بعنوان واضح وشبكة منتظمة بمقاسات موحدة.
class _HomeGroup extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<(IconData, String, VoidCallback)> tiles;
  const _HomeGroup(
      {required this.title, required this.subtitle, required this.tiles});

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 720;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(title, subtitle: subtitle, dark: true),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: tiles.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: wide ? 6 : 4,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            mainAxisExtent: 130 + ((textScale - 1) * 56).clamp(0, 48),
          ),
          itemBuilder: (context, i) => _HomeTile(tile: tiles[i]),
        ),
      ],
    );
  }
}

class _HomeTile extends StatelessWidget {
  final (IconData, String, VoidCallback) tile;
  const _HomeTile({required this.tile});

  @override
  Widget build(BuildContext context) {
    return _Pressable3D(
      onTap: tile.$3,
      child: Stack(
        children: [
          Positioned.fill(
            top: 5,
            left: 4,
            right: -4,
            bottom: -5,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [warmGold, green],
                ),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            decoration: _raised3D(
              radius: 20,
              gradient: const LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [Colors.white, Color(0xFFF1F7EC)],
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [Color(0xFFFFF3C4), Color(0xFFDCEEDC)],
                    ),
                    border: Border.all(color: warmGold.withOpacity(.75)),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x55000000),
                          blurRadius: 8,
                          offset: Offset(0, 5)),
                    ],
                  ),
                  child: Icon(tile.$1, color: green, size: 25),
                ),
                const SizedBox(height: 8),
                Text(
                  tile.$2,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.3,
                    fontWeight: FontWeight.w900,
                    color: ink,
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

class _FieldStatusStrip extends StatelessWidget {
  final int? humidity;
  final double? windSpeed;
  final VoidCallback onFieldTap;
  final VoidCallback onWaterTap;

  const _FieldStatusStrip({
    required this.humidity,
    required this.windSpeed,
    required this.onFieldTap,
    required this.onWaterTap,
  });

  @override
  Widget build(BuildContext context) {
    final fields = <(String, String, IconData)>[
      ('قصب السكر', 'متابعة الري والنمو', Icons.grass),
      ('بنجر السكر', 'متابعة الجذر والتوريد', Icons.eco),
      ('القمح', 'متابعة السنابل والري', Icons.agriculture),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('حقولك وحالة الماء',
            subtitle: 'صور ومؤشرات سريعة قبل قرار الري', dark: true),
        SizedBox(
          height: 132 +
              ((MediaQuery.textScalerOf(context).scale(1) - 1) * 54)
                  .clamp(0, 44),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            itemCount: fields.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final field = fields[i];
              final images = imagesForPlant(field.$1);
              return InkWell(
                onTap: onFieldTap,
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  width: 168,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(.14),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: warmGold.withOpacity(.5)),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (images.isNotEmpty)
                        Image.memory(images.first.bytes, fit: BoxFit.cover)
                      else
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [green, freshGreen.withOpacity(.75)],
                            ),
                          ),
                        ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Color(0xD90D3B16)],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(11),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: warmGold,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(field.$3, size: 14, color: deepGreen),
                                  const SizedBox(width: 4),
                                  const Text('حقل',
                                      style: TextStyle(
                                          color: deepGreen,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w900)),
                                ],
                              ),
                            ),
                            const Spacer(),
                            Text(field.$1,
                                maxLines: 1,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                    height: 1.25)),
                            Text(field.$2,
                                maxLines: 2,
                                style: const TextStyle(
                                    color: Color(0xFFDCE7DA),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    height: 1.35)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        InkWell(
          onTap: onWaterTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(.14),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withOpacity(.22)),
            ),
            child: Row(
              children: [
                const Icon(Icons.water_drop, color: warmGold, size: 21),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('مؤشر الماء والجو',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w900,
                              height: 1.3)),
                      Text(
                        humidity == null
                            ? 'راجع رطوبة التربة قبل الري'
                            : 'رطوبة الجو $humidity%${windSpeed == null ? '' : ' • الرياح ${windSpeed!.round()} كم/س'} — راجع التربة قبل الري',
                        style: const TextStyle(
                            color: Color(0xFFDCE7DA),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            height: 1.4),
                      ),
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: humidity == null
                              ? .35
                              : (humidity! / 100).clamp(.05, 1),
                          minHeight: 7,
                          backgroundColor: Colors.white.withOpacity(.22),
                          valueColor:
                              const AlwaysStoppedAnimation<Color>(warmGold),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.arrow_back_ios_new, color: warmGold, size: 15),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _WeatherCard extends StatelessWidget {
  final bool loading;
  final String? error;
  final double? temperature;
  final int? humidity;
  final double? windSpeed;
  final String description;
  final String? updatedAt;
  final List<Map<String, dynamic>> forecast;
  final VoidCallback onRefresh;
  final bool compact;

  const _WeatherCard({
    required this.loading,
    required this.error,
    required this.temperature,
    required this.humidity,
    required this.windSpeed,
    required this.description,
    required this.updatedAt,
    this.forecast = const [],
    required this.onRefresh,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(compact ? 11 : 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF14532D), green],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: warmGold.withOpacity(.65)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x12000000),
            blurRadius: 14,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.memory(
                  appIcons['assets/icons/weather.png']!,
                  width: compact ? 38 : 54,
                  height: compact ? 38 : 54,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.location_on,
                            color: warmGold, size: 18),
                        const SizedBox(width: 4),
                        const Expanded(
                          child: Text(
                            'المنيا • طقس اليوم',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w900,
                              height: 1.3,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'تحديث الطقس',
                          onPressed: loading ? null : onRefresh,
                          icon: const Icon(Icons.refresh,
                              color: warmGold, size: 21),
                        ),
                      ],
                    ),
                    if (loading)
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.5, color: warmGold),
                            ),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'جارٍ تحديث الطقس...',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (error != null)
                      Text(
                        error!,
                        style: const TextStyle(
                          color: Color(0xFFFFD6D6),
                          fontWeight: FontWeight.w800,
                          height: 1.5,
                        ),
                      )
                    else
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        children: [
                          Text(
                            temperature == null
                                ? '--°'
                                : '${temperature!.round()}°',
                            style: const TextStyle(
                              color: warmGold,
                              fontSize: 32,
                              height: 1,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Text(
                            description,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w900,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (!loading && error == null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _WeatherMetric(
                  icon: Icons.water_drop_outlined,
                  label:
                      humidity == null ? 'الرطوبة --%' : 'الرطوبة $humidity%',
                ),
                _WeatherMetric(
                  icon: Icons.air,
                  label: windSpeed == null
                      ? 'الرياح -- كم/س'
                      : 'الرياح ${windSpeed!.round()} كم/س',
                ),
                _WeatherMetric(
                  icon: Icons.schedule,
                  label: updatedAt == null || updatedAt!.isEmpty
                      ? 'المصدر: Open-Meteo'
                      : 'Open-Meteo • ${updatedAt!.replaceFirst('T', ' ')}',
                ),
              ],
            ),
            if (forecast.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final alert in _weatherAlerts(forecast))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4D6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.warning_amber_outlined,
                            color: Color(0xFF9A7418)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(alert,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, height: 1.5)),
                        ),
                      ],
                    ),
                  ),
                ),
              SizedBox(
                height: 84,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  itemCount: forecast.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final day = forecast[i];
                    final date = DateTime.tryParse(day['date'].toString());
                    return Container(
                      width: 84,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 9),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(date == null ? '' : '${date.day}/${date.month}',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w900)),
                          Text(
                              '${(day['min'] as num?)?.round() ?? '--'}° / ${(day['max'] as num?)?.round() ?? '--'}°'),
                          Text('مطر ${day['rain'] ?? '--'}%',
                              style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'توقعات Open-Meteo للمنيا استرشادية، راجع حالة أرضك قبل الري أو الرش.',
                style: TextStyle(
                    color: Color(0xFFDCE7DA), fontSize: 12, height: 1.5),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

List<String> _weatherAlerts(List<Map<String, dynamic>> forecast) {
  final alerts = <String>[];
  for (final day in forecast.take(3)) {
    final date = DateTime.tryParse(day['date'].toString());
    final label = date == null ? 'قريبًا' : '${date.day}/${date.month}';
    final min = (day['min'] as num?)?.toDouble();
    final max = (day['max'] as num?)?.toDouble();
    final rain = (day['rain'] as num?)?.toDouble();
    final wind = (day['wind'] as num?)?.toDouble();
    if (min != null && min <= 5) {
      alerts.add(
          'تنبيه صقيع محتمل $label: الصغرى ${min.round()}°. غطِّ الشتلات الحساسة وراجع الري بحذر.');
    }
    if (max != null && max >= 40) {
      alerts.add(
          'تنبيه موجة حر $label: العظمى ${max.round()}°. راجع رطوبة التربة وتجنب الرش وقت الحر.');
    }
    if (wind != null && wind >= 30) {
      alerts.add(
          'رياح قوية متوقعة $label (${wind.round()} كم/س): أجل الرش حتى تهدأ الرياح.');
    }
    if (rain != null && rain >= 60) {
      alerts.add(
          'احتمال مطر مرتفع $label (${rain.round()}%): راجع موعد الري والصرف قبل إضافة ماء.');
    }
  }
  return alerts.take(3).toList();
}

class _WeatherMetric extends StatelessWidget {
  final IconData icon;
  final String label;

  const _WeatherMetric({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withOpacity(.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: warmGold, size: 17),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  height: 1.3)),
        ],
      ),
    );
  }
}


/// بطاقة ثلاثية الأبعاد خفيفة: طبقة خلفية مزاحة + ظل عميق + ميلان بسيط
/// عند اللمس، من غير صور أو حركات ثقيلة تبطئ التطبيق.
class _Pressable3D extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  const _Pressable3D({required this.child, required this.onTap});
  @override
  State<_Pressable3D> createState() => _Pressable3DState();
}

class _Pressable3DState extends State<_Pressable3D> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        transform: Matrix4.identity()
          ..setEntry(3, 2, 0.0012)
          ..rotateX(_down ? 0.045 : 0)
          ..scale(_down ? 0.975 : 1.0),
        transformAlignment: Alignment.center,
        child: widget.child,
      ),
    );
  }
}

BoxDecoration _raised3D({
  Color color = Colors.white,
  double radius = 20,
  Gradient? gradient,
}) {
  return BoxDecoration(
    color: gradient == null ? color : null,
    gradient: gradient,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: warmGold.withOpacity(.65), width: 1.2),
    boxShadow: const [
      BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 10)),
      BoxShadow(color: Color(0x33D4AF37), blurRadius: 6, offset: Offset(0, 3)),
      BoxShadow(color: Color(0x99FFFFFF), blurRadius: 2, offset: Offset(0, -1)),
    ],
  );
}

class MarketPricesPage extends StatefulWidget {
  final VoidCallback onAdvisor;

  const MarketPricesPage({super.key, required this.onAdvisor});

  // Documented price snapshot, updated 2026-12-26. No invented prices:
  // every row carries its source and date, and daily wholesale prices are
  // a dated snapshot until a live official feed is connected.
  static const _officialPrices = <(String, String, String)>[
    (
      'القمح — سعر التوريد للموسم الجديد',
      '2850 جنيهًا للأردب',
      'وزارة التموين والتجارة الداخلية، 14 ديسمبر 2026'
    ),
    (
      'قصب السكر — سعر التوريد المعتمد 2025/2026',
      '2500 جنيه للطن',
      'قرار مجلس الوزراء، أغسطس 2025؛ وسعر الموسم الجديد ما زال محل دراسة مع وزارتي المالية والزراعة (وزارة التموين، 14 ديسمبر 2026)'
    ),
    (
      'بنجر السكر — سعر التوريد المعتمد 2025/2026',
      '2000 جنيه للطن',
      'قرار مجلس الوزراء، أغسطس 2025؛ وسعر الموسم الجديد ما زال محل دراسة (وزارة التموين، 14 ديسمبر 2026)'
    ),
  ];

  static const _wholesalePrices = <(String, String)>[
    ('طماطم', '12 - 20 جنيهًا للكيلو'),
    ('بطاطس', '8 - 18 جنيهًا للكيلو'),
    ('بصل أبيض', '17 - 23 جنيهًا للكيلو'),
    ('بصل أحمر', '17 - 20 جنيهًا للكيلو'),
    ('كوسة', '15 - 35 جنيهًا للكيلو'),
    ('جزر', '7 - 9 جنيهات للكيلو'),
    ('فاصوليا خضراء', '20 - 30 جنيهًا للكيلو'),
    ('ثوم', '20 - 35 جنيهًا للكيلو'),
    ('برتقال بلدي', '8 - 15 جنيهًا للكيلو'),
    ('برتقال أبو سرة', '8 - 20 جنيهًا للكيلو'),
    ('يوسفي', '8 - 20 جنيهًا للكيلو'),
    ('ليمون بلدي', '15 - 27 جنيهًا للكيلو'),
    ('جوافة', '8 - 18 جنيهًا للكيلو'),
    ('رمان', '20 - 35 جنيهًا للكيلو'),
    ('فراولة', '20 - 32 جنيهًا للكيلو'),
  ];

  @override
  State<MarketPricesPage> createState() => _MarketPricesPageState();
}

class _MarketPricesPageState extends State<MarketPricesPage> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = normalizeArabicSearch(query);
    bool matches(String value) =>
        normalizedQuery.isEmpty ||
        normalizeArabicSearch(value).contains(normalizedQuery);
    final officialPrices = MarketPricesPage._officialPrices
        .where((price) => matches('${price.$1} ${price.$2} ${price.$3}'))
        .toList();
    final wholesalePrices = MarketPricesPage._wholesalePrices
        .where((price) => matches('${price.$1} ${price.$2}'))
        .toList();
    final snapshotDate = DateTime(2026, 12, 26);
    return Scaffold(
      appBar: AppBar(title: const Text('أسعار المحاصيل وعرض المحصول')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Image.memory(
                      appIcons['assets/icons/prices.png']!,
                      width: 76,
                      height: 76,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'أسعار بمصدر وتاريخ، من غير تخمين',
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w900),
                        ),
                        SizedBox(height: 6),
                        Text(
                          'آخر تحديث للأسعار المعروضة: 26 ديسمبر 2026. أسعار الجملة لقطة بتاريخها من سوق العبور، وبتتغير كل يوم، فاتأكد من سعر يوم البيع قبل ما تقرر.',
                          style: TextStyle(
                              color: muted,
                              height: 1.65,
                              fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => const CropListingPage()),
              ),
              icon: const Icon(Icons.storefront_outlined),
              label: const Text('اعرض محصولك للبيع — بذرة البورصة'),
            ),
          ),
          const SizedBox(height: 18),
          const SectionTitle(
            'أسعار التوريد الرسمية',
            subtitle: 'المحاصيل الاستراتيجية بمصدرها وتاريخها',
          ),
          for (final price in officialPrices) ...[
            Card(
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFEAF5EA),
                  child: Icon(Icons.verified_outlined, color: green),
                ),
                title: Text(price.$1,
                    style: const TextStyle(fontWeight: FontWeight.w900)),
                subtitle: Text('${price.$2}\nالمصدر: ${price.$3}',
                    style: const TextStyle(height: 1.55)),
                isThreeLine: true,
              ),
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 14),
          Card(
            color: DateTime.now().difference(snapshotDate).inDays > 7
                ? const Color(0xFFFFF1F1)
                : const Color(0xFFEAF5EA),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'حداثة لقطة الجملة: ${priceFreshnessLabel(snapshotDate)}. الأسعار الرسمية مرتبطة بموسمها ومصدرها، وأسعار الجملة ليست تحديثًا يوميًا حيًا قبل ربط مصدر موثق.',
                style:
                    const TextStyle(height: 1.6, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('prices_search'),
            onChanged: (value) => setState(() => query = value),
            decoration: const InputDecoration(
              hintText: 'ابحث عن محصول أو سعر',
              prefixIcon: Icon(Icons.search, color: green),
            ),
          ),
          if (officialPrices.isEmpty)
            const _EmptyCard(text: 'لا توجد أسعار رسمية مطابقة للبحث.'),
          const SizedBox(height: 8),
          const SectionTitle(
            'أسعار جملة سوق العبور',
            subtitle:
                'لقطة 26 ديسمبر 2026 من الأسعار المعلنة بسوق العبور للجملة، والمدى حسب الجودة والحجم',
          ),
          for (final price in wholesalePrices) ...[
            Card(
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFEAF5EA),
                  child: Icon(Icons.storefront_outlined, color: green),
                ),
                title: Text(price.$1,
                    style: const TextStyle(fontWeight: FontWeight.w900)),
                subtitle: const Text(
                  'المصدر: الأسعار المعلنة بسوق العبور للجملة • السوق: العبور • التاريخ: 26 ديسمبر 2026',
                  style: TextStyle(height: 1.45),
                ),
                isThreeLine: true,
                trailing: SizedBox(
                  width: 104,
                  child: Text(
                    price.$2,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    style: const TextStyle(
                        color: green, fontWeight: FontWeight.w900),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (wholesalePrices.isEmpty)
            const _EmptyCard(text: 'لا توجد أسعار جملة مطابقة للبحث.'),
          const SizedBox(height: 14),
          LocalPriceReportsSection(
            onQueueSync: SupabaseService().queueSync,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: widget.onAdvisor,
            icon: const Icon(Icons.support_agent),
            label: const Text('اسأل مستشار حصاد عن توقيت البيع'),
          ),
          const SizedBox(height: 12),
          const Text(
            'قبل البيع قارن السعر بنفس الوحدة والجودة ومكان التسليم، وخصم النقل والعمولة والفاقد. أي سعر من المستشار يحتاج تأكيدًا من السوق أو جهة رسمية في يوم البيع.',
            style: TextStyle(height: 1.65, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _CropCard extends StatelessWidget {
  final CropInfo crop;

  const _CropCard({required this.crop});

  @override
  Widget build(BuildContext context) {
    return _Pressable3D(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(
            title: crop.name,
            subtitle: '${crop.category} • ${crop.season}',
            body: crop.summary,
            icon: crop.icon,
            colors: crop.colors,
          ),
        ),
      ),
      child: Container(
        width: 142,
        padding: const EdgeInsets.all(14),
        decoration: _raised3D(
          radius: 18,
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: crop.colors,
          ),
        ),
        child: Stack(
          children: [
            if (imagesForPlant(crop.name).isNotEmpty)
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Image.memory(
                    imagesForPlant(crop.name).first.bytes,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            const Positioned(
              left: -22,
              top: -18,
              child:
                  CircleAvatar(radius: 48, backgroundColor: Color(0x22FFFFFF)),
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(16)),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0x99000000)],
                  ),
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(crop.icon, color: Colors.white, size: 44),
                const Spacer(),
                Text(
                  crop.name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    height: 1.3,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(crop.season,
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 12.5, height: 1.35)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DiseaseCard extends StatelessWidget {
  final DiseaseInfo disease;

  const _DiseaseCard({required this.disease});

  /// صورة ميدانية حقيقية موثقة الترخيص من مكتبة صور التطبيق لكل مرض.
  PlantImage? get _photo {
    const wanted = <String, (String, String)>{
      'البياض الدقيقي': ('العنب', 'البياض الدقيقي — نمو أبيض على العناقيد'),
      'البياض الزغبي': ('العنب', 'البياض الزغبي — نمو زغبي أسفل الورقة'),
      'الندوة المتأخرة': ('البطاطس', 'الندوة المتأخرة'),
      'العفن الأسود': ('الفاصوليا', 'العفن الأسود'),
      'العفن الرمادي': ('الفراولة', 'العفن الرمادي'),
      'العناكب الحمراء': ('الفاصوليا', 'العناكب الحمراء'),
    };
    (String, String)? key;
    for (final entry in wanted.entries) {
      if (disease.name.startsWith(entry.key)) key = entry.value;
    }
    if (key == null) return null;
    for (final image in plantImages) {
      if (image.plant == key.$1 && image.condition.startsWith(key.$2)) {
        return image;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    return _Pressable3D(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(
            title: disease.name,
            subtitle: disease.crops,
            body:
                'العلامات:\n${disease.signs}\n\nالوقاية:\n${disease.prevention}\n\nالتشخيص من الصورة استرشادي، أكّده مع مهندس زراعي قبل الرش.',
            icon: disease.icon,
            colors: disease.colors,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              clipBehavior: Clip.antiAlias,
              decoration: _raised3D(
                radius: 18,
                gradient: LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: disease.colors,
                ),
              ),
              child: photo != null
                  ? Image.memory(photo.bytes, fit: BoxFit.cover)
                  : Stack(
                      children: [
                        const Positioned(
                          left: -15,
                          bottom: -22,
                          child:
                              Icon(Icons.eco, size: 92, color: Color(0x2AFFFFFF)),
                        ),
                        Center(
                            child: Icon(disease.icon,
                                color: Colors.white, size: 40)),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            disease.name,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                height: 1.35),
          ),
        ],
      ),
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  final String title;
  final String body;
  final IconData icon;
  final VoidCallback onTap;

  const _SuggestionCard({
    required this.title,
    required this.body,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        onTap: onTap,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        leading: Container(
          width: 50,
          height: 50,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [Color(0xFFFFF3C4), Color(0xFFDCEEDC)],
            ),
            border: Border.all(color: warmGold.withOpacity(.75)),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x55000000),
                  blurRadius: 9,
                  offset: Offset(0, 5)),
            ],
          ),
          child: Icon(icon, color: green, size: 24),
        ),
        title: Text(title,
            style: const TextStyle(
                fontSize: 15.5, fontWeight: FontWeight.w800, height: 1.35)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 5),
          child:
              Text(body, style: const TextStyle(fontSize: 13.5, height: 1.55)),
        ),
        trailing: const Icon(Icons.arrow_back_ios_new, size: 15, color: green),
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  final String text;

  const _EmptyCard({required this.text});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Center(child: Text(text, style: const TextStyle(color: muted))),
      ),
    );
  }
}

class DetailPage extends StatelessWidget {
  final String title;
  final String subtitle;
  final String body;
  final IconData icon;
  final List<Color> colors;

  const DetailPage({
    super.key,
    required this.title,
    required this.subtitle,
    required this.body,
    required this.icon,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            height: 220,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: colors),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Center(child: Icon(icon, color: Colors.white, size: 110)),
          ),
          const SizedBox(height: 20),
          Text(title,
              style:
                  const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
          Text(subtitle,
              style:
                  const TextStyle(color: green, fontWeight: FontWeight.bold)),
          const SizedBox(height: 14),
          Text(body, style: const TextStyle(fontSize: 17, height: 1.8)),
        ],
      ),
    );
  }
}

class FarmPage extends StatefulWidget {
  final int initialTab;
  final VoidCallback onScan;
  final VoidCallback onCalculator;

  const FarmPage({
    super.key,
    this.initialTab = 0,
    required this.onScan,
    required this.onCalculator,
  });

  @override
  State<FarmPage> createState() => _FarmPageState();
}

class _FarmPageState extends State<FarmPage> {
  late int tab = widget.initialTab;
  List<String> farms = [];
  List<String> tasks = [];
  List<String> scans = [];
  List<String> schedules = [];
  List<String> history = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      farms = prefs.getStringList('farms') ?? [];
      tasks = prefs.getStringList('tasks') ?? [];
      scans = prefs.getStringList('scans') ?? [];
      schedules = prefs.getStringList('schedules') ?? [];
      history = prefs.getStringList('history_events') ?? [];
    });
  }

  Future<void> _addItem({
    required String title,
    required String hint,
    required String key,
    required String eventType,
  }) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getStringList(key) ?? [];
    await prefs.setStringList(key, [value, ...current].take(50).toList());
    await addHistoryEvent(eventType, title, value);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.agriculture),
                  label: Text('مزرعتي')),
              ButtonSegment(
                  value: 1, icon: Icon(Icons.task_alt), label: Text('المهام')),
              ButtonSegment(
                  value: 2, icon: Icon(Icons.history), label: Text('السجل')),
            ],
            selected: {tab},
            onSelectionChanged: (values) => setState(() => tab = values.first),
          ),
          const SizedBox(height: 20),
          if (tab == 0) ..._farmTab(),
          if (tab == 1) ..._tasksTab(),
          if (tab == 2) ..._historyTab(),
        ],
      ),
    );
  }

  List<Widget> _farmTab() {
    return [
      Row(
        children: [
          const Expanded(child: SectionTitle('مزارعي ومحاصيلي')),
          FilledButton.icon(
            onPressed: () => _addItem(
              title: 'إضافة مزرعة أو محصول',
              hint: 'مثال: أرض ملوي — بنجر السكر — 2 فدان',
              key: 'farms',
              eventType: 'farm',
            ),
            icon: const Icon(Icons.add),
            label: const Text('إضافة'),
          ),
        ],
      ),
      if (farms.isEmpty)
        _EmptyAction(
          icon: Icons.agriculture_outlined,
          title: 'مزرعتك فارغة بعد',
          body:
              'أضف أول مزرعة أو محصول، وتابع الري والتسميد والفحص والحصاد من مكان واحد.',
          button: 'أضف أول محصول',
          onTap: () => _addItem(
            title: 'إضافة مزرعة أو محصول',
            hint: 'مثال: أرض ملوي — بنجر السكر — 2 فدان',
            key: 'farms',
            eventType: 'farm',
          ),
        )
      else
        for (final farm in farms)
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFEAF5EA),
                child: Icon(Icons.eco, color: green),
              ),
              title: Text(farm,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle:
                  const Text('محفوظ على هذا الجهاز حتى تفعيل الحساب السحابي'),
            ),
          ),
      const SizedBox(height: 18),
      Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: widget.onScan,
              icon: const Icon(Icons.camera_alt),
              label: const Text('فحص نبات'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: widget.onCalculator,
              icon: const Icon(Icons.water_drop_outlined),
              label: const Text('حاسبة الري'),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _tasksTab() {
    return [
      Row(
        children: [
          const Expanded(child: SectionTitle('مهام قادمة')),
          FilledButton.icon(
            onPressed: () => _addItem(
              title: 'إضافة مهمة',
              hint: 'مثال: ري البنجر صباح الخميس',
              key: 'tasks',
              eventType: 'task',
            ),
            icon: const Icon(Icons.add),
            label: const Text('مهمة'),
          ),
        ],
      ),
      if (tasks.isEmpty)
        const _EmptyCard(text: 'لا توجد مهام محفوظة بعد.')
      else
        for (final entry in tasks.asMap().entries)
          Card(
            child: CheckboxListTile(
              value: false,
              onChanged: (_) async {
                final prefs = await SharedPreferences.getInstance();
                final updated = [...tasks]..removeAt(entry.key);
                await prefs.setStringList('tasks', updated);
                await addHistoryEvent('task_done', 'إتمام مهمة', entry.value);
                await _load();
              },
              title: Text(entry.value),
              subtitle: const Text('اضغط عند إتمام المهمة لحفظها في السجل'),
            ),
          ),
    ];
  }

  List<Widget> _historyTab() {
    final events = <Map<String, dynamic>>[];
    for (final raw in history) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) events.add(decoded);
      } catch (_) {
        events.add({'title': 'حدث محفوظ', 'description': raw, 'date': ''});
      }
    }
    return [
      const SectionTitle(
        'سجلّي الزراعي',
        subtitle:
            'محاصيلك ومواعيد الري والعزيق والتسميد والمكافحة والحصاد، مع تذكير بالعمليات القادمة والمتأخرة',
      ),
      FilledButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const FarmLogPage()),
        ),
        icon: const Icon(Icons.event_note_outlined),
        label: const Text('افتح سجلّي الزراعي وجدول العمليات'),
      ),
      const SizedBox(height: 16),
      if (events.isEmpty && scans.isEmpty && schedules.isEmpty)
        const _EmptyCard(
            text: 'لا يوجد تاريخ محفوظ بعد. ابدأ بفحص نبات أو حساب جدول ري.'),
      for (final event in events)
        _HistoryTile(
          icon: Icons.timeline,
          title: event['title']?.toString() ?? 'حدث',
          body: event['description']?.toString() ?? '',
          date: formatDate(event['date']?.toString()),
        ),
      for (final scan in scans)
        _HistoryTile(
          icon: Icons.center_focus_strong,
          title: 'فحص نبات',
          body: scan,
          date: '',
        ),
      for (final schedule in schedules)
        _HistoryTile(
          icon: Icons.water_drop_outlined,
          title: 'جدول ري وتسميد',
          body: schedule,
          date: '',
        ),
    ];
  }
}

class _EmptyAction extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final String button;
  final VoidCallback onTap;

  const _EmptyAction({
    required this.icon,
    required this.title,
    required this.body,
    required this.button,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            CircleAvatar(
              radius: 42,
              backgroundColor: const Color(0xFFEAF5EA),
              child: Icon(icon, color: green, size: 44),
            ),
            const SizedBox(height: 14),
            Text(title,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 7),
            Text(body,
                textAlign: TextAlign.center,
                style: const TextStyle(color: muted, height: 1.6)),
            const SizedBox(height: 16),
            FilledButton(onPressed: onTap, child: Text(button)),
          ],
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final String date;

  const _HistoryTile({
    required this.icon,
    required this.title,
    required this.body,
    required this.date,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: const Color(0xFFFFF4D6),
          child: Icon(icon, color: const Color(0xFF9A7418)),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(date.isEmpty ? body : '$body\n$date'),
        isThreeLine: date.isNotEmpty,
      ),
    );
  }
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجلّي الزراعي')),
      body: FarmPage(
        initialTab: 2,
        onScan: () => Navigator.of(context).pop(),
        onCalculator: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const CalculatorPage()),
        ),
      ),
    );
  }
}

class FarmLogPage extends StatefulWidget {
  final String? initialPlant;
  const FarmLogPage({super.key, this.initialPlant});

  @override
  State<FarmLogPage> createState() => _FarmLogPageState();
}

class _FarmLogPageState extends State<FarmLogPage> {
  List<Map<String, dynamic>> crops = [];
  String selectedPlant = 'بنجر السكر';
  String unit = 'فدان';
  DateTime plantingDate = DateTime.now();
  final areaController = TextEditingController(text: '1');

  @override
  void initState() {
    super.initState();
    if (widget.initialPlant != null &&
        plantLibrary.any((p) => p.name == widget.initialPlant)) {
      selectedPlant = widget.initialPlant!;
    }
    _load();
  }

  @override
  void dispose() {
    areaController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('farm_log_crops') ?? [];
    if (!mounted) return;
    setState(() {
      crops = raw
          .map((item) {
            try {
              final decoded = jsonDecode(item);
              return decoded is Map<String, dynamic>
                  ? decoded
                  : <String, dynamic>{};
            } catch (_) {
              return <String, dynamic>{};
            }
          })
          .where((item) => item.isNotEmpty)
          .toList();
    });
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('farm_log_crops', crops.map(jsonEncode).toList());
    await HasadNotifications.requestPermission();
    await HasadNotifications.scheduleFarmReminders();
  }

  int _durationDays(PlantInfo plant) {
    const known = <String, int>{
      'قصب السكر': 360,
      'بنجر السكر': 210,
      'القمح': 150,
      'الذرة الشامية': 120,
      'البرسيم': 180,
      'القطن': 210,
      'الأرز': 150,
      'الفول البلدي': 150,
      'الطماطم': 140,
      'البطاطس': 120,
      'البصل': 150,
      'الثوم': 180,
      'الخيار': 80,
      'الكوسة': 70,
      'الباذنجان': 160,
      'الفلفل': 160,
      'الفراولة': 180,
    };
    if (known.containsKey(plant.name)) return known[plant.name]!;
    switch (plant.category) {
      case 'فواكه':
        return 365;
      case 'نباتات زينة':
        return 180;
      case 'خضر':
        return 100;
      case 'أعشاب عطرية وطبية':
        return 100;
      default:
        return 150;
    }
  }

  int _irrigationInterval(PlantInfo plant) {
    switch (plant.category) {
      case 'خضر':
      case 'أعشاب عطرية وطبية':
        return 6;
      case 'نباتات زينة':
        return 7;
      case 'فواكه':
        return 14;
      default:
        return 12;
    }
  }

  List<Map<String, dynamic>> _generateOps(PlantInfo plant, DateTime start) {
    final duration = _durationDays(plant);
    final ops = <Map<String, dynamic>>[];
    var seq = 0;
    void add(String type, String title, int dayOffset) {
      if (dayOffset < 0 || dayOffset > duration) return;
      ops.add({
        'id': '${DateTime.now().microsecondsSinceEpoch}-${seq++}',
        'type': type,
        'title': title,
        'date': start.add(Duration(days: dayOffset)).toIso8601String(),
        'done': false,
      });
    }

    final interval = _irrigationInterval(plant);
    for (var day = interval; day < duration; day += interval) {
      add('ري', 'ري ${plant.name}', day);
    }
    if (plant.category == 'فواكه' || plant.category == 'نباتات زينة') {
      add('تقليم', 'تقليم وتنظيف ${plant.name}', 30);
      add('تقليم', 'تقليم خفيف وتهوية ${plant.name}', duration ~/ 2);
    } else {
      add('عزيق', 'عزيق ومكافحة حشائش ${plant.name}', 20);
      add('عزيق', 'عزيق ثانٍ وخربشة سطح التربة', 45);
      if (duration > 140) add('عزيق', 'عزيق ومراجعة الحشائش', 80);
    }
    add('تسميد', 'دفعة تسميد أولى حسب تحليل التربة', 15);
    add('تسميد', 'دفعة تسميد ثانية حسب مرحلة النمو', 40);
    if (duration > 110) {
      add('تسميد', 'دفعة تسميد قبل الإزهار أو تكوين الثمار', 70);
    }
    if (duration > 200) {
      add('تسميد', 'مراجعة التسميد في منتصف الموسم', duration ~/ 2);
    }
    add('مكافحة', 'فحص الآفات والأمراض ومكافحة عند الحاجة', 25);
    add('مكافحة', 'فحص دوري لظهر الورقة والثمار', 55);
    if (duration > 120) {
      add('مكافحة', 'فحص دوري قبل النضج', duration - 30);
    }
    add(
        'حصاد',
        plant.category == 'نباتات زينة'
            ? 'مراجعة الإزهار والتقليم الموسمي'
            : 'حصاد ${plant.name} عند اكتمال علامات النضج',
        duration);
    ops.sort((a, b) => (a['date'] as String).compareTo(b['date'] as String));
    return ops;
  }

  Future<void> _addCrop() async {
    final areaText =
        normalizeDigits(areaController.text).trim().replaceAll(',', '.');
    final areaValue = double.tryParse(areaText);
    if (areaValue == null || areaValue <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اكتب مساحة صحيحة أكبر من صفر.')),
      );
      return;
    }
    final plant = plantLibrary.firstWhere((p) => p.name == selectedPlant);
    final crop = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'plant': plant.name,
      'category': plant.category,
      'area': areaText,
      'unit': unit,
      'plantingDate': plantingDate.toIso8601String(),
      'ops': _generateOps(plant, plantingDate),
    };
    setState(() => crops = [crop, ...crops]);
    await _save();
    await addHistoryEvent('farm_log', 'إضافة ${plant.name} إلى سجلّي الزراعي',
        'زراعة ${formatDate(plantingDate.toIso8601String())} — ${crop['area']} $unit');
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                'أُضيف ${plant.name} وتولّد جدول عملياته. المواعيد إرشادية وقابلة للتعديل.')),
      );
    }
  }

  List<Map<String, dynamic>> _opsOf(Map<String, dynamic> crop) {
    final raw = crop['ops'];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList()
      ..sort((a, b) =>
          (a['date']?.toString() ?? '').compareTo(b['date']?.toString() ?? ''));
  }

  String _relativeDay(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final diff = target.difference(today).inDays;
    if (diff == 0) return 'اليوم';
    if (diff == 1) return 'غدًا';
    if (diff > 1) return 'بعد $diff يوم';
    if (diff == -1) return 'متأخرة منذ يوم';
    return 'متأخرة منذ ${-diff} يوم';
  }

  Future<void> _editOpDate(
      Map<String, dynamic> crop, Map<String, dynamic> op) async {
    final current =
        DateTime.tryParse(op['date']?.toString() ?? '') ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked == null) return;
    final ops = _opsOf(crop);
    final index = ops.indexWhere((e) => e['id'] == op['id']);
    if (index < 0) return;
    ops[index]['date'] = picked.toIso8601String();
    crop['ops'] = ops;
    setState(() {});
    await _save();
  }

  Future<void> _addCustomOp(Map<String, dynamic> crop) async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('إضافة عملية'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration:
              const InputDecoration(hintText: 'مثال: رش وقائي أو عزيق إضافي'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: const Text('اختيار الموعد')),
        ],
      ),
    );
    if (title == null || title.isEmpty || !mounted) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked == null) return;
    final ops = _opsOf(crop);
    ops.add({
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'type': 'عملية',
      'title': title,
      'date': picked.toIso8601String(),
      'done': false,
    });
    crop['ops'] = ops;
    setState(() {});
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var overdue = 0;
    var dueSoon = 0;
    for (final crop in crops) {
      for (final op in _opsOf(crop)) {
        if (op['done'] == true) continue;
        final date = DateTime.tryParse(op['date']?.toString() ?? '');
        if (date == null) continue;
        final target = DateTime(date.year, date.month, date.day);
        final diff = target.difference(today).inDays;
        if (diff < 0) overdue++;
        if (diff >= 0 && diff <= 3) dueSoon++;
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('سجلّي الزراعي')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'محاصيلك ومواعيد عملياتها',
            subtitle:
                'ري وعزيق وتسميد ومكافحة وحصاد بمواعيد إرشادية تقريبية، محفوظة على جهازك وقابلة للتعديل',
          ),
          if (overdue > 0 || dueSoon > 0)
            Card(
              color: overdue > 0
                  ? const Color(0xFFFFF1F1)
                  : const Color(0xFFFFF4D6),
              child: ListTile(
                leading: Icon(Icons.notifications_active_outlined,
                    color: overdue > 0
                        ? const Color(0xFF9B2226)
                        : const Color(0xFF9A7418)),
                title: Text(
                  [
                    if (overdue > 0) '$overdue عملية متأخرة',
                    if (dueSoon > 0) '$dueSoon عملية اليوم أو خلال 3 أيام',
                  ].join(' • '),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
                subtitle: const Text(
                    'تذكير داخل التطبيق عند فتحه. علّم العملية كمُنجزة أو عدّل موعدها.'),
              ),
            ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('إضافة محصول أو نبات',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: selectedPlant,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'النبات من المكتبة'),
                    items: [
                      for (final plant in plantLibrary)
                        DropdownMenuItem(
                          value: plant.name,
                          child: Text('${plant.name} — ${plant.category}',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => selectedPlant = value);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: areaController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(labelText: 'المساحة'),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: unit,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'الوحدة'),
                    items: const [
                      DropdownMenuItem(value: 'فدان', child: Text('فدان')),
                      DropdownMenuItem(value: 'قيراط', child: Text('قيراط')),
                      DropdownMenuItem(
                          value: 'متر مربع', child: Text('متر مربع')),
                      DropdownMenuItem(value: 'أصيص', child: Text('أصيص')),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => unit = value);
                    },
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: plantingDate,
                        firstDate:
                            DateTime.now().subtract(const Duration(days: 730)),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) {
                        setState(() => plantingDate = picked);
                      }
                    },
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: Text(
                        'تاريخ الزراعة: ${formatDate(plantingDate.toIso8601String())}'),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _addCrop,
                      icon: const Icon(Icons.playlist_add_check),
                      label: const Text('أضف وولّد جدول العمليات'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          if (crops.isEmpty)
            const _EmptyCard(
                text:
                    'لا توجد محاصيل في سجلّك بعد. أضف محصولك وتاريخ زراعته وسيولّد التطبيق جدول عملياته.')
          else
            for (final crop in crops) ...[
              Card(
                child: ExpansionTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFEAF5EA),
                    child: Icon(Icons.eco, color: green),
                  ),
                  title: Text(
                      '${crop['plant']} — ${crop['area']} ${crop['unit']}',
                      style: const TextStyle(fontWeight: FontWeight.w900)),
                  subtitle: Text(
                      '${crop['category']} • زراعة ${formatDate(crop['plantingDate']?.toString())} • ${_opsOf(crop).where((e) => e['done'] != true).length} عملية متبقية'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              final matches = plantLibrary
                                  .where((p) => p.name == crop['plant'])
                                  .toList();
                              if (matches.isNotEmpty) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) => PlantDetailPage(
                                          plant: matches.first)),
                                );
                              }
                            },
                            icon: const Icon(Icons.menu_book_outlined),
                            label: const Text('بطاقة المكتبة'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _addCustomOp(crop),
                            icon: const Icon(Icons.add_task),
                            label: const Text('عملية'),
                          ),
                          IconButton(
                            tooltip: 'حذف المحصول من السجل',
                            onPressed: () async {
                              setState(() => crops.remove(crop));
                              await _save();
                            },
                            icon: const Icon(Icons.delete_outline,
                                color: Color(0xFF9B2226)),
                          ),
                        ],
                      ),
                    ),
                    for (final op in _opsOf(crop))
                      CheckboxListTile(
                        value: op['done'] == true,
                        onChanged: (value) async {
                          final ops = _opsOf(crop);
                          final index =
                              ops.indexWhere((e) => e['id'] == op['id']);
                          if (index < 0) return;
                          ops[index]['done'] = value ?? false;
                          crop['ops'] = ops;
                          setState(() {});
                          await _save();
                        },
                        title: Text(
                          op['title']?.toString() ?? 'عملية',
                          style: TextStyle(
                            decoration: op['done'] == true
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        subtitle: Text(
                            '${op['type']} • ${formatDate(op['date']?.toString())} • ${_relativeDay(DateTime.tryParse(op['date']?.toString() ?? '') ?? DateTime.now())}'),
                        secondary: IconButton(
                          tooltip: 'تعديل الموعد',
                          onPressed: () => _editOpDate(crop, op),
                          icon: const Icon(Icons.edit_calendar_outlined),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
          const Text(
            'المواعيد إرشادية تقريبية حسب نوع المحصول، وتتغير حسب الصنف والتربة والطقس وطريقة الري. عدّل أي موعد بما يناسب أرضك.',
            style: TextStyle(color: muted, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class LibraryPage extends StatefulWidget {
  final String? initialCategory;
  const LibraryPage({super.key, this.initialCategory});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String query = '';
  String category = 'الكل';
  String qualityFilter = 'الكل';
  Set<String> favorites = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null) category = widget.initialCategory!;
    _loadFavorites();
  }

  Future<void> _loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      favorites =
          (prefs.getStringList('library_favorite_plants_v1') ?? []).toSet();
    });
  }

  bool _hasDiseaseImage(String name) => imagesForPlant(name).any((image) {
        final text = image.condition;
        return text.contains('مرض') ||
            text.contains('آفة') ||
            text.contains('إصابة') ||
            text.contains('نقص');
      });

  @override
  Widget build(BuildContext context) {
    final plants = plantLibrary.where((plant) {
      final inCategory = category == 'الكل' || plant.category == category;
      final inQuery = query.isEmpty ||
          arabicSearchMatches(
              query, [plant.name, plant.category, plant.problems]);
      final images = imagesForPlant(plant.name);
      final inQuality = switch (qualityFilter) {
        'المفضلة' => favorites.contains(plant.name),
        'بصورة' => images.isNotEmpty,
        'صورة مرض/آفة' => _hasDiseaseImage(plant.name),
        'بيانات ناقصة' => images.isEmpty ||
            plantingGuides[plant.name] == null ||
            companionWeeds[plant.name] == null,
        _ => true,
      };
      return inCategory && inQuery && inQuality;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('مكتبة النباتات'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copyright_outlined),
            tooltip: 'مصادر الصور وتراخيصها',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ImageCreditsPage()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'كل أنواع النباتات في مكان واحد',
            subtitle:
                'محاصيل حقلية وخضر وفواكه ونباتات زينة وأعشاب — بيانات إرشادية عامة تختلف حسب التربة والصنف والطقس',
          ),
          TextField(
            textInputAction: TextInputAction.search,
            onChanged: (value) =>
                setState(() => query = normalizeArabicSearch(value)),
            decoration: const InputDecoration(
              hintText: 'ابحث باسم النبات أو المرض أو الآفة',
              prefixIcon: Icon(Icons.search, color: green),
            ),
          ),
          const SizedBox(height: 14),
          LibraryQualityCard(
            total: plantLibrary.length,
            withImage: plantLibrary
                .where((plant) => imagesForPlant(plant.name).isNotEmpty)
                .length,
            withDiseaseImage: plantLibrary
                .where((plant) => _hasDiseaseImage(plant.name))
                .length,
            withPlantingGuide: plantLibrary
                .where((plant) => plantingGuides[plant.name] != null)
                .length,
            withWeedsGuide: plantLibrary
                .where((plant) => companionWeeds[plant.name] != null)
                .length,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in const [
                'الكل',
                'المفضلة',
                'بصورة',
                'صورة مرض/آفة',
                'بيانات ناقصة',
              ])
                ChoiceChip(
                  label: Text(item),
                  selected: qualityFilter == item,
                  onSelected: (_) async {
                    setState(() => qualityFilter = item);
                    await _loadFavorites();
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in ['الكل', ...plantCategories])
                ChoiceChip(
                  label: Text(item),
                  selected: category == item,
                  onSelected: (_) => setState(() => category = item),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '${plants.length} نبات',
            style: const TextStyle(fontWeight: FontWeight.w800, color: muted),
          ),
          const SizedBox(height: 10),
          if (plants.isEmpty)
            const _EmptyCard(
                text:
                    'لا توجد نباتات مطابقة. جرّب كلمة بحث أخرى أو فئة مختلفة.')
          else
            for (final plant in plants) ...[
              Card(
                child: ListTile(
                  leading: imagesForPlant(plant.name).isEmpty
                      ? CircleAvatar(
                          backgroundColor: const Color(0xFFEAF5EA),
                          child: Icon(plant.icon, color: green),
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.memory(
                            imagesForPlant(plant.name).first.bytes,
                            width: 56,
                            height: 56,
                            fit: BoxFit.cover,
                          ),
                        ),
                  title: Text(plant.name,
                      style: const TextStyle(fontWeight: FontWeight.w900)),
                  subtitle: Text(
                      '${plant.category} • ${plant.season}\n${plant.summary}'),
                  isThreeLine: true,
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => PlantDetailPage(plant: plant)),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

class PlantDetailPage extends StatelessWidget {
  final PlantInfo plant;
  const PlantDetailPage({super.key, required this.plant});

  @override
  Widget build(BuildContext context) {
    final sections = <(String, String)>[
      ('الموسم', plant.season),
      ('نبذة', plant.summary),
      ('الري', plant.irrigation),
      ('التسميد', plant.fertilization),
      ('الحصاد أو التقليم', plant.harvest),
      ('أشهر الأمراض والآفات', plant.problems),
      ('الوقاية والعناية', plant.prevention),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(plant.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Card(
            color: const Color(0xFFEAF5EA),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 34,
                    backgroundColor: green,
                    child: Icon(plant.icon, color: Colors.white, size: 36),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(plant.name,
                            style: const TextStyle(
                                fontSize: 22, fontWeight: FontWeight.w900)),
                        Text('${plant.category} • ${plant.season}',
                            style: const TextStyle(color: muted)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: PlantFavoriteButton(plantName: plant.name),
          ),
          if (imagesForPlant(plant.name).isNotEmpty) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(imagesForPlant(plant.name).first.bytes,
                  height: 220, width: double.infinity, fit: BoxFit.cover),
            ),
            const SizedBox(height: 6),
            Text(
              '${plant.name} — ${imagesForPlant(plant.name).first.condition} • ${imagesForPlant(plant.name).first.license}',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            if (imagesForPlant(plant.name).length > 1) ...[
              const SizedBox(height: 12),
              const SectionTitle('صور الحالة والأمراض'),
              const SizedBox(height: 8),
              SizedBox(
                height: 150,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  itemCount: imagesForPlant(plant.name).length - 1,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 10),
                  itemBuilder: (context, i) {
                    final img = imagesForPlant(plant.name)[i + 1];
                    return SizedBox(
                      width: 150,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.memory(img.bytes,
                                height: 110, width: 150, fit: BoxFit.cover),
                          ),
                          const SizedBox(height: 4),
                          Text(img.condition,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w700)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
          const SizedBox(height: 14),
          for (final section in sections) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(section.$1,
                        style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 6),
                    Text(section.$2, style: const TextStyle(height: 1.7)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (companionWeeds[plant.name] != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('الحشائش المصاحبة وطريقة التعامل معها',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final weedName
                            in companionWeeds[plant.name]!.weeds)
                          ActionChip(
                            label: Text(weedName),
                            backgroundColor: const Color(0xFFEAF5EA),
                            side: const BorderSide(color: Color(0xFFDCE7DA)),
                            onPressed: () {
                              final matches = plantLibrary
                                  .where((p) => p.name == weedName)
                                  .toList();
                              if (matches.isNotEmpty) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) => PlantDetailPage(
                                          plant: matches.first)),
                                );
                              }
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(companionWeeds[plant.name]!.handling,
                        style: const TextStyle(height: 1.7)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (plantingGuides[plant.name] != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        plant.category == 'حشائش'
                            ? 'مواعيد الظهور والإزالة'
                            : 'مواعيد الزراعة والحصاد',
                        style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Text(
                        '${plant.category == 'حشائش' ? 'موعد الظهور' : 'موعد الزراعة'}: ${plantingGuides[plant.name]!.planting}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        'مدة البقاء في الأرض: ${plantingGuides[plant.name]!.duration}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        '${plant.category == 'حشائش' ? 'موعد الإزالة' : 'موعد الحصاد وعلامات النضج'}: ${plantingGuides[plant.name]!.harvestTime}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        '${plant.category == 'حشائش' ? 'طريقة التعامل' : 'طريقة الحصاد وبعده'}: ${plantingGuides[plant.name]!.harvestMethod}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    const Text(
                        'مواعيد إرشادية لمصر والمنيا وتختلف بالصنف والطقس وطريقة الري. سجّل محصولك في سجلّي الزراعي لتوليد مواعيد عملياته.',
                        style: TextStyle(color: muted, height: 1.6)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (officialNotes[plant.name] != null) ...[
            Card(
              color: const Color(0xFFFFF8E1),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('من المصادر الرسمية المصرية',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Text(officialNotes[plant.name]!.text,
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text('المصدر: ${officialNotes[plant.name]!.source}',
                        style: const TextStyle(color: muted, height: 1.6)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (commercialFarmGuides[plant.name] != null)
            for (final section in commercialFarmGuides[plant.name]!) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(section.$1,
                          style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              color: green)),
                      const SizedBox(height: 6),
                      Text(section.$2, style: const TextStyle(height: 1.7)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => FarmLogPage(initialPlant: plant.name)),
              ),
              icon: const Icon(Icons.event_note_outlined),
              label: const Text('أضف إلى سجلّي وولّد المواعيد'),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'بيانات إرشادية عامة. الكميات الدقيقة للري والتسميد والمبيدات تحتاج تحليل تربة ومراجعة مهندس زراعي حسب الصنف والمنطقة والطقس.',
            style: TextStyle(fontWeight: FontWeight.w800, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class ImageCreditsPage extends StatelessWidget {
  const ImageCreditsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('مصادر الصور وتراخيصها')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'صور مكتبة النباتات',
            subtitle:
                'كل الصور من Wikimedia Commons بتراخيص مفتوحة، ومذكور تحت كل صورة مؤلفها وترخيصها ورابط صفحة مصدرها كما هو موثق فيها. التعديل الوحيد على الصور هو تصغير أبعادها وضغطها داخل التطبيق دون تغيير محتواها. صور CC BY-SA تبقى خاضعة لترخيصها الأصلي.',
          ),
          const SizedBox(height: 12),
          for (final img in plantImages) ...[
            Card(
              child: ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.memory(img.bytes,
                      width: 52, height: 52, fit: BoxFit.cover),
                ),
                title: Text('${img.plant} — ${img.condition}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: SelectableText(
                    'المؤلف: ${img.author}\nالمصدر: ${img.source} • الترخيص: ${img.license}\nصفحة المصدر: ${img.sourcePage}'),
                isThreeLine: true,
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

typedef ScanPage = PlantScannerScreen;

class GeminiPlantScannerService {
  Future<Map<String, dynamic>> analyze(File image) async {
    if (!aiServiceConfigured) {
      throw GeminiException(
        'خدمة الذكاء غير مضبوطة في هذه النسخة. يلزم ربطها بخادم وسيط آمن قبل النشر.',
      );
    }
    final bytes = await image.readAsBytes();
    final lowerPath = image.path.toLowerCase();
    final mime = lowerPath.endsWith('.png')
        ? 'image/png'
        : lowerPath.endsWith('.webp')
            ? 'image/webp'
            : lowerPath.endsWith('.heic')
                ? 'image/heic'
                : lowerPath.endsWith('.heif')
                    ? 'image/heif'
                    : 'image/jpeg';
    const prompt =
        'أنت خبير نباتات ومهندس زراعي يعرف نباتات مصر والمنطقة العربية. مهمتك الأولى التعرف على النبات نفسه من الصورة حتى لو كان سليمًا، وليس البحث عن مرض فقط. يشمل التعرف المحاصيل والخضر والفواكه ونباتات الزينة والأعشاب والنباتات الطبية وحشائش الحقول، ومن أي جزء ظاهر: النبات الكامل أو الجذور أو السيقان أو الأوراق أو الأزهار أو الثمار أو البذور. اذكر في growth_stage الجزء الظاهر في الصورة ومرحلة النمو، وفي notes نبّه صراحة إذا كان النبات يشبه نباتًا آخر أو حشيشة تشبه المحصول، ولا تؤكد الاسم عند الشبه. أعد JSON فقط دون أي شرح، بالمفاتيح التالية وبالعربية البسيطة: crop_name اسم النبات بالعربي، is_healthy قيمة منطقية true أو false، disease_name اسم المرض أو الآفة أو "لا توجد إصابة ظاهرة"، severity واحدة فقط من: لا توجد، منخفضة، متوسطة، عالية، confidence رقم من 0 إلى 100 يمثل ثقة التعرف، treatment_steps مصفوفة من 3 خطوات بس، كل خطوة جملة قصيرة بالمصري السهل وفيها عمل واحد فقط، من غير إنجليزي ومن غير جرعات مبيدات محددة، prevention_tip نصيحة وقاية واحدة في جملة قصيرة بالمصري السهل، plant_type نوع النبات، growth_stage مرحلة النمو أو غير واضحة، care طريقة العناية في جملة أو جملتين بالمصري السهل، notes ملحوظة قصيرة عند عدم وضوح الصورة. alternatives مصفوفة بحد أقصى احتمالين بديلين حقيقيين فقط، وكل عنصر فيه disease_name وconfidence من 0 إلى 100 أقل من أو تساوي الثقة الأساسية وreason سبب الشبه بجملة قصيرة وdistinguishing_check علامة واحدة تفرّق بين الاحتمالين؛ إذا لم يوجد بديل معقول اجعلها مصفوفة فارغة ولا تخترع بدائل. إذا لم تكن الصورة نباتًا فاجعل crop_name "ليست صورة نبات" وis_healthy false وseverity متوسطة واذكر السبب في notes. لا تخترع اسمًا مؤكدًا عند الشك؛ اذكر أقرب احتمال واخفض confidence.';
    final text = await geminiGenerate({
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inline_data': {
                'mime_type': mime,
                'data': base64Encode(bytes),
              },
            },
          ],
        },
      ],
      'generationConfig': {'responseMimeType': 'application/json'},
    });
    return normalizeScanResult(text);
  }

  static Map<String, dynamic> normalizeScanResult(String text) {
    var clean = text.replaceAll('```json', '').replaceAll('```', '').trim();
    final start = clean.indexOf('{');
    final end = clean.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw GeminiException(
        'رجع Gemini بنتيجة غير منظمة. جرّب إعادة الفحص بصورة أوضح.',
      );
    }
    clean = clean.substring(start, end + 1);
    Object? decoded;
    try {
      decoded = jsonDecode(clean);
    } catch (_) {
      throw GeminiException(
        'تعذر قراءة نتيجة الفحص. جرّب إعادة الفحص بصورة أوضح.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw GeminiException('رجع Gemini بنتيجة غير مفهومة. أعد الفحص.');
    }
    final raw = decoded;
    String textValue(List<String> keys, String fallback) {
      for (final key in keys) {
        final value = raw[key]?.toString().trim() ?? '';
        if (value.isNotEmpty && value != 'null') return value;
      }
      return fallback;
    }

    final cropName =
        textValue(['crop_name', 'plant_name', 'crop'], 'نبات غير مؤكد');
    final diseaseName = textValue(
      ['disease_name', 'disease'],
      'لا توجد إصابة ظاهرة',
    );
    final healthyRaw = raw['is_healthy'];
    final isHealthy = healthyRaw is bool
        ? healthyRaw
        : healthyRaw?.toString().toLowerCase() == 'true' ||
            diseaseName.contains('لا توجد');
    var severity = textValue(['severity'], isHealthy ? 'لا توجد' : 'متوسطة');
    if (isHealthy || diseaseName.contains('لا توجد')) {
      severity = 'لا توجد';
    } else if (severity.contains('عال') || severity.contains('شديد')) {
      severity = 'عالية';
    } else if (severity.contains('منخفض') || severity.contains('خفيف')) {
      severity = 'منخفضة';
    } else {
      severity = 'متوسطة';
    }
    final confidenceRaw = raw['confidence'];
    var confidence = confidenceRaw is num
        ? confidenceRaw.toDouble()
        : double.tryParse(
              normalizeDigits(confidenceRaw?.toString() ?? '')
                  .replaceAll('%', '')
                  .trim(),
            ) ??
            0;
    if (confidence > 0 && confidence <= 1) confidence *= 100;
    confidence = confidence.clamp(0, 100).toDouble();

    final stepsRaw = raw['treatment_steps'] ?? raw['treatment'];
    final steps = <String>[];
    if (stepsRaw is List) {
      steps.addAll(
        stepsRaw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty),
      );
    } else if (stepsRaw != null) {
      steps.addAll(
        stepsRaw
            .toString()
            .split(RegExp(r'\n|؛|;'))
            .map((e) => e.replaceFirst(RegExp(r'^\s*[-•\d.)]+\s*'), '').trim())
            .where((e) => e.isNotEmpty),
      );
    }
    if (steps.isEmpty) {
      steps.add(isHealthy
          ? 'استمر في الري والتسميد المعتدل وراقب النبات دوريًا.'
          : 'اعزل الجزء المصاب وراجع مهندسًا زراعيًا قبل أي رش.');
    }

    final alternatives = normalizeScanAlternatives(
      raw['alternatives'] ?? raw['alternative_diagnoses'],
      primaryName: diseaseName,
      primaryConfidence: confidence.round(),
    );
    return {
      'crop_name': cropName,
      'is_healthy': isHealthy,
      'disease_name': diseaseName,
      'severity': severity,
      'confidence': confidence.round(),
      'treatment_steps': steps.take(5).toList(),
      'prevention_tip': textValue(
        ['prevention_tip', 'prevention'],
        'افحص ظهر الورقة دوريًا وحافظ على التهوية والصرف الجيد.',
      ),
      'plant_type': textValue(['plant_type'], 'غير محدد'),
      'growth_stage': textValue(['growth_stage'], 'غير واضحة'),
      'care': textValue(['care'], ''),
      'notes': textValue(['notes'], ''),
      'alternatives': alternatives.map((item) => item.toJson()).toList(),
      'needs_clearer_photo': scanNeedsClearerPhoto(
        confidence: confidence.round(),
        alternatives: alternatives,
      ),
    };
  }
}

class PlantScannerScreen extends StatefulWidget {
  const PlantScannerScreen({super.key});

  @override
  State<PlantScannerScreen> createState() => _PlantScannerScreenState();
}

class _PlantScannerScreenState extends State<PlantScannerScreen> {
  final _scanner = GeminiPlantScannerService();
  final _speech = stt.SpeechToText();
  final _noteController = TextEditingController();
  File? image;
  bool loading = false;
  bool saved = false;
  bool speechReady = false;
  bool listening = false;
  String? error;
  String? speechMessage;
  String? selectedLocale;
  String _noteBeforeSpeech = '';
  Map<String, dynamic>? result;
  List<Map<String, dynamic>> reports = [];
  List<PendingScanJob> pendingJobs = [];
  bool pendingBusy = false;
  bool lastFailureWasConnectivity = false;

  @override
  void initState() {
    super.initState();
    _loadReports();
    _loadPendingJobs();
  }

  @override
  void dispose() {
    _speech.cancel();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _loadReports() async {
    final prefs = await SharedPreferences.getInstance();
    final rawReports = prefs.getStringList('plant_scan_reports') ?? [];
    final loaded = <Map<String, dynamic>>[];
    for (final raw in rawReports) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) loaded.add(decoded);
      } catch (_) {
        // Ignore one corrupted local report.
      }
    }
    if (loaded.isEmpty) {
      final old = prefs.getStringList('scans') ?? [];
      loaded.addAll(old.map((item) => {'legacy': item}));
    }
    if (mounted) setState(() => reports = loaded);
  }

  Future<void> _loadPendingJobs() async {
    final jobs = await PendingScanStore().load();
    if (mounted) setState(() => pendingJobs = jobs);
    if (jobs.isEmpty) {
      await HasadNotifications.cancelOne('pending-scan-retry');
    }
  }

  Future<void> _queuePendingScan() async {
    if (image == null || pendingBusy) return;
    setState(() => pendingBusy = true);
    try {
      var job = await PendingScanStore().enqueue(
        image!,
        note: _noteController.text,
      );
      if ((error ?? '').isNotEmpty) {
        job = job.copyWith(lastError: error);
        await PendingScanStore().update(job);
      }
      await _loadPendingJobs();
      await HasadNotifications.scheduleOne(
        id: 'pending-scan-retry',
        title: 'حصاد: فحص مؤجل',
        body: 'افتح حصاد عند عودة الإنترنت لإكمال فحص الصورة المحفوظة.',
        at: DateTime.now().add(const Duration(hours: 2)),
      );
      if (!mounted) return;
      setState(() {
        error =
            'اتحفظت الصورة بأمان على الجهاز للفحص لاحقًا (${job.id}). افتح الصفحة عند عودة الإنترنت واضغط إعادة المحاولة.';
      });
    } catch (e) {
      if (mounted) {
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => pendingBusy = false);
    }
  }

  Future<void> _deletePendingScan(PendingScanJob job) async {
    await PendingScanStore().remove(job.id);
    await _loadPendingJobs();
  }

  Future<void> _retryPendingScan(PendingScanJob job) async {
    if (pendingBusy || loading) return;
    setState(() {
      pendingBusy = true;
      loading = true;
      error = null;
    });
    try {
      final parsed = await _scanner.analyze(File(job.imagePath));
      final report = <String, dynamic>{
        ...parsed,
        'note': job.note,
        'image_path': job.imagePath,
        'saved_at': DateTime.now().toIso8601String(),
        'deferred_scan_id': job.id,
      };
      final prefs = await SharedPreferences.getInstance();
      final updated = [report, ...reports].take(50).toList();
      await prefs.setStringList(
        'plant_scan_reports',
        updated.map(jsonEncode).toList(),
      );
      await addHistoryEvent(
        'scan',
        'حفظ تقرير ${report['crop_name']} في سجل الأرض',
        '${report['disease_name']} — الخطورة ${report['severity']} — الثقة ${report['confidence']}%',
      );
      await PendingScanStore().remove(job.id);
      if (!mounted) return;
      setState(() {
        reports = updated;
        image = File(job.imagePath);
        result = parsed;
        saved = true;
        _noteController.text = job.note;
      });
      await _loadPendingJobs();
      await maybeRecordAnonymousPestReport(context, report);
      await _showResultSheet();
    } on GeminiException catch (e) {
      final updatedJob = job.copyWith(
        attempts: job.attempts + 1,
        lastError: e.message,
        nextRetryAt: DateTime.now().add(syncBackoff(job.attempts + 1)),
      );
      await PendingScanStore().update(updatedJob);
      await _loadPendingJobs();
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      final updatedJob = job.copyWith(
        attempts: job.attempts + 1,
        lastError: 'تعذر إتمام الفحص المؤجل الآن.',
        nextRetryAt: DateTime.now().add(syncBackoff(job.attempts + 1)),
      );
      await PendingScanStore().update(updatedJob);
      await _loadPendingJobs();
      if (mounted) {
        setState(() => error = 'تعذر إتمام الفحص المؤجل الآن. حاول لاحقًا.');
      }
    } finally {
      if (mounted) {
        setState(() {
          pendingBusy = false;
          loading = false;
        });
      }
    }
  }

  Future<void> _retryAllPendingScans() async {
    for (final job in List<PendingScanJob>.of(pendingJobs)) {
      await _retryPendingScan(job);
      if (error != null) break;
    }
  }

  Future<void> _pick(ImageSource source) async {
    if (loading) return;
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;
      setState(() {
        image = File(picked.path);
        result = null;
        error = null;
        saved = false;
      });
      await _scan();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        error =
            'تعذر فتح الكاميرا أو المعرض. راجع إذن الصور والكاميرا ثم حاول مرة أخرى.';
      });
    }
  }

  Future<void> _scan() async {
    if (image == null || loading) return;
    setState(() {
      loading = true;
      error = null;
      saved = false;
    });
    try {
      final parsed = await _scanner.analyze(image!);
      if (!mounted) return;
      setState(() {
        result = parsed;
        lastFailureWasConnectivity = false;
      });
      await _showResultSheet();
    } on GeminiException catch (e) {
      if (mounted) {
        setState(() {
          error = e.message;
          lastFailureWasConnectivity = e.isConnectivity;
        });
      }
    } on SocketException {
      if (mounted) {
        setState(() {
          error =
              'لا يوجد اتصال بالإنترنت. تقدر تحفظ الصورة للفحص لاحقًا، والتقارير المحفوظة تعمل دون إنترنت.';
          lastFailureWasConnectivity = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => error =
            'تعذر إتمام الفحص الآن. تأكد من الإنترنت ووضوح الصورة ثم أعد الفحص.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _saveReport() async {
    if (result == null || saved) return;
    final report = <String, dynamic>{
      ...result!,
      'note': _noteController.text.trim(),
      'image_path': image?.path ?? '',
      'saved_at': DateTime.now().toIso8601String(),
    };
    final prefs = await SharedPreferences.getInstance();
    final updated = [report, ...reports].take(50).toList();
    await prefs.setStringList(
      'plant_scan_reports',
      updated.map(jsonEncode).toList(),
    );
    await addHistoryEvent(
      'scan',
      'حفظ تقرير ${report['crop_name']} في سجل الأرض',
      '${report['disease_name']} — الخطورة ${report['severity']} — الثقة ${report['confidence']}%',
    );
    if (!mounted) return;
    setState(() {
      reports = updated;
      saved = true;
    });
    await maybeRecordAnonymousPestReport(context, report);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('حُفظ التقرير في سجل الأرض على هذا الجهاز.')),
    );
  }

  Future<void> _saveNoteOnly() async {
    final note = _noteController.text.trim();
    if (note.isEmpty) {
      setState(() => speechMessage = 'اكتب ملاحظة. أو سجلها بالميكروفون.');
      return;
    }
    await addHistoryEvent('farmer_note', 'ملاحظة مزارع', note);
    if (!mounted) return;
    setState(() => speechMessage = 'اتحفظت الملاحظة في سجل الأرض.');
  }

  String _speechErrorText(String code) {
    if (code.contains('permission')) {
      return 'اسمح لحصاد يستخدم الميكروفون. فعّله من إعدادات التطبيق. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('language')) {
      return 'العربي مش موجود في خدمة الصوت. نزّله من إعدادات الموبايل. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('network')) {
      return 'خدمة الصوت محتاجة نت على الموبايل ده. شوف الشبكة. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('no_match') || code.contains('speech_timeout')) {
      return 'ما سمعتش كلام واضح. قرّب الموبايل منك. واتكلم بالمصري تاني.';
    }
    if (code.contains('busy')) {
      return 'خدمة الصوت مشغولة دلوقتي. استنى شوية. وجرّب تاني.';
    }
    return 'الصوت مش شغال على الموبايل ده. اكتب الملاحظة بإيدك.';
  }

  Future<void> _toggleSpeech() async {
    if (listening) {
      await _speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    setState(() => speechMessage = null);
    try {
      if (!speechReady) {
        speechReady = await _speech.initialize(
          onError: (e) {
            if (!mounted) return;
            setState(() {
              listening = false;
              speechMessage = _speechErrorText(e.errorMsg);
            });
          },
          onStatus: (status) {
            if (!mounted) return;
            if (status == 'done' || status == 'notListening') {
              setState(() => listening = false);
            }
          },
        ).timeout(const Duration(seconds: 12));
      }
      if (!speechReady) {
        if (mounted) {
          setState(() => speechMessage =
              'الصوت مش متاح. أو إذن الميكروفون مقفول. اكتب الملاحظة بإيدك.');
        }
        return;
      }
      final locales =
          await _speech.locales().timeout(const Duration(seconds: 8));
      String? chosen;
      for (final locale in locales) {
        final id = locale.localeId.replaceAll('-', '_');
        if (id.toLowerCase() == 'ar_eg') chosen = locale.localeId;
      }
      chosen ??= locales
          .where((l) => l.localeId.toLowerCase().startsWith('ar'))
          .map((l) => l.localeId)
          .firstOrNull;
      if (chosen == null) {
        if (mounted) {
          setState(() => speechMessage =
              'العربي مش موجود في خدمة الصوت. نزّله من إعدادات الموبايل. أو اكتب الملاحظة بإيدك.');
        }
        return;
      }
      selectedLocale = chosen;
      _noteBeforeSpeech = _noteController.text.trim();
      setState(() {
        listening = true;
        speechMessage = chosen!.replaceAll('-', '_').toLowerCase() == 'ar_eg'
            ? 'بسمعك بالمصري. اتكلم براحتك. ودوس الميكروفون لما تخلص.'
            : 'المصري مش متاح. بسمعك بأقرب عربي موجود.';
      });
      await _speech.listen(
        onResult: (recognition) {
          if (!mounted) return;
          final words = recognition.recognizedWords.trim();
          final combined =
              [_noteBeforeSpeech, words].where((e) => e.isNotEmpty).join(' ');
          _noteController.value = TextEditingValue(
            text: combined,
            selection: TextSelection.collapsed(offset: combined.length),
          );
          setState(() {
            saved = false;
            if (recognition.finalResult) listening = false;
          });
        },
        listenOptions: stt.SpeechListenOptions(
          localeId: chosen,
          listenMode: stt.ListenMode.dictation,
          partialResults: true,
          cancelOnError: true,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 8),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        listening = false;
        speechMessage =
            'الميكروفون مش شغال. شوف الإذن وخدمة الصوت. أو اكتب الملاحظة بإيدك.';
      });
    }
  }

  Future<void> _showResultSheet() async {
    if (result == null || !mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: .74,
              minChildSize: .45,
              maxChildSize: .94,
              builder: (context, scrollController) {
                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                  children: [
                    _ScanResultContent(
                      result: result!,
                      note: _noteController.text.trim(),
                      saved: saved,
                      onSave: () async {
                        await _saveReport();
                        setSheetState(() {});
                      },
                      onRescan: () {
                        Navigator.of(sheetContext).pop();
                        _scan();
                      },
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
          children: [
            const SectionTitle(
              'صوّر النبات للتعرف عليه وفحصه',
              subtitle:
                  'محاصيل وخضر وفواكه ونباتات زينة وأعشاب — النبات كاملًا أو الورقة أو الزهرة أو الثمرة',
            ),
            Container(
              height: 240,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFEAF5EA), Color(0xFFFFF4D6)],
                ),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: green.withOpacity(.18)),
              ),
              child: image == null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.memory(
                              appIcons['assets/icons/scan.png']!,
                              width: 88,
                              height: 88,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(height: 14),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              'صوّر النبات أو الورقة أو الزهرة أو الثمرة بوضوح\nوتجنب الظل والاهتزاز',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontWeight: FontWeight.w900, height: 1.6),
                            ),
                          ),
                        ],
                      ),
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.file(image!, fit: BoxFit.cover),
                    ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: loading ? null : () => _pick(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt),
                    label: const Text('التقاط صورة'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        loading ? null : () => _pick(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('من المعرض'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: image == null || loading ? null : _scan,
              style: FilledButton.styleFrom(
                  backgroundColor: gold, foregroundColor: deepGreen),
              icon: loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(loading
                  ? 'جارٍ التعرف والفحص...'
                  : result == null
                      ? 'تعرف على النبات وافحصه'
                      : 'إعادة الفحص'),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'ملاحظات المزارع',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'اكتب ملاحظة. أو دوس الميكروفون واتكلم بالمصري.',
                      style:
                          TextStyle(color: muted, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _noteController,
                      minLines: 2,
                      maxLines: 4,
                      onChanged: (_) => setState(() => saved = false),
                      decoration: const InputDecoration(
                        hintText: 'مثال: الاصفرار ظهر بعد الري من يومين...',
                        prefixIcon: Icon(Icons.note_alt_outlined, color: green),
                      ),
                    ),
                    if (speechMessage != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        speechMessage!,
                        style: const TextStyle(
                            color: Color(0xFF8A5A00),
                            fontWeight: FontWeight.w800,
                            height: 1.55),
                      ),
                    ],
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _saveNoteOnly,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('حفظ الملاحظة في سجل الأرض'),
                    ),
                  ],
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Card(
                  color: const Color(0xFFFFF1F1),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(error!,
                            style: const TextStyle(
                                color: Color(0xFF9B2226),
                                fontWeight: FontWeight.w800,
                                height: 1.6)),
                        if (image != null) ...[
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: pendingBusy ? null : _queuePendingScan,
                            icon: const Icon(Icons.schedule_outlined),
                            label: Text(lastFailureWasConnectivity
                                ? 'حفظ الصورة للفحص عند عودة الإنترنت'
                                : 'حفظ الصورة للفحص لاحقًا'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (result != null) ...[
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: _ScanResultContent(
                    result: result!,
                    note: _noteController.text.trim(),
                    saved: saved,
                    onSave: _saveReport,
                    onRescan: _scan,
                  ),
                ),
              ),
            ],
            if (pendingJobs.isNotEmpty) ...[
              const SizedBox(height: 22),
              const SectionTitle(
                'فحوص مؤجلة دون إنترنت',
                subtitle:
                    'الصور محفوظة داخل التطبيق على الجهاز. أعد المحاولة عند عودة الإنترنت؛ لا تُرسل تلقائيًا في الخلفية.',
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: pendingBusy ? null : _retryAllPendingScans,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('إعادة محاولة الكل'),
                ),
              ),
              const SizedBox(height: 10),
              for (final job in pendingJobs)
                Card(
                  child: ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        File(job.imagePath),
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.broken_image_outlined),
                      ),
                    ),
                    title: Text(
                      'فحص محفوظ ${formatDate(job.createdAt.toIso8601String())}',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    subtitle: Text(
                      'محاولات: ${job.attempts}${job.note.isEmpty ? '' : '\n${job.note}'}${job.lastError.isEmpty ? '' : '\nآخر خطأ: ${job.lastError}'}',
                    ),
                    isThreeLine:
                        job.note.isNotEmpty || job.lastError.isNotEmpty,
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        IconButton(
                          tooltip: 'إعادة الفحص',
                          onPressed:
                              pendingBusy ? null : () => _retryPendingScan(job),
                          icon: const Icon(Icons.refresh, color: green),
                        ),
                        IconButton(
                          tooltip: 'حذف الفحص المؤجل',
                          onPressed: pendingBusy
                              ? null
                              : () => _deletePendingScan(job),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
            if (reports.isNotEmpty) ...[
              const SizedBox(height: 22),
              const SectionTitle('تقارير محفوظة في سجل الأرض',
                  subtitle: 'متاحة على هذا الجهاز دون إنترنت'),
              for (final report in reports.take(10))
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.assignment_turned_in_outlined,
                        color: green),
                    title: Text(
                      report['legacy']?.toString() ??
                          '${report['crop_name'] ?? 'نبات'} — ${report['disease_name'] ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    subtitle: Text(
                      report['legacy'] != null
                          ? 'تقرير محفوظ سابقًا'
                          : 'الخطورة: ${report['severity'] ?? '-'} • الثقة: ${report['confidence'] ?? '-'}% • ${formatDate(report['saved_at']?.toString())}'
                              '${(report['note'] ?? '').toString().isEmpty ? '' : '\n${report['note']}'}',
                    ),
                    isThreeLine: (report['note'] ?? '').toString().isNotEmpty,
                  ),
                ),
            ],
          ],
        ),
        if (!keyboardOpen)
          PositionedDirectional(
            end: 16,
            bottom: 16,
            child: FloatingActionButton(
              heroTag: 'farmer-voice-note',
              tooltip: listening ? 'إيقاف التسجيل' : 'تسجيل ملاحظة صوتية',
              onPressed: _toggleSpeech,
              backgroundColor: listening ? const Color(0xFFB3261E) : gold,
              foregroundColor: listening ? Colors.white : deepGreen,
              child: Icon(listening ? Icons.stop : Icons.mic, size: 28),
            ),
          ),
      ],
    );
  }
}

class _ScanResultContent extends StatelessWidget {
  final Map<String, dynamic> result;
  final String note;
  final bool saved;
  final Future<void> Function() onSave;
  final VoidCallback onRescan;

  const _ScanResultContent({
    required this.result,
    required this.note,
    required this.saved,
    required this.onSave,
    required this.onRescan,
  });

  @override
  Widget build(BuildContext context) {
    final steps = (result['treatment_steps'] as List? ?? [])
        .map((e) => e.toString())
        .toList();
    final summary = [
      'النبات: ${result['crop_name'] ?? '-'}',
      'الحالة: ${result['is_healthy'] == true ? 'سليم' : 'يحتاج متابعة'}',
      'المرض أو الآفة: ${result['disease_name'] ?? '-'}',
      'درجة الخطورة: ${result['severity'] ?? '-'}',
      'درجة الثقة: ${result['confidence'] ?? '-'}%',
      if (steps.isNotEmpty) 'خطوات العلاج:',
      for (var i = 0; i < steps.length; i++) '${i + 1}. ${steps[i]}',
      'نصيحة الوقاية: ${result['prevention_tip'] ?? '-'}',
    ].join('\n');
    return GestureDetector(
      onLongPress: () => copyHasadText(context, summary),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => copyHasadText(context, summary),
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('نسخ النتيجة'),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('النبات',
                      style:
                          TextStyle(color: muted, fontWeight: FontWeight.w800)),
                  Text(
                    '${result['crop_name'] ?? '-'}',
                    style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        color: green),
                  ),
                  Text(
                    '${result['plant_type'] ?? ''} • ${result['growth_stage'] ?? ''}',
                    style: const TextStyle(
                        color: muted, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _SeverityBadge(
              severity: '${result['severity'] ?? 'متوسطة'}',
              isHealthy: result['is_healthy'] == true,
            ),
          ],
        ),
        const SizedBox(height: 16),
        _ResultLine(
            'الحالة', result['is_healthy'] == true ? 'سليم' : 'يحتاج متابعة'),
        _ResultLine('المرض أو الآفة', '${result['disease_name'] ?? '-'}'),
        _ResultLine('درجة الخطورة', '${result['severity'] ?? '-'}'),
        _ResultLine('درجة الثقة في التعرف', '${result['confidence'] ?? '-'}%'),
        if ((result['alternatives'] as List? ?? []).isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'احتمالات بديلة — لا تعالج على أساسها وحدها',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          for (final raw in (result['alternatives'] as List))
            if (raw is Map)
              Card(
                color: const Color(0xFFFFF8E1),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${raw['disease_name'] ?? 'احتمال بديل'} — ${raw['confidence'] ?? '-'}%',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                      if ((raw['reason'] ?? '').toString().isNotEmpty)
                        Text('سبب الشبه: ${raw['reason']}',
                            style: const TextStyle(height: 1.55)),
                      if ((raw['distinguishing_check'] ?? '')
                          .toString()
                          .isNotEmpty)
                        Text(
                          'علامة تفرّق: ${raw['distinguishing_check']}',
                          style: const TextStyle(height: 1.55),
                        ),
                    ],
                  ),
                ),
              ),
        ],
        if (result['needs_clearer_photo'] == true) ...[
          const SizedBox(height: 8),
          const Card(
            color: Color(0xFFFFF1F1),
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'الثقة غير كافية أو الاحتمالات متقاربة. صوّر الورقة من فوق ومن تحت، وقرّب من العرض، وصوّر النبات كله قبل أي علاج.',
                style: TextStyle(fontWeight: FontWeight.w900, height: 1.6),
              ),
            ),
          ),
        ],
        const Divider(height: 28),
        const Text('خطوات العلاج المبسطة',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 10),
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 15,
                  backgroundColor: const Color(0xFFEAF5EA),
                  child: Text('${i + 1}',
                      style: const TextStyle(
                          color: green, fontWeight: FontWeight.w900)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(steps[i],
                      style: const TextStyle(
                          height: 1.6, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        _ResultLine('نصيحة الوقاية', '${result['prevention_tip'] ?? '-'}'),
        if ((result['care'] ?? '').toString().trim().isNotEmpty)
          _ResultLine('العناية بالنبات', '${result['care']}'),
        if ((result['notes'] ?? '').toString().trim().isNotEmpty)
          _ResultLine('ملحوظة الفحص', '${result['notes']}'),
        if (note.isNotEmpty) _ResultLine('ملاحظة المزارع', note),
        const SizedBox(height: 8),
        const Text(
          'التعرف والتشخيص استرشاديان، أكّدهما مع مهندس زراعي قبل الرش أو تغيير العناية.',
          style: TextStyle(fontWeight: FontWeight.w900, height: 1.55),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: saved ? null : onSave,
            icon: Icon(saved ? Icons.check_circle : Icons.save_outlined),
            label: Text(saved ? 'محفوظ في سجل الأرض' : 'حفظ في سجل الأرض'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: onRescan,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة الفحص'),
          ),
        ),
      ],
      ),
    );
  }
}

class _SeverityBadge extends StatelessWidget {
  final String severity;
  final bool isHealthy;

  const _SeverityBadge({required this.severity, required this.isHealthy});

  @override
  Widget build(BuildContext context) {
    final high = severity.contains('عال');
    final medium = severity.contains('متوسط') || severity.contains('منخفض');
    final background = isHealthy || severity.contains('لا توجد')
        ? const Color(0xFFE3F4E5)
        : high
            ? const Color(0xFFFFE3E0)
            : const Color(0xFFFFF0D6);
    final foreground = isHealthy || severity.contains('لا توجد')
        ? green
        : high
            ? const Color(0xFF9B2226)
            : const Color(0xFF8A5A00);
    final label = isHealthy ? 'سليم' : 'خطورة $severity';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: foreground.withOpacity(.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isHealthy
                ? Icons.check_circle
                : medium
                    ? Icons.warning_amber
                    : Icons.error_outline,
            color: foreground,
            size: 18,
          ),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(color: foreground, fontWeight: FontWeight.w900)),
        ],
      ),
    );
  }
}

class _ResultLine extends StatelessWidget {
  final String label;
  final String value;

  const _ResultLine(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: RichText(
        text: TextSpan(
          style: DefaultTextStyle.of(context).style.copyWith(height: 1.6),
          children: [
            TextSpan(
                text: '$label: ',
                style: const TextStyle(fontWeight: FontWeight.w900)),
            TextSpan(text: value),
          ],
        ),
      ),
    );
  }
}

class CropData {
  final String name;
  final double water;
  final double n;
  final double p;
  final double k;
  final int days;

  const CropData(this.name, this.water, this.n, this.p, this.k, this.days);
}

const cropData = [
  CropData('قصب السكر', 420, 210, 45, 90, 360),
  CropData('بنجر السكر', 300, 110, 35, 60, 210),
  CropData('القمح', 240, 90, 30, 40, 150),
  CropData('الذرة', 330, 130, 40, 55, 120),
  CropData('البرسيم', 280, 40, 30, 50, 180),
  CropData('البصل', 260, 120, 40, 80, 150),
  CropData('الثوم', 240, 110, 40, 70, 180),
  CropData('الطماطم', 280, 150, 60, 120, 140),
  CropData('البطاطس', 300, 140, 50, 140, 120),
  CropData('الموالح', 350, 160, 40, 120, 365),
];

class CalculatorPage extends StatefulWidget {
  const CalculatorPage({super.key});

  @override
  State<CalculatorPage> createState() => _CalculatorState();
}

class _CalculatorState extends State<CalculatorPage> {
  CropData crop = cropData[2];
  String unit = 'فدان';
  String soil = 'صفراء';
  String irrigation = 'غمر';
  final area = TextEditingController(text: '1');
  final age = TextEditingController(text: '30');
  final soilN = TextEditingController();
  final soilP = TextEditingController();
  final soilK = TextEditingController();
  IrrigationEstimate? estimate;
  List<List<String>> rows = [];
  List<String> saved = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    area.dispose();
    age.dispose();
    soilN.dispose();
    soilP.dispose();
    soilK.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => saved = prefs.getStringList('schedules') ?? []);
  }

  Future<void> _calc() async {
    final areaValue =
        double.tryParse(normalizeDigits(area.text).trim().replaceAll(',', '.'));
    final parsedAge = int.tryParse(normalizeDigits(age.text).trim());
    if (areaValue == null ||
        areaValue <= 0 ||
        parsedAge == null ||
        parsedAge < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('اكتب مساحة أكبر من صفر وعمر نبات صحيحًا بالأيام.'),
        ),
      );
      return;
    }
    var feddan = areaValue;
    if (unit == 'قيراط') feddan /= 24;
    if (unit == 'هكتار') feddan *= 2.381;
    double credit(TextEditingController controller) =>
        double.tryParse(
          normalizeDigits(controller.text).trim().replaceAll(',', '.'),
        ) ??
        0;
    final calculated = calculateIrrigationEstimate(
      areaFeddan: feddan,
      ageDays: parsedAge,
      cropDurationDays: crop.days,
      baseWeeklyWaterPerFeddan: crop.water,
      nitrogenKgPerFeddanSeason: crop.n,
      phosphorusKgPerFeddanSeason: crop.p,
      potassiumKgPerFeddanSeason: crop.k,
      soil: soil,
      irrigation: irrigation,
      soilNitrogenCreditKgPerFeddan: credit(soilN),
      soilPhosphorusCreditKgPerFeddan: credit(soilP),
      soilPotassiumCreditKgPerFeddan: credit(soilK),
    );
    estimate = calculated;
    String nutrient(double perFeddan, double total) =>
        '${perFeddan.toStringAsFixed(1)} / إجمالي ${total.toStringAsFixed(1)}';
    rows = [
      for (int week = 1; week <= 4; week++)
        [
          'الأسبوع $week',
          '${calculated.weeklyWaterM3.toStringAsFixed(0)} م³',
          nutrient(
            calculated.nitrogenKgPerFeddanWeek,
            calculated.nitrogenKgTotalWeek,
          ),
          nutrient(
            calculated.phosphorusKgPerFeddanWeek,
            calculated.phosphorusKgTotalWeek,
          ),
          nutrient(
            calculated.potassiumKgPerFeddanWeek,
            calculated.potassiumKgTotalWeek,
          ),
        ],
    ];
    final weeklyWater = calculated.weeklyWaterM3;
    final summary =
        '${crop.name} | ${feddan.toStringAsFixed(2)} فدان | $soil | $irrigation | ماء أسبوعي ${weeklyWater.toStringAsFixed(0)} م³';
    saved = [summary, ...saved].take(10).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('schedules', saved);
    await addHistoryEvent('calculator', 'حساب ري وتسميد ${crop.name}', summary);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('التسميد')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'احسب احتياج محصولك',
            subtitle:
                'جدول أسبوعي استرشادي للماء والنيتروجين والفوسفور والبوتاسيوم',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                children: [
                  DropdownButtonFormField<CropData>(
                    value: crop,
                    decoration: const InputDecoration(labelText: 'المحصول'),
                    items: [
                      for (final item in cropData)
                        DropdownMenuItem(value: item, child: Text(item.name)),
                    ],
                    onChanged: (value) => setState(() => crop = value!),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: area,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'مساحة الأرض'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: unit,
                          decoration:
                              const InputDecoration(labelText: 'الوحدة'),
                          items: [
                            for (final item in ['فدان', 'قيراط', 'هكتار'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) => setState(() => unit = value!),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: age,
                    keyboardType: TextInputType.number,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    decoration:
                        const InputDecoration(labelText: 'عمر النبات بالأيام'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: soil,
                          decoration:
                              const InputDecoration(labelText: 'نوع التربة'),
                          items: [
                            for (final item in ['طينية', 'رملية', 'صفراء'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) => setState(() => soil = value!),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: irrigation,
                          decoration:
                              const InputDecoration(labelText: 'نظام الري'),
                          items: [
                            for (final item in ['غمر', 'تنقيط', 'رش'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) =>
                              setState(() => irrigation = value!),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'من تحليل التربة عندك — اختياري (كجم/فدان للموسم)',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: soilN,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'نيتروجين'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: soilP,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'فوسفور'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: soilK,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'بوتاسيوم'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'سيبها فاضية لو ما عندكش تحليل. الحاسبة مش هتفترض قيم من عندها.',
                    style: TextStyle(color: muted, height: 1.55),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _calc,
                      icon: const Icon(Icons.calculate_outlined),
                      label: const Text('احسب الآن'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (rows.isNotEmpty && estimate != null) ...[
            const SizedBox(height: 16),
            Card(
              color: const Color(0xFFEAF5EA),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'مرحلة النمو: ${estimate!.growthStage} • عامل النمو ${estimate!.growthFactor.toStringAsFixed(2)} • عامل ماء التربة ${estimate!.soilWaterFactor.toStringAsFixed(2)} • عامل سماد التربة ${estimate!.soilFertilizerFactor.toStringAsFixed(2)} • عامل الري ${estimate!.irrigationFactor.toStringAsFixed(2)}.\nأعمدة العناصر: كجم/فدان/أسبوع ثم إجمالي المساحة/أسبوع.',
                  style: const TextStyle(
                      height: 1.65, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('الأسبوع')),
                    DataColumn(label: Text('الماء')),
                    DataColumn(label: Text('نيتروجين كجم/فدان')),
                    DataColumn(label: Text('فوسفور كجم/فدان')),
                    DataColumn(label: Text('بوتاسيوم كجم/فدان')),
                  ],
                  rows: [
                    for (final row in rows)
                      DataRow(cells: [
                        for (final cell in row) DataCell(Text(cell))
                      ]),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                estimate!.warnings.join('\n'),
                style: const TextStyle(color: muted, height: 1.6),
              ),
            ),
          ],
          if (saved.isNotEmpty) ...[
            const SizedBox(height: 22),
            const SectionTitle('جداول محفوظة',
                subtitle: 'متاحة دون إنترنت على هذا الجهاز'),
            for (final item in saved)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.save_outlined, color: gold),
                  title: Text(item),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class AdvisorPage extends StatefulWidget {
  final VoidCallback? onScan;
  const AdvisorPage({super.key, this.onScan});

  @override
  State<AdvisorPage> createState() => _AdvisorState();
}

class _AdvisorState extends State<AdvisorPage> {
  final question = TextEditingController();
  final _speech = stt.SpeechToText();
  static const _ttsChannel = MethodChannel('hasad/tts');
  bool loading = false;
  bool listening = false;
  bool voiceMode = true;
  bool speaking = false;
  String dialect = 'egyptian'; // egyptian | fusha
  VoicePersona persona = VoicePersona.engineer;
  SpeechSpeed speechSpeed = SpeechSpeed.medium;
  String? selectedVoiceName;
  List<Map<String, String>> deviceVoices = [];
  String? voiceMessage;
  // تجهيز الميكروفون مرة واحدة وحفظ اللغة، حتى لا يتهنج الزر كل مرة.
  bool _speechReady = false;
  String? _localeId;
  DateTime _lastPartialAt = DateTime.fromMillisecondsSinceEpoch(0);
  List<Map<String, String>> messages = [
    {
      'role': 'advisor',
      'text':
          'أهلًا بيك في حصاد. دوس على الميكروفون. قولّي شايف إيه في الزرع. وأنا هرد عليك بكلام بسيط.',
    },
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    question.dispose();
    _speech.cancel();
    _ttsChannel.invokeMethod('stop');
    super.dispose();
  }

  Future<void> _speak(String text, {bool force = false}) async {
    if (!voiceMode && !force) return;
    try {
      if (mounted) setState(() => speaking = true);
      // معالجة النص وتشكيله تلقائيًا قبل إرساله لمحرك الصوت.
      final clean = addAutomaticTashkeel(simpleSpokenArabic(text));
      // الصوت الأساسي عالي الجودة من الخادم بالنبرة والسرعة المختارتين.
      // صوت الجهاز بديل عند الفشل فقط، لا أساس.
      final voiceFile = await cloudVoiceFile(clean, dialect,
          persona: persona, speed: speechSpeed);
      if (voiceFile != null) {
        final played = await _ttsChannel.invokeMethod<bool>('playFile', {
          'path': voiceFile,
          'rate': speechSpeed.rate,
        })
            .timeout(const Duration(minutes: 3), onTimeout: () => false);
        if (played == true) return;
      }
      final ok = await _ttsChannel.invokeMethod<bool>('speak', {
        'text': clean,
        'dialect': dialect,
        'persona': persona.id,
        'rate': speechSpeed.rate,
        if (selectedVoiceName != null) 'voiceName': selectedVoiceName,
      });
      if (ok != true && mounted) {
        setState(() => voiceMessage =
            'الصوت مش شغال على الموبايل ده. الرد مكتوب قدامك. فعّل الصوت العربي من إعدادات الموبايل.');
      }
    } catch (_) {
      if (mounted) {
        setState(
            () => voiceMessage = 'الصوت مش متاح دلوقتي. الرد مكتوب قدامك.');
      }
    } finally {
      if (mounted) setState(() => speaking = false);
    }
  }

  Future<void> _toggleListen() async {
    if (listening) {
      await _speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    // رد فوري على الزر قبل أي انتظار، حتى لا تبدو الصفحة مهنجة.
    setState(() {
      listening = true;
      voiceMessage = 'لحظة، بنجهز الميكروفون...';
    });
    // إيقاف الصوت من غير انتظار يعطل بدء الاستماع.
    _ttsChannel.invokeMethod('stop').catchError((_) => null);
    try {
      if (!_speechReady) {
        _speechReady = await _speech.initialize(
          onError: (e) {
            if (mounted) {
              setState(() {
                listening = false;
                voiceMessage =
                    'ما سمعتش كلام واضح. قرّب الموبايل منك. واتكلم تاني. أو اكتب سؤالك تحت.';
              });
            }
          },
          onStatus: (status) {
            if ((status == 'done' || status == 'notListening') && mounted) {
              setState(() => listening = false);
            }
          },
        );
      }
    } catch (_) {
      _speechReady = false;
    }
    if (!_speechReady) {
      if (mounted) {
        setState(() {
          listening = false;
          voiceMessage =
              'اسمح لحصاد يستخدم الميكروفون. لو رفضت قبل كده، فعّله من إعدادات التطبيق. أو اكتب سؤالك تحت.';
        });
      }
      return;
    }
    if (_localeId == null) {
      try {
        final locales = await _speech.locales().timeout(
              const Duration(seconds: 3),
            );
        String normalize(String id) => id.replaceAll('-', '_').toLowerCase();
        for (final l in locales) {
          if (normalize(l.localeId).startsWith('ar_eg')) {
            _localeId = l.localeId;
            break;
          }
        }
        _localeId ??= locales
            .where((l) => normalize(l.localeId).startsWith('ar'))
            .map((l) => l.localeId)
            .firstOrNull;
      } catch (_) {}
    }
    final localeId = _localeId;
    if (localeId == null) {
      if (mounted) {
        setState(() {
          listening = false;
          voiceMessage =
              'العربي مش موجود في خدمة الصوت على الموبايل ده. نزّل اللغة العربية من إعدادات الصوت. أو اكتب سؤالك تحت.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      listening = true;
      voiceMessage =
          localeId.replaceAll('-', '_').toLowerCase().startsWith('ar_eg')
              ? 'بسمعك بالمصري. اتكلم براحتك.'
              : 'المصري مش متاح. بسمعك بأقرب عربي موجود.';
    });
    await _speech.listen(
      listenOptions: stt.SpeechListenOptions(
        localeId: localeId,
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
        cancelOnError: true,
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 8),
      ),
      onResult: (result) {
        final words = result.recognizedWords.trim();
        if (words.isEmpty) return;
        if (result.finalResult) {
          question.text = words;
          if (mounted) setState(() => listening = false);
          ask(words);
          return;
        }
        // تخفيف تحديثات النتائج الجزئية حتى لا تثقل الصفحة أثناء الكلام.
        final now = DateTime.now();
        if (now.difference(_lastPartialAt).inMilliseconds < 350) return;
        _lastPartialAt = now;
        if (question.text != words) question.text = words;
      },
    );
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      farms = prefs.getStringList('farms') ?? [];
      tasks = prefs.getStringList('tasks') ?? [];
      scans = prefs.getStringList('scans') ?? [];
      schedules = prefs.getStringList('schedules') ?? [];
      history = prefs.getStringList('history_events') ?? [];
    });
  }

  Future<void> _addItem({
    required String title,
    required String hint,
    required String key,
    required String eventType,
  }) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getStringList(key) ?? [];
    await prefs.setStringList(key, [value, ...current].take(50).toList());
    await addHistoryEvent(eventType, title, value);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.agriculture),
                  label: Text('مزرعتي')),
              ButtonSegment(
                  value: 1, icon: Icon(Icons.task_alt), label: Text('المهام')),
              ButtonSegment(
                  value: 2, icon: Icon(Icons.history), label: Text('السجل')),
            ],
            selected: {tab},
            onSelectionChanged: (values) => setState(() => tab = values.first),
          ),
          const SizedBox(height: 20),
          if (tab == 0) ..._farmTab(),
          if (tab == 1) ..._tasksTab(),
          if (tab == 2) ..._historyTab(),
        ],
      ),
    );
  }

  List<Widget> _farmTab() {
    return [
      Row(
        children: [
          const Expanded(child: SectionTitle('مزارعي ومحاصيلي')),
          FilledButton.icon(
            onPressed: () => _addItem(
              title: 'إضافة مزرعة أو محصول',
              hint: 'مثال: أرض ملوي — بنجر السكر — 2 فدان',
              key: 'farms',
              eventType: 'farm',
            ),
            icon: const Icon(Icons.add),
            label: const Text('إضافة'),
          ),
        ],
      ),
      if (farms.isEmpty)
        _EmptyAction(
          icon: Icons.agriculture_outlined,
          title: 'مزرعتك فارغة بعد',
          body:
              'أضف أول مزرعة أو محصول، وتابع الري والتسميد والفحص والحصاد من مكان واحد.',
          button: 'أضف أول محصول',
          onTap: () => _addItem(
            title: 'إضافة مزرعة أو محصول',
            hint: 'مثال: أرض ملوي — بنجر السكر — 2 فدان',
            key: 'farms',
            eventType: 'farm',
          ),
        )
      else
        for (final farm in farms)
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFEAF5EA),
                child: Icon(Icons.eco, color: green),
              ),
              title: Text(farm,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle:
                  const Text('محفوظ على هذا الجهاز حتى تفعيل الحساب السحابي'),
            ),
          ),
      const SizedBox(height: 18),
      Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: widget.onScan,
              icon: const Icon(Icons.camera_alt),
              label: const Text('فحص نبات'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: widget.onCalculator,
              icon: const Icon(Icons.water_drop_outlined),
              label: const Text('حاسبة الري'),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _tasksTab() {
    return [
      Row(
        children: [
          const Expanded(child: SectionTitle('مهام قادمة')),
          FilledButton.icon(
            onPressed: () => _addItem(
              title: 'إضافة مهمة',
              hint: 'مثال: ري البنجر صباح الخميس',
              key: 'tasks',
              eventType: 'task',
            ),
            icon: const Icon(Icons.add),
            label: const Text('مهمة'),
          ),
        ],
      ),
      if (tasks.isEmpty)
        const _EmptyCard(text: 'لا توجد مهام محفوظة بعد.')
      else
        for (final entry in tasks.asMap().entries)
          Card(
            child: CheckboxListTile(
              value: false,
              onChanged: (_) async {
                final prefs = await SharedPreferences.getInstance();
                final updated = [...tasks]..removeAt(entry.key);
                await prefs.setStringList('tasks', updated);
                await addHistoryEvent('task_done', 'إتمام مهمة', entry.value);
                await _load();
              },
              title: Text(entry.value),
              subtitle: const Text('اضغط عند إتمام المهمة لحفظها في السجل'),
            ),
          ),
    ];
  }

  List<Widget> _historyTab() {
    final events = <Map<String, dynamic>>[];
    for (final raw in history) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) events.add(decoded);
      } catch (_) {
        events.add({'title': 'حدث محفوظ', 'description': raw, 'date': ''});
      }
    }
    return [
      const SectionTitle(
        'سجلّي الزراعي',
        subtitle:
            'محاصيلك ومواعيد الري والعزيق والتسميد والمكافحة والحصاد، مع تذكير بالعمليات القادمة والمتأخرة',
      ),
      FilledButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const FarmLogPage()),
        ),
        icon: const Icon(Icons.event_note_outlined),
        label: const Text('افتح سجلّي الزراعي وجدول العمليات'),
      ),
      const SizedBox(height: 16),
      if (events.isEmpty && scans.isEmpty && schedules.isEmpty)
        const _EmptyCard(
            text: 'لا يوجد تاريخ محفوظ بعد. ابدأ بفحص نبات أو حساب جدول ري.'),
      for (final event in events)
        _HistoryTile(
          icon: Icons.timeline,
          title: event['title']?.toString() ?? 'حدث',
          body: event['description']?.toString() ?? '',
          date: formatDate(event['date']?.toString()),
        ),
      for (final scan in scans)
        _HistoryTile(
          icon: Icons.center_focus_strong,
          title: 'فحص نبات',
          body: scan,
          date: '',
        ),
      for (final schedule in schedules)
        _HistoryTile(
          icon: Icons.water_drop_outlined,
          title: 'جدول ري وتسميد',
          body: schedule,
          date: '',
        ),
    ];
  }
}

class _EmptyAction extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final String button;
  final VoidCallback onTap;

  const _EmptyAction({
    required this.icon,
    required this.title,
    required this.body,
    required this.button,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            CircleAvatar(
              radius: 42,
              backgroundColor: const Color(0xFFEAF5EA),
              child: Icon(icon, color: green, size: 44),
            ),
            const SizedBox(height: 14),
            Text(title,
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 7),
            Text(body,
                textAlign: TextAlign.center,
                style: const TextStyle(color: muted, height: 1.6)),
            const SizedBox(height: 16),
            FilledButton(onPressed: onTap, child: Text(button)),
          ],
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final String date;

  const _HistoryTile({
    required this.icon,
    required this.title,
    required this.body,
    required this.date,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: const Color(0xFFFFF4D6),
          child: Icon(icon, color: const Color(0xFF9A7418)),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(date.isEmpty ? body : '$body\n$date'),
        isThreeLine: date.isNotEmpty,
      ),
    );
  }
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجلّي الزراعي')),
      body: FarmPage(
        initialTab: 2,
        onScan: () => Navigator.of(context).pop(),
        onCalculator: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const CalculatorPage()),
        ),
      ),
    );
  }
}

class FarmLogPage extends StatefulWidget {
  final String? initialPlant;
  const FarmLogPage({super.key, this.initialPlant});

  @override
  State<FarmLogPage> createState() => _FarmLogPageState();
}

class _FarmLogPageState extends State<FarmLogPage> {
  List<Map<String, dynamic>> crops = [];
  String selectedPlant = 'بنجر السكر';
  String unit = 'فدان';
  DateTime plantingDate = DateTime.now();
  final areaController = TextEditingController(text: '1');

  @override
  void initState() {
    super.initState();
    if (widget.initialPlant != null &&
        plantLibrary.any((p) => p.name == widget.initialPlant)) {
      selectedPlant = widget.initialPlant!;
    }
    _load();
  }

  @override
  void dispose() {
    areaController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('farm_log_crops') ?? [];
    if (!mounted) return;
    setState(() {
      crops = raw
          .map((item) {
            try {
              final decoded = jsonDecode(item);
              return decoded is Map<String, dynamic>
                  ? decoded
                  : <String, dynamic>{};
            } catch (_) {
              return <String, dynamic>{};
            }
          })
          .where((item) => item.isNotEmpty)
          .toList();
    });
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('farm_log_crops', crops.map(jsonEncode).toList());
    await HasadNotifications.requestPermission();
    await HasadNotifications.scheduleFarmReminders();
  }

  int _durationDays(PlantInfo plant) {
    const known = <String, int>{
      'قصب السكر': 360,
      'بنجر السكر': 210,
      'القمح': 150,
      'الذرة الشامية': 120,
      'البرسيم': 180,
      'القطن': 210,
      'الأرز': 150,
      'الفول البلدي': 150,
      'الطماطم': 140,
      'البطاطس': 120,
      'البصل': 150,
      'الثوم': 180,
      'الخيار': 80,
      'الكوسة': 70,
      'الباذنجان': 160,
      'الفلفل': 160,
      'الفراولة': 180,
    };
    if (known.containsKey(plant.name)) return known[plant.name]!;
    switch (plant.category) {
      case 'فواكه':
        return 365;
      case 'نباتات زينة':
        return 180;
      case 'خضر':
        return 100;
      case 'أعشاب عطرية وطبية':
        return 100;
      default:
        return 150;
    }
  }

  int _irrigationInterval(PlantInfo plant) {
    switch (plant.category) {
      case 'خضر':
      case 'أعشاب عطرية وطبية':
        return 6;
      case 'نباتات زينة':
        return 7;
      case 'فواكه':
        return 14;
      default:
        return 12;
    }
  }

  List<Map<String, dynamic>> _generateOps(PlantInfo plant, DateTime start) {
    final duration = _durationDays(plant);
    final ops = <Map<String, dynamic>>[];
    var seq = 0;
    void add(String type, String title, int dayOffset) {
      if (dayOffset < 0 || dayOffset > duration) return;
      ops.add({
        'id': '${DateTime.now().microsecondsSinceEpoch}-${seq++}',
        'type': type,
        'title': title,
        'date': start.add(Duration(days: dayOffset)).toIso8601String(),
        'done': false,
      });
    }

    final interval = _irrigationInterval(plant);
    for (var day = interval; day < duration; day += interval) {
      add('ري', 'ري ${plant.name}', day);
    }
    if (plant.category == 'فواكه' || plant.category == 'نباتات زينة') {
      add('تقليم', 'تقليم وتنظيف ${plant.name}', 30);
      add('تقليم', 'تقليم خفيف وتهوية ${plant.name}', duration ~/ 2);
    } else {
      add('عزيق', 'عزيق ومكافحة حشائش ${plant.name}', 20);
      add('عزيق', 'عزيق ثانٍ وخربشة سطح التربة', 45);
      if (duration > 140) add('عزيق', 'عزيق ومراجعة الحشائش', 80);
    }
    add('تسميد', 'دفعة تسميد أولى حسب تحليل التربة', 15);
    add('تسميد', 'دفعة تسميد ثانية حسب مرحلة النمو', 40);
    if (duration > 110) {
      add('تسميد', 'دفعة تسميد قبل الإزهار أو تكوين الثمار', 70);
    }
    if (duration > 200) {
      add('تسميد', 'مراجعة التسميد في منتصف الموسم', duration ~/ 2);
    }
    add('مكافحة', 'فحص الآفات والأمراض ومكافحة عند الحاجة', 25);
    add('مكافحة', 'فحص دوري لظهر الورقة والثمار', 55);
    if (duration > 120) {
      add('مكافحة', 'فحص دوري قبل النضج', duration - 30);
    }
    add(
        'حصاد',
        plant.category == 'نباتات زينة'
            ? 'مراجعة الإزهار والتقليم الموسمي'
            : 'حصاد ${plant.name} عند اكتمال علامات النضج',
        duration);
    ops.sort((a, b) => (a['date'] as String).compareTo(b['date'] as String));
    return ops;
  }

  Future<void> _addCrop() async {
    final areaText =
        normalizeDigits(areaController.text).trim().replaceAll(',', '.');
    final areaValue = double.tryParse(areaText);
    if (areaValue == null || areaValue <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اكتب مساحة صحيحة أكبر من صفر.')),
      );
      return;
    }
    final plant = plantLibrary.firstWhere((p) => p.name == selectedPlant);
    final crop = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'plant': plant.name,
      'category': plant.category,
      'area': areaText,
      'unit': unit,
      'plantingDate': plantingDate.toIso8601String(),
      'ops': _generateOps(plant, plantingDate),
    };
    setState(() => crops = [crop, ...crops]);
    await _save();
    await addHistoryEvent('farm_log', 'إضافة ${plant.name} إلى سجلّي الزراعي',
        'زراعة ${formatDate(plantingDate.toIso8601String())} — ${crop['area']} $unit');
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                'أُضيف ${plant.name} وتولّد جدول عملياته. المواعيد إرشادية وقابلة للتعديل.')),
      );
    }
  }

  List<Map<String, dynamic>> _opsOf(Map<String, dynamic> crop) {
    final raw = crop['ops'];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList()
      ..sort((a, b) =>
          (a['date']?.toString() ?? '').compareTo(b['date']?.toString() ?? ''));
  }

  String _relativeDay(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final diff = target.difference(today).inDays;
    if (diff == 0) return 'اليوم';
    if (diff == 1) return 'غدًا';
    if (diff > 1) return 'بعد $diff يوم';
    if (diff == -1) return 'متأخرة منذ يوم';
    return 'متأخرة منذ ${-diff} يوم';
  }

  Future<void> _editOpDate(
      Map<String, dynamic> crop, Map<String, dynamic> op) async {
    final current =
        DateTime.tryParse(op['date']?.toString() ?? '') ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked == null) return;
    final ops = _opsOf(crop);
    final index = ops.indexWhere((e) => e['id'] == op['id']);
    if (index < 0) return;
    ops[index]['date'] = picked.toIso8601String();
    crop['ops'] = ops;
    setState(() {});
    await _save();
  }

  Future<void> _addCustomOp(Map<String, dynamic> crop) async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('إضافة عملية'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration:
              const InputDecoration(hintText: 'مثال: رش وقائي أو عزيق إضافي'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: const Text('اختيار الموعد')),
        ],
      ),
    );
    if (title == null || title.isEmpty || !mounted) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 730)),
    );
    if (picked == null) return;
    final ops = _opsOf(crop);
    ops.add({
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'type': 'عملية',
      'title': title,
      'date': picked.toIso8601String(),
      'done': false,
    });
    crop['ops'] = ops;
    setState(() {});
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var overdue = 0;
    var dueSoon = 0;
    for (final crop in crops) {
      for (final op in _opsOf(crop)) {
        if (op['done'] == true) continue;
        final date = DateTime.tryParse(op['date']?.toString() ?? '');
        if (date == null) continue;
        final target = DateTime(date.year, date.month, date.day);
        final diff = target.difference(today).inDays;
        if (diff < 0) overdue++;
        if (diff >= 0 && diff <= 3) dueSoon++;
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('سجلّي الزراعي')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'محاصيلك ومواعيد عملياتها',
            subtitle:
                'ري وعزيق وتسميد ومكافحة وحصاد بمواعيد إرشادية تقريبية، محفوظة على جهازك وقابلة للتعديل',
          ),
          if (overdue > 0 || dueSoon > 0)
            Card(
              color: overdue > 0
                  ? const Color(0xFFFFF1F1)
                  : const Color(0xFFFFF4D6),
              child: ListTile(
                leading: Icon(Icons.notifications_active_outlined,
                    color: overdue > 0
                        ? const Color(0xFF9B2226)
                        : const Color(0xFF9A7418)),
                title: Text(
                  [
                    if (overdue > 0) '$overdue عملية متأخرة',
                    if (dueSoon > 0) '$dueSoon عملية اليوم أو خلال 3 أيام',
                  ].join(' • '),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
                subtitle: const Text(
                    'تذكير داخل التطبيق عند فتحه. علّم العملية كمُنجزة أو عدّل موعدها.'),
              ),
            ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('إضافة محصول أو نبات',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: selectedPlant,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'النبات من المكتبة'),
                    items: [
                      for (final plant in plantLibrary)
                        DropdownMenuItem(
                          value: plant.name,
                          child: Text('${plant.name} — ${plant.category}',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => selectedPlant = value);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: areaController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(labelText: 'المساحة'),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: unit,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'الوحدة'),
                    items: const [
                      DropdownMenuItem(value: 'فدان', child: Text('فدان')),
                      DropdownMenuItem(value: 'قيراط', child: Text('قيراط')),
                      DropdownMenuItem(
                          value: 'متر مربع', child: Text('متر مربع')),
                      DropdownMenuItem(value: 'أصيص', child: Text('أصيص')),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => unit = value);
                    },
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: plantingDate,
                        firstDate:
                            DateTime.now().subtract(const Duration(days: 730)),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) {
                        setState(() => plantingDate = picked);
                      }
                    },
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: Text(
                        'تاريخ الزراعة: ${formatDate(plantingDate.toIso8601String())}'),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _addCrop,
                      icon: const Icon(Icons.playlist_add_check),
                      label: const Text('أضف وولّد جدول العمليات'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          if (crops.isEmpty)
            const _EmptyCard(
                text:
                    'لا توجد محاصيل في سجلّك بعد. أضف محصولك وتاريخ زراعته وسيولّد التطبيق جدول عملياته.')
          else
            for (final crop in crops) ...[
              Card(
                child: ExpansionTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFEAF5EA),
                    child: Icon(Icons.eco, color: green),
                  ),
                  title: Text(
                      '${crop['plant']} — ${crop['area']} ${crop['unit']}',
                      style: const TextStyle(fontWeight: FontWeight.w900)),
                  subtitle: Text(
                      '${crop['category']} • زراعة ${formatDate(crop['plantingDate']?.toString())} • ${_opsOf(crop).where((e) => e['done'] != true).length} عملية متبقية'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              final matches = plantLibrary
                                  .where((p) => p.name == crop['plant'])
                                  .toList();
                              if (matches.isNotEmpty) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) => PlantDetailPage(
                                          plant: matches.first)),
                                );
                              }
                            },
                            icon: const Icon(Icons.menu_book_outlined),
                            label: const Text('بطاقة المكتبة'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _addCustomOp(crop),
                            icon: const Icon(Icons.add_task),
                            label: const Text('عملية'),
                          ),
                          IconButton(
                            tooltip: 'حذف المحصول من السجل',
                            onPressed: () async {
                              setState(() => crops.remove(crop));
                              await _save();
                            },
                            icon: const Icon(Icons.delete_outline,
                                color: Color(0xFF9B2226)),
                          ),
                        ],
                      ),
                    ),
                    for (final op in _opsOf(crop))
                      CheckboxListTile(
                        value: op['done'] == true,
                        onChanged: (value) async {
                          final ops = _opsOf(crop);
                          final index =
                              ops.indexWhere((e) => e['id'] == op['id']);
                          if (index < 0) return;
                          ops[index]['done'] = value ?? false;
                          crop['ops'] = ops;
                          setState(() {});
                          await _save();
                        },
                        title: Text(
                          op['title']?.toString() ?? 'عملية',
                          style: TextStyle(
                            decoration: op['done'] == true
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        subtitle: Text(
                            '${op['type']} • ${formatDate(op['date']?.toString())} • ${_relativeDay(DateTime.tryParse(op['date']?.toString() ?? '') ?? DateTime.now())}'),
                        secondary: IconButton(
                          tooltip: 'تعديل الموعد',
                          onPressed: () => _editOpDate(crop, op),
                          icon: const Icon(Icons.edit_calendar_outlined),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
          const Text(
            'المواعيد إرشادية تقريبية حسب نوع المحصول، وتتغير حسب الصنف والتربة والطقس وطريقة الري. عدّل أي موعد بما يناسب أرضك.',
            style: TextStyle(color: muted, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class LibraryPage extends StatefulWidget {
  final String? initialCategory;
  const LibraryPage({super.key, this.initialCategory});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String query = '';
  String category = 'الكل';
  String qualityFilter = 'الكل';
  Set<String> favorites = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null) category = widget.initialCategory!;
    _loadFavorites();
  }

  Future<void> _loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      favorites =
          (prefs.getStringList('library_favorite_plants_v1') ?? []).toSet();
    });
  }

  bool _hasDiseaseImage(String name) => imagesForPlant(name).any((image) {
        final text = image.condition;
        return text.contains('مرض') ||
            text.contains('آفة') ||
            text.contains('إصابة') ||
            text.contains('نقص');
      });

  @override
  Widget build(BuildContext context) {
    final plants = plantLibrary.where((plant) {
      final inCategory = category == 'الكل' || plant.category == category;
      final inQuery = query.isEmpty ||
          arabicSearchMatches(
              query, [plant.name, plant.category, plant.problems]);
      final images = imagesForPlant(plant.name);
      final inQuality = switch (qualityFilter) {
        'المفضلة' => favorites.contains(plant.name),
        'بصورة' => images.isNotEmpty,
        'صورة مرض/آفة' => _hasDiseaseImage(plant.name),
        'بيانات ناقصة' => images.isEmpty ||
            plantingGuides[plant.name] == null ||
            companionWeeds[plant.name] == null,
        _ => true,
      };
      return inCategory && inQuery && inQuality;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('مكتبة النباتات'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copyright_outlined),
            tooltip: 'مصادر الصور وتراخيصها',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ImageCreditsPage()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'كل أنواع النباتات في مكان واحد',
            subtitle:
                'محاصيل حقلية وخضر وفواكه ونباتات زينة وأعشاب — بيانات إرشادية عامة تختلف حسب التربة والصنف والطقس',
          ),
          TextField(
            textInputAction: TextInputAction.search,
            onChanged: (value) =>
                setState(() => query = normalizeArabicSearch(value)),
            decoration: const InputDecoration(
              hintText: 'ابحث باسم النبات أو المرض أو الآفة',
              prefixIcon: Icon(Icons.search, color: green),
            ),
          ),
          const SizedBox(height: 14),
          LibraryQualityCard(
            total: plantLibrary.length,
            withImage: plantLibrary
                .where((plant) => imagesForPlant(plant.name).isNotEmpty)
                .length,
            withDiseaseImage: plantLibrary
                .where((plant) => _hasDiseaseImage(plant.name))
                .length,
            withPlantingGuide: plantLibrary
                .where((plant) => plantingGuides[plant.name] != null)
                .length,
            withWeedsGuide: plantLibrary
                .where((plant) => companionWeeds[plant.name] != null)
                .length,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in const [
                'الكل',
                'المفضلة',
                'بصورة',
                'صورة مرض/آفة',
                'بيانات ناقصة',
              ])
                ChoiceChip(
                  label: Text(item),
                  selected: qualityFilter == item,
                  onSelected: (_) async {
                    setState(() => qualityFilter = item);
                    await _loadFavorites();
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in ['الكل', ...plantCategories])
                ChoiceChip(
                  label: Text(item),
                  selected: category == item,
                  onSelected: (_) => setState(() => category = item),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '${plants.length} نبات',
            style: const TextStyle(fontWeight: FontWeight.w800, color: muted),
          ),
          const SizedBox(height: 10),
          if (plants.isEmpty)
            const _EmptyCard(
                text:
                    'لا توجد نباتات مطابقة. جرّب كلمة بحث أخرى أو فئة مختلفة.')
          else
            for (final plant in plants) ...[
              Card(
                child: ListTile(
                  leading: imagesForPlant(plant.name).isEmpty
                      ? CircleAvatar(
                          backgroundColor: const Color(0xFFEAF5EA),
                          child: Icon(plant.icon, color: green),
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.memory(
                            imagesForPlant(plant.name).first.bytes,
                            width: 56,
                            height: 56,
                            fit: BoxFit.cover,
                          ),
                        ),
                  title: Text(plant.name,
                      style: const TextStyle(fontWeight: FontWeight.w900)),
                  subtitle: Text(
                      '${plant.category} • ${plant.season}\n${plant.summary}'),
                  isThreeLine: true,
                  trailing: const Icon(Icons.arrow_back_ios_new, size: 18),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => PlantDetailPage(plant: plant)),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

class PlantDetailPage extends StatelessWidget {
  final PlantInfo plant;
  const PlantDetailPage({super.key, required this.plant});

  @override
  Widget build(BuildContext context) {
    final sections = <(String, String)>[
      ('الموسم', plant.season),
      ('نبذة', plant.summary),
      ('الري', plant.irrigation),
      ('التسميد', plant.fertilization),
      ('الحصاد أو التقليم', plant.harvest),
      ('أشهر الأمراض والآفات', plant.problems),
      ('الوقاية والعناية', plant.prevention),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(plant.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Card(
            color: const Color(0xFFEAF5EA),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 34,
                    backgroundColor: green,
                    child: Icon(plant.icon, color: Colors.white, size: 36),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(plant.name,
                            style: const TextStyle(
                                fontSize: 22, fontWeight: FontWeight.w900)),
                        Text('${plant.category} • ${plant.season}',
                            style: const TextStyle(color: muted)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: PlantFavoriteButton(plantName: plant.name),
          ),
          if (imagesForPlant(plant.name).isNotEmpty) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(imagesForPlant(plant.name).first.bytes,
                  height: 220, width: double.infinity, fit: BoxFit.cover),
            ),
            const SizedBox(height: 6),
            Text(
              '${plant.name} — ${imagesForPlant(plant.name).first.condition} • ${imagesForPlant(plant.name).first.license}',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            if (imagesForPlant(plant.name).length > 1) ...[
              const SizedBox(height: 12),
              const SectionTitle('صور الحالة والأمراض'),
              const SizedBox(height: 8),
              SizedBox(
                height: 150,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  itemCount: imagesForPlant(plant.name).length - 1,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 10),
                  itemBuilder: (context, i) {
                    final img = imagesForPlant(plant.name)[i + 1];
                    return SizedBox(
                      width: 150,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.memory(img.bytes,
                                height: 110, width: 150, fit: BoxFit.cover),
                          ),
                          const SizedBox(height: 4),
                          Text(img.condition,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w700)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
          const SizedBox(height: 14),
          for (final section in sections) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(section.$1,
                        style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 6),
                    Text(section.$2, style: const TextStyle(height: 1.7)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (companionWeeds[plant.name] != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('الحشائش المصاحبة وطريقة التعامل معها',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final weedName
                            in companionWeeds[plant.name]!.weeds)
                          ActionChip(
                            label: Text(weedName),
                            backgroundColor: const Color(0xFFEAF5EA),
                            side: const BorderSide(color: Color(0xFFDCE7DA)),
                            onPressed: () {
                              final matches = plantLibrary
                                  .where((p) => p.name == weedName)
                                  .toList();
                              if (matches.isNotEmpty) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) => PlantDetailPage(
                                          plant: matches.first)),
                                );
                              }
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(companionWeeds[plant.name]!.handling,
                        style: const TextStyle(height: 1.7)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (plantingGuides[plant.name] != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        plant.category == 'حشائش'
                            ? 'مواعيد الظهور والإزالة'
                            : 'مواعيد الزراعة والحصاد',
                        style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Text(
                        '${plant.category == 'حشائش' ? 'موعد الظهور' : 'موعد الزراعة'}: ${plantingGuides[plant.name]!.planting}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        'مدة البقاء في الأرض: ${plantingGuides[plant.name]!.duration}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        '${plant.category == 'حشائش' ? 'موعد الإزالة' : 'موعد الحصاد وعلامات النضج'}: ${plantingGuides[plant.name]!.harvestTime}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text(
                        '${plant.category == 'حشائش' ? 'طريقة التعامل' : 'طريقة الحصاد وبعده'}: ${plantingGuides[plant.name]!.harvestMethod}',
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    const Text(
                        'مواعيد إرشادية لمصر والمنيا وتختلف بالصنف والطقس وطريقة الري. سجّل محصولك في سجلّي الزراعي لتوليد مواعيد عملياته.',
                        style: TextStyle(color: muted, height: 1.6)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (officialNotes[plant.name] != null) ...[
            Card(
              color: const Color(0xFFFFF8E1),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('من المصادر الرسمية المصرية',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: green)),
                    const SizedBox(height: 8),
                    Text(officialNotes[plant.name]!.text,
                        style: const TextStyle(height: 1.7)),
                    const SizedBox(height: 6),
                    Text('المصدر: ${officialNotes[plant.name]!.source}',
                        style: const TextStyle(color: muted, height: 1.6)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (commercialFarmGuides[plant.name] != null)
            for (final section in commercialFarmGuides[plant.name]!) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(section.$1,
                          style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              color: green)),
                      const SizedBox(height: 6),
                      Text(section.$2, style: const TextStyle(height: 1.7)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => FarmLogPage(initialPlant: plant.name)),
              ),
              icon: const Icon(Icons.event_note_outlined),
              label: const Text('أضف إلى سجلّي وولّد المواعيد'),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'بيانات إرشادية عامة. الكميات الدقيقة للري والتسميد والمبيدات تحتاج تحليل تربة ومراجعة مهندس زراعي حسب الصنف والمنطقة والطقس.',
            style: TextStyle(fontWeight: FontWeight.w800, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class ImageCreditsPage extends StatelessWidget {
  const ImageCreditsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('مصادر الصور وتراخيصها')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'صور مكتبة النباتات',
            subtitle:
                'كل الصور من Wikimedia Commons بتراخيص مفتوحة، ومذكور تحت كل صورة مؤلفها وترخيصها ورابط صفحة مصدرها كما هو موثق فيها. التعديل الوحيد على الصور هو تصغير أبعادها وضغطها داخل التطبيق دون تغيير محتواها. صور CC BY-SA تبقى خاضعة لترخيصها الأصلي.',
          ),
          const SizedBox(height: 12),
          for (final img in plantImages) ...[
            Card(
              child: ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.memory(img.bytes,
                      width: 52, height: 52, fit: BoxFit.cover),
                ),
                title: Text('${img.plant} — ${img.condition}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: SelectableText(
                    'المؤلف: ${img.author}\nالمصدر: ${img.source} • الترخيص: ${img.license}\nصفحة المصدر: ${img.sourcePage}'),
                isThreeLine: true,
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

typedef ScanPage = PlantScannerScreen;

class GeminiPlantScannerService {
  Future<Map<String, dynamic>> analyze(File image) async {
    if (!aiServiceConfigured) {
      throw GeminiException(
        'خدمة الذكاء غير مضبوطة في هذه النسخة. يلزم ربطها بخادم وسيط آمن قبل النشر.',
      );
    }
    final bytes = await image.readAsBytes();
    final lowerPath = image.path.toLowerCase();
    final mime = lowerPath.endsWith('.png')
        ? 'image/png'
        : lowerPath.endsWith('.webp')
            ? 'image/webp'
            : lowerPath.endsWith('.heic')
                ? 'image/heic'
                : lowerPath.endsWith('.heif')
                    ? 'image/heif'
                    : 'image/jpeg';
    const prompt =
        'أنت خبير نباتات ومهندس زراعي يعرف نباتات مصر والمنطقة العربية. مهمتك الأولى التعرف على النبات نفسه من الصورة حتى لو كان سليمًا، وليس البحث عن مرض فقط. يشمل التعرف المحاصيل والخضر والفواكه ونباتات الزينة والأعشاب والنباتات الطبية وحشائش الحقول، ومن أي جزء ظاهر: النبات الكامل أو الجذور أو السيقان أو الأوراق أو الأزهار أو الثمار أو البذور. اذكر في growth_stage الجزء الظاهر في الصورة ومرحلة النمو، وفي notes نبّه صراحة إذا كان النبات يشبه نباتًا آخر أو حشيشة تشبه المحصول، ولا تؤكد الاسم عند الشبه. أعد JSON فقط دون أي شرح، بالمفاتيح التالية وبالعربية البسيطة: crop_name اسم النبات بالعربي، is_healthy قيمة منطقية true أو false، disease_name اسم المرض أو الآفة أو "لا توجد إصابة ظاهرة"، severity واحدة فقط من: لا توجد، منخفضة، متوسطة، عالية، confidence رقم من 0 إلى 100 يمثل ثقة التعرف، treatment_steps مصفوفة من 3 خطوات بس، كل خطوة جملة قصيرة بالمصري السهل وفيها عمل واحد فقط، من غير إنجليزي ومن غير جرعات مبيدات محددة، prevention_tip نصيحة وقاية واحدة في جملة قصيرة بالمصري السهل، plant_type نوع النبات، growth_stage مرحلة النمو أو غير واضحة، care طريقة العناية في جملة أو جملتين بالمصري السهل، notes ملحوظة قصيرة عند عدم وضوح الصورة. alternatives مصفوفة بحد أقصى احتمالين بديلين حقيقيين فقط، وكل عنصر فيه disease_name وconfidence من 0 إلى 100 أقل من أو تساوي الثقة الأساسية وreason سبب الشبه بجملة قصيرة وdistinguishing_check علامة واحدة تفرّق بين الاحتمالين؛ إذا لم يوجد بديل معقول اجعلها مصفوفة فارغة ولا تخترع بدائل. إذا لم تكن الصورة نباتًا فاجعل crop_name "ليست صورة نبات" وis_healthy false وseverity متوسطة واذكر السبب في notes. لا تخترع اسمًا مؤكدًا عند الشك؛ اذكر أقرب احتمال واخفض confidence.';
    final text = await geminiGenerate({
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inline_data': {
                'mime_type': mime,
                'data': base64Encode(bytes),
              },
            },
          ],
        },
      ],
      'generationConfig': {'responseMimeType': 'application/json'},
    });
    return normalizeScanResult(text);
  }

  static Map<String, dynamic> normalizeScanResult(String text) {
    var clean = text.replaceAll('```json', '').replaceAll('```', '').trim();
    final start = clean.indexOf('{');
    final end = clean.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw GeminiException(
        'رجع Gemini بنتيجة غير منظمة. جرّب إعادة الفحص بصورة أوضح.',
      );
    }
    clean = clean.substring(start, end + 1);
    Object? decoded;
    try {
      decoded = jsonDecode(clean);
    } catch (_) {
      throw GeminiException(
        'تعذر قراءة نتيجة الفحص. جرّب إعادة الفحص بصورة أوضح.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw GeminiException('رجع Gemini بنتيجة غير مفهومة. أعد الفحص.');
    }
    final raw = decoded;
    String textValue(List<String> keys, String fallback) {
      for (final key in keys) {
        final value = raw[key]?.toString().trim() ?? '';
        if (value.isNotEmpty && value != 'null') return value;
      }
      return fallback;
    }

    final cropName =
        textValue(['crop_name', 'plant_name', 'crop'], 'نبات غير مؤكد');
    final diseaseName = textValue(
      ['disease_name', 'disease'],
      'لا توجد إصابة ظاهرة',
    );
    final healthyRaw = raw['is_healthy'];
    final isHealthy = healthyRaw is bool
        ? healthyRaw
        : healthyRaw?.toString().toLowerCase() == 'true' ||
            diseaseName.contains('لا توجد');
    var severity = textValue(['severity'], isHealthy ? 'لا توجد' : 'متوسطة');
    if (isHealthy || diseaseName.contains('لا توجد')) {
      severity = 'لا توجد';
    } else if (severity.contains('عال') || severity.contains('شديد')) {
      severity = 'عالية';
    } else if (severity.contains('منخفض') || severity.contains('خفيف')) {
      severity = 'منخفضة';
    } else {
      severity = 'متوسطة';
    }
    final confidenceRaw = raw['confidence'];
    var confidence = confidenceRaw is num
        ? confidenceRaw.toDouble()
        : double.tryParse(
              normalizeDigits(confidenceRaw?.toString() ?? '')
                  .replaceAll('%', '')
                  .trim(),
            ) ??
            0;
    if (confidence > 0 && confidence <= 1) confidence *= 100;
    confidence = confidence.clamp(0, 100).toDouble();

    final stepsRaw = raw['treatment_steps'] ?? raw['treatment'];
    final steps = <String>[];
    if (stepsRaw is List) {
      steps.addAll(
        stepsRaw.map((e) => e.toString().trim()).where((e) => e.isNotEmpty),
      );
    } else if (stepsRaw != null) {
      steps.addAll(
        stepsRaw
            .toString()
            .split(RegExp(r'\n|؛|;'))
            .map((e) => e.replaceFirst(RegExp(r'^\s*[-•\d.)]+\s*'), '').trim())
            .where((e) => e.isNotEmpty),
      );
    }
    if (steps.isEmpty) {
      steps.add(isHealthy
          ? 'استمر في الري والتسميد المعتدل وراقب النبات دوريًا.'
          : 'اعزل الجزء المصاب وراجع مهندسًا زراعيًا قبل أي رش.');
    }

    final alternatives = normalizeScanAlternatives(
      raw['alternatives'] ?? raw['alternative_diagnoses'],
      primaryName: diseaseName,
      primaryConfidence: confidence.round(),
    );
    return {
      'crop_name': cropName,
      'is_healthy': isHealthy,
      'disease_name': diseaseName,
      'severity': severity,
      'confidence': confidence.round(),
      'treatment_steps': steps.take(5).toList(),
      'prevention_tip': textValue(
        ['prevention_tip', 'prevention'],
        'افحص ظهر الورقة دوريًا وحافظ على التهوية والصرف الجيد.',
      ),
      'plant_type': textValue(['plant_type'], 'غير محدد'),
      'growth_stage': textValue(['growth_stage'], 'غير واضحة'),
      'care': textValue(['care'], ''),
      'notes': textValue(['notes'], ''),
      'alternatives': alternatives.map((item) => item.toJson()).toList(),
      'needs_clearer_photo': scanNeedsClearerPhoto(
        confidence: confidence.round(),
        alternatives: alternatives,
      ),
    };
  }
}

class PlantScannerScreen extends StatefulWidget {
  const PlantScannerScreen({super.key});

  @override
  State<PlantScannerScreen> createState() => _PlantScannerScreenState();
}

class _PlantScannerScreenState extends State<PlantScannerScreen> {
  final _scanner = GeminiPlantScannerService();
  final _speech = stt.SpeechToText();
  final _noteController = TextEditingController();
  File? image;
  bool loading = false;
  bool saved = false;
  bool speechReady = false;
  bool listening = false;
  String? error;
  String? speechMessage;
  String? selectedLocale;
  String _noteBeforeSpeech = '';
  Map<String, dynamic>? result;
  List<Map<String, dynamic>> reports = [];
  List<PendingScanJob> pendingJobs = [];
  bool pendingBusy = false;
  bool lastFailureWasConnectivity = false;

  @override
  void initState() {
    super.initState();
    _loadReports();
    _loadPendingJobs();
  }

  @override
  void dispose() {
    _speech.cancel();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _loadReports() async {
    final prefs = await SharedPreferences.getInstance();
    final rawReports = prefs.getStringList('plant_scan_reports') ?? [];
    final loaded = <Map<String, dynamic>>[];
    for (final raw in rawReports) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) loaded.add(decoded);
      } catch (_) {
        // Ignore one corrupted local report.
      }
    }
    if (loaded.isEmpty) {
      final old = prefs.getStringList('scans') ?? [];
      loaded.addAll(old.map((item) => {'legacy': item}));
    }
    if (mounted) setState(() => reports = loaded);
  }

  Future<void> _loadPendingJobs() async {
    final jobs = await PendingScanStore().load();
    if (mounted) setState(() => pendingJobs = jobs);
    if (jobs.isEmpty) {
      await HasadNotifications.cancelOne('pending-scan-retry');
    }
  }

  Future<void> _queuePendingScan() async {
    if (image == null || pendingBusy) return;
    setState(() => pendingBusy = true);
    try {
      var job = await PendingScanStore().enqueue(
        image!,
        note: _noteController.text,
      );
      if ((error ?? '').isNotEmpty) {
        job = job.copyWith(lastError: error);
        await PendingScanStore().update(job);
      }
      await _loadPendingJobs();
      await HasadNotifications.scheduleOne(
        id: 'pending-scan-retry',
        title: 'حصاد: فحص مؤجل',
        body: 'افتح حصاد عند عودة الإنترنت لإكمال فحص الصورة المحفوظة.',
        at: DateTime.now().add(const Duration(hours: 2)),
      );
      if (!mounted) return;
      setState(() {
        error =
            'اتحفظت الصورة بأمان على الجهاز للفحص لاحقًا (${job.id}). افتح الصفحة عند عودة الإنترنت واضغط إعادة المحاولة.';
      });
    } catch (e) {
      if (mounted) {
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => pendingBusy = false);
    }
  }

  Future<void> _deletePendingScan(PendingScanJob job) async {
    await PendingScanStore().remove(job.id);
    await _loadPendingJobs();
  }

  Future<void> _retryPendingScan(PendingScanJob job) async {
    if (pendingBusy || loading) return;
    setState(() {
      pendingBusy = true;
      loading = true;
      error = null;
    });
    try {
      final parsed = await _scanner.analyze(File(job.imagePath));
      final report = <String, dynamic>{
        ...parsed,
        'note': job.note,
        'image_path': job.imagePath,
        'saved_at': DateTime.now().toIso8601String(),
        'deferred_scan_id': job.id,
      };
      final prefs = await SharedPreferences.getInstance();
      final updated = [report, ...reports].take(50).toList();
      await prefs.setStringList(
        'plant_scan_reports',
        updated.map(jsonEncode).toList(),
      );
      await addHistoryEvent(
        'scan',
        'حفظ تقرير ${report['crop_name']} في سجل الأرض',
        '${report['disease_name']} — الخطورة ${report['severity']} — الثقة ${report['confidence']}%',
      );
      await PendingScanStore().remove(job.id);
      if (!mounted) return;
      setState(() {
        reports = updated;
        image = File(job.imagePath);
        result = parsed;
        saved = true;
        _noteController.text = job.note;
      });
      await _loadPendingJobs();
      await maybeRecordAnonymousPestReport(context, report);
      await _showResultSheet();
    } on GeminiException catch (e) {
      final updatedJob = job.copyWith(
        attempts: job.attempts + 1,
        lastError: e.message,
        nextRetryAt: DateTime.now().add(syncBackoff(job.attempts + 1)),
      );
      await PendingScanStore().update(updatedJob);
      await _loadPendingJobs();
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      final updatedJob = job.copyWith(
        attempts: job.attempts + 1,
        lastError: 'تعذر إتمام الفحص المؤجل الآن.',
        nextRetryAt: DateTime.now().add(syncBackoff(job.attempts + 1)),
      );
      await PendingScanStore().update(updatedJob);
      await _loadPendingJobs();
      if (mounted) {
        setState(() => error = 'تعذر إتمام الفحص المؤجل الآن. حاول لاحقًا.');
      }
    } finally {
      if (mounted) {
        setState(() {
          pendingBusy = false;
          loading = false;
        });
      }
    }
  }

  Future<void> _retryAllPendingScans() async {
    for (final job in List<PendingScanJob>.of(pendingJobs)) {
      await _retryPendingScan(job);
      if (error != null) break;
    }
  }

  Future<void> _pick(ImageSource source) async {
    if (loading) return;
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;
      setState(() {
        image = File(picked.path);
        result = null;
        error = null;
        saved = false;
      });
      await _scan();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        error =
            'تعذر فتح الكاميرا أو المعرض. راجع إذن الصور والكاميرا ثم حاول مرة أخرى.';
      });
    }
  }

  Future<void> _scan() async {
    if (image == null || loading) return;
    setState(() {
      loading = true;
      error = null;
      saved = false;
    });
    try {
      final parsed = await _scanner.analyze(image!);
      if (!mounted) return;
      setState(() {
        result = parsed;
        lastFailureWasConnectivity = false;
      });
      await _showResultSheet();
    } on GeminiException catch (e) {
      if (mounted) {
        setState(() {
          error = e.message;
          lastFailureWasConnectivity = e.isConnectivity;
        });
      }
    } on SocketException {
      if (mounted) {
        setState(() {
          error =
              'لا يوجد اتصال بالإنترنت. تقدر تحفظ الصورة للفحص لاحقًا، والتقارير المحفوظة تعمل دون إنترنت.';
          lastFailureWasConnectivity = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => error =
            'تعذر إتمام الفحص الآن. تأكد من الإنترنت ووضوح الصورة ثم أعد الفحص.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _saveReport() async {
    if (result == null || saved) return;
    final report = <String, dynamic>{
      ...result!,
      'note': _noteController.text.trim(),
      'image_path': image?.path ?? '',
      'saved_at': DateTime.now().toIso8601String(),
    };
    final prefs = await SharedPreferences.getInstance();
    final updated = [report, ...reports].take(50).toList();
    await prefs.setStringList(
      'plant_scan_reports',
      updated.map(jsonEncode).toList(),
    );
    await addHistoryEvent(
      'scan',
      'حفظ تقرير ${report['crop_name']} في سجل الأرض',
      '${report['disease_name']} — الخطورة ${report['severity']} — الثقة ${report['confidence']}%',
    );
    if (!mounted) return;
    setState(() {
      reports = updated;
      saved = true;
    });
    await maybeRecordAnonymousPestReport(context, report);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('حُفظ التقرير في سجل الأرض على هذا الجهاز.')),
    );
  }

  Future<void> _saveNoteOnly() async {
    final note = _noteController.text.trim();
    if (note.isEmpty) {
      setState(() => speechMessage = 'اكتب ملاحظة. أو سجلها بالميكروفون.');
      return;
    }
    await addHistoryEvent('farmer_note', 'ملاحظة مزارع', note);
    if (!mounted) return;
    setState(() => speechMessage = 'اتحفظت الملاحظة في سجل الأرض.');
  }

  String _speechErrorText(String code) {
    if (code.contains('permission')) {
      return 'اسمح لحصاد يستخدم الميكروفون. فعّله من إعدادات التطبيق. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('language')) {
      return 'العربي مش موجود في خدمة الصوت. نزّله من إعدادات الموبايل. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('network')) {
      return 'خدمة الصوت محتاجة نت على الموبايل ده. شوف الشبكة. أو اكتب الملاحظة بإيدك.';
    }
    if (code.contains('no_match') || code.contains('speech_timeout')) {
      return 'ما سمعتش كلام واضح. قرّب الموبايل منك. واتكلم بالمصري تاني.';
    }
    if (code.contains('busy')) {
      return 'خدمة الصوت مشغولة دلوقتي. استنى شوية. وجرّب تاني.';
    }
    return 'الصوت مش شغال على الموبايل ده. اكتب الملاحظة بإيدك.';
  }

  Future<void> _toggleSpeech() async {
    if (listening) {
      await _speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    setState(() => speechMessage = null);
    try {
      if (!speechReady) {
        speechReady = await _speech.initialize(
          onError: (e) {
            if (!mounted) return;
            setState(() {
              listening = false;
              speechMessage = _speechErrorText(e.errorMsg);
            });
          },
          onStatus: (status) {
            if (!mounted) return;
            if (status == 'done' || status == 'notListening') {
              setState(() => listening = false);
            }
          },
        ).timeout(const Duration(seconds: 12));
      }
      if (!speechReady) {
        if (mounted) {
          setState(() => speechMessage =
              'الصوت مش متاح. أو إذن الميكروفون مقفول. اكتب الملاحظة بإيدك.');
        }
        return;
      }
      final locales =
          await _speech.locales().timeout(const Duration(seconds: 8));
      String? chosen;
      for (final locale in locales) {
        final id = locale.localeId.replaceAll('-', '_');
        if (id.toLowerCase() == 'ar_eg') chosen = locale.localeId;
      }
      chosen ??= locales
          .where((l) => l.localeId.toLowerCase().startsWith('ar'))
          .map((l) => l.localeId)
          .firstOrNull;
      if (chosen == null) {
        if (mounted) {
          setState(() => speechMessage =
              'العربي مش موجود في خدمة الصوت. نزّله من إعدادات الموبايل. أو اكتب الملاحظة بإيدك.');
        }
        return;
      }
      selectedLocale = chosen;
      _noteBeforeSpeech = _noteController.text.trim();
      setState(() {
        listening = true;
        speechMessage = chosen!.replaceAll('-', '_').toLowerCase() == 'ar_eg'
            ? 'بسمعك بالمصري. اتكلم براحتك. ودوس الميكروفون لما تخلص.'
            : 'المصري مش متاح. بسمعك بأقرب عربي موجود.';
      });
      await _speech.listen(
        onResult: (recognition) {
          if (!mounted) return;
          final words = recognition.recognizedWords.trim();
          final combined =
              [_noteBeforeSpeech, words].where((e) => e.isNotEmpty).join(' ');
          _noteController.value = TextEditingValue(
            text: combined,
            selection: TextSelection.collapsed(offset: combined.length),
          );
          setState(() {
            saved = false;
            if (recognition.finalResult) listening = false;
          });
        },
        listenOptions: stt.SpeechListenOptions(
          localeId: chosen,
          listenMode: stt.ListenMode.dictation,
          partialResults: true,
          cancelOnError: true,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 8),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        listening = false;
        speechMessage =
            'الميكروفون مش شغال. شوف الإذن وخدمة الصوت. أو اكتب الملاحظة بإيدك.';
      });
    }
  }

  Future<void> _showResultSheet() async {
    if (result == null || !mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: .74,
              minChildSize: .45,
              maxChildSize: .94,
              builder: (context, scrollController) {
                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                  children: [
                    _ScanResultContent(
                      result: result!,
                      note: _noteController.text.trim(),
                      saved: saved,
                      onSave: () async {
                        await _saveReport();
                        setSheetState(() {});
                      },
                      onRescan: () {
                        Navigator.of(sheetContext).pop();
                        _scan();
                      },
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
          children: [
            const SectionTitle(
              'صوّر النبات للتعرف عليه وفحصه',
              subtitle:
                  'محاصيل وخضر وفواكه ونباتات زينة وأعشاب — النبات كاملًا أو الورقة أو الزهرة أو الثمرة',
            ),
            Container(
              height: 240,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFEAF5EA), Color(0xFFFFF4D6)],
                ),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: green.withOpacity(.18)),
              ),
              child: image == null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.memory(
                              appIcons['assets/icons/scan.png']!,
                              width: 88,
                              height: 88,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(height: 14),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              'صوّر النبات أو الورقة أو الزهرة أو الثمرة بوضوح\nوتجنب الظل والاهتزاز',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontWeight: FontWeight.w900, height: 1.6),
                            ),
                          ),
                        ],
                      ),
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.file(image!, fit: BoxFit.cover),
                    ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: loading ? null : () => _pick(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt),
                    label: const Text('التقاط صورة'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        loading ? null : () => _pick(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('من المعرض'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: image == null || loading ? null : _scan,
              style: FilledButton.styleFrom(
                  backgroundColor: gold, foregroundColor: deepGreen),
              icon: loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(loading
                  ? 'جارٍ التعرف والفحص...'
                  : result == null
                      ? 'تعرف على النبات وافحصه'
                      : 'إعادة الفحص'),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'ملاحظات المزارع',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'اكتب ملاحظة. أو دوس الميكروفون واتكلم بالمصري.',
                      style:
                          TextStyle(color: muted, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _noteController,
                      minLines: 2,
                      maxLines: 4,
                      onChanged: (_) => setState(() => saved = false),
                      decoration: const InputDecoration(
                        hintText: 'مثال: الاصفرار ظهر بعد الري من يومين...',
                        prefixIcon: Icon(Icons.note_alt_outlined, color: green),
                      ),
                    ),
                    if (speechMessage != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        speechMessage!,
                        style: const TextStyle(
                            color: Color(0xFF8A5A00),
                            fontWeight: FontWeight.w800,
                            height: 1.55),
                      ),
                    ],
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _saveNoteOnly,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('حفظ الملاحظة في سجل الأرض'),
                    ),
                  ],
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Card(
                  color: const Color(0xFFFFF1F1),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(error!,
                            style: const TextStyle(
                                color: Color(0xFF9B2226),
                                fontWeight: FontWeight.w800,
                                height: 1.6)),
                        if (image != null) ...[
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: pendingBusy ? null : _queuePendingScan,
                            icon: const Icon(Icons.schedule_outlined),
                            label: Text(lastFailureWasConnectivity
                                ? 'حفظ الصورة للفحص عند عودة الإنترنت'
                                : 'حفظ الصورة للفحص لاحقًا'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (result != null) ...[
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: _ScanResultContent(
                    result: result!,
                    note: _noteController.text.trim(),
                    saved: saved,
                    onSave: _saveReport,
                    onRescan: _scan,
                  ),
                ),
              ),
            ],
            if (pendingJobs.isNotEmpty) ...[
              const SizedBox(height: 22),
              const SectionTitle(
                'فحوص مؤجلة دون إنترنت',
                subtitle:
                    'الصور محفوظة داخل التطبيق على الجهاز. أعد المحاولة عند عودة الإنترنت؛ لا تُرسل تلقائيًا في الخلفية.',
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: pendingBusy ? null : _retryAllPendingScans,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('إعادة محاولة الكل'),
                ),
              ),
              const SizedBox(height: 10),
              for (final job in pendingJobs)
                Card(
                  child: ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        File(job.imagePath),
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.broken_image_outlined),
                      ),
                    ),
                    title: Text(
                      'فحص محفوظ ${formatDate(job.createdAt.toIso8601String())}',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    subtitle: Text(
                      'محاولات: ${job.attempts}${job.note.isEmpty ? '' : '\n${job.note}'}${job.lastError.isEmpty ? '' : '\nآخر خطأ: ${job.lastError}'}',
                    ),
                    isThreeLine:
                        job.note.isNotEmpty || job.lastError.isNotEmpty,
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        IconButton(
                          tooltip: 'إعادة الفحص',
                          onPressed:
                              pendingBusy ? null : () => _retryPendingScan(job),
                          icon: const Icon(Icons.refresh, color: green),
                        ),
                        IconButton(
                          tooltip: 'حذف الفحص المؤجل',
                          onPressed: pendingBusy
                              ? null
                              : () => _deletePendingScan(job),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
            if (reports.isNotEmpty) ...[
              const SizedBox(height: 22),
              const SectionTitle('تقارير محفوظة في سجل الأرض',
                  subtitle: 'متاحة على هذا الجهاز دون إنترنت'),
              for (final report in reports.take(10))
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.assignment_turned_in_outlined,
                        color: green),
                    title: Text(
                      report['legacy']?.toString() ??
                          '${report['crop_name'] ?? 'نبات'} — ${report['disease_name'] ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    subtitle: Text(
                      report['legacy'] != null
                          ? 'تقرير محفوظ سابقًا'
                          : 'الخطورة: ${report['severity'] ?? '-'} • الثقة: ${report['confidence'] ?? '-'}% • ${formatDate(report['saved_at']?.toString())}'
                              '${(report['note'] ?? '').toString().isEmpty ? '' : '\n${report['note']}'}',
                    ),
                    isThreeLine: (report['note'] ?? '').toString().isNotEmpty,
                  ),
                ),
            ],
          ],
        ),
        if (!keyboardOpen)
          PositionedDirectional(
            end: 16,
            bottom: 16,
            child: FloatingActionButton(
              heroTag: 'farmer-voice-note',
              tooltip: listening ? 'إيقاف التسجيل' : 'تسجيل ملاحظة صوتية',
              onPressed: _toggleSpeech,
              backgroundColor: listening ? const Color(0xFFB3261E) : gold,
              foregroundColor: listening ? Colors.white : deepGreen,
              child: Icon(listening ? Icons.stop : Icons.mic, size: 28),
            ),
          ),
      ],
    );
  }
}

class _ScanResultContent extends StatelessWidget {
  final Map<String, dynamic> result;
  final String note;
  final bool saved;
  final Future<void> Function() onSave;
  final VoidCallback onRescan;

  const _ScanResultContent({
    required this.result,
    required this.note,
    required this.saved,
    required this.onSave,
    required this.onRescan,
  });

  @override
  Widget build(BuildContext context) {
    final steps = (result['treatment_steps'] as List? ?? [])
        .map((e) => e.toString())
        .toList();
    final summary = [
      'النبات: ${result['crop_name'] ?? '-'}',
      'الحالة: ${result['is_healthy'] == true ? 'سليم' : 'يحتاج متابعة'}',
      'المرض أو الآفة: ${result['disease_name'] ?? '-'}',
      'درجة الخطورة: ${result['severity'] ?? '-'}',
      'درجة الثقة: ${result['confidence'] ?? '-'}%',
      if (steps.isNotEmpty) 'خطوات العلاج:',
      for (var i = 0; i < steps.length; i++) '${i + 1}. ${steps[i]}',
      'نصيحة الوقاية: ${result['prevention_tip'] ?? '-'}',
    ].join('\n');
    return GestureDetector(
      onLongPress: () => copyHasadText(context, summary),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => copyHasadText(context, summary),
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('نسخ النتيجة'),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('النبات',
                      style:
                          TextStyle(color: muted, fontWeight: FontWeight.w800)),
                  Text(
                    '${result['crop_name'] ?? '-'}',
                    style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        color: green),
                  ),
                  Text(
                    '${result['plant_type'] ?? ''} • ${result['growth_stage'] ?? ''}',
                    style: const TextStyle(
                        color: muted, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _SeverityBadge(
              severity: '${result['severity'] ?? 'متوسطة'}',
              isHealthy: result['is_healthy'] == true,
            ),
          ],
        ),
        const SizedBox(height: 16),
        _ResultLine(
            'الحالة', result['is_healthy'] == true ? 'سليم' : 'يحتاج متابعة'),
        _ResultLine('المرض أو الآفة', '${result['disease_name'] ?? '-'}'),
        _ResultLine('درجة الخطورة', '${result['severity'] ?? '-'}'),
        _ResultLine('درجة الثقة في التعرف', '${result['confidence'] ?? '-'}%'),
        if ((result['alternatives'] as List? ?? []).isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'احتمالات بديلة — لا تعالج على أساسها وحدها',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          for (final raw in (result['alternatives'] as List))
            if (raw is Map)
              Card(
                color: const Color(0xFFFFF8E1),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${raw['disease_name'] ?? 'احتمال بديل'} — ${raw['confidence'] ?? '-'}%',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                      if ((raw['reason'] ?? '').toString().isNotEmpty)
                        Text('سبب الشبه: ${raw['reason']}',
                            style: const TextStyle(height: 1.55)),
                      if ((raw['distinguishing_check'] ?? '')
                          .toString()
                          .isNotEmpty)
                        Text(
                          'علامة تفرّق: ${raw['distinguishing_check']}',
                          style: const TextStyle(height: 1.55),
                        ),
                    ],
                  ),
                ),
              ),
        ],
        if (result['needs_clearer_photo'] == true) ...[
          const SizedBox(height: 8),
          const Card(
            color: Color(0xFFFFF1F1),
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'الثقة غير كافية أو الاحتمالات متقاربة. صوّر الورقة من فوق ومن تحت، وقرّب من العرض، وصوّر النبات كله قبل أي علاج.',
                style: TextStyle(fontWeight: FontWeight.w900, height: 1.6),
              ),
            ),
          ),
        ],
        const Divider(height: 28),
        const Text('خطوات العلاج المبسطة',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 10),
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 15,
                  backgroundColor: const Color(0xFFEAF5EA),
                  child: Text('${i + 1}',
                      style: const TextStyle(
                          color: green, fontWeight: FontWeight.w900)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(steps[i],
                      style: const TextStyle(
                          height: 1.6, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        _ResultLine('نصيحة الوقاية', '${result['prevention_tip'] ?? '-'}'),
        if ((result['care'] ?? '').toString().trim().isNotEmpty)
          _ResultLine('العناية بالنبات', '${result['care']}'),
        if ((result['notes'] ?? '').toString().trim().isNotEmpty)
          _ResultLine('ملحوظة الفحص', '${result['notes']}'),
        if (note.isNotEmpty) _ResultLine('ملاحظة المزارع', note),
        const SizedBox(height: 8),
        const Text(
          'التعرف والتشخيص استرشاديان، أكّدهما مع مهندس زراعي قبل الرش أو تغيير العناية.',
          style: TextStyle(fontWeight: FontWeight.w900, height: 1.55),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: saved ? null : onSave,
            icon: Icon(saved ? Icons.check_circle : Icons.save_outlined),
            label: Text(saved ? 'محفوظ في سجل الأرض' : 'حفظ في سجل الأرض'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: onRescan,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة الفحص'),
          ),
        ),
      ],
      ),
    );
  }
}

class _SeverityBadge extends StatelessWidget {
  final String severity;
  final bool isHealthy;

  const _SeverityBadge({required this.severity, required this.isHealthy});

  @override
  Widget build(BuildContext context) {
    final high = severity.contains('عال');
    final medium = severity.contains('متوسط') || severity.contains('منخفض');
    final background = isHealthy || severity.contains('لا توجد')
        ? const Color(0xFFE3F4E5)
        : high
            ? const Color(0xFFFFE3E0)
            : const Color(0xFFFFF0D6);
    final foreground = isHealthy || severity.contains('لا توجد')
        ? green
        : high
            ? const Color(0xFF9B2226)
            : const Color(0xFF8A5A00);
    final label = isHealthy ? 'سليم' : 'خطورة $severity';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: foreground.withOpacity(.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isHealthy
                ? Icons.check_circle
                : medium
                    ? Icons.warning_amber
                    : Icons.error_outline,
            color: foreground,
            size: 18,
          ),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(color: foreground, fontWeight: FontWeight.w900)),
        ],
      ),
    );
  }
}

class _ResultLine extends StatelessWidget {
  final String label;
  final String value;

  const _ResultLine(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: RichText(
        text: TextSpan(
          style: DefaultTextStyle.of(context).style.copyWith(height: 1.6),
          children: [
            TextSpan(
                text: '$label: ',
                style: const TextStyle(fontWeight: FontWeight.w900)),
            TextSpan(text: value),
          ],
        ),
      ),
    );
  }
}

class CropData {
  final String name;
  final double water;
  final double n;
  final double p;
  final double k;
  final int days;

  const CropData(this.name, this.water, this.n, this.p, this.k, this.days);
}

const cropData = [
  CropData('قصب السكر', 420, 210, 45, 90, 360),
  CropData('بنجر السكر', 300, 110, 35, 60, 210),
  CropData('القمح', 240, 90, 30, 40, 150),
  CropData('الذرة', 330, 130, 40, 55, 120),
  CropData('البرسيم', 280, 40, 30, 50, 180),
  CropData('البصل', 260, 120, 40, 80, 150),
  CropData('الثوم', 240, 110, 40, 70, 180),
  CropData('الطماطم', 280, 150, 60, 120, 140),
  CropData('البطاطس', 300, 140, 50, 140, 120),
  CropData('الموالح', 350, 160, 40, 120, 365),
];

class CalculatorPage extends StatefulWidget {
  const CalculatorPage({super.key});

  @override
  State<CalculatorPage> createState() => _CalculatorState();
}

class _CalculatorState extends State<CalculatorPage> {
  CropData crop = cropData[2];
  String unit = 'فدان';
  String soil = 'صفراء';
  String irrigation = 'غمر';
  final area = TextEditingController(text: '1');
  final age = TextEditingController(text: '30');
  final soilN = TextEditingController();
  final soilP = TextEditingController();
  final soilK = TextEditingController();
  IrrigationEstimate? estimate;
  List<List<String>> rows = [];
  List<String> saved = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    area.dispose();
    age.dispose();
    soilN.dispose();
    soilP.dispose();
    soilK.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => saved = prefs.getStringList('schedules') ?? []);
  }

  Future<void> _calc() async {
    final areaValue =
        double.tryParse(normalizeDigits(area.text).trim().replaceAll(',', '.'));
    final parsedAge = int.tryParse(normalizeDigits(age.text).trim());
    if (areaValue == null ||
        areaValue <= 0 ||
        parsedAge == null ||
        parsedAge < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('اكتب مساحة أكبر من صفر وعمر نبات صحيحًا بالأيام.'),
        ),
      );
      return;
    }
    var feddan = areaValue;
    if (unit == 'قيراط') feddan /= 24;
    if (unit == 'هكتار') feddan *= 2.381;
    double credit(TextEditingController controller) =>
        double.tryParse(
          normalizeDigits(controller.text).trim().replaceAll(',', '.'),
        ) ??
        0;
    final calculated = calculateIrrigationEstimate(
      areaFeddan: feddan,
      ageDays: parsedAge,
      cropDurationDays: crop.days,
      baseWeeklyWaterPerFeddan: crop.water,
      nitrogenKgPerFeddanSeason: crop.n,
      phosphorusKgPerFeddanSeason: crop.p,
      potassiumKgPerFeddanSeason: crop.k,
      soil: soil,
      irrigation: irrigation,
      soilNitrogenCreditKgPerFeddan: credit(soilN),
      soilPhosphorusCreditKgPerFeddan: credit(soilP),
      soilPotassiumCreditKgPerFeddan: credit(soilK),
    );
    estimate = calculated;
    String nutrient(double perFeddan, double total) =>
        '${perFeddan.toStringAsFixed(1)} / إجمالي ${total.toStringAsFixed(1)}';
    rows = [
      for (int week = 1; week <= 4; week++)
        [
          'الأسبوع $week',
          '${calculated.weeklyWaterM3.toStringAsFixed(0)} م³',
          nutrient(
            calculated.nitrogenKgPerFeddanWeek,
            calculated.nitrogenKgTotalWeek,
          ),
          nutrient(
            calculated.phosphorusKgPerFeddanWeek,
            calculated.phosphorusKgTotalWeek,
          ),
          nutrient(
            calculated.potassiumKgPerFeddanWeek,
            calculated.potassiumKgTotalWeek,
          ),
        ],
    ];
    final weeklyWater = calculated.weeklyWaterM3;
    final summary =
        '${crop.name} | ${feddan.toStringAsFixed(2)} فدان | $soil | $irrigation | ماء أسبوعي ${weeklyWater.toStringAsFixed(0)} م³';
    saved = [summary, ...saved].take(10).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('schedules', saved);
    await addHistoryEvent('calculator', 'حساب ري وتسميد ${crop.name}', summary);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('التسميد')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'احسب احتياج محصولك',
            subtitle:
                'جدول أسبوعي استرشادي للماء والنيتروجين والفوسفور والبوتاسيوم',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                children: [
                  DropdownButtonFormField<CropData>(
                    value: crop,
                    decoration: const InputDecoration(labelText: 'المحصول'),
                    items: [
                      for (final item in cropData)
                        DropdownMenuItem(value: item, child: Text(item.name)),
                    ],
                    onChanged: (value) => setState(() => crop = value!),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: area,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'مساحة الأرض'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: unit,
                          decoration:
                              const InputDecoration(labelText: 'الوحدة'),
                          items: [
                            for (final item in ['فدان', 'قيراط', 'هكتار'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) => setState(() => unit = value!),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: age,
                    keyboardType: TextInputType.number,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    decoration:
                        const InputDecoration(labelText: 'عمر النبات بالأيام'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: soil,
                          decoration:
                              const InputDecoration(labelText: 'نوع التربة'),
                          items: [
                            for (final item in ['طينية', 'رملية', 'صفراء'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) => setState(() => soil = value!),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: irrigation,
                          decoration:
                              const InputDecoration(labelText: 'نظام الري'),
                          items: [
                            for (final item in ['غمر', 'تنقيط', 'رش'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) =>
                              setState(() => irrigation = value!),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'من تحليل التربة عندك — اختياري (كجم/فدان للموسم)',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: soilN,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'نيتروجين'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: soilP,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'فوسفور'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: soilK,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'بوتاسيوم'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'سيبها فاضية لو ما عندكش تحليل. الحاسبة مش هتفترض قيم من عندها.',
                    style: TextStyle(color: muted, height: 1.55),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _calc,
                      icon: const Icon(Icons.calculate_outlined),
                      label: const Text('احسب الآن'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (rows.isNotEmpty && estimate != null) ...[
            const SizedBox(height: 16),
            Card(
              color: const Color(0xFFEAF5EA),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'مرحلة النمو: ${estimate!.growthStage} • عامل النمو ${estimate!.growthFactor.toStringAsFixed(2)} • عامل ماء التربة ${estimate!.soilWaterFactor.toStringAsFixed(2)} • عامل سماد التربة ${estimate!.soilFertilizerFactor.toStringAsFixed(2)} • عامل الري ${estimate!.irrigationFactor.toStringAsFixed(2)}.\nأعمدة العناصر: كجم/فدان/أسبوع ثم إجمالي المساحة/أسبوع.',
                  style: const TextStyle(
                      height: 1.65, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('الأسبوع')),
                    DataColumn(label: Text('الماء')),
                    DataColumn(label: Text('نيتروجين كجم/فدان')),
                    DataColumn(label: Text('فوسفور كجم/فدان')),
                    DataColumn(label: Text('بوتاسيوم كجم/فدان')),
                  ],
                  rows: [
                    for (final row in rows)
                      DataRow(cells: [
                        for (final cell in row) DataCell(Text(cell))
                      ]),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                estimate!.warnings.join('\n'),
                style: const TextStyle(color: muted, height: 1.6),
              ),
            ),
          ],
          if (saved.isNotEmpty) ...[
            const SizedBox(height: 22),
            const SectionTitle('جداول محفوظة',
                subtitle: 'متاحة دون إنترنت على هذا الجهاز'),
            for (final item in saved)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.save_outlined, color: gold),
                  title: Text(item),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class AdvisorPage extends StatefulWidget {
  final VoidCallback? onScan;
  const AdvisorPage({super.key, this.onScan});

  @override
  State<AdvisorPage> createState() => _AdvisorState();
}

class _AdvisorState extends State<AdvisorPage> {
  final question = TextEditingController();
  final _speech = stt.SpeechToText();
  static const _ttsChannel = MethodChannel('hasad/tts');
  bool loading = false;
  bool listening = false;
  bool voiceMode = true;
  bool speaking = false;
  String dialect = 'egyptian'; // egyptian | fusha
  VoicePersona persona = VoicePersona.engineer;
  SpeechSpeed speechSpeed = SpeechSpeed.medium;
  String? selectedVoiceName;
  List<Map<String, String>> deviceVoices = [];
  String? voiceMessage;
  // تجهيز الميكروفون مرة واحدة وحفظ اللغة، حتى لا يتهنج الزر كل مرة.
  bool _speechReady = false;
  String? _localeId;
  DateTime _lastPartialAt = DateTime.fromMillisecondsSinceEpoch(0);
  List<Map<String, String>> messages = [
    {
      'role': 'advisor',
      'text':
          'أهلًا بيك في حصاد. دوس على الميكروفون. قولّي شايف إيه في الزرع. وأنا هرد عليك بكلام بسيط.',
    },
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    question.dispose();
    _speech.cancel();
    _ttsChannel.invokeMethod('stop');
    super.dispose();
  }

  Future<void> _speak(String text, {bool force = false}) async {
    if (!voiceMode && !force) return;
    try {
      if (mounted) setState(() => speaking = true);
      // معالجة النص وتشكيله تلقائيًا قبل إرساله لمحرك الصوت.
      final clean = addAutomaticTashkeel(simpleSpokenArabic(text));
      // الصوت الأساسي عالي الجودة من الخادم بالنبرة والسرعة المختارتين.
      // صوت الجهاز بديل عند الفشل فقط، لا أساس.
      final voiceFile = await cloudVoiceFile(clean, dialect,
          persona: persona, speed: speechSpeed);
      if (voiceFile != null) {
        final played = await _ttsChannel.invokeMethod<bool>('playFile', {
          'path': voiceFile,
          'rate': speechSpeed.rate,
        })
            .timeout(const Duration(minutes: 3), onTimeout: () => false);
        if (played == true) return;
      }
      final ok = await _ttsChannel.invokeMethod<bool>('speak', {
        'text': clean,
        'dialect': dialect,
        'persona': persona.id,
        'rate': speechSpeed.rate,
        if (selectedVoiceName != null) 'voiceName': selectedVoiceName,
      });
      if (ok != true && mounted) {
        setState(() => voiceMessage =
            'الصوت مش شغال على الموبايل ده. الرد مكتوب قدامك. فعّل الصوت العربي من إعدادات الموبايل.');
      }
    } catch (_) {
      if (mounted) {
        setState(
            () => voiceMessage = 'الصوت مش متاح دلوقتي. الرد مكتوب قدامك.');
      }
    } finally {
      if (mounted) setState(() => speaking = false);
    }
  }

  Future<void> _toggleListen() async {
    if (listening) {
      await _speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    await _ttsChannel.invokeMethod('stop');
    setState(() => voiceMessage = null);
    var ready = false;
    try {
      ready = await _speech.initialize(
        onError: (e) {
          if (mounted) {
            setState(() {
              listening = false;
              voiceMessage =
                  'ما سمعتش كلام واضح. قرّب الموبايل منك. واتكلم تاني. أو اكتب سؤالك تحت.';
            });
          }
        },
        onStatus: (status) {
          if ((status == 'done' || status == 'notListening') && mounted) {
            setState(() => listening = false);
          }
        },
      );
    } catch (_) {
      ready = false;
    }
    if (!ready) {
      if (mounted) {
        setState(() => voiceMessage =
            'اسمح لحصاد يستخدم الميكروفون. لو رفضت قبل كده، فعّله من إعدادات التطبيق. أو اكتب سؤالك تحت.');
      }
      return;
    }
    String? localeId;
    try {
      final locales = await _speech.locales().timeout(
            const Duration(seconds: 8),
          );
      String normalize(String id) => id.replaceAll('-', '_').toLowerCase();
      for (final l in locales) {
        if (normalize(l.localeId).startsWith('ar_eg')) {
          localeId = l.localeId;
          break;
        }
      }
      localeId ??= locales
          .where((l) => normalize(l.localeId).startsWith('ar'))
          .map((l) => l.localeId)
          .firstOrNull;
    } catch (_) {}
    if (localeId == null) {
      if (mounted) {
        setState(() => voiceMessage =
            'العربي مش موجود في خدمة الصوت على الموبايل ده. نزّل اللغة العربية من إعدادات الصوت. أو اكتب سؤالك تحت.');
      }
      return;
    }
    setState(() {
      listening = true;
      voiceMessage =
          localeId!.replaceAll('-', '_').toLowerCase().startsWith('ar_eg')
              ? 'بسمعك بالمصري. اتكلم براحتك.'
              : 'المصري مش متاح. بسمعك بأقرب عربي موجود.';
    });
    await _speech.listen(
      listenOptions: stt.SpeechListenOptions(
        localeId: localeId,
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
        cancelOnError: true,
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 8),
      ),
      onResult: (result) {
        final words = result.recognizedWords.trim();
        if (words.isEmpty) return;
        question.text = words;
        if (result.finalResult) {
          setState(() => listening = false);
          ask(words);
        }
      },
    );
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    dialect = prefs.getString('advisor_dialect') ?? 'egyptian';
    persona = VoicePersona.fromId(prefs.getString('advisor_voice_persona'));
    speechSpeed =
        SpeechSpeed.fromId(prefs.getString('advisor_speech_speed'));
    selectedVoiceName = prefs.getString('advisor_voice_name');
    try {
      final raw = await _ttsChannel.invokeListMethod<dynamic>('listVoices');
      if (raw != null) {
        deviceVoices = raw
            .whereType<Map<dynamic, dynamic>>()
            .map((v) => {
                  'name': v['name']?.toString() ?? '',
                  'label': v['label']?.toString() ?? '',
                })
            .where((v) => v['name']!.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    if (mounted) setState(() {});
    final saved = prefs.getStringList('advisor_messages') ?? [];
    if (saved.isEmpty || !mounted) return;
    final loaded = <Map<String, String>>[];
    for (final raw in saved) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          loaded.add({
            'role': decoded['role']?.toString() ?? 'advisor',
            'text': decoded['text']?.toString() ?? '',
          });
        }
      } catch (_) {
        // Ignore one corrupted saved message instead of breaking the advisor.
      }
    }
    if (loaded.isNotEmpty && mounted) {
      setState(() => messages = loaded);
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'advisor_messages',
      messages.map(jsonEncode).toList(),
    );
  }

  Future<void> ask([String? preset]) async {
    final text = (preset ?? question.text).trim();
    if (text.isEmpty || loading) return;
    question.clear();
    setState(() {
      messages = [
        ...messages,
        {'role': 'farmer', 'text': text}
      ];
      loading = true;
    });
    if (!aiServiceConfigured) {
      setState(() {
        messages = [
          ...messages,
          {
            'role': 'advisor',
            'text': 'خدمة الرد مش جاهزة في النسخة دي. جرّب نسخة أحدث.'
          },
        ];
        loading = false;
      });
      await _save();
      return;
    }
    try {
      final answer = await geminiGenerate({
        'generationConfig': {'temperature': 0.35, 'maxOutputTokens': 420},
        'systemInstruction': {
          'parts': [
            {
              'text': dialect == 'fusha'
                  ? 'أنت مساعد زراعي خبير تخاطب مزارعًا بسيطًا. رد بالعربية الفصحى المهذبة المبسطة فقط، بلا عامية وبلا إنجليزية، وبأسلوب ودود مباشر بلا مقدمات ولا ترحيب طويل. الرد من ثلاث إلى أربع جمل قصيرة فقط، واختم دائمًا بسؤال بسيط واحد. الرد سيُنطق صوتيًا: اكتب الأرقام والوحدات بالحروف دائمًا مثل «خمسين كيلو» و«يومين»، ولا تستخدم أرقامًا ولا رموزًا ولا إيموجي ولا عناوين ولا جداول ولا ترقيمًا. في أسئلة التسميد والري: إن نقصك المحصول أو عمر النبات أو نوع التربة فاطلبها أولًا في سؤالك الختامي ولا تعط جرعة، وإن اكتملت فاذكر الجرعة أو الموعد بدقة وبالحروف، ولا تخترع جرعة لا تعرفها. لا تذكر جرعة مبيد محددة أبدًا. في أسئلة المرض: اسأل عن الأعراض بدقة أو اطلب تصوير النبات بالكاميرا صورة قريبة للجزء المصاب وصورة لظهر الورقة، ولا تشخّص بثقة من وصف ناقص. إن ذكرت اسم مرض صعب فاشرح شكله بعدها بكلمات سهلة. عند الخطر أو عدم التأكد انصح بمراجعة مهندس زراعي قريب. مثال جيد: «اصفرار الأوراق السفلية غالبًا سببه نقص النيتروجين أو زيادة الماء. أوقف الري يومين حتى تجف التربة قليلًا، ثم أضف السماد الآزوتي بالكمية المعتادة لأرضك. هل الاصفرار في الأوراق القديمة فقط أم وصل إلى الأوراق الجديدة؟»'
                  : 'أنت مساعد زراعي مصري خبير بتكلم مزارع بسيط في الغيط. رد باللهجة المصرية المهذبة المبسطة فقط، زي ما بيتكلم أهل مصر بالظبط، من غير فصحى ومن غير إنجليزي ومن غير كلام مترجم ركيك، وبأسلوب ودود مباشر من غير مقدمات ولا ترحيب طويل. ممنوع كلمات الفصحى زي: يجب، ينبغي، قم بـ، حيث إن، بالإضافة إلى، يتم، سوف، لقد، إذًا. استخدم كلمات المزارع: الزرع، الورق، المية، الأرض، الغيط، الدودة، الاصفرار، اسقي، عطّش، رش، شيّل، بص على ضهر الورقة. الرد من ثلاث لأربع جمل قصيرة بس، واختم دايمًا بسؤال بسيط واحد. الرد هيتنطق صوتيًا: اكتب الأرقام والوحدات بالحروف دايمًا زي «خمسين كيلو» و«يومين»، وما تستخدمش أرقام ولا رموز ولا إيموجي ولا عناوين ولا جداول ولا ترقيم. في أسئلة التسميد والري: لو ناقصك المحصول أو عمر النبات أو نوع التربة اطلبها الأول في سؤالك اللي في الآخر وما تديش جرعة، ولو اكتملت قول الجرعة أو الميعاد بدقة وبالحروف، وما تخترعش جرعة ما تعرفهاش. ما تقولش جرعة مبيد محددة أبدًا. في أسئلة المرض: اسأل عن الأعراض بالظبط أو اطلب تصوير النبات بالكاميرا صورة قريبة للجزء التعبان وصورة لضهر الورقة، وما تشخّصش بثقة من وصف ناقص. لو قلت اسم مرض صعب قوله مرة واحدة وبعده اشرح شكله بكلمات سهلة. لو الخطر كبير أو مش متأكد قوله يراجع مهندس زراعي قريب منه. مثال جيد: «الاصفرار اللي في الورق اللي تحت ده غالبًا من نقص الآزوت أو كتر المية. وقّف الري يومين لحد ما الأرض تنشف شوية، وبعدها حط السماد الآزوتي بالكمية اللي متعود عليها في أرضك. الاصفرار في الورق القديم بس ولا وصل للورق الجديد؟» ومثال وحش ممنوع زيه: «يجب عليك القيام بإيقاف الري حيث إن ذلك يساعد على تحسين حالة النبات».',
            },
          ],
        },
        'contents': [
          for (final m in messages.length > 8
              ? messages.sublist(messages.length - 8)
              : messages)
            {
              'role': m['role'] == 'farmer' ? 'user' : 'model',
              'parts': [
                {'text': m['text'] ?? ''},
              ],
            },
        ],
      });
      if (!mounted) return;
      setState(() {
        messages = [
          ...messages,
          {'role': 'advisor', 'text': answer}
        ];
      });
      await _speak(answer);
      await addHistoryEvent('advisor', 'سؤال لطبيب الحقل الصوتي', text);
    } on GeminiException catch (e) {
      if (mounted) {
        final text = e.isAuth
            ? 'بنجهّز وضع الضيف تلقائيًا. اسألني تاني.'
            : e.isConnectivity
                ? 'النت مش واصل. شوف الشبكة. وجرّب تاني.'
                : e.statusCode == 429
                    ? 'وصلنا لحد الاستخدام المؤقت. استنى دقيقة. وجرّب تاني.'
                    : 'الخدمة مشغولة دلوقتي. استنى شوية. وجرّب تاني.';
        setState(() {
          messages = [
            ...messages,
            {'role': 'advisor', 'text': text}
          ];
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          messages = [
            ...messages,
            {
              'role': 'advisor',
              'text': 'النت مش واصل. شوف الشبكة. وجرّب تاني.'
            },
          ];
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
      await _save();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Card(
            color: const Color(0xFFEAF5EA),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      gradient:
                          const LinearGradient(colors: [green, freshGreen]),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Icon(Icons.chat_bubble,
                        color: Colors.white, size: 34),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'طبيب الحقل الصوتي',
                          style: TextStyle(
                              fontSize: 21, fontWeight: FontWeight.w900),
                        ),
                        Text(
                          'اتكلم بالمصري. واسمع الرد بكلام بسيط.',
                          style: TextStyle(color: muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: loading ? null : _toggleListen,
                  style: FilledButton.styleFrom(
                    backgroundColor: listening ? Colors.red : green,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: Icon(listening ? Icons.stop : Icons.mic),
                  label:
                      Text(listening ? 'بسمعك... دوس للإيقاف' : 'دوس واتكلم'),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: voiceMode ? 'إيقاف الرد الصوتي' : 'تشغيل الرد الصوتي',
                onPressed: () async {
                  setState(() => voiceMode = !voiceMode);
                  if (!voiceMode) await _ttsChannel.invokeMethod('stop');
                },
                icon: Icon(voiceMode ? Icons.volume_up : Icons.volume_off),
              ),
              if (speaking)
                IconButton.filledTonal(
                  tooltip: 'إيقاف الكلام',
                  onPressed: () async {
                    await _ttsChannel.invokeMethod('stop');
                    if (mounted) setState(() => speaking = false);
                  },
                  icon: const Icon(Icons.stop_circle_outlined),
                ),
            ],
          ),
        ),
        if (voiceMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(voiceMessage!,
                style: const TextStyle(color: Color(0xFF9A7418), height: 1.6)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<String>(
                style: SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                  textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
                segments: const [
                  ButtonSegment(
                      value: 'egyptian',
                      icon: Icon(Icons.record_voice_over),
                      label: Text('مصري')),
                  ButtonSegment(
                      value: 'fusha',
                      icon: Icon(Icons.menu_book_outlined),
                      label: Text('فصحى')),
                ],
                selected: {dialect},
                onSelectionChanged: (v) async {
                  setState(() => dialect = v.first);
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString('advisor_dialect', dialect);
                },
              ),
              const SizedBox(height: 6),
              Text(
                dialect == 'fusha'
                    ? 'الرد بالفصحى السليمة وبصوت عالي الجودة.'
                    : 'الرد بالمصري السليم وبصوت عالي الجودة.',
                style: const TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('إعدادات الصوت',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                  '${persona.label} · سرعة ${speechSpeed.label}',
                  style: const TextStyle(color: muted, fontSize: 13),
                ),
                children: [
              const Align(
                alignment: Alignment.centerRight,
                child: Text('نبرة الصوت',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 6),
              SegmentedButton<VoicePersona>(
                style: SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
                segments: const [
                  ButtonSegment(
                      value: VoicePersona.engineer,
                      icon: Icon(Icons.engineering_outlined),
                      label: Text('مهندس زراعي')),
                  ButtonSegment(
                      value: VoicePersona.guide,
                      icon: Icon(Icons.support_agent_outlined),
                      label: Text('مرشدة زراعية')),
                ],
                selected: {persona},
                onSelectionChanged: (v) async {
                  setState(() => persona = v.first);
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString('advisor_voice_persona', persona.id);
                  await _speak('أهلًا بيك في حصاد', force: true);
                },
              ),
              const SizedBox(height: 14),
              const Align(
                alignment: Alignment.centerRight,
                child: Text('سرعة القراءة',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 6),
              SegmentedButton<SpeechSpeed>(
                style: SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
                segments: const [
                  ButtonSegment(
                      value: SpeechSpeed.slow,
                      icon: Icon(Icons.slow_motion_video_outlined),
                      label: Text('بطيء')),
                  ButtonSegment(
                      value: SpeechSpeed.medium,
                      icon: Icon(Icons.play_arrow_outlined),
                      label: Text('متوسط')),
                  ButtonSegment(
                      value: SpeechSpeed.fast,
                      icon: Icon(Icons.fast_forward_outlined),
                      label: Text('سريع')),
                ],
                selected: {speechSpeed},
                onSelectionChanged: (v) async {
                  setState(() => speechSpeed = v.first);
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString('advisor_speech_speed', speechSpeed.id);
                },
              ),
              if (deviceVoices.isNotEmpty) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<String?>(
                  isExpanded: true,
                  value: deviceVoices.any((v) => v['name'] == selectedVoiceName)
                      ? selectedVoiceName
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'صوت الجهاز (بديل)',
                    helperText: 'يُستخدم عند تعذر الصوت عالي الجودة',
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('تلقائي')),
                    for (final v in deviceVoices)
                      DropdownMenuItem<String?>(
                          value: v['name'],
                          child: Text(v['label']!,
                              maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) async {
                    setState(() => selectedVoiceName = v);
                    final prefs = await SharedPreferences.getInstance();
                    if (v == null) {
                      await prefs.remove('advisor_voice_name');
                    } else {
                      await prefs.setString('advisor_voice_name', v);
                    }
                    await _speak('أهلًا بيك في حصاد', force: true);
                  },
                ),
              ],
                ],
              ),
            ],
          ),
        ),
        if (widget.onScan != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: OutlinedButton.icon(
              onPressed: widget.onScan,
              icon: const Icon(Icons.camera_alt_outlined),
              label: const Text('صوّر النبات المصاب للفحص'),
            ),
          ),
        SizedBox(
          height: 56,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics()),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                for (final preset in [
                  'أروي بنجر السكر إمتى؟',
                  'أعرف نقص النيتروجين إزاي؟',
                  'أحمي الطماطم من الندوة إزاي؟',
                  'الشجر ما بيكبرش، أعمل إيه؟',
                  'أسمّد القمح إمتى؟',
                  'أحارب الحشائش إزاي؟',
                ])
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: ActionChip(
                      label: Text(preset),
                      onPressed: loading ? null : () => ask(preset),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            itemCount: messages.length + (loading ? 1 : 0),
            itemBuilder: (context, i) {
              if (loading && i == messages.length) {
                return const Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(),
                  ),
                );
              }
              final message = messages[i];
              final farmer = message['role'] == 'farmer';
              return Align(
                alignment:
                    farmer ? Alignment.centerLeft : Alignment.centerRight,
                child: GestureDetector(
                  onLongPress: () =>
                      copyHasadText(context, message['text'] ?? ''),
                  child: Container(
                  constraints: BoxConstraints(
                    maxWidth: (MediaQuery.of(context).size.width * .82)
                        .clamp(220.0, 330.0),
                  ),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: farmer ? green : Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: farmer
                        ? null
                        : Border.all(color: const Color(0xFFE7EEE5)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        message['text'] ?? '',
                        style: TextStyle(
                          color: farmer ? Colors.white : ink,
                          height: 1.65,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton.icon(
                            onPressed: () => copyHasadText(
                                context, message['text'] ?? ''),
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('نسخ'),
                          ),
                          if (!farmer)
                            TextButton.icon(
                              onPressed: () => _speak(
                                message['text'] ?? '',
                                force: true,
                              ),
                              icon: const Icon(Icons.replay, size: 20),
                              label: const Text('اسمع تاني'),
                            ),
                        ],
                      ),
                    ],
                  ),
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: question,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'اكتب سؤالك الزراعي...',
                  ),
                  onSubmitted: (_) => ask(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: loading ? null : () => ask(),
                style: FilledButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                ),
                icon: const Icon(Icons.send, size: 19),
                label: const Text('اسأل'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class ProfilePage extends StatefulWidget {
  final ValueChanged<int> onNavigate;
  final VoidCallback onHistory;
  final VoidCallback onCalculator;

  const ProfilePage({
    super.key,
    required this.onNavigate,
    required this.onHistory,
    required this.onCalculator,
  });

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  String name = '';
  String email = '';
  String phone = '';
  bool notifications = true;
  LocalAccountDeletionRequest? pendingDeletion;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final deletion = await AccountDeletionQueue().load();
    if (!mounted) return;
    setState(() {
      name = prefs.getString('profile_name') ?? '';
      email = prefs.getString('profile_email') ?? '';
      phone = prefs.getString('profile_phone') ?? '';
      notifications = prefs.getBool('notifications') ?? true;
      pendingDeletion = deletion;
    });
  }

  Future<void> _openAuth() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AuthPage()),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final configured = SupabaseService().isConfigured;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        Card(
          color: const Color(0xFFEAF5EA),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 34,
                  backgroundColor: green,
                  child: Icon(Icons.person, color: Colors.white, size: 36),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name.isEmpty ? 'حساب المزارع' : name,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w900),
                      ),
                      Text(
                        email.isNotEmpty
                            ? email
                            : phone.isNotEmpty
                                ? phone
                                : 'وضع الضيف شغال. الإيميل اختياري لحفظ مزرعتك وسجلّك ومزامنته',
                        style: const TextStyle(color: muted),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.cloud_outlined, color: green),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: _openAuth,
          icon: const Icon(Icons.login),
          label: Text(
              name.isEmpty ? 'إنشاء حساب أو تسجيل الدخول' : 'إدارة الحساب'),
        ),
        if (!configured)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text(
              'الحسابات السحابية غير مفعّلة في هذه النسخة بعد؛ يلزم تشغيل جداول Supabase وإضافة المفتاح العام عند البناء.',
              style: TextStyle(color: Color(0xFF9A7418), height: 1.6),
            ),
          ),
        const SizedBox(height: 24),
        const SectionTitle('حسابي وإعداداتي'),
        Card(
          child: Column(
            children: [
              _SettingsTile(
                icon: Icons.agriculture_outlined,
                title: 'مزرعتي ومحاصيلي',
                subtitle: 'المزارع والمحاصيل والمهام',
                onTap: () => widget.onNavigate(1),
              ),
              _SettingsTile(
                icon: Icons.history,
                title: 'سجلّي الزراعي',
                subtitle: 'الفحوصات والجداول والمهام السابقة',
                onTap: widget.onHistory,
              ),
              _SettingsTile(
                icon: Icons.water_drop_outlined,
                title: 'التسميد',
                subtitle: 'جدول أسبوعي للماء وNPK',
                onTap: widget.onCalculator,
              ),
              SwitchListTile(
                value: notifications,
                onChanged: (value) async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setBool('notifications', value);
                  if (value) {
                    await HasadNotifications.requestPermission();
                    await HasadNotifications.scheduleFarmReminders();
                  } else {
                    await HasadNotifications.cancelFarmReminders();
                  }
                  if (mounted) setState(() => notifications = value);
                },
                secondary: const Icon(Icons.notifications_none, color: green),
                title: const Text('التنبيهات'),
                subtitle:
                    const Text('تذكيرات الهاتف ومركز التنبيهات داخل التطبيق'),
              ),
              _SettingsTile(
                icon: Icons.location_on_outlined,
                title: 'الموقع',
                subtitle: 'المنيا — يُضبط بدقة من بيانات الحساب',
                onTap: _openAuth,
              ),
              _SettingsTile(
                icon: Icons.privacy_tip_outlined,
                title: 'الخصوصية وحذف البيانات',
                subtitle: 'سياسة الخصوصية وطريقة حذف الحساب والبيانات',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PrivacyPolicyPage(),
                  ),
                ),
              ),
              _SettingsTile(
                icon: Icons.help_outline,
                title: 'المساعدة والأسئلة الشائعة',
                subtitle: 'طريقة الفحص والحساب والحفظ',
                onTap: () => _showMessage(
                  context,
                  'المساعدة',
                  'صوّر الجزء المصاب بوضوح، راجع نتيجة الفحص مع مهندس زراعي، واستخدم الحاسبة كأرقام استرشادية تحتاج معايرة محلية.',
                ),
              ),
            ],
          ),
        ),
        if (pendingDeletion != null) ...[
          const SizedBox(height: 18),
          Card(
            color: const Color(0xFFFFF4D6),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'طلب حذف الحساب محفوظ على الجهاز',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'لم يصل إلى الخادم بعد. افتح التطبيق عند عودة الإنترنت وتفعيل الحسابات، أو ألغِ الطلب المحلي. تاريخ الطلب: ${formatDate(pendingDeletion!.requestedAt.toIso8601String())}',
                    style: const TextStyle(height: 1.6),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () async {
                          final sent = await SupabaseService()
                              .flushAccountDeletionRequest();
                          await _load();
                          if (context.mounted) {
                            _showMessage(
                              context,
                              'طلب حذف الحساب',
                              sent
                                  ? 'وصل طلب حذف الحساب إلى الخادم.'
                                  : 'لسه الطلب محفوظ على الجهاز لحد ما يتوفر اتصال وحساب سحابي.',
                            );
                          }
                        },
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('محاولة الإرسال الآن'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await AccountDeletionQueue().clear();
                          await HasadNotifications.cancelOne(
                              'account-deletion-retry');
                          await _load();
                        },
                        icon: const Icon(Icons.undo_outlined),
                        label: const Text('إلغاء الطلب المحلي'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: () async {
            await SupabaseService().signOut();
            await _load();
            if (context.mounted) {
              _showMessage(context, 'تسجيل الخروج',
                  'خرجت من الحساب على هذا الجهاز. بياناتك المحلية ما زالت موجودة.');
            }
          },
          icon: const Icon(Icons.logout),
          label: const Text('تسجيل الخروج'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () async {
            final result = await SupabaseService().requestAccountDeletion();
            await _load();
            if (context.mounted) {
              _showMessage(
                context,
                'طلب حذف الحساب',
                result == 'sent'
                    ? 'وصل طلب حذف الحساب والبيانات. سيتم تنفيذه من الخادم بعد التحقق، ولا يمكن التراجع بعد الحذف النهائي.'
                    : 'اتحفظ طلب حذف الحساب على الجهاز لأنه لا يوجد اتصال أو حساب سحابي مفعّل الآن. هيظهر هنا لحد ما يتبعت أو تلغيه.',
              );
            }
          },
          icon: const Icon(Icons.person_remove_outlined, color: Colors.red),
          label: const Text('طلب حذف الحساب والبيانات السحابية',
              style: TextStyle(color: Colors.red)),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () async {
            final queued = await AccountDeletionQueue().load();
            if (!context.mounted) return;
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text('حذف البيانات المحلية؟'),
                content: Text(
                  queued == null
                      ? 'هيتحذف سجل الأرض والفحوص المؤجلة والأسئلة والأسعار المحلية والإعدادات من الجهاز. لا يمكن التراجع.'
                      : 'هيتحذف كل شيء محلي ما عدا طلب حذف الحساب المعلّق، عشان يقدر يوصل للخادم لاحقًا. لو عاوز تلغيه استخدم زر إلغاء الطلب المحلي الأول.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('إلغاء'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('حذف نهائي'),
                  ),
                ],
              ),
            );
            if (confirmed != true) return;
            await PendingScanStore().clear();
            await CommunityStore().clear();
            await SupabaseService().signOut();
            final prefs = await SharedPreferences.getInstance();
            await prefs.clear();
            if (queued != null) {
              await AccountDeletionQueue().enqueue(
                ownerId: queued.ownerId,
                lastError: queued.lastError,
              );
            }
            await HasadNotifications.cancelFarmReminders();
            await _load();
            if (context.mounted) {
              _showMessage(
                context,
                'تم الحذف',
                queued == null
                    ? 'حُذفت البيانات المحلية والصور المؤجلة من هذا الجهاز.'
                    : 'حُذفت البيانات المحلية، وفضل طلب حذف الحساب المعلّق بس عشان يتبعت لاحقًا.',
              );
            }
          },
          icon: const Icon(Icons.delete_outline, color: Colors.red),
          label: const Text('حذف البيانات المحلية',
              style: TextStyle(color: Colors.red)),
        ),
      ],
    );
  }
}

class _SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onTap,
      leading: Icon(icon, color: green),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.arrow_back_ios_new, size: 16, color: muted),
    );
  }
}

class AuthPage extends StatefulWidget {
  const AuthPage({super.key});

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final formKey = GlobalKey<FormState>();
  final name = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  final password = TextEditingController();
  final governorate = TextEditingController(text: 'المنيا');
  final center = TextEditingController();
  final village = TextEditingController();
  bool signup = true;
  bool loading = false;
  String role = 'farmer';
  String? message;

  @override
  void dispose() {
    name.dispose();
    email.dispose();
    phone.dispose();
    password.dispose();
    governorate.dispose();
    center.dispose();
    village.dispose();
    super.dispose();
  }

  String get normalizedEmail => email.text.trim().toLowerCase();

  String get normalizedPhone {
    if (phone.text.trim().isEmpty) return '';
    var value = normalizeDigits(phone.text).replaceAll(RegExp(r'[^0-9+]'), '');
    if (value.startsWith('0020')) {
      value = '+${value.substring(2)}';
    } else if (value.startsWith('20') && value.length >= 12) {
      value = '+$value';
    } else if (value.startsWith('0')) {
      value = '+2$value';
    } else if (!value.startsWith('+')) {
      value = '+$value';
    }
    return value;
  }

  Future<void> _submit() async {
    if (!formKey.currentState!.validate()) return;
    final service = SupabaseService();
    if (!service.isConfigured) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profile_name', name.text.trim());
      await prefs.setString('profile_email', normalizedEmail);
      if (normalizedPhone.isEmpty) {
        await prefs.remove('profile_phone');
      } else {
        await prefs.setString('profile_phone', normalizedPhone);
      }
      if (!mounted) return;
      setState(() {
        message =
            'حُفظ الاسم والإيميل على هذا الجهاز فقط. الحساب السحابي لن يعمل قبل إضافة المفتاح العام عند بناء التطبيق.';
      });
      return;
    }
    setState(() {
      loading = true;
      message = null;
    });
    try {
      final data = signup
          ? await service.signUp(
              name: name.text.trim(),
              email: normalizedEmail,
              phone: normalizedPhone.isEmpty ? null : normalizedPhone,
              password: password.text,
              role: role,
              governorate: governorate.text.trim(),
              center: center.text.trim(),
              village: village.text.trim(),
            )
          : await service.signIn(
              email: normalizedEmail,
              password: password.text,
            );
      final prefs = await SharedPreferences.getInstance();
      if (name.text.trim().isNotEmpty) {
        await prefs.setString('profile_name', name.text.trim());
      }
      await prefs.setString('profile_email', normalizedEmail);
      if (signup) {
        if (normalizedPhone.isEmpty) {
          await prefs.remove('profile_phone');
        } else {
          await prefs.setString('profile_phone', normalizedPhone);
        }
      }
      final user = data['user'] is Map<String, dynamic>
          ? data['user'] as Map<String, dynamic>
          : null;
      if (user?['id'] != null) {
        await prefs.setString('profile_id', user!['id'].toString());
      }
      await addHistoryEvent(
        'account',
        signup ? 'إنشاء حساب' : 'تسجيل دخول',
        normalizedEmail,
      );
      await service.flushSync(force: true);
      await service.flushAccountDeletionRequest();
      if (!mounted) return;
      final hasSession = data['session'] is Map<String, dynamic> ||
          data['access_token'] != null;
      setState(() => message = signup
          ? hasSession
              ? 'تم إنشاء الحساب بنجاح.'
              : 'تم إنشاء الحساب. افتح إيميلك ودوس رابط التأكيد، وبعدين سجّل الدخول.'
          : 'تم تسجيل الدخول بنجاح.');
    } on FormatException catch (error) {
      if (mounted) setState(() => message = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => message =
            'تعذر الاتصال بخدمة الحسابات. تأكد من الإنترنت وإعدادات Supabase.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _forgotPassword() async {
    final value = normalizedEmail;
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value)) {
      setState(() => message = 'اكتب إيميلك الأول عشان نبعت لك رابط استعادة كلمة المرور.');
      return;
    }
    setState(() {
      loading = true;
      message = null;
    });
    try {
      await SupabaseService().resetPassword(value);
      if (mounted) {
        setState(() => message =
            'لو الإيميل ده مسجل عندنا، هيوصلك رابط استعادة كلمة المرور. راجع البريد الوارد والمزعج.');
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => message = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => message = 'تعذر إرسال رابط الاستعادة. تأكد من الإنترنت وحاول تاني.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final configured = SupabaseService().isConfigured;
    return Scaffold(
      appBar: AppBar(title: const Text('حساب حصاد')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [deepGreen, freshGreen]),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.eco, color: warmGold, size: 46),
                SizedBox(height: 12),
                Text(
                  'حسابك يحفظ مزرعتك وتاريخك',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                SizedBox(height: 6),
                Text(
                  'سجّل بالإيميل وكلمة مرور، وارجع لفحوصاتك ومهامك وجداول الري في أي وقت. رقم الموبايل اختياري في ملفك.',
                  style: TextStyle(color: Color(0xFFE8F5E9), height: 1.65),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('إنشاء حساب')),
              ButtonSegment(value: false, label: Text('تسجيل الدخول')),
            ],
            selected: {signup},
            onSelectionChanged: (values) =>
                setState(() => signup = values.first),
          ),
          const SizedBox(height: 18),
          Form(
            key: formKey,
            child: Column(
              children: [
                if (signup) ...[
                  TextFormField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'الاسم بالكامل',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                    validator: (value) =>
                        value == null || value.trim().length < 3
                            ? 'اكتب الاسم بالكامل'
                            : null,
                  ),
                  const SizedBox(height: 12),
                ],
                TextFormField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  decoration: const InputDecoration(
                    labelText: 'البريد الإلكتروني',
                    hintText: 'name@example.com',
                    prefixIcon: Icon(Icons.email_outlined),
                  ),
                  validator: (value) =>
                      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                              .hasMatch((value ?? '').trim())
                          ? null
                          : 'اكتب إيميل صحيحًا',
                ),
                if (signup) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: phone,
                    keyboardType: TextInputType.phone,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    decoration: const InputDecoration(
                      labelText: 'رقم الموبايل (اختياري)',
                      hintText: '01000000000',
                      helperText: 'للتواصل فقط، مش لتسجيل الدخول',
                      prefixIcon: Icon(Icons.phone_outlined),
                    ),
                    validator: (value) {
                      if ((value ?? '').trim().isEmpty) return null;
                      final digits = normalizeDigits(value ?? '')
                          .replaceAll(RegExp(r'\D'), '');
                      return digits.length < 10
                          ? 'اكتب رقم موبايل صحيحًا أو سيبه فاضي'
                          : null;
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: password,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  decoration: const InputDecoration(
                    labelText: 'كلمة المرور',
                    prefixIcon: Icon(Icons.lock_outline),
                  ),
                  validator: (value) => value == null || value.length < 6
                      ? 'كلمة المرور 6 أحرف على الأقل'
                      : null,
                ),
                if (signup) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: role,
                    decoration:
                        const InputDecoration(labelText: 'نوع المستخدم'),
                    items: const [
                      DropdownMenuItem(value: 'farmer', child: Text('مزارع')),
                      DropdownMenuItem(
                          value: 'engineer', child: Text('مهندس زراعي')),
                    ],
                    onChanged: (value) => setState(() => role = value!),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: governorate,
                          decoration:
                              const InputDecoration(labelText: 'المحافظة'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: center,
                          decoration:
                              const InputDecoration(labelText: 'المركز'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: village,
                    decoration: const InputDecoration(labelText: 'القرية'),
                  ),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: loading ? null : _submit,
                    icon: loading
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.login),
                    label: Text(signup ? 'إنشاء الحساب' : 'تسجيل الدخول'),
                  ),
                ),
                if (!signup)
                  TextButton(
                    onPressed: loading ? null : _forgotPassword,
                    child: const Text('نسيت كلمة المرور؟'),
                  ),
              ],
            ),
          ),
          if (!configured)
            const Padding(
              padding: EdgeInsets.only(top: 14),
              child: Text(
                'تنبيه: خدمة الحسابات السحابية غير مفعّلة في هذه النسخة بعد. لن تُرسل كلمة المرور إلى أي مكان قبل تفعيل Supabase.',
                style: TextStyle(color: Color(0xFF9A7418), height: 1.65),
              ),
            ),
          if (message != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(message!, style: const TextStyle(height: 1.65)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// خريطة آفات المنطقة والتنبيه المبكر
// Privacy first: a report carries only crop, disease, severity, centre and
// date. No name, no phone, no village, no GPS, no photo. Reports are stored
// on this device only until a shared server is activated; the anonymous
// payload below is the exact shape that will be sent then.
// ---------------------------------------------------------------------------

const minyaCenters = <String>[
  'العدوة',
  'مغاغة',
  'بني مزار',
  'مطاي',
  'سمالوط',
  'المنيا',
  'أبو قرقاص',
  'ملوي',
  'دير مواس',
];

class AnonymousPestReport {
  final String crop;
  final String disease;
  final String severity;
  final String center;
  final DateTime date;

  const AnonymousPestReport({
    required this.crop,
    required this.disease,
    required this.severity,
    required this.center,
    required this.date,
  });

  Map<String, dynamic> toAnonymousJson() => {
        'crop': crop,
        'disease': disease,
        'severity': severity,
        'governorate': 'المنيا',
        'center': center,
        'date': date.toIso8601String().substring(0, 10),
      };

  static AnonymousPestReport? fromJson(Map<String, dynamic> json) {
    final crop = json['crop']?.toString() ?? '';
    final disease = json['disease']?.toString() ?? '';
    final center = json['center']?.toString() ?? '';
    if (crop.isEmpty || disease.isEmpty || center.isEmpty) return null;
    return AnonymousPestReport(
      crop: crop,
      disease: disease,
      severity: json['severity']?.toString() ?? 'متوسطة',
      center: center,
      date: DateTime.tryParse(json['date']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}

Future<List<AnonymousPestReport>> loadPestReports() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getStringList('pest_reports_anonymous') ?? [];
  final reports = <AnonymousPestReport>[];
  for (final item in raw) {
    try {
      final decoded = jsonDecode(item);
      if (decoded is Map<String, dynamic>) {
        final report = AnonymousPestReport.fromJson(decoded);
        if (report != null) reports.add(report);
      }
    } catch (_) {}
  }
  reports.sort((a, b) => b.date.compareTo(a.date));
  return reports;
}

Future<void> savePestReport(AnonymousPestReport report) async {
  final prefs = await SharedPreferences.getInstance();
  final existing = await loadPestReports();
  final updated = [report, ...existing].take(300).toList();
  await prefs.setStringList(
    'pest_reports_anonymous',
    updated.map((r) => jsonEncode(r.toAnonymousJson())).toList(),
  );
}

/// After a diseased scan is saved, offer (never force) an anonymous
/// centre-level report for the regional pest map.
Future<void> maybeRecordAnonymousPestReport(
  BuildContext context,
  Map<String, dynamic> report,
) async {
  final healthy = report['is_healthy'] == true;
  final disease = report['disease_name']?.toString() ?? '';
  if (healthy || disease.isEmpty || disease.contains('لا توجد')) return;
  if (!context.mounted) return;
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return;
  var center = prefs.getString('pest_center') ?? 'ملوي';
  final agreed = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) => AlertDialog(
        title: const Text('تنبيه مزارعين المنطقة؟'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'ممكن نضيف بلاغًا مجهولًا لخريطة آفات المنطقة: المحصول والمرض والمركز والتاريخ بس، من غير اسمك ولا قريتك ولا موقع أرضك ولا صورتك. البلاغ بيتحفظ على موبايلك دلوقتي، وهيتشارك مجهولًا لما الخادم المشترك يشتغل.',
              style: TextStyle(height: 1.65),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: center,
              decoration: const InputDecoration(labelText: 'المركز'),
              items: [
                for (final c in minyaCenters)
                  DropdownMenuItem(value: c, child: Text(c)),
              ],
              onChanged: (value) => setLocal(() => center = value ?? center),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('لا، شكرًا'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('أيوه، بلّغ مجهولًا'),
          ),
        ],
      ),
    ),
  );
  if (agreed != true) return;
  await prefs.setString('pest_center', center);
  await savePestReport(
    AnonymousPestReport(
      crop: report['crop_name']?.toString() ?? 'محصول غير مؤكد',
      disease: disease,
      severity: report['severity']?.toString() ?? 'متوسطة',
      center: center,
      date: DateTime.now(),
    ),
  );
}

class PestMapPage extends StatefulWidget {
  const PestMapPage({super.key});

  @override
  State<PestMapPage> createState() => _PestMapPageState();
}

class _PestMapPageState extends State<PestMapPage> {
  List<AnonymousPestReport> reports = [];
  String myCenter = 'ملوي';
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final loaded = await loadPestReports();
    if (!mounted) return;
    setState(() {
      reports = loaded;
      myCenter = prefs.getString('pest_center') ?? 'ملوي';
      loading = false;
    });
  }

  List<AnonymousPestReport> get recent => reports
      .where((r) => DateTime.now().difference(r.date).inDays <= 30)
      .toList();

  /// Early-warning rule, declared in the UI: 3+ reports of the same disease
  /// in the same centre within 14 days, or any high-severity report nearby.
  List<String> get warnings {
    final result = <String>[];
    final last14 = reports
        .where((r) => DateTime.now().difference(r.date).inDays <= 14)
        .toList();
    final counts = <String, int>{};
    for (final r in last14) {
      final key = '${r.center}|${r.disease}|${r.crop}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    counts.forEach((key, count) {
      if (count >= 3) {
        final parts = key.split('|');
        result.add(
            'تنبيه مبكر: ${parts[1]} على ${parts[2]} اتسجل $count مرات في مركز ${parts[0]} خلال آخر 14 يوم. افحص زرعك وظهر الورقة بدري.');
      }
    });
    for (final r in last14) {
      if (r.severity == 'عالية' && r.center == myCenter) {
        result.add(
            'إصابة شديدة بـ${r.disease} على ${r.crop} اتسجلت في مركزك ($myCenter) من ${DateTime.now().difference(r.date).inDays} يوم. راقب الحواف والبقع واعزل المصاب.');
      }
    }
    return result.toSet().toList();
  }

  @override
  Widget build(BuildContext context) {
    final byCenter = <String, int>{};
    for (final r in recent) {
      byCenter[r.center] = (byCenter[r.center] ?? 0) + 1;
    }
    final maxCount = byCenter.values.isEmpty
        ? 1
        : byCenter.values.reduce((a, b) => a > b ? a : b);
    return Scaffold(
      appBar: AppBar(title: const Text('خريطة آفات المنطقة')),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
              children: [
                Card(
                  color: const Color(0xFFFFF3E0),
                  child: const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'الخريطة دي بتجمع بلاغات مجهولة على مستوى المركز بس: محصول ومرض وخطورة وتاريخ، من غير أسماء ولا مواقع أراضٍ. البلاغات اللي شايفها دلوقتي محفوظة على موبايلك من فحوصاتك، وانتشار المنطقة الحقيقي هيظهر لما الخادم المشترك يشتغل ويجمع بلاغات كل المزارعين مجهولة.',
                      style: TextStyle(height: 1.65),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Expanded(
                      child: Text('مركزي',
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                    ),
                    DropdownButton<String>(
                      value: myCenter,
                      items: [
                        for (final c in minyaCenters)
                          DropdownMenuItem(value: c, child: Text(c)),
                      ],
                      onChanged: (value) async {
                        if (value == null) return;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString('pest_center', value);
                        if (mounted) setState(() => myCenter = value);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const SectionTitle('مراكز المنيا من الشمال للجنوب',
                    subtitle: 'حجم النقطة بعدد بلاغات آخر 30 يوم على جهازك'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        for (final center in minyaCenters)
                          ListTile(
                            dense: true,
                            leading: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: Container(
                                  width: (byCenter[center] ?? 0) == 0
                                      ? 10.0
                                      : 14 +
                                          26 *
                                              ((byCenter[center] ?? 0) /
                                                  maxCount),
                                  height: (byCenter[center] ?? 0) == 0
                                      ? 10.0
                                      : 14 +
                                          26 *
                                              ((byCenter[center] ?? 0) /
                                                  maxCount),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: (byCenter[center] ?? 0) == 0
                                        ? const Color(0xFFDCE7DA)
                                        : Colors.red.withOpacity(0.75),
                                  ),
                                ),
                              ),
                            ),
                            title: Text(center,
                                style: TextStyle(
                                    fontWeight: center == myCenter
                                        ? FontWeight.w900
                                        : FontWeight.w700)),
                            trailing: Text('${byCenter[center] ?? 0} بلاغ'),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const SectionTitle('التنبيه المبكر'),
                if (warnings.isEmpty)
                  const _EmptyCard(
                      text:
                          'لا تنبيه مبكر دلوقتي. التنبيه بيظهر لو نفس المرض اتسجل 3 مرات أو أكتر في نفس المركز خلال 14 يوم، أو إصابة شديدة في مركزك.')
                else
                  for (final warning in warnings)
                    Card(
                      color: const Color(0xFFFDECEA),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.warning_amber, color: Colors.red),
                            const SizedBox(width: 10),
                            Expanded(
                                child: Text(warning,
                                    style: const TextStyle(height: 1.65))),
                          ],
                        ),
                      ),
                    ),
                const SizedBox(height: 18),
                const SectionTitle('أحدث البلاغات المجهولة على جهازك'),
                if (reports.isEmpty)
                  const _EmptyCard(
                      text:
                          'لسه ما فيش بلاغات. افحص نبات مصاب واحفظ التقرير، وهيتعرض عليك تضيف بلاغًا مجهولًا للخريطة.')
                else
                  for (final r in reports.take(30))
                    Card(
                      child: ListTile(
                        leading: Icon(
                          r.severity == 'عالية'
                              ? Icons.error_outline
                              : Icons.bug_report_outlined,
                          color: r.severity == 'عالية' ? Colors.red : green,
                        ),
                        title: Text('${r.disease} — ${r.crop}'),
                        subtitle: Text(
                            'مركز ${r.center} • الخطورة ${r.severity} • ${r.date.toIso8601String().substring(0, 10)}'),
                      ),
                    ),
              ],
            ),
    );
  }
}

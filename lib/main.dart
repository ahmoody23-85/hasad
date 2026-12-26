import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

const green = Color(0xFF1B5E20);
const deepGreen = Color(0xFF0D3B16);
const freshGreen = Color(0xFF2E9E4F);
const gold = Color(0xFFD4AF37);
const warmGold = Color(0xFFF2C94C);
const bg = Color(0xFFFAFAF7);
const ink = Color(0xFF17251A);
const muted = Color(0xFF68766B);
const geminiKey = String.fromEnvironment('GEMINI_API_KEY');
// Ordered from fastest/cheapest to stronger multimodal models.
const geminiModels = <String>[
  'gemini-3.1-flash-lite',
  'gemini-3.5-flash-lite',
  'gemini-3.6-flash',
  'gemini-3.8-flash',
];

class GeminiException implements Exception {
  GeminiException(this.message);
  final String message;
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
      }
    }
  } catch (_) {
    detail = '';
  }
  if (detail.length > 220) detail = '${detail.substring(0, 220)}…';
  final hint = switch (response.statusCode) {
    400 => 'طلب غير صالح أو مفتاح غير مقبول.',
    401 || 403 => 'تحقق أن المفتاح غير ملغي ومسموح له باستخدام Gemini API.',
    404 => 'النموذج غير متاح لهذا المشروع.',
    429 => 'تم تجاوز حد الاستخدام أو الحصة.',
    _ => 'حاول مرة أخرى بعد قليل.',
  };
  return 'خطأ Gemini (${response.statusCode}): $hint${detail.isEmpty ? '' : '\n$detail'}';
}

String geminiText(http.Response response) {
  if (response.statusCode != 200) {
    throw GeminiException(geminiErrorMessage(response));
  }
  final data = jsonDecode(response.body) as Map<String, dynamic>;
  final candidates = data['candidates'];
  if (candidates is! List || candidates.isEmpty) {
    throw GeminiException('لم يرجع Gemini بنتيجة. جرّب صورة أو سؤالًا أوضح.');
  }
  final content = (candidates.first as Map<String, dynamic>)['content'];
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
  final failures = <String>[];
  http.Response? lastResponse;

  Future<http.Response> send(String model) {
    return http.post(
      Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
      ),
      headers: {
        'Content-Type': 'application/json',
        'x-goog-api-key': geminiKey.trim(),
      },
      body: jsonEncode(body),
    );
  }

  bool retryable(int statusCode) =>
      statusCode == 404 || statusCode == 429 || statusCode == 503;

  for (var i = 0; i < geminiModels.length; i++) {
    final model = geminiModels[i];
    final response = await send(model);
    if (response.statusCode == 200) return geminiText(response);
    if (!retryable(response.statusCode)) {
      throw GeminiException(geminiErrorMessage(response));
    }
    lastResponse = response;
    failures.add('$model: ${response.statusCode}');
    if (i < geminiModels.length - 1) {
      await Future<void>.delayed(Duration(milliseconds: 600 + (i * 400)));
    }
  }

  // One final short retry of the cheapest model for transient overload/quota.
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  final retryModel = geminiModels.first;
  final retryResponse = await send(retryModel);
  if (retryResponse.statusCode == 200) return geminiText(retryResponse);
  if (!retryable(retryResponse.statusCode)) {
    throw GeminiException(geminiErrorMessage(retryResponse));
  }
  lastResponse = retryResponse;
  failures.add('$retryModel (إعادة): ${retryResponse.statusCode}');

  final last = lastResponse;
  throw GeminiException(
    'تعذر الوصول إلى Gemini بعد تجربة النماذج البديلة (${failures.join('، ')}). '
    'قد يكون الضغط أو حد الاستخدام مؤقتًا؛ حاول مرة أخرى بعد قليل.'
    '${last == null ? '' : '\n${geminiErrorMessage(last)}'}',
  );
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
        textTheme: GoogleFonts.cairoTextTheme(base.textTheme).apply(
          bodyColor: ink,
          displayColor: ink,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: bg,
          foregroundColor: ink,
          elevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardTheme(
          color: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: const BorderSide(color: Color(0xFFE7EEE5)),
          ),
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
      'البياض الدقيقي',
      'الطماطم والعنب والقرعيات',
      'مسحوق أبيض على سطح الورقة مع اصفرار وضعف النمو.',
      'التهوية، تجنب البلل الزائد، وإزالة الأوراق شديدة الإصابة.',
      Icons.cloud_outlined,
      [Color(0xFF546E7A), Color(0xFFB0BEC5)]),
  DiseaseInfo(
      'البياض الزغبي',
      'البصل والعنب والقرعيات',
      'بقع صفراء أعلى الورقة ونمو زغبي أسفلها.',
      'تقليل الرطوبة، الري في الصباح، وتباعد النباتات.',
      Icons.water_drop_outlined,
      [Color(0xFF1565C0), Color(0xFF64B5F6)]),
  DiseaseInfo(
      'الندوة المتأخرة',
      'البطاطس والطماطم',
      'بقع مائية داكنة سريعة الانتشار في الجو الرطب.',
      'تقاوي سليمة، صرف جيد، وفحص الحقل بعد المطر أو الندى.',
      Icons.thunderstorm_outlined,
      [Color(0xFF37474F), Color(0xFF78909C)]),
  DiseaseInfo(
      'الأنثراكنوز',
      'المانجو والفاصوليا والقرعيات',
      'بقع غائرة داكنة على الأوراق والثمار.',
      'نظافة الحقل، تقليم الأجزاء المصابة، وتجنب الري العلوي.',
      Icons.bug_report_outlined,
      [Color(0xFF6D4C41), Color(0xFFA1887F)]),
  DiseaseInfo(
      'العفن الرمادي',
      'العنب والفراولة والطماطم',
      'عفن رمادي قطني على الثمار والأزهار.',
      'التهوية، خفض الرطوبة، وإزالة الثمار المصابة.',
      Icons.grain,
      [Color(0xFF616161), Color(0xFFBDBDBD)]),
  DiseaseInfo(
      'العناكب الحمراء',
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
];

// General advisory library for common plants in Egypt and Minya.
// Guidance is qualitative on purpose: exact quantities depend on soil
// analysis, variety, weather, and irrigation method.
const plantLibrary = <PlantInfo>[
  // محاصيل حقلية
  PlantInfo('قصب السكر','محاصيل حقلية','معمّر، غرس ربيعي أو خريفي','محصول سكري أساسي في جنوب المنيا، يحتاج موسم نمو طويل وحرارة وماء منتظم.','ري منتظم دون تغريق، وتقليل الري تدريجيًا قبل الحصاد حتى لا تنخفض نسبة السكر.','تسميد متوازن على دفعات حسب تحليل التربة، مع الاهتمام بالنيتروجين في النمو الخضري والبوتاسيوم قبل النضج.','يُحصد عند اكتمال النضج وارتفاع السكر، ويُورَّد للمصنع أو العصارات سريعًا بعد القطع.','الثاقبات، الحشرة القشرية، العفن الأحمر، والتفحم.','تقاوي سليمة من مصدر موثوق، إزالة النباتات المصابة، وتدوير المحاصيل وعدم الإفراط في النيتروجين.',Icons.grass),
  PlantInfo('بنجر السكر','محاصيل حقلية','شتوي','محصول سكري شتوي مهم في المنيا، يتحمل قدرًا من الملوحة أكثر من محاصيل كثيرة.','ري خفيف منتظم خاصة بعد الزراعة وعند تكوين الجذر، وتجنب العطش الشديد ثم الري الغزير.','يحتاج بوتاسيوم وعناصر صغرى حسب التحليل، والإفراط في النيتروجين يقلل جودة السكر.','يُقلع عند اصفرار الأوراق الخارجية واكتمال حجم الجذر، حسب موعد التوريد المتفق عليه.','دودة ورق القطن، المن، البياض الدقيقي، وأعفان الجذور.','زراعة في الموعد المناسب، خفّ الشتلات، صرف جيد، وفحص الأوراق أولًا بأول.',Icons.eco),
  PlantInfo('القمح','محاصيل حقلية','شتوي','محصول الحبوب الشتوي الأول، ينجح في الأراضي الطينية والصفراء جيدة الصرف.','ريات منتظمة في مراحل التفريع وطرد السنابل وامتلاء الحبوب، وتجنب الري وقت الرياح الشديدة حتى لا يرقد.','نيتروجين على دفعات مع الريات الأولى، وفوسفور عند الزراعة حسب تحليل التربة.','يُحصد عند اصفرار النبات وجفاف الحبوب وصلابتها.','الأصداء، التفحم، المن، والحشائش.','تقاوي معاملة ومعتمدة، زراعة في الموعد، ومكافحة الحشائش مبكرًا.',Icons.agriculture),
  PlantInfo('الذرة الشامية','محاصيل حقلية','صيفي','محصول صيفي للحبوب والسيلاج، سريع النمو ومحب للحرارة والشمس.','ري منتظم خاصة عند التزهير وامتلاء الكيزان، فالعطش وقت التلقيح يقلل المحصول بشدة.','نيتروجين على دفعات قبل الري، مع فوسفور وبوتاسيوم حسب التحليل.','للحبوب عند جفاف الكوز وصلابة الحبوب، وللسيلاج قبل اكتمال الجفاف.','دودة الحشد الخريفية، ثاقبة الساق، والمن.','فحص قلب النبات مبكرًا، زراعة مبكرة قدر الإمكان، وإزالة النباتات شديدة الإصابة.',Icons.spa),
  PlantInfo('البرسيم','محاصيل حقلية','شتوي','محصول علف أخضر أساسي، يثبّت النيتروجين في التربة ويحسّنها للمحصول التالي.','ري بعد كل حشة بانتظام، وتجنب التغريق حتى لا تعفن الجذور.','فوسفور عند الزراعة، ولا يحتاج نيتروجينًا كثيرًا لأنه بقولي.','يُحش عند بداية التزهير للحصول على علف جيد، ويترك جزء لإنتاج التقاوي عند الحاجة.','دودة ورق القطن، المن، والبياض الدقيقي.','حش في الموعد، صرف جيد، وعدم ترك الحشائش تنافسه في البداية.',Icons.local_florist),
  PlantInfo('القطن','محاصيل حقلية','صيفي','محصول ألياف صيفي يحتاج موسمًا طويلًا وشمسًا قوية وخدمة دقيقة.','ري منتظم دون إفراط، فالماء الزائد يشجع النمو الخضري على حساب اللوز.','تسميد متوازن على دفعات، وتجنب النيتروجين الزائد آخر الموسم.','يُجنى على دفعات عند تفتح اللوز وجفافه.','دودة اللوز، دودة ورق القطن، المن، والعناكب.','مصائد وفحص دوري، إزالة اللوز المصاب، وعدم التأخر في الجني.',Icons.cloud_outlined),
  PlantInfo('الأرز','محاصيل حقلية','صيفي','محصول صيفي يحتاج ماء كثيرًا، وزراعته مقيدة بمناطق ومساحات محددة.','غمر أو ري متقارب حسب الطريقة المعتمدة في المنطقة، مع صرف قبل الحصاد.','نيتروجين على دفعات، والاهتمام بالزنك في الأراضي التي يظهر فيها نقصه.','يُحصد عند اصفرار معظم السنابل وامتلاء الحبوب.','اللفحة، ثاقبة الساق، والحشائش المائية.','شتلات سليمة، تسوية جيدة للأرض، وعدم الإفراط في النيتروجين.',Icons.water_drop_outlined),
  PlantInfo('الفول البلدي','محاصيل حقلية','شتوي','محصول بقولي شتوي للغذاء، يفيد التربة بتثبيت النيتروجين.','ري خفيف منتظم، وتجنب التغريق خاصة وقت التزهير.','فوسفور وبوتاسيوم حسب التحليل، ونيتروجين قليل عند الحاجة فقط.','يُحصد أخضر للاستهلاك أو جافًا عند اسوداد القرون وجفافها.','المن الأسود، التبقع البني، والصدأ، والهالوك.','تقاوي نظيفة، زراعة مبكرة، وإزالة نباتات الهالوك قبل تكوين بذورها.',Icons.eco_outlined),
  PlantInfo('العدس','محاصيل حقلية','شتوي','بقول شتوي قصير الموسم نسبيًا، يناسب الأراضي الخفيفة والمتوسطة.','ريات خفيفة متباعدة، فهو حساس لزيادة الماء.','فوسفور عند الزراعة غالبًا، حسب تحليل التربة.','يُحصد عند اصفرار القرون وقبل تفتحها وفقد البذور.','الذبول، أعفان الجذور، والمن.','صرف جيد، دورة زراعية، وعدم تكراره في نفس الأرض كل عام.',Icons.grain),
  PlantInfo('الفول السوداني','محاصيل حقلية','صيفي','محصول زيتي صيفي يفضل التربة الرملية الخفيفة حتى تتكون القرون تحت الأرض.','ري منتظم خاصة وقت التزهير وتكوين القرون، وتقليله قرب الحصاد.','يحتاج كالسيوم في منطقة القرون وبوتاسيوم حسب التحليل.','يُقلع عند اصفرار الأوراق ونضج القرون وتلون قشرتها الداخلية.','تبقع الأوراق، أعفان القرون، والعناكب.','تربة خفيفة جيدة الصرف، دورة زراعية، وتجفيف المحصول جيدًا بعد القلع.',Icons.egg_outlined),
  PlantInfo('السمسم','محاصيل حقلية','صيفي','محصول زيتي صيفي يتحمل الحرارة والجفاف النسبي.','ري خفيف متباعد، فالإفراط في الماء يضره.','تسميد معتدل حسب التحليل، دون إفراط في النيتروجين.','يُحصد عند اصفرار القرون السفلية وقبل تفتحها وفقد البذور.','ذبول الفيوزاريوم، المن، ودودة القرون.','تقاوي سليمة، صرف جيد، وحصاد في الموعد المناسب.',Icons.spa_outlined),
  PlantInfo('دوار الشمس','محاصيل حقلية','صيفي','محصول زيتي صيفي سريع النمو، أزهاره تجذب النحل.','ري منتظم خاصة عند تكوين القرص وامتلاء البذور.','نيتروجين وبوتاسيوم متوازنان، والاهتمام بالبورون عند ظهور نقصه.','يُحصد عند اصفرار ظهر القرص وجفاف البذور.','البياض الزغبي، عفن القرص، والطيور.','زراعة في موعد مناسب، تباعد كافٍ، وحماية الأقراص الناضجة من الطيور.',Icons.wb_sunny_outlined),
  PlantInfo('الشعير','محاصيل حقلية','شتوي','حبوب شتوية تتحمل الملوحة والجفاف أكثر من القمح، للغذاء والعلف.','ريات أقل من القمح عادة، مع انتظام في المراحل الحساسة.','تسميد معتدل حسب الغرض وتحليل التربة.','يُحصد عند اصفرار النبات وصلابة الحبوب.','الأصداء، التفحم، والمن.','تقاوي معتمدة وزراعة في الموعد ومكافحة الحشائش مبكرًا.',Icons.grass_outlined),
  // خضر
  PlantInfo('الطماطم','خضر','عروات متعددة','من أهم الخضر، تزرع بالشتل في عروات متعددة حسب المنطقة والصنف.','ري منتظم دون تذبذب شديد حتى لا تتشقق الثمار أو يظهر عفن الطرف الزهري.','تسميد متوازن، وكالسيوم وبوتاسيوم مهمان لجودة الثمرة.','تُقطف عند بدء التلوين أو اكتماله حسب التسويق.','الندوة المبكرة والمتأخرة، الذبول، حفار الطماطم، والذبابة البيضاء.','شتلات سليمة، تهوية وتباعد، ري أرضي لا علوي، وفحص ظهر الورقة.',Icons.circle),
  PlantInfo('البطاطس','خضر','شتوي وصيفي','محصول درني مهم، نجاحه يبدأ من تقاوي سليمة معتمدة.','ري منتظم خاصة عند تكوين الدرنات، وتقليله قبل الحصاد.','بوتاسيوم مهم لحجم الدرنات وجودتها، مع نيتروجين وفوسفور حسب التحليل.','تُقلع عند اصفرار المجموع الخضري واكتمال قشرة الدرنة.','الندوة المتأخرة، الجرب، ودودة درنات البطاطس.','تقاوي معتمدة، دورة زراعية، وتغطية الدرنات بالتربة حتى لا تخضر.',Icons.egg_outlined),
  PlantInfo('البصل','خضر','شتوي','يزرع بالشتل أو البذرة، ويحتاج نهارًا طويلًا لتكوين الأبصال حسب الصنف.','ري منتظم في النمو، ويُمنع أو يقلل قبل القلع حتى تجف الأبصال.','نيتروجين على دفعات مبكرة، وبوتاسيوم لتحسين الحجم والتخزين.','يُقلع عند رقاد العرش وجفاف العنق، ثم يُجفف في الظل والهواء.','البياض الزغبي، التربس، وأعفان الأبصال.','شتلات سليمة، تهوية، وعدم الإفراط في النيتروجين آخر الموسم.',Icons.circle_outlined),
  PlantInfo('الثوم','خضر','شتوي','يزرع بالفصوص، ويفضل الجو البارد في بدايته ثم الدفء عند النضج.','ري منتظم خفيف، ويقلل قبل القلع حتى لا تتعفن الرؤوس.','تسميد متوازن، والكبريت عنصر مهم له حسب تحليل التربة.','يُقلع عند اصفرار الأوراق السفلية، ويجفف بعرشه في مكان مظلل مهوى.','الصدأ، البياض الزغبي، وأعفان الجذور.','فصوص سليمة كبيرة، دورة زراعية، وصرف جيد.',Icons.spa_outlined),
  PlantInfo('الخيار','خضر','صيفي وعروات محمية','خضار سريع النمو محب للدفء، يزرع مكشوفًا أو تحت صوب وأنفاق.','ري متقارب منتظم، فالعطش يسبب مرارة وتشوه الثمار.','تسميد متوازن متكرر بكميات صغيرة، خاصة مع الري بالتنقيط.','يُقطف صغيرًا ومتكررًا حتى يستمر الإنتاج.','البياض الدقيقي والزغبي، المن، والذبابة البيضاء.','تهوية جيدة، إزالة الأوراق المصابة، وعدم بلل الأوراق مساءً.',Icons.eco_outlined),
  PlantInfo('الكوسة','خضر','صيفي وربيعي','خضار سريع الإنتاج، أزهاره وثماره حساسة للبرد.','ري منتظم دون تغريق حول الساق.','تسميد متوازن، والاهتمام بالكالسيوم والبورون عند ظهور تشوهات.','تُقطف صغيرة طرية وبشكل متكرر.','البياض الدقيقي، فيروسات الاصفرار، والذبابة البيضاء.','مكافحة الحشرات الناقلة مبكرًا، وإزالة النباتات المصابة بالفيروس.',Icons.eco),
  PlantInfo('الباذنجان','خضر','صيفي وعروات متعددة','خضار محب للحرارة وطويل الموسم نسبيًا، يزرع بالشتل.','ري منتظم، وتجنب تعطيشه وقت التزهير والعقد.','تسميد متوازن على دفعات طوال الموسم.','يُقطف عند اكتمال الحجم ولمعان القشرة وقبل تصلب البذور.','الذبول، العناكب، حفار الساق والثمرة.','شتلات سليمة، دورة زراعية، وجمع الثمار المصابة وإتلافها.',Icons.circle),
  PlantInfo('الفلفل','خضر','صيفي وعروات محمية','يشمل الفلفل الحلو والحار، حساس للبرد والصقيع.','ري منتظم معتدل، فزيادة الماء تسبب أعفان الجذور.','بوتاسيوم وكالسيوم مهمان لجودة الثمرة وسمك جدارها.','يُقطف أخضر أو ملونًا حسب الصنف والسوق.','الذبول، عفن الطرف الزهري، التربس، والمن.','صرف جيد، كالسيوم كافٍ، وفحص الأزهار والثمار الصغيرة.',Icons.local_fire_department_outlined),
  PlantInfo('الفاصوليا','خضر','ربيعي وخريفي','بقول خضري حساس للبرد والحرارة الشديدة وقت التزهير.','ري خفيف منتظم، وتجنب الري العلوي وقت التزهير.','فوسفور وبوتاسيوم، ونيتروجين قليل لأنها بقولية.','تُقطف القرون طرية قبل امتلاء البذور، أو جافة للبذور.','الصدأ، الأنثراكنوز، والعناكب.','بذور سليمة، تهوية، وعدم العمل في الحقل والأوراق مبللة.',Icons.eco_outlined),
  PlantInfo('البسلة','خضر','شتوي','خضار بقولي شتوي، يفضل الجو المعتدل البارد.','ري خفيف منتظم خاصة وقت التزهير وامتلاء القرون.','فوسفور وبوتاسيوم حسب التحليل.','تُقطف القرون عند امتلائها وقبل قساوة البذور.','البياض الدقيقي، الذبول، والمن.','زراعة في الموعد، تهوية، ودعامات للأصناف الطويلة.',Icons.grain),
  PlantInfo('الجزر','خضر','شتوي','خضار جذري يحتاج تربة خفيفة عميقة خالية من الأحجار حتى يستقيم الجذر.','ري منتظم خفيف، فالتذبذب يسبب تشقق الجذور.','بوتاسيوم مهم، والإفراط في النيتروجين يشوه الجذور.','يُقلع عند وصول الجذر للحجم واللون المناسبين للصنف.','البياض الدقيقي، أعفان الجذور، وذبابة الجزر.','تربة مفككة، خفّ النباتات، ودورة زراعية.',Icons.eco),
  PlantInfo('الخس','خضر','شتوي','خضار ورقي سريع، يفضل الجو المعتدل ويتأثر بالحرارة.','ري خفيف متقارب دون تغريق قلب النبات.','نيتروجين معتدل لنمو الأوراق، وكالسيوم لمنع احتراق الحواف.','يُحصد عند اكتمال الرأس أو الأوراق وقبل الإزهار والمرارة.','أعفان القلب، البياض الزغبي، والمن.','تهوية، ري صباحي، وعدم زراعته متتاليًا في نفس المكان.',Icons.local_florist_outlined),
  PlantInfo('الكرنب','خضر','شتوي','خضار ورقي كبير الرأس، يحتاج تربة خصبة وماء منتظمًا.','ري منتظم خاصة عند تكوين الرأس.','نيتروجين وبوتاسيوم على دفعات حسب التحليل.','يُحصد عند صلابة الرأس واكتمال حجمها.','دودة ورق الكرنب، المن، والعفن الطري.','فحص ظهر الورقة، شبك أو تغطية عند الحاجة، ونظافة الحقل.',Icons.circle_outlined),
  PlantInfo('البامية','خضر','صيفي','خضار صيفي محب للحرارة، ثماره سريعة النمو.','ري منتظم، وتقليله نسبيًا عند بدء الإثمار حتى لا يزيد النمو الخضري.','تسميد متوازن معتدل.','تُقطف القرون صغيرة طرية كل يومين تقريبًا في ذروة الإنتاج.','البياض الدقيقي، المن، ودودة اللوز الشوكية.','جمع متكرر، إزالة القرون المصابة، وتهوية النباتات.',Icons.eco_outlined),
  PlantInfo('الملوخية','خضر','صيفي','خضار ورقي صيفي سريع، يزرع على دفعات متتالية.','ري متقارب خفيف للحفاظ على طراوة الأوراق.','نيتروجين معتدل بعد كل حشة حسب حالة النبات.','تُحش الأوراق والفروع الطرية قبل الإزهار وخشونة الساق.','المن، البياض الدقيقي، وأعفان الجذور.','بذور نظيفة، صرف جيد، وحش في الموعد.',Icons.grass_outlined),
  // فواكه
  PlantInfo('الموالح','فواكه','أشجار معمّرة','تشمل البرتقال واليوسفي والليمون، من أهم أشجار الفاكهة في مصر.','ري منتظم حسب العمر والتربة، وتجنب العطش وقت التزهير والعقد.','تسميد متوازن على دفعات، والاهتمام بالعناصر الصغرى عند ظهور اصفرار.','تُقطف عند اكتمال اللون والطعم حسب الصنف، دون شد الثمرة بعنف.','المن، الذبابة البيضاء، الحشرات القشرية، وذبابة الفاكهة.','تقليم للتهوية، جمع الثمار المتساقطة، ومصائد لذبابة الفاكهة.',Icons.brightness_5_outlined),
  PlantInfo('المانجو','فواكه','أشجار معمّرة','شجرة فاكهة استوائية محبة للدفء، حساسة للصقيع خاصة وهي صغيرة.','ري منتظم في النمو والإثمار، وتقليله قبل التزهير حسب إرشاد المنطقة.','تسميد متوازن بعد الحصاد وخلال النمو، دون إفراط في النيتروجين وقت التزهير.','تُقطف عند اكتمال الحجم وتغير لون القشرة واللب حسب الصنف.','البياض الدقيقي على الشماريخ، الأنثراكنوز، وذبابة الفاكهة.','تقليم وتهوية، إزالة الشماريخ المصابة، وجمع الثمار المتساقطة.',Icons.eco),
  PlantInfo('العنب','فواكه','متساقط الأوراق','كرمة متسلقة تحتاج تقليمًا سنويًا وتدعيمًا جيدًا.','ري منتظم وقت النمو ونمو الحبات، وتقليله عند النضج.','بوتاسيوم مهم للسكر واللون، مع تسميد متوازن حسب التحليل.','يُقطف عند اكتمال السكر واللون والطعم، فهو لا ينضج بعد القطف.','البياض الدقيقي والزغبي، العفن الرمادي، ودودة ثمار العنب.','تقليم وتهوية العناقيد، إزالة الأوراق حولها باعتدال، ونظافة الكرم.',Icons.grain),
  PlantInfo('الرمان','فواكه','أشجار معمّرة','شجرة تتحمل الحرارة والجفاف النسبي، ثمارها غنية ومطلوبة.','ري منتظم خاصة وقت نمو الثمرة، فتذبذب الماء يسبب تشققها.','تسميد متوازن، وبوتاسيوم وكالسيوم لجودة الثمرة.','يُقطف عند اكتمال اللون وصوت الثمرة المعدني عند النقر الخفيف.','دودة ثمار الرمان، المن، وتشقق الثمار.','تكييس الثمار عند الإمكان، جمع المصاب والمتساقط، وري منتظم.',Icons.circle),
  PlantInfo('التين','فواكه','أشجار معمّرة','شجرة تتحمل الحرارة، ثمارها سريعة التلف بعد النضج.','ري معتدل منتظم، فالإفراط يقلل حلاوة الثمرة.','تسميد معتدل متوازن حسب عمر الشجرة وتحليل التربة.','يُقطف ناضجًا طريًا على دفعات متقاربة.','ذبابة الفاكهة، الحشرات القشرية، وأعفان الثمار.','جمع الثمار الناضجة والمتساقطة أولًا بأول، وتقليم للتهوية.',Icons.eco_outlined),
  PlantInfo('الزيتون','فواكه','أشجار معمّرة','شجرة معمّرة تتحمل الجفاف والملوحة النسبية، للزيت والتخليل.','ري تكميلي منتظم خاصة وقت التزهير ونمو الثمرة، رغم تحمله للعطش.','تسميد متوازن، والبورون مهم عند ظهور نقصه على الأوراق والثمار.','للتخليل قبل اكتمال السواد، وللزيت عند بدء تلون معظم الثمار.','ذبابة ثمار الزيتون، عين الطاووس، وحفار الساق.','مصائد للذبابة، تقليم للتهوية، وجمع الثمار المتساقطة.',Icons.eco),
  PlantInfo('نخيل البلح','فواكه','أشجار معمّرة','شجرة الواحات والوادي، تحتاج تلقيحًا يدويًا وخدمة للعذوق.','ري منتظم عميق حسب التربة والعمر، وتقليله عند نضج الثمار.','تسميد عضوي ومعدني متوازن سنويًا حسب التحليل.','يُجنى عند اكتمال النضج حسب الصنف: بسر أو رطب أو تمر.','سوسة النخيل الحمراء، الحشرة القشرية، وعفن الثمار.','فحص جذوع النخيل دوريًا، تنظيف التاج، وعدم جرح الجذع، والإبلاغ عن أي اشتباه بالسوسة.',Icons.park_outlined),
  PlantInfo('الموز','فواكه','معمّر عشبي','نبات كبير الأوراق محب للدفء والماء، حساس للرياح والبرد.','ري متقارب منتظم، فهو من أكثر الفاكهة احتياجًا للماء.','تسميد متكرر متوازن، والبوتاسيوم مهم جدًا لحجم السباطة.','تُقطع السباطة عند اكتمال امتلاء الأصابع وقبل اصفرارها على النبات.','الذبول، النيماتودا، والمن الناقل للفيروسات.','خلفات سليمة، مصدات رياح، وإزالة الأوراق الجافة والمصابة.',Icons.spa),
  PlantInfo('الجوافة','فواكه','أشجار معمّرة','شجرة سريعة الإثمار نسبيًا، ثمارها غنية بفيتامين ج.','ري منتظم خاصة وقت نمو الثمرة.','تسميد متوازن على دفعات حسب العمر والتحليل.','تُقطف عند تغير اللون للأصفر المخضر وبدء الليونة.','ذبابة الفاكهة، المن، والحشرات القشرية.','تكييس الثمار، جمع المتساقط، وتقليم للتهوية.',Icons.circle_outlined),
  PlantInfo('الخوخ','فواكه','متساقط الأوراق','شجرة تحتاج ساعات برودة شتوية تختلف حسب الصنف.','ري منتظم وقت نمو الثمرة، وتجنب التغريق حول الجذع.','تسميد متوازن، وحديد عند ظهور اصفرار في الأراضي الجيرية.','يُقطف عند اكتمال اللون والرائحة وقبل الليونة الزائدة.','ذبابة الفاكهة، المن، والعفن البني.','خفّ الثمار، جمع المتساقط، وتقليم سنوي منتظم.',Icons.eco_outlined),
  PlantInfo('المشمش','فواكه','متساقط الأوراق','شجرة مبكرة التزهير، أزهارها حساسة للصقيع الربيعي.','ري منتظم في الربيع والصيف حتى الحصاد.','تسميد متوازن معتدل حسب التحليل.','يُقطف عند اكتمال اللون والطعم، فهو سريع التلف.','المن، ذبابة الفاكهة، والعفن البني.','تقليم للتهوية، جمع الثمار المصابة، وحماية الأزهار من الصقيع قدر الإمكان.',Icons.brightness_5_outlined),
  PlantInfo('الكمثرى','فواكه','متساقط الأوراق','شجرة تحتاج تقليمًا وتدريبًا جيدًا، أصنافها تختلف في احتياج البرودة.','ري منتظم خاصة وقت نمو الثمرة.','تسميد متوازن، وكالسيوم لجودة الثمرة وتخزينها.','تُقطف قبل اكتمال الليونة ثم تنضج بعد القطف.','اللفحة النارية، المن، ودودة الثمار.','تقليم الأفرع المصابة وحرقها بعيدًا، وتعقيم أدوات التقليم.',Icons.eco),
  PlantInfo('الفراولة','فواكه','شتوي','نبات عشبي يزرع بالشتلات، ثماره حساسة وسريعة التلف.','ري خفيف منتظم، ويفضل التنقيط وتغطية التربة حتى لا تلامس الثمار التراب.','تسميد متوازن متكرر، وبوتاسيوم وكالسيوم لجودة الثمرة.','تُقطف حمراء ناضجة على دفعات متقاربة صباحًا.','العفن الرمادي، العناكب، والمن.','شتلات سليمة، تهوية، إزالة الثمار المصابة، وتغطية المصاطب.',Icons.local_florist_outlined),
  // نباتات زينة
  PlantInfo('الورد البلدي','نباتات زينة','معمّر مزهر','شجيرة مزهرة محبة للشمس، تزهر على دفعات مع التقليم والتسميد.','ري عند جفاف سطح التربة، على قاعدة النبات لا على الأوراق.','سماد متوازن في موسم النمو، وتقليل التسميد في الشتاء.','تُقطف الأزهار صباحًا، ويُقلم النبات بعد موجات الإزهار.','البياض الدقيقي، المن، والعناكب، والبقعة السوداء.','شمس وتهوية، إزالة الأوراق المصابة، وري صباحي أرضي.',Icons.local_florist),
  PlantInfo('الياسمين','نباتات زينة','معمّر مزهر','شجيرة أو متسلق عطري الأزهار، يحب الشمس والدفء.','ري منتظم معتدل، وتقليله في الشتاء.','سماد متوازن خفيف في الربيع والصيف.','يُقلم بعد الإزهار لتشجيع نموات جديدة مزهرة.','المن، الذبابة البيضاء، والعناكب.','تهوية وشمس، وفحص ظهر الورقة، وغسل النبات بالماء عند الإصابة الخفيفة.',Icons.local_florist_outlined),
  PlantInfo('الفل','نباتات زينة','معمّر مزهر','شجيرة صغيرة عطرية الأزهار البيضاء، محبة للدفء.','ري منتظم دون تغريق، فجذوره حساسة لزيادة الماء.','سماد متوازن خفيف في موسم النمو، وحديد عند اصفرار الأوراق.','يُقلم تقليمًا خفيفًا بعد الإزهار.','المن، العناكب، واصفرار نقص الحديد.','شمس صباحية وظل خفيف ظهرًا في الحر الشديد، وصرف جيد.',Icons.local_florist_outlined),
  PlantInfo('الجهنمية','نباتات زينة','متسلق معمّر','متسلق قوي ملون القنابات، يتحمل الحرارة والجفاف بعد تأسيسه.','ري متباعد، فالعطش النسبي يشجع الإزهار على حساب الأوراق.','تسميد خفيف، والإفراط في النيتروجين يقلل الإزهار.','تُقلم بعد موجة الإزهار وتُوجَّه على سور أو تعريشة.','المن والعناكب أحيانًا، وأعفان الجذور مع زيادة الماء.','شمس كاملة، صرف ممتاز، وري عند الحاجة فقط.',Icons.local_florist),
  PlantInfo('الهيبسكس','نباتات زينة','شجيرة معمّرة','شجيرة مزهرة كبيرة الأزهار، تحب الشمس والدفء.','ري منتظم في الصيف، وتقليله في الشتاء.','سماد متوازن خفيف في موسم النمو.','تقليم خفيف في آخر الشتاء لتشجيع التفرع والإزهار.','المن، الذبابة البيضاء، والعناكب.','فحص البراعم وظهر الورقة، وتهوية جيدة.',Icons.local_florist_outlined),
  PlantInfo('البوتس','نباتات زينة','نبات داخلي','نبات داخلي متسلق سهل العناية، يتحمل الإضاءة المتوسطة.','ري عند جفاف الجزء العلوي من التربة، دون ترك ماء راكد في الصحن.','سماد سائل خفيف في الربيع والصيف فقط.','تُقص الأطراف الطويلة وتُجذَّر العقل في الماء أو التربة.','أعفان الجذور من زيادة الري، والعناكب في الجو الجاف.','إضاءة ساطعة غير مباشرة، وصرف جيد، ومسح الأوراق من الغبار.',Icons.eco_outlined),
  PlantInfo('فيكس بنجامين','نباتات زينة','شجيرة داخلية وخارجية','شجيرة زينة كثيفة الأوراق، تتأثر بتغيير المكان والتيارات الهوائية.','ري معتدل منتظم، وتجنب التذبذب الشديد بين العطش والتغريق.','سماد متوازن خفيف في موسم النمو.','تقليم خفيف للحفاظ على الشكل، وتثبيت مكانه قدر الإمكان.','تساقط الأوراق من تغير البيئة، والعناكب والحشرات القشرية.','إضاءة ساطعة غير مباشرة، وبعد عن التكييف المباشر.',Icons.park_outlined),
  PlantInfo('جلد النمر (سانسيفيريا)','نباتات زينة','نبات داخلي','نبات عصاري قوي يتحمل قلة الماء والإضاءة الضعيفة نسبيًا.','ري قليل متباعد، ولا يُروى إلا بعد جفاف التربة تمامًا.','تسميد نادر خفيف في الربيع والصيف.','يُكاثر بتقسيم الخلفات من القاعدة.','عفن الجذور والقاعدة من زيادة الري.','تربة خفيفة سريعة الصرف، وأصيص بفتحات تصريف.',Icons.grass_outlined),
  PlantInfo('الصبار','نباتات زينة','نبات عصاري','نباتات عصارية متنوعة تتحمل الشمس وقلة الماء.','ري قليل جدًا، ويقلل أكثر في الشتاء.','تسميد نادر خفيف في موسم النمو.','يُكاثر بالخلفات أو العقل بعد تجفيف موضع القطع.','عفن القاعدة من زيادة الماء، والبق الدقيقي.','شمس قوية، تربة رملية سريعة الصرف، وحذر من الأشواك عند التعامل.',Icons.eco_outlined),
  PlantInfo('الأرولا (الكريزانتيم)','نباتات زينة','مزهر موسمي','نبات مزهر خريفي غالبًا، ألوانه كثيرة ويزرع في أصص وأحواض.','ري منتظم على القاعدة، دون بلل الأزهار والأوراق مساءً.','سماد متوازن في النمو، وبوتاسيوم عند تكوين البراعم.','إزالة الأزهار الذابلة تشجع استمرار الإزهار.','المن، العناكب، والبياض الدقيقي.','شمس وتهوية، وتباعد النباتات، وري صباحي.',Icons.local_florist),
  PlantInfo('الريحان للزينة','نباتات زينة','حولي صيفي','نبات عطري يزرع للزينة والرائحة، وأيضًا للاستخدام الغذائي.','ري منتظم خفيف، فهو يذبل سريعًا عند العطش.','سماد خفيف متوازن، وقطف القمم يشجع التفرع.','قطف الأوراق والقمم باستمرار وقبل الإزهار الكامل.','البياض الزغبي، المن، وذبابة الأوراق.','شمس جيدة، تهوية، وعدم بلل الأوراق ليلًا.',Icons.spa_outlined),
  PlantInfo('النعناع للزينة','نباتات زينة','معمّر عشبي','نبات عطري سريع الانتشار، يفضل زراعته في أصيص حتى لا يغزو الحوض.','ري متقارب، فهو محب للرطوبة.','سماد خفيف بعد القص.','قص الفروع الطرية باستمرار، وتجديد النبات عند تفرع سيقانه وقلة أوراقه.','الصدأ، المن، والعناكب.','تهوية، قص الأجزاء المصابة، وعدم ترك التربة تجف تمامًا.',Icons.spa),
  // أعشاب
  PlantInfo('النعناع','أعشاب عطرية وطبية','معمّر عشبي','عشب عطري سريع النمو، يزرع في أحواض وأصص.','ري متقارب منتظم دون تغريق.','سماد خفيف بعد كل قص.','يُقص عند اكتمال النمو وقبل الإزهار لرائحة أقوى.','الصدأ والمن والعناكب.','تهوية وقص المصاب، وتجديد الزراعة عند ضعف النمو.',Icons.spa),
  PlantInfo('الريحان','أعشاب عطرية وطبية','حولي صيفي','عشب عطري صيفي، أوراقه تستخدم طازجة ومجففة.','ري منتظم خفيف صباحًا.','سماد متوازن خفيف.','قطف القمم والأوراق باستمرار وقبل الإزهار.','البياض الزغبي والمن.','شمس وتهوية وري أرضي.',Icons.spa_outlined),
  PlantInfo('الزعتر','أعشاب عطرية وطبية','معمّر عشبي','عشب عطري يتحمل الجفاف والتربة الفقيرة نسبيًا.','ري متباعد، فزيادة الماء تضره.','تسميد خفيف جدًا عند الحاجة.','قص الأطراف الخضراء قبل الإزهار الكامل.','أعفان الجذور من زيادة الري.','تربة خفيفة سريعة الصرف وشمس كاملة.',Icons.eco_outlined),
  PlantInfo('الروزماري (إكليل الجبل)','أعشاب عطرية وطبية','شجيرة معمّرة','شجيرة عطرية تتحمل الجفاف بعد تأسيسها.','ري متباعد، وتجنب التغريق.','تسميد خفيف في الربيع.','قص الأطراف بانتظام للحفاظ على الشكل وتشجيع النمو.','البياض الدقيقي في الرطوبة والتهوية الضعيفة.','شمس وتهوية وصرف ممتاز.',Icons.grass_outlined),
  PlantInfo('الكمون','أعشاب عطرية وطبية','شتوي','محصول بذور عطرية شتوي، حساس لزيادة الرطوبة.','ري خفيف متباعد، وتجنب الري وقت الإزهار في الجو الرطب.','تسميد معتدل حسب التحليل.','يُحصد عند اصفرار النبات وقبل تناثر البذور.','الذبول والبياض الدقيقي والمن.','صرف جيد ودورة زراعية وبذور نظيفة.',Icons.grain),
  PlantInfo('الكزبرة','أعشاب عطرية وطبية','شتوي','تزرع للأوراق الخضراء أو للبذور الجافة.','ري خفيف منتظم.','سماد خفيف متوازن.','للأوراق تُحش خضراء، وللبذور تُترك حتى تجف النورات.','البياض الدقيقي والمن.','زراعة على دفعات وتهوية جيدة.',Icons.eco_outlined),
  PlantInfo('الشبت','أعشاب عطرية وطبية','شتوي وربيعي','عشب ورقي سريع، أوراقه وبذوره عطرية.','ري خفيف منتظم دون تغريق.','سماد خفيف.','يُحش أخضر قبل الإزهار، أو يُترك للبذور.','المن والبياض الدقيقي.','شمس جيدة وزراعة متتابعة على دفعات.',Icons.grass_outlined),
  PlantInfo('البقدونس','أعشاب عطرية وطبية','شتوي','خضار ورقي عطري بطيء الإنبات نسبيًا.','ري خفيف متقارب حتى الإنبات ثم بانتظام.','سماد خفيف بعد كل حشة.','حش الأوراق الخارجية أولًا وترك القلب للنمو.','تبقع الأوراق والمن.','بذور جيدة وتربة رطبة دون تغريق وتهوية.',Icons.local_florist_outlined),
  PlantInfo('حبة البركة','أعشاب عطرية وطبية','شتوي','محصول بذور شتوي، كبسولاته تحتوي البذور السوداء.','ري خفيف متباعد، وتقليله عند النضج.','تسميد معتدل حسب التحليل.','تُحصد عند اصفرار الكبسولات وقبل تفتحها.','الذبول وأعفان الجذور والمن.','صرف جيد ودورة زراعية وحصاد في الموعد.',Icons.grain),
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
}

String formatDate(String? value) {
  if (value == null || value.isEmpty) return '';
  final date = DateTime.tryParse(value);
  if (date == null) return value;
  return '${date.day}/${date.month}/${date.year}';
}

class SupabaseService {
  bool get isConfigured => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  Map<String, String> get _headers => {
        'apikey': supabaseAnonKey,
        'Content-Type': 'application/json',
      };

  Future<Map<String, dynamic>> signUp({
    required String name,
    required String phone,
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
    final response = await http.post(
      Uri.parse('$supabaseUrl/auth/v1/signup'),
      headers: _headers,
      body: jsonEncode({
        'phone': phone,
        'password': password,
        'data': {
          'full_name': name,
          'role': role,
          'governorate': governorate,
          'center': center,
          'village': village,
        },
      }),
    );
    final data = _decode(response);
    final user = data['user'] as Map<String, dynamic>?;
    final session = data['session'] as Map<String, dynamic>?;
    final token = session?['access_token'] as String?;
    if (user != null && token != null) {
      await _saveProfile(
        token: token,
        userId: user['id'] as String,
        name: name,
        phone: phone,
        role: role,
        governorate: governorate,
        center: center,
        village: village,
      );
    }
    return data;
  }

  Future<Map<String, dynamic>> signIn({
    required String phone,
    required String password,
  }) async {
    if (!isConfigured) {
      throw const FormatException(
          'خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
    }
    final response = await http.post(
      Uri.parse('$supabaseUrl/auth/v1/token?grant_type=password'),
      headers: _headers,
      body: jsonEncode({'phone': phone, 'password': password}),
    );
    return _decode(response);
  }

  Future<void> _saveProfile({
    required String token,
    required String userId,
    required String name,
    required String phone,
    required String role,
    required String governorate,
    required String center,
    required String village,
  }) async {
    final response = await http.post(
      Uri.parse('$supabaseUrl/rest/v1/profiles'),
      headers: {
        ..._headers,
        'Authorization': 'Bearer $token',
        'Prefer': 'resolution=merge-duplicates',
      },
      body: jsonEncode({
        'id': userId,
        'full_name': name,
        'phone': phone,
        'role': role,
        'governorate': governorate,
        'center': center,
        'village': village,
      }),
    );
    if (response.statusCode >= 400) {
      throw const FormatException(
          'تم إنشاء الحساب، لكن تعذر حفظ بيانات الملف الشخصي.');
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    final decoded = jsonDecode(response.body);
    final data =
        decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    if (response.statusCode >= 400) {
      final message =
          data['msg'] ?? data['message'] ?? data['error_description'];
      throw FormatException(
          message?.toString() ?? 'تعذر الاتصال بخدمة الحسابات.');
    }
    return data;
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int index = 0;

  void goTo(int value) => setState(() => index = value);

  void openCalculator() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const CalculatorPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(onNavigate: goTo, onCalculator: openCalculator),
      FarmPage(onScan: () => goTo(2), onCalculator: openCalculator),
      const ScanPage(),
      const AdvisorPage(),
      ProfilePage(onNavigate: goTo, onCalculator: openCalculator),
    ];
    final titles = ['حصاد', 'مزرعتي', 'فحص النبات', 'مستشار حصاد', 'حسابي'];
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [green, freshGreen]),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.eco, color: Colors.white),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titles[index],
                  style: const TextStyle(
                      fontSize: 21, fontWeight: FontWeight.w800),
                ),
                const Text(
                  'دليلك الزراعي الذكي',
                  style: TextStyle(fontSize: 12, color: muted, height: 1),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'التنبيهات',
            onPressed: () => _showMessage(
              context,
              'تنبيهات حصاد',
              'افحص رطوبة التربة قبل الري، وتابع حالة المحصول بعد موجات الحر أو الرياح.',
            ),
            icon: const Icon(Icons.notifications_none),
          ),
        ],
      ),
      body: IndexedStack(index: index, children: pages),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      // Hide the camera button on the advisor page and while the keyboard is
      // open so it never covers the question field.
      floatingActionButton: index == 3 ||
              MediaQuery.of(context).viewInsets.bottom > 0
          ? null
          : FloatingActionButton(
        onPressed: () => goTo(2),
        backgroundColor: green,
        foregroundColor: Colors.white,
        elevation: 5,
        shape:
            const CircleBorder(side: BorderSide(color: Colors.white, width: 4)),
        child: const Icon(Icons.camera_alt, size: 30),
      ),
      bottomNavigationBar: BottomAppBar(
        color: Colors.white,
        elevation: 10,
        notchMargin: 8,
        shape: const CircularNotchedRectangle(),
        child: SizedBox(
          height: 68,
          child: Row(
            children: [
              _NavItem(
                  icon: Icons.grid_view_rounded,
                  label: 'الرئيسية',
                  selected: index == 0,
                  onTap: () => goTo(0)),
              _NavItem(
                  icon: Icons.agriculture_outlined,
                  label: 'مزرعتي',
                  selected: index == 1,
                  onTap: () => goTo(1)),
              const Expanded(child: SizedBox()),
              _NavItem(
                  icon: Icons.chat_bubble_outline,
                  label: 'مستشار حصاد',
                  selected: index == 3,
                  onTap: () => goTo(3)),
              _NavItem(
                  icon: Icons.person_outline,
                  label: 'حسابي',
                  selected: index == 4,
                  onTap: () => goTo(4)),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = selected ? green : muted;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 25),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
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

  const SectionTitle(this.title, {super.key, this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style:
                  const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
          if (subtitle != null)
            Text(subtitle!, style: const TextStyle(color: muted, fontSize: 13)),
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

  @override
  Widget build(BuildContext context) {
    final crops = cropInfos.where((crop) {
      return query.isEmpty ||
          crop.name.contains(query) ||
          crop.category.contains(query);
    }).toList();
    final diseases = diseaseInfos.where((disease) {
      return query.isEmpty ||
          disease.name.contains(query) ||
          disease.crops.contains(query);
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _HeroCard(onScan: () => widget.onNavigate(2)),
        const SizedBox(height: 16),
        TextField(
          onChanged: (value) => setState(() => query = value.trim()),
          decoration: const InputDecoration(
            hintText: 'ابحث عن محصول أو مرض أو آفة',
            prefixIcon: Icon(Icons.search, color: green),
          ),
        ),
        const SizedBox(height: 24),
        const SectionTitle('أدوات حصاد',
            subtitle: 'كل ما يحتاجه المزارع في مكان واحد'),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: .82,
          children: [
            _ToolCard(
                icon: Icons.center_focus_strong,
                label: 'التعرف على النبات',
                color: freshGreen,
                onTap: () => widget.onNavigate(2)),
            _ToolCard(
                icon: Icons.menu_book_outlined,
                label: 'مكتبة النباتات',
                color: const Color(0xFFE53935),
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const LibraryPage()),
                    )),
            _ToolCard(
                icon: Icons.water_drop,
                label: 'حاسبة الري',
                color: const Color(0xFF1E88E5),
                onTap: widget.onCalculator),
            _ToolCard(
                icon: Icons.science_outlined,
                label: 'حاسبة التسميد',
                color: const Color(0xFF8E24AA),
                onTap: widget.onCalculator),
            _ToolCard(
                icon: Icons.support_agent,
                label: 'مستشار حصاد',
                color: const Color(0xFF00897B),
                onTap: () => widget.onNavigate(3)),
            _ToolCard(
                icon: Icons.event_note_outlined,
                label: 'سجلّي الزراعي',
                color: const Color(0xFFFB8C00),
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const FarmLogPage()),
                    )),
          ],
        ),
        const SizedBox(height: 26),
        const SectionTitle('محاصيل الموسم',
            subtitle: 'محاصيل المنيا الأساسية أولًا'),
        SizedBox(
          height: 190,
          child: crops.isEmpty
              ? const _EmptyCard(text: 'لا توجد محاصيل مطابقة للبحث.')
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: crops.length,
                  separatorBuilder: (_, index) => const SizedBox(width: 12),
                  itemBuilder: (context, i) => _CropCard(crop: crops[i]),
                ),
        ),
        const SizedBox(height: 26),
        const SectionTitle('مكتبة النباتات',
            subtitle: 'محاصيل وخضر وفواكه ونباتات زينة وأعشاب'),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final category in plantCategories)
              ActionChip(
                avatar: const Icon(Icons.eco_outlined, color: green, size: 18),
                label: Text(category),
                backgroundColor: const Color(0xFFEAF5EA),
                side: BorderSide.none,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                      builder: (_) =>
                          LibraryPage(initialCategory: category)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 26),
        const SectionTitle('أمراض وآفات شائعة',
            subtitle: 'تعرّف على العلامات الأولى قبل انتشار الإصابة'),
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
              childAspectRatio: .72,
            ),
            itemBuilder: (context, i) => _DiseaseCard(disease: diseases[i]),
          ),
        const SizedBox(height: 26),
        const SectionTitle('اقتراحات لك'),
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
    );
  }
}

class _HeroCard extends StatelessWidget {
  final VoidCallback onScan;

  const _HeroCard({required this.onScan});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [deepGreen, green, freshGreen],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(28),
      ),
      child: Stack(
        children: [
          const Positioned(
            left: -18,
            bottom: -28,
            child: Icon(Icons.grass, size: 150, color: Color(0x22FFFFFF)),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.location_on_outlined, color: warmGold, size: 19),
                  SizedBox(width: 5),
                  Text('المنيا',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                  Spacer(),
                  Icon(Icons.wb_sunny_outlined, color: warmGold),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                'اعرف نباتك،\nواحمِ محصولك',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 30,
                  height: 1.25,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'صوّر أي نبات: محصول أو خضار أو فاكهة أو نبات زينة، واعرف اسمه وحالته وطريقة العناية به.',
                style: TextStyle(color: Color(0xFFE8F5E9), height: 1.6),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onScan,
                style: FilledButton.styleFrom(
                  backgroundColor: warmGold,
                  foregroundColor: deepGreen,
                ),
                icon: const Icon(Icons.camera_alt),
                label: const Text('تعرف على النبات وافحصه'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ToolCard({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: const Color(0xFFE7EEE5)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 27,
                backgroundColor: color.withOpacity(.13),
                child: Icon(icon, color: color, size: 30),
              ),
              const SizedBox(height: 10),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                style:
                    const TextStyle(fontWeight: FontWeight.w800, height: 1.25),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CropCard extends StatelessWidget {
  final CropInfo crop;

  const _CropCard({required this.crop});

  @override
  Widget build(BuildContext context) {
    return InkWell(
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
      borderRadius: BorderRadius.circular(24),
      child: Container(
        width: 150,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: crop.colors),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Stack(
          children: [
            const Positioned(
              left: -22,
              top: -18,
              child:
                  CircleAvatar(radius: 48, backgroundColor: Color(0x22FFFFFF)),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(crop.icon, color: Colors.white, size: 54),
                const Spacer(),
                Text(
                  crop.name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(crop.season,
                    style: const TextStyle(color: Colors.white70)),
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

  @override
  Widget build(BuildContext context) {
    return InkWell(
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
      borderRadius: BorderRadius.circular(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: disease.colors),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Stack(
                children: [
                  const Positioned(
                    left: -15,
                    bottom: -22,
                    child: Icon(Icons.eco, size: 92, color: Color(0x2AFFFFFF)),
                  ),
                  Center(
                      child: Icon(disease.icon, color: Colors.white, size: 48)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            disease.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800, height: 1.25),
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
        contentPadding: const EdgeInsets.all(16),
        leading: CircleAvatar(
          radius: 28,
          backgroundColor: const Color(0xFFEAF5EA),
          child: Icon(icon, color: green, size: 29),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Text(body, style: const TextStyle(height: 1.55)),
        ),
        trailing: const Icon(Icons.arrow_back_ios_new, size: 17, color: green),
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
              borderRadius: BorderRadius.circular(28),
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
  final VoidCallback onScan;
  final VoidCallback onCalculator;

  const FarmPage({
    super.key,
    required this.onScan,
    required this.onCalculator,
  });

  @override
  State<FarmPage> createState() => _FarmPageState();
}

class _FarmPageState extends State<FarmPage> {
  int tab = 0;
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
        for (final task in tasks)
          Card(
            child: CheckboxListTile(
              value: false,
              onChanged: (_) async {
                final prefs = await SharedPreferences.getInstance();
                final updated = tasks.where((item) => item != task).toList();
                await prefs.setStringList('tasks', updated);
                await addHistoryEvent('task_done', 'إتمام مهمة', task);
                await _load();
              },
              title: Text(task),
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
    await prefs.setStringList(
        'farm_log_crops', crops.map(jsonEncode).toList());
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

  List<Map<String, dynamic>> _generateOps(
      PlantInfo plant, DateTime start) {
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
    ops.sort((a, b) =>
        (a['date'] as String).compareTo(b['date'] as String));
    return ops;
  }

  Future<void> _addCrop() async {
    final plant = plantLibrary.firstWhere((p) => p.name == selectedPlant);
    final crop = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'plant': plant.name,
      'category': plant.category,
      'area': areaController.text.trim().isEmpty
          ? '1'
          : areaController.text.trim(),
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
                      style: TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w900)),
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
                          child: Text('${plant.name} — ${plant.category}'),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => selectedPlant = value);
                      }
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: areaController,
                          keyboardType: TextInputType.number,
                          decoration:
                              const InputDecoration(labelText: 'المساحة'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: unit,
                          decoration:
                              const InputDecoration(labelText: 'الوحدة'),
                          items: const [
                            DropdownMenuItem(
                                value: 'فدان', child: Text('فدان')),
                            DropdownMenuItem(
                                value: 'قيراط', child: Text('قيراط')),
                            DropdownMenuItem(
                                value: 'متر مربع', child: Text('متر مربع')),
                            DropdownMenuItem(
                                value: 'أصيص', child: Text('أصيص')),
                          ],
                          onChanged: (value) {
                            if (value != null) setState(() => unit = value);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: plantingDate,
                        firstDate:
                            DateTime.now().subtract(const Duration(days: 730)),
                        lastDate:
                            DateTime.now().add(const Duration(days: 365)),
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
                  title: Text('${crop['plant']} — ${crop['area']} ${crop['unit']}',
                      style: const TextStyle(fontWeight: FontWeight.w900)),
                  subtitle: Text(
                      '${crop['category']} • زراعة ${formatDate(crop['plantingDate']?.toString())} • ${_opsOf(crop).where((e) => e['done'] != true).length} عملية متبقية'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              final matches = plantLibrary
                                  .where((p) => p.name == crop['plant'])
                                  .toList();
                              if (matches.isNotEmpty) {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                      builder: (_) =>
                                          PlantDetailPage(plant: matches.first)),
                                );
                              }
                            },
                            icon: const Icon(Icons.menu_book_outlined),
                            label: const Text('بطاقة المكتبة'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () => _addCustomOp(crop),
                            icon: const Icon(Icons.add_task),
                            label: const Text('عملية'),
                          ),
                          const Spacer(),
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

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null) category = widget.initialCategory!;
  }

  @override
  Widget build(BuildContext context) {
    final plants = plantLibrary.where((plant) {
      final inCategory = category == 'الكل' || plant.category == category;
      final inQuery = query.isEmpty ||
          plant.name.contains(query) ||
          plant.category.contains(query) ||
          plant.problems.contains(query);
      return inCategory && inQuery;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('مكتبة النباتات')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          const SectionTitle(
            'كل أنواع النباتات في مكان واحد',
            subtitle:
                'محاصيل حقلية وخضر وفواكه ونباتات زينة وأعشاب — بيانات إرشادية عامة تختلف حسب التربة والصنف والطقس',
          ),
          TextField(
            onChanged: (value) => setState(() => query = value.trim()),
            decoration: const InputDecoration(
              hintText: 'ابحث باسم النبات أو المرض أو الآفة',
              prefixIcon: Icon(Icons.search, color: green),
            ),
          ),
          const SizedBox(height: 14),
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
                text: 'لا توجد نباتات مطابقة. جرّب كلمة بحث أخرى أو فئة مختلفة.')
          else
            for (final plant in plants) ...[
              Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: const Color(0xFFEAF5EA),
                    child: Icon(plant.icon, color: green),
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
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                    builder: (_) => FarmLogPage(initialPlant: plant.name)),
              ),
              icon: const Icon(Icons.event_note_outlined),
              label: const Text('أضف إلى سجلّي الزراعي وولّد مواعيد عملياته'),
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


class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanState();
}

class _ScanState extends State<ScanPage> {
  File? image;
  bool loading = false;
  Map<String, dynamic>? result;
  String? error;
  List<String> history = [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => history = prefs.getStringList('scans') ?? []);
  }

  Future<void> _pick(ImageSource source) async {
    final picked = await ImagePicker().pickImage(
      source: source,
      imageQuality: 82,
      maxWidth: 1600,
    );
    if (picked != null && mounted) {
      setState(() {
        image = File(picked.path);
        result = null;
        error = null;
      });
    }
  }

  Future<void> _scan() async {
    if (image == null) return;
    if (geminiKey.isEmpty) {
      setState(() {
        error =
            'مفتاح Gemini غير مضبوط في هذه النسخة. يلزم بناؤها بالمفتاح أو ربطها بخادم وسيط آمن قبل النشر.';
      });
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final bytes = await image!.readAsBytes();
      final mime = image!.path.toLowerCase().endsWith('.png')
          ? 'image/png'
          : 'image/jpeg';
      const prompt =
          'أنت خبير نباتات ومهندس زراعي يعرف نباتات مصر والمنطقة العربية. مهمتك الأولى التعرف على النبات نفسه من الصورة حتى لو كان سليمًا تمامًا، وليس البحث عن مرض فقط. يشمل التعرف: المحاصيل الحقلية، والخضر، والفواكه وأشجار الفاكهة، ونباتات الزينة الداخلية والخارجية، والأعشاب العطرية والطبية، سواء ظهر النبات كاملًا أو ورقة أو زهرة أو ثمرة أو جذر منه. حلل الصورة وأعد JSON فقط بالمفاتيح التالية وكل القيم بالعربية البسيطة: is_plant هل الصورة لنبات أم لا (true أو false)، plant_name اسم النبات أو المحصول بالعربي، plant_type نوعه: محصول حقلي أو خضر أو فاكهة أو نبات زينة أو أعشاب عطرية وطبية أو غير ذلك، growth_stage مرحلة النمو الظاهرة إن أمكن (إنبات أو نمو خضري أو إزهار أو إثمار أو نضج أو غير واضحة)، health_status الحالة الصحية العامة (سليم أو مصاب أو مجهد أو غير واضحة)، disease اسم المرض أو الآفة إن وجدت أو لا توجد إصابة ظاهرة، severity درجة الخطورة أو لا توجد، confidence درجة الثقة في التعرف كنسبة مئوية، care طريقة العناية بالنبات من ري وإضاءة وتسميد بشكل عام دون جرعات محددة، treatment العلاج المقترح الآمن عند وجود إصابة دون جرعات مبيدات محددة أو لا يحتاج علاجًا، prevention نصائح الوقاية، notes ملحوظة قصيرة إن كانت الصورة غير واضحة أو تحتاج صورة أقرب للورقة أو الزهرة أو الثمرة. إن لم تكن الصورة نباتًا فاجعل is_plant تساوي false واذكر ذلك في plant_name وnotes بوضوح. لا تخترع اسمًا مؤكدًا عند الشك، واذكر أقرب احتمال مع خفض نسبة الثقة.';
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
      final cleanText =
          text.replaceAll('```json', '').replaceAll('```', '').trim();
      final parsed = jsonDecode(cleanText) as Map<String, dynamic>;
      final prefs = await SharedPreferences.getInstance();
      final plantName =
          (parsed['plant_name'] ?? parsed['crop'] ?? 'نبات').toString();
      final item =
          '${DateTime.now().toIso8601String()} | $plantName | ${parsed['health_status'] ?? ''} | ${parsed['disease'] ?? ''}';
      history = [item, ...history].take(10).toList();
      await prefs.setStringList('scans', history);
      await addHistoryEvent(
        'scan',
        'تعرف وفحص $plantName',
        '${parsed['plant_type'] ?? ''} — ${parsed['health_status'] ?? ''} — ${parsed['disease'] ?? ''}',
      );
      if (mounted) setState(() => result = parsed);
    } on GeminiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() =>
            error = 'تعذر إتمام الفحص. تأكد من الإنترنت ثم حاول مرة أخرى.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        const SectionTitle(
          'صوّر النبات للتعرف عليه وفحصه',
          subtitle:
              'محاصيل وخضر وفواكه ونباتات زينة وأعشاب — النبات كاملًا أو الورقة أو الزهرة أو الثمرة',
        ),
        Container(
          height: 320,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFFEAF5EA), Color(0xFFFFF4D6)],
            ),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: green.withOpacity(.18)),
          ),
          child: image == null
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircleAvatar(
                        radius: 48,
                        backgroundColor: Colors.white,
                        child: Icon(Icons.eco, size: 54, color: green),
                      ),
                      SizedBox(height: 14),
                      Text(
                        'صوّر النبات أو الورقة أو الزهرة أو الثمرة بوضوح\nوتجنب الظل والاهتزاز',
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(fontWeight: FontWeight.bold, height: 1.6),
                      ),
                    ],
                  ),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: Image.file(image!, fit: BoxFit.cover),
                ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => _pick(ImageSource.camera),
                icon: const Icon(Icons.camera_alt),
                label: const Text('التقاط صورة'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _pick(ImageSource.gallery),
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
              : const Icon(Icons.search),
          label: Text(loading ? 'جارٍ التعرف والفحص...' : 'تعرف على النبات وافحصه'),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Card(
              color: const Color(0xFFFFF1F1),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(error!,
                    style: const TextStyle(color: Color(0xFF9B2226))),
              ),
            ),
          ),
        if (result != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'النبات: ${result!['plant_name'] ?? result!['crop'] ?? '-'}',
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: green),
                  ),
                  const SizedBox(height: 8),
                  _ResultLine('نوع النبات', '${result!['plant_type'] ?? '-'}'),
                  _ResultLine(
                      'مرحلة النمو', '${result!['growth_stage'] ?? '-'}'),
                  _ResultLine(
                      'الحالة الصحية', '${result!['health_status'] ?? '-'}'),
                  _ResultLine('المرض أو الآفة', '${result!['disease'] ?? '-'}'),
                  _ResultLine('درجة الخطورة', '${result!['severity'] ?? '-'}'),
                  _ResultLine(
                      'درجة الثقة في التعرف', '${result!['confidence'] ?? '-'}'),
                  const Divider(height: 28),
                  _ResultLine('العناية بالنبات', '${result!['care'] ?? '-'}'),
                  _ResultLine(
                      'العلاج المقترح', '${result!['treatment'] ?? '-'}'),
                  _ResultLine(
                      'نصائح الوقاية', '${result!['prevention'] ?? '-'}'),
                  if ((result!['notes'] ?? '').toString().trim().isNotEmpty)
                    _ResultLine('ملحوظة', '${result!['notes']}'),
                  const SizedBox(height: 8),
                  const Text(
                    'التعرف والتشخيص استرشاديان، أكّدهما مع مهندس زراعي قبل الرش أو تغيير العناية.',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (history.isNotEmpty) ...[
          const SizedBox(height: 22),
          const SectionTitle('آخر الفحوصات',
              subtitle: 'محفوظة على الجهاز وتعمل دون إنترنت'),
          for (final item in history)
            Card(
              child: ListTile(
                leading: const Icon(Icons.history, color: gold),
                title: Text(item),
              ),
            ),
        ],
      ],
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
                style: const TextStyle(fontWeight: FontWeight.w800)),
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
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => saved = prefs.getStringList('schedules') ?? []);
  }

  Future<void> _calc() async {
    var feddan = double.tryParse(area.text) ?? 0;
    if (unit == 'قيراط') feddan /= 24;
    if (unit == 'هكتار') feddan *= 2.381;
    final ageDays = int.tryParse(age.text) ?? 0;
    final ratio = crop.days == 0 ? 0 : ageDays / crop.days;
    final growth = ratio < .2
        ? .65
        : ratio < .7
            ? 1.0
            : ratio < .9
                ? .85
                : .55;
    final soilWater = soil == 'رملية'
        ? 1.2
        : soil == 'طينية'
            ? .85
            : 1.0;
    final soilFert = soil == 'رملية'
        ? 1.15
        : soil == 'طينية'
            ? .95
            : 1.0;
    final irrigationFactor = irrigation == 'تنقيط'
        ? .7
        : irrigation == 'رش'
            ? .85
            : 1.15;
    final weeks = (crop.days / 7).ceil();
    final weeklyWater =
        crop.water * feddan * soilWater * irrigationFactor * growth;
    rows = [
      for (int week = 1; week <= 4; week++)
        [
          'الأسبوع $week',
          '${weeklyWater.toStringAsFixed(0)} م³',
          (crop.n * soilFert / weeks).toStringAsFixed(1),
          (crop.p * soilFert / weeks).toStringAsFixed(1),
          (crop.k * soilFert / weeks).toStringAsFixed(1),
        ],
    ];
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
      appBar: AppBar(title: const Text('حاسبة الري والتسميد')),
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
                          keyboardType: TextInputType.number,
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
          if (rows.isNotEmpty) ...[
            const SizedBox(height: 16),
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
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
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text(
                'أرقام استرشادية تحتاج معايرة حسب المحافظة والصنف والطقس وتحليل التربة وطريقة الري.',
                style: TextStyle(color: muted, height: 1.6),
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
  const AdvisorPage({super.key});

  @override
  State<AdvisorPage> createState() => _AdvisorState();
}

class _AdvisorState extends State<AdvisorPage> {
  final question = TextEditingController();
  bool loading = false;
  List<Map<String, String>> messages = [
    {
      'role': 'advisor',
      'text':
          'أهلًا بك في مستشار حصاد. اسألني عن الزراعة أو الري أو التسميد أو إصابة في محصولك.',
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
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList('advisor_messages') ?? [];
    if (saved.isEmpty || !mounted) return;
    setState(() {
      messages = saved.map((raw) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        return {
          'role': decoded['role']?.toString() ?? 'advisor',
          'text': decoded['text']?.toString() ?? '',
        };
      }).toList();
    });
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
    if (geminiKey.isEmpty) {
      setState(() {
        messages = [
          ...messages,
          {
            'role': 'advisor',
            'text': 'مفتاح Gemini غير مضبوط في هذه النسخة بعد.',
          },
        ];
        loading = false;
      });
      await _save();
      return;
    }
    try {
      final answer = await geminiGenerate({
        'system_instruction': {
          'parts': [
            {
              'text':
                  'أنت مستشار زراعي مصري. أجب بالعربية البسيطة، بلا جرعات مبيدات محددة، ونبّه لمراجعة مهندس زراعي عند الخطر.',
            },
          ],
        },
        'contents': [
          {
            'parts': [
              {'text': text},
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
      await addHistoryEvent('advisor', 'سؤال لمستشار حصاد', text);
    } on GeminiException catch (e) {
      if (mounted) {
        setState(() {
          messages = [
            ...messages,
            {'role': 'advisor', 'text': e.message}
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
              'text':
                  'تعذر الاتصال بالمستشار الآن. تأكد من الإنترنت وحاول مرة أخرى.'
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
                          'مستشار حصاد',
                          style: TextStyle(
                              fontSize: 21, fontWeight: FontWeight.w900),
                        ),
                        Text(
                          'إرشاد زراعي بالذكاء الاصطناعي بالعربية',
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
        SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            children: [
              for (final preset in [
                'متى أروي بنجر السكر؟',
                'علامات نقص النيتروجين؟',
                'كيف أحمي الطماطم من الندوة؟',
              ])
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ActionChip(
                    label: Text(preset),
                    onPressed: () => ask(preset),
                  ),
                ),
            ],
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
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 330),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: farmer ? green : Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: farmer
                        ? null
                        : Border.all(color: const Color(0xFFE7EEE5)),
                  ),
                  child: Text(
                    message['text'] ?? '',
                    style: TextStyle(
                      color: farmer ? Colors.white : ink,
                      height: 1.65,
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
              FilledButton(
                onPressed: loading ? null : () => ask(),
                child: const Text('اسأل'),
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
  final VoidCallback onCalculator;

  const ProfilePage({
    super.key,
    required this.onNavigate,
    required this.onCalculator,
  });

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  String name = '';
  String phone = '';
  bool notifications = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      name = prefs.getString('profile_name') ?? '';
      phone = prefs.getString('profile_phone') ?? '';
      notifications = prefs.getBool('notifications') ?? true;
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
                        phone.isEmpty
                            ? 'سجّل برقم الموبايل لحفظ مزرعتك وسجلّك'
                            : phone,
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
                onTap: () => widget.onNavigate(1),
              ),
              _SettingsTile(
                icon: Icons.water_drop_outlined,
                title: 'حاسبة الري والتسميد',
                subtitle: 'جدول أسبوعي للماء وNPK',
                onTap: widget.onCalculator,
              ),
              SwitchListTile(
                value: notifications,
                onChanged: (value) async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setBool('notifications', value);
                  if (mounted) setState(() => notifications = value);
                },
                secondary: const Icon(Icons.notifications_none, color: green),
                title: const Text('التنبيهات'),
                subtitle: const Text('تنبيهات الري والمهام داخل التطبيق'),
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
                subtitle: 'بياناتك لا تُشارك دون إذنك',
                onTap: () => _showMessage(
                  context,
                  'الخصوصية',
                  'قبل النشر على Google Play ستتوفر سياسة خصوصية عربية وطريقة واضحة لحذف الحساب والبيانات. في هذه النسخة التجريبية يمكنك حذف البيانات المحلية من الزر أسفل الصفحة.',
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
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: () async {
            final prefs = await SharedPreferences.getInstance();
            await prefs.clear();
            await _load();
            if (context.mounted) {
              _showMessage(
                  context, 'تم الحذف', 'حُذفت البيانات المحلية من هذا الجهاز.');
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
    phone.dispose();
    password.dispose();
    governorate.dispose();
    center.dispose();
    village.dispose();
    super.dispose();
  }

  String get normalizedPhone {
    var value = phone.text.replaceAll(RegExp(r'[^0-9+]'), '');
    if (value.startsWith('0')) value = '+2$value';
    if (!value.startsWith('+')) value = '+$value';
    return value;
  }

  Future<void> _submit() async {
    if (!formKey.currentState!.validate()) return;
    final service = SupabaseService();
    if (!service.isConfigured) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profile_name', name.text.trim());
      await prefs.setString('profile_phone', normalizedPhone);
      if (!mounted) return;
      setState(() {
        message =
            'حُفظ الاسم ورقم الموبايل على هذا الجهاز فقط. الحساب السحابي لن يعمل قبل تشغيل جداول Supabase وإضافة المفتاح العام عند بناء التطبيق.';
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
              phone: normalizedPhone,
              password: password.text,
              role: role,
              governorate: governorate.text.trim(),
              center: center.text.trim(),
              village: village.text.trim(),
            )
          : await service.signIn(
              phone: normalizedPhone,
              password: password.text,
            );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profile_name', name.text.trim());
      await prefs.setString('profile_phone', normalizedPhone);
      final user = data['user'] as Map<String, dynamic>?;
      if (user?['id'] != null) {
        await prefs.setString('profile_id', user!['id'].toString());
      }
      await addHistoryEvent(
        'account',
        signup ? 'إنشاء حساب' : 'تسجيل دخول',
        normalizedPhone,
      );
      if (!mounted) return;
      setState(() => message =
          signup ? 'تم إنشاء الحساب بنجاح.' : 'تم تسجيل الدخول بنجاح.');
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
              borderRadius: BorderRadius.circular(28),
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
                  'سجّل برقم الموبايل وكلمة مرور، وارجع لفحوصاتك ومهامك وجداول الري في أي وقت.',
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
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'رقم الموبايل',
                    hintText: '01000000000',
                    prefixIcon: Icon(Icons.phone_outlined),
                  ),
                  validator: (value) {
                    final digits = (value ?? '').replaceAll(RegExp(r'\D'), '');
                    return digits.length < 10 ? 'اكتب رقم موبايل صحيحًا' : null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: password,
                  obscureText: true,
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
                        : const Icon(Icons.arrow_forward),
                    label: Text(signup ? 'إنشاء الحساب' : 'تسجيل الدخول'),
                  ),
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

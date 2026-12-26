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
const geminiModel = 'gemini-3.5-flash-lite';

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
  CropInfo('قصب السكر', 'محاصيل سكرية', 'محصول معمّر', 'متابعة الري والتسميد والحصاد والتوريد في جنوب المنيا.', Icons.grass, [Color(0xFF1B5E20), Color(0xFF66BB6A)]),
  CropInfo('بنجر السكر', 'محاصيل سكرية', 'شتوي', 'الزراعة والري والتسميد وموعد التقليع والتوريد.', Icons.eco, [Color(0xFF6A1B4D), Color(0xFFAD4778)]),
  CropInfo('القمح', 'حبوب', 'شتوي', 'مواعيد الزراعة والريات والتسميد والحصاد.', Icons.agriculture, [Color(0xFFB7791F), Color(0xFFF2C94C)]),
  CropInfo('الذرة', 'حبوب', 'صيفي', 'الخدمة والري والتسميد ومكافحة الآفات.', Icons.spa, [Color(0xFF2E7D32), Color(0xFFF9A825)]),
  CropInfo('البرسيم', 'أعلاف', 'شتوي', 'الحشات والري والتسميد وإنتاج التقاوي.', Icons.local_florist, [Color(0xFF00796B), Color(0xFF4DB6AC)]),
  CropInfo('البصل', 'خضروات', 'شتوي', 'الشتل والري والتسميد وعلاج الأعفان.', Icons.circle_outlined, [Color(0xFF7B4B2A), Color(0xFFD7A86E)]),
  CropInfo('الثوم', 'خضروات', 'شتوي', 'التقاوي والري والتسميد وموعد القلع.', Icons.spa_outlined, [Color(0xFF8E7CC3), Color(0xFFD9D2E9)]),
  CropInfo('الطماطم', 'خضروات', 'عروات متعددة', 'الشتل والري والتسميد والأمراض الشائعة.', Icons.local_pizza_outlined, [Color(0xFFB71C1C), Color(0xFFEF5350)]),
  CropInfo('البطاطس', 'خضروات', 'شتوي وصيفي', 'التقاوي والري والتسميد والندوة المتأخرة.', Icons.egg_outlined, [Color(0xFF8D6E63), Color(0xFFD7CCC8)]),
  CropInfo('الموالح', 'فاكهة', 'معمّرة', 'التقليم والري والتسميد والآفات.', Icons.brightness_5_outlined, [Color(0xFFEF6C00), Color(0xFFFFB74D)]),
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
  DiseaseInfo('البياض الدقيقي', 'الطماطم والعنب والقرعيات', 'مسحوق أبيض على سطح الورقة مع اصفرار وضعف النمو.', 'التهوية، تجنب البلل الزائد، وإزالة الأوراق شديدة الإصابة.', Icons.cloud_outlined, [Color(0xFF546E7A), Color(0xFFB0BEC5)]),
  DiseaseInfo('البياض الزغبي', 'البصل والعنب والقرعيات', 'بقع صفراء أعلى الورقة ونمو زغبي أسفلها.', 'تقليل الرطوبة، الري في الصباح، وتباعد النباتات.', Icons.water_drop_outlined, [Color(0xFF1565C0), Color(0xFF64B5F6)]),
  DiseaseInfo('الندوة المتأخرة', 'البطاطس والطماطم', 'بقع مائية داكنة سريعة الانتشار في الجو الرطب.', 'تقاوي سليمة، صرف جيد، وفحص الحقل بعد المطر أو الندى.', Icons.thunderstorm_outlined, [Color(0xFF37474F), Color(0xFF78909C)]),
  DiseaseInfo('الأنثراكنوز', 'المانجو والفاصوليا والقرعيات', 'بقع غائرة داكنة على الأوراق والثمار.', 'نظافة الحقل، تقليم الأجزاء المصابة، وتجنب الري العلوي.', Icons.bug_report_outlined, [Color(0xFF6D4C41), Color(0xFFA1887F)]),
  DiseaseInfo('العفن الرمادي', 'العنب والفراولة والطماطم', 'عفن رمادي قطني على الثمار والأزهار.', 'التهوية، خفض الرطوبة، وإزالة الثمار المصابة.', Icons.grain, [Color(0xFF616161), Color(0xFFBDBDBD)]),
  DiseaseInfo('العناكب الحمراء', 'القطن والخضروات والفاكهة', 'نقط صفراء وخيوط دقيقة أسفل الورقة.', 'فحص ظهر الورقة، تقليل الإجهاد، والحفاظ على الأعداء الحيوية.', Icons.pest_control_outlined, [Color(0xFFAD1457), Color(0xFFF06292)]),
];

Future<void> addHistoryEvent(String type, String title, String description) async {
  final prefs = await SharedPreferences.getInstance();
  final events = prefs.getStringList('history_events') ?? [];
  final item = jsonEncode({
    'type': type,
    'title': title,
    'description': description,
    'date': DateTime.now().toIso8601String(),
  });
  await prefs.setStringList('history_events', [item, ...events].take(100).toList());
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
      throw const FormatException('خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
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
      throw const FormatException('خدمة الحسابات غير مفعّلة بعد في هذه النسخة.');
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
      throw const FormatException('تم إنشاء الحساب، لكن تعذر حفظ بيانات الملف الشخصي.');
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    final decoded = jsonDecode(response.body);
    final data = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    if (response.statusCode >= 400) {
      final message = data['msg'] ?? data['message'] ?? data['error_description'];
      throw FormatException(message?.toString() ?? 'تعذر الاتصال بخدمة الحسابات.');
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
                  style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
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
      floatingActionButton: FloatingActionButton(
        onPressed: () => goTo(2),
        backgroundColor: green,
        foregroundColor: Colors.white,
        elevation: 5,
        shape: const CircleBorder(side: BorderSide(color: Colors.white, width: 4)),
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
              _NavItem(icon: Icons.grid_view_rounded, label: 'الرئيسية', selected: index == 0, onTap: () => goTo(0)),
              _NavItem(icon: Icons.agriculture_outlined, label: 'مزرعتي', selected: index == 1, onTap: () => goTo(1)),
              const Expanded(child: SizedBox()),
              _NavItem(icon: Icons.chat_bubble_outline, label: 'مستشار حصاد', selected: index == 3, onTap: () => goTo(3)),
              _NavItem(icon: Icons.person_outline, label: 'حسابي', selected: index == 4, onTap: () => goTo(4)),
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
          Text(title, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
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
      return query.isEmpty || crop.name.contains(query) || crop.category.contains(query);
    }).toList();
    final diseases = diseaseInfos.where((disease) {
      return query.isEmpty || disease.name.contains(query) || disease.crops.contains(query);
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
        const SectionTitle('أدوات حصاد', subtitle: 'كل ما يحتاجه المزارع في مكان واحد'),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: .82,
          children: [
            _ToolCard(icon: Icons.center_focus_strong, label: 'التعرف على النبات', color: freshGreen, onTap: () => widget.onNavigate(2)),
            _ToolCard(icon: Icons.favorite, label: 'تشخيص الأمراض', color: const Color(0xFFE53935), onTap: () => widget.onNavigate(2)),
            _ToolCard(icon: Icons.water_drop, label: 'حاسبة الري', color: const Color(0xFF1E88E5), onTap: widget.onCalculator),
            _ToolCard(icon: Icons.science_outlined, label: 'حاسبة التسميد', color: const Color(0xFF8E24AA), onTap: widget.onCalculator),
            _ToolCard(icon: Icons.support_agent, label: 'مستشار حصاد', color: const Color(0xFF00897B), onTap: () => widget.onNavigate(3)),
            _ToolCard(icon: Icons.history, label: 'سجلّي الزراعي', color: const Color(0xFFFB8C00), onTap: () => widget.onNavigate(1)),
          ],
        ),
        const SizedBox(height: 26),
        const SectionTitle('محاصيل الموسم', subtitle: 'محاصيل المنيا الأساسية أولًا'),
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
        const SectionTitle('تصفح حسب الفئة'),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final category in ['محاصيل سكرية', 'حبوب', 'خضروات', 'أعلاف', 'فاكهة'])
              ActionChip(
                avatar: const Icon(Icons.eco_outlined, color: green, size: 18),
                label: Text(category),
                backgroundColor: const Color(0xFFEAF5EA),
                side: BorderSide.none,
                onPressed: () => setState(() => query = category),
              ),
          ],
        ),
        const SizedBox(height: 26),
        const SectionTitle('أمراض وآفات شائعة', subtitle: 'تعرّف على العلامات الأولى قبل انتشار الإصابة'),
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
          body: 'قرّب الكاميرا من الورقة، وصوّر وجهها وظهرها في إضاءة طبيعية دون ظل قوي.',
          icon: Icons.photo_camera_outlined,
          onTap: () => widget.onNavigate(2),
        ),
        const SizedBox(height: 12),
        _SuggestionCard(
          title: 'راجع الري قبل التسميد',
          body: 'لا تضف السماد على تربة جافة جدًا أو مشبعة بالماء، وراجع احتياج المحصول ومرحلة النمو.',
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
                  Text('المنيا', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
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
                'صوّر الورقة أو الثمرة أو الجزء المصاب، واحصل على تشخيص استرشادي وخطوات آمنة.',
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
                label: const Text('ابدأ فحص النبات'),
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
                style: const TextStyle(fontWeight: FontWeight.w800, height: 1.25),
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
              child: CircleAvatar(radius: 48, backgroundColor: Color(0x22FFFFFF)),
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
                Text(crop.season, style: const TextStyle(color: Colors.white70)),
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
            body: 'العلامات:\n${disease.signs}\n\nالوقاية:\n${disease.prevention}\n\nالتشخيص من الصورة استرشادي، أكّده مع مهندس زراعي قبل الرش.',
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
                  Center(child: Icon(disease.icon, color: Colors.white, size: 48)),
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
          Text(title, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
          Text(subtitle, style: const TextStyle(color: green, fontWeight: FontWeight.bold)),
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
              ButtonSegment(value: 0, icon: Icon(Icons.agriculture), label: Text('مزرعتي')),
              ButtonSegment(value: 1, icon: Icon(Icons.task_alt), label: Text('المهام')),
              ButtonSegment(value: 2, icon: Icon(Icons.history), label: Text('السجل')),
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
          body: 'أضف أول مزرعة أو محصول، وتابع الري والتسميد والفحص والحصاد من مكان واحد.',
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
              title: Text(farm, style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: const Text('محفوظ على هذا الجهاز حتى تفعيل الحساب السحابي'),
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
        subtitle: 'فحوصات وجداول ومهام محفوظة على الجهاز، وتُربط بالحساب بعد تفعيل Supabase',
      ),
      if (events.isEmpty && scans.isEmpty && schedules.isEmpty)
        const _EmptyCard(text: 'لا يوجد تاريخ محفوظ بعد. ابدأ بفحص نبات أو حساب جدول ري.'),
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
            Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
            const SizedBox(height: 7),
            Text(body, textAlign: TextAlign.center, style: const TextStyle(color: muted, height: 1.6)),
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
        error = 'مفتاح Gemini غير مضبوط في هذه النسخة. يلزم بناؤها بالمفتاح أو ربطها بخادم وسيط آمن قبل النشر.';
      });
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final bytes = await image!.readAsBytes();
      final mime = image!.path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$geminiModel:generateContent',
      );
      const prompt = 'أنت مهندس زراعي خبير في المحاصيل المصرية والعربية. حلل صورة النبات وأعد JSON فقط بالمفاتيح: crop اسم المحصول، disease اسم المرض أو الآفة أو سليم، severity درجة الخطورة، treatment العلاج المقترح الآمن دون جرعات مبيدات محددة، prevention نصائح الوقاية، confidence نسبة الثقة. إن لم تكن الصورة نباتًا فاذكر ذلك بوضوح.';
      final response = await http.post(
        uri,
        headers: {'Content-Type': 'application/json', 'x-goog-api-key': geminiKey.trim()},
        body: jsonEncode({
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
        }),
      );
      final text = geminiText(response);
      final cleanText = text.replaceAll('```json', '').replaceAll('```', '').trim();
      final parsed = jsonDecode(cleanText) as Map<String, dynamic>;
      final prefs = await SharedPreferences.getInstance();
      final item = '${DateTime.now().toIso8601String()} | ${parsed['crop']} | ${parsed['disease']} | ${parsed['severity']}';
      history = [item, ...history].take(10).toList();
      await prefs.setStringList('scans', history);
      await addHistoryEvent(
        'scan',
        'فحص ${parsed['crop'] ?? 'نبات'}',
        '${parsed['disease'] ?? ''} — ${parsed['severity'] ?? ''}',
      );
      if (mounted) setState(() => result = parsed);
    } on GeminiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'تعذر إتمام الفحص. تأكد من الإنترنت ثم حاول مرة أخرى.');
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
          'صوّر النبات بوضوح',
          subtitle: 'الورقة أو الثمرة أو أي جزء واضح تظهر عليه الإصابة',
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
                        'قرّب الكاميرا من موضع الإصابة\nوتجنب الظل والاهتزاز',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontWeight: FontWeight.bold, height: 1.6),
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
          style: FilledButton.styleFrom(backgroundColor: gold, foregroundColor: deepGreen),
          icon: loading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.search),
          label: Text(loading ? 'جارٍ الفحص...' : 'بدء الفحص'),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Card(
              color: const Color(0xFFFFF1F1),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(error!, style: const TextStyle(color: Color(0xFF9B2226))),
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
                    'المحصول: ${result!['crop'] ?? '-'}',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: green),
                  ),
                  const SizedBox(height: 8),
                  _ResultLine('المرض أو الآفة', '${result!['disease'] ?? '-'}'),
                  _ResultLine('درجة الخطورة', '${result!['severity'] ?? '-'}'),
                  _ResultLine('نسبة الثقة', '${result!['confidence'] ?? '-'}'),
                  const Divider(height: 28),
                  _ResultLine('العلاج المقترح', '${result!['treatment'] ?? '-'}'),
                  _ResultLine('نصائح الوقاية', '${result!['prevention'] ?? '-'}'),
                  const SizedBox(height: 8),
                  const Text(
                    'التشخيص استرشادي، أكّده مع مهندس زراعي قبل الرش.',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (history.isNotEmpty) ...[
          const SizedBox(height: 22),
          const SectionTitle('آخر الفحوصات', subtitle: 'محفوظة على الجهاز وتعمل دون إنترنت'),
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
            TextSpan(text: '$label: ', style: const TextStyle(fontWeight: FontWeight.w800)),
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
    final growth = ratio < .2 ? .65 : ratio < .7 ? 1.0 : ratio < .9 ? .85 : .55;
    final soilWater = soil == 'رملية' ? 1.2 : soil == 'طينية' ? .85 : 1.0;
    final soilFert = soil == 'رملية' ? 1.15 : soil == 'طينية' ? .95 : 1.0;
    final irrigationFactor = irrigation == 'تنقيط' ? .7 : irrigation == 'رش' ? .85 : 1.15;
    final weeks = (crop.days / 7).ceil();
    final weeklyWater = crop.water * feddan * soilWater * irrigationFactor * growth;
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
    final summary = '${crop.name} | ${feddan.toStringAsFixed(2)} فدان | $soil | $irrigation | ماء أسبوعي ${weeklyWater.toStringAsFixed(0)} م³';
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
            subtitle: 'جدول أسبوعي استرشادي للماء والنيتروجين والفوسفور والبوتاسيوم',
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
                          decoration: const InputDecoration(labelText: 'مساحة الأرض'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: unit,
                          decoration: const InputDecoration(labelText: 'الوحدة'),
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
                    decoration: const InputDecoration(labelText: 'عمر النبات بالأيام'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: soil,
                          decoration: const InputDecoration(labelText: 'نوع التربة'),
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
                          decoration: const InputDecoration(labelText: 'نظام الري'),
                          items: [
                            for (final item in ['غمر', 'تنقيط', 'رش'])
                              DropdownMenuItem(value: item, child: Text(item)),
                          ],
                          onChanged: (value) => setState(() => irrigation = value!),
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
                      DataRow(cells: [for (final cell in row) DataCell(Text(cell))]),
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
            const SectionTitle('جداول محفوظة', subtitle: 'متاحة دون إنترنت على هذا الجهاز'),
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
      'text': 'أهلًا بك في مستشار حصاد. اسألني عن الزراعة أو الري أو التسميد أو إصابة في محصولك.',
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
      messages = [...messages, {'role': 'farmer', 'text': text}];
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
      final response = await http.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$geminiModel:generateContent',
        ),
        headers: {'Content-Type': 'application/json', 'x-goog-api-key': geminiKey.trim()},
        body: jsonEncode({
          'system_instruction': {
            'parts': [
              {
                'text': 'أنت مستشار زراعي مصري. أجب بالعربية البسيطة، بلا جرعات مبيدات محددة، ونبّه لمراجعة مهندس زراعي عند الخطر.',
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
        }),
      );
      final answer = geminiText(response);
      if (!mounted) return;
      setState(() {
        messages = [...messages, {'role': 'advisor', 'text': answer}];
      });
      await addHistoryEvent('advisor', 'سؤال لمستشار حصاد', text);
    } on GeminiException catch (e) {
      if (mounted) {
        setState(() {
          messages = [...messages, {'role': 'advisor', 'text': e.message}];
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          messages = [
            ...messages,
            {'role': 'advisor', 'text': 'تعذر الاتصال بالمستشار الآن. تأكد من الإنترنت وحاول مرة أخرى.'},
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
                      gradient: const LinearGradient(colors: [green, freshGreen]),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Icon(Icons.chat_bubble, color: Colors.white, size: 34),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'مستشار حصاد',
                          style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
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
                alignment: farmer ? Alignment.centerLeft : Alignment.centerRight,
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
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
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
          label: Text(name.isEmpty ? 'إنشاء حساب أو تسجيل الدخول' : 'إدارة الحساب'),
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
              _showMessage(context, 'تم الحذف', 'حُذفت البيانات المحلية من هذا الجهاز.');
            }
          },
          icon: const Icon(Icons.delete_outline, color: Colors.red),
          label: const Text('حذف البيانات المحلية', style: TextStyle(color: Colors.red)),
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
        message = 'حُفظ الاسم ورقم الموبايل على هذا الجهاز فقط. الحساب السحابي لن يعمل قبل تشغيل جداول Supabase وإضافة المفتاح العام عند بناء التطبيق.';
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
      setState(() => message = signup ? 'تم إنشاء الحساب بنجاح.' : 'تم تسجيل الدخول بنجاح.');
    } on FormatException catch (error) {
      if (mounted) setState(() => message = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => message = 'تعذر الاتصال بخدمة الحسابات. تأكد من الإنترنت وإعدادات Supabase.');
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
            onSelectionChanged: (values) => setState(() => signup = values.first),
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
                        value == null || value.trim().length < 3 ? 'اكتب الاسم بالكامل' : null,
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
                  validator: (value) =>
                      value == null || value.length < 6 ? 'كلمة المرور 6 أحرف على الأقل' : null,
                ),
                if (signup) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: role,
                    decoration: const InputDecoration(labelText: 'نوع المستخدم'),
                    items: const [
                      DropdownMenuItem(value: 'farmer', child: Text('مزارع')),
                      DropdownMenuItem(value: 'engineer', child: Text('مهندس زراعي')),
                    ],
                    onChanged: (value) => setState(() => role = value!),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: governorate,
                          decoration: const InputDecoration(labelText: 'المحافظة'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: center,
                          decoration: const InputDecoration(labelText: 'المركز'),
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

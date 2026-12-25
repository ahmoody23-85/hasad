import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

const green = Color(0xFF1B5E20);
const gold = Color(0xFFD4AF37);
const bg = Color(0xFFFAFAFA);
const geminiKey = String.fromEnvironment('GEMINI_API_KEY');

void main() => runApp(const HasadApp());

class HasadApp extends StatelessWidget {
  const HasadApp({super.key});
  @override
  Widget build(BuildContext context) {
    final base = ThemeData(useMaterial3: true, scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(seedColor: green, primary: green, secondary: gold, surface: Colors.white));
    return MaterialApp(
      title: 'حصاد', debugShowCheckedModeBanner: false,
      locale: const Locale('ar'), supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      theme: base.copyWith(textTheme: GoogleFonts.cairoTextTheme(base.textTheme),
        appBarTheme: const AppBarTheme(backgroundColor: green, foregroundColor: Colors.white, centerTitle: true),
        filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: gold, foregroundColor: green, padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))))),
      home: const Shell(),
    );
  }
}

class Shell extends StatefulWidget { const Shell({super.key}); @override State<Shell> createState() => _ShellState(); }
class _ShellState extends State<Shell> {
  int i = 0;
  final pages = const [HomePage(), ScanPage(), CalculatorPage(), AdvisorPage()];
  final titles = const ['حصاد | دليلك الزراعي الذكي', 'فحص النبات', 'حاسبة الري والتسميد', 'مستشار حصاد'];
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(titles[i], style: const TextStyle(fontWeight: FontWeight.bold))),
    body: IndexedStack(index: i, children: pages),
    bottomNavigationBar: NavigationBar(selectedIndex: i, onDestinationSelected: (v) => setState(() => i = v), destinations: const [
      NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'الرئيسية'),
      NavigationDestination(icon: Icon(Icons.document_scanner_outlined), selectedIcon: Icon(Icons.document_scanner), label: 'فحص النبات'),
      NavigationDestination(icon: Icon(Icons.water_drop_outlined), selectedIcon: Icon(Icons.water_drop), label: 'حاسبة الري'),
      NavigationDestination(icon: Icon(Icons.support_agent_outlined), selectedIcon: Icon(Icons.support_agent), label: 'مستشار حصاد'),
    ]),
  );
}

Widget card(Widget child) => Card(elevation: 0, color: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: green.withValues(alpha: .12))), child: Padding(padding: const EdgeInsets.all(16), child: child));

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override Widget build(BuildContext context) {
    const crops = ['قصب السكر','بنجر السكر','القمح','الذرة','البرسيم','البصل','الثوم','الطماطم','البطاطس','الموالح'];
    return ListView(padding: const EdgeInsets.all(16), children: [
      card(const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Icon(Icons.wb_sunny, color: gold, size: 34), SizedBox(width: 10), Text('طقس المنيا اليوم', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: green))]),
        SizedBox(height: 8), Text('راجع تنبيهات الري قبل الري، خصوصًا في أيام الحرارة والرياح. الطقس المباشر يُربط في نسخة الإنتاج بخدمة أرصاد.'),
      ])),
      const SizedBox(height: 16),
      const Text('محاصيل يغطيها حصاد', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: green)),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [for (final c in crops) Chip(avatar: const Icon(Icons.grass, color: green, size: 18), label: Text(c), backgroundColor: const Color(0xFFE8F5E9))]),
      const SizedBox(height: 16),
      card(const ListTile(leading: Icon(Icons.notifications_active, color: gold), title: Text('تنبيه ري'), subtitle: Text('افحص رطوبة التربة قبل الري، ولا تروِ وقت الظهيرة في الحر الشديد.'))),
    ]);
  }
}

class ScanPage extends StatefulWidget { const ScanPage({super.key}); @override State<ScanPage> createState() => _ScanState(); }
class _ScanState extends State<ScanPage> {
  File? image; bool loading = false; Map<String, dynamic>? result; String? error; List<String> history = [];
  @override void initState() { super.initState(); _loadHistory(); }
  Future<void> _loadHistory() async { final p = await SharedPreferences.getInstance(); setState(() => history = p.getStringList('scans') ?? []); }
  Future<void> _pick(ImageSource source) async {
    final x = await ImagePicker().pickImage(source: source, imageQuality: 82, maxWidth: 1600);
    if (x != null) setState(() { image = File(x.path); result = null; error = null; });
  }
  Future<void> _scan() async {
    if (image == null) return;
    if (geminiKey.isEmpty) { setState(() => error = 'مفتاح Gemini غير مضبوط. شغّل التطبيق بـ --dart-define=GEMINI_API_KEY=... أو اربطه بخادم وسيط آمن قبل النشر.'); return; }
    setState(() { loading = true; error = null; });
    try {
      final bytes = await image!.readAsBytes();
      final mime = image!.path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
      final uri = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent');
      final prompt = '''أنت مهندس زراعي خبير في المحاصيل المصرية والعربية. حلل صورة النبات وأعد JSON فقط بالمفاتيح: crop اسم المحصول، disease اسم المرض أو الآفة أو سليم، severity درجة الخطورة، treatment العلاج المقترح الآمن دون جرعات مبيدات محددة، prevention نصائح الوقاية، confidence نسبة الثقة. إن لم تكن الصورة نباتًا فاذكر ذلك بوضوح.''';
      final r = await http.post(uri, headers: {'Content-Type': 'application/json', 'x-goog-api-key': geminiKey}, body: jsonEncode({'contents':[{'parts':[{'text':prompt},{'inline_data':{'mime_type':mime,'data':base64Encode(bytes)}}]}], 'generationConfig':{'responseMimeType':'application/json'}}));
      if (r.statusCode != 200) throw Exception('Gemini ${r.statusCode}');
      final data = jsonDecode(r.body);
      final text = data['candidates'][0]['content']['parts'][0]['text'] as String;
      final parsed = jsonDecode(text) as Map<String, dynamic>;
      final p = await SharedPreferences.getInstance();
      final item = '${DateTime.now().toIso8601String()} | ${parsed['crop']} | ${parsed['disease']} | ${parsed['severity']}';
      history = [item, ...history].take(10).toList();
      await p.setStringList('scans', history);
      setState(() => result = parsed);
    } catch (e) { setState(() => error = 'تعذر إتمام الفحص. تأكد من الإنترنت والمفتاح ثم حاول مرة أخرى.'); }
    finally { if (mounted) setState(() => loading = false); }
  }
  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    Container(height: 300, decoration: BoxDecoration(color: const Color(0xFFE8F5E9), borderRadius: BorderRadius.circular(20), border: Border.all(color: green.withValues(alpha: .2))),
      child: image == null ? const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.eco, size: 72, color: green), Text('صوّر الورقة أو الثمرة أو الجزء المصاب بوضوح')])) : ClipRRect(borderRadius: BorderRadius.circular(20), child: Image.file(image!, fit: BoxFit.cover))),
    const SizedBox(height: 14),
    Row(children: [
      Expanded(child: FilledButton.icon(onPressed: () => _pick(ImageSource.camera), icon: const Icon(Icons.camera_alt), label: const Text('التقاط صورة بالكاميرا'))),
      const SizedBox(width: 10),
      Expanded(child: OutlinedButton.icon(onPressed: () => _pick(ImageSource.gallery), icon: const Icon(Icons.photo_library), label: const Text('اختيار صورة من المعرض'))),
    ]),
    const SizedBox(height: 10),
    FilledButton.icon(onPressed: image == null || loading ? null : _scan, icon: loading ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.search), label: Text(loading ? 'جارٍ الفحص...' : 'بدء الفحص')),
    if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: card(Text(error!, style: const TextStyle(color: Colors.red)))),
    if (result != null) ...[
      const SizedBox(height: 14),
      card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('المحصول: ${result!['crop'] ?? '-'}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: green)),
        Text('المرض أو الآفة: ${result!['disease'] ?? '-'}'),
        Text('درجة الخطورة: ${result!['severity'] ?? '-'}'),
        Text('نسبة الثقة: ${result!['confidence'] ?? '-'}'),
        const Divider(), Text('العلاج المقترح: ${result!['treatment'] ?? '-'}'),
        const SizedBox(height: 8), Text('نصائح الوقاية: ${result!['prevention'] ?? '-'}'),
        const SizedBox(height: 8), const Text('التشخيص استرشادي، أكّده مع مهندس زراعي قبل الرش.', style: TextStyle(fontWeight: FontWeight.bold)),
      ])),
    ],
    if (history.isNotEmpty) ...[const SizedBox(height: 16), const Text('آخر الفحوصات المحفوظة دون إنترنت', style: TextStyle(fontWeight: FontWeight.bold, color: green)), for (final h in history) ListTile(leading: const Icon(Icons.history, color: gold), title: Text(h))],
  ]);
}

class CropData { final String name; final double water, n, p, k; final int days; const CropData(this.name,this.water,this.n,this.p,this.k,this.days); }
const cropData = [
  CropData('قصب السكر',420,210,45,90,360), CropData('بنجر السكر',300,110,35,60,210),
  CropData('القمح',240,90,30,40,150), CropData('الذرة',330,130,40,55,120),
  CropData('البرسيم',280,40,30,50,180), CropData('البصل',260,120,40,80,150),
  CropData('الثوم',240,110,40,70,180), CropData('الطماطم',280,150,60,120,140),
  CropData('البطاطس',300,140,50,140,120), CropData('الموالح',350,160,40,120,365),
];

class CalculatorPage extends StatefulWidget { const CalculatorPage({super.key}); @override State<CalculatorPage> createState() => _CalculatorState(); }
class _CalculatorState extends State<CalculatorPage> {
  CropData crop = cropData[2]; String unit = 'فدان', soil = 'صفراء', irrigation = 'غمر';
  final area = TextEditingController(text: '1'); final age = TextEditingController(text: '30');
  List<List<String>> rows = []; List<String> saved = [];
  @override void initState() { super.initState(); _load(); }
  Future<void> _load() async { final p = await SharedPreferences.getInstance(); setState(() => saved = p.getStringList('schedules') ?? []); }
  Future<void> _calc() async {
    var feddan = double.tryParse(area.text) ?? 0;
    if (unit == 'قيراط') feddan /= 24;
    if (unit == 'هكتار') feddan *= 2.381;
    final ageDays = int.tryParse(age.text) ?? 0;
    final ratio = crop.days == 0 ? 0 : ageDays / crop.days;
    final growth = ratio < .2 ? .65 : ratio < .7 ? 1.0 : ratio < .9 ? .85 : .55;
    final soilWater = soil == 'رملية' ? 1.2 : soil == 'طينية' ? .85 : 1.0;
    final soilFert = soil == 'رملية' ? 1.15 : soil == 'طينية' ? .95 : 1.0;
    final irr = irrigation == 'تنقيط' ? .7 : irrigation == 'رش' ? .85 : 1.15;
    final weeks = (crop.days / 7).ceil();
    rows = [for (int w = 1; w <= 4; w++) [
      'الأسبوع $w',
      '${(crop.water * feddan * soilWater * irr * growth).toStringAsFixed(0)} م³',
      '${(crop.n * soilFert / weeks).toStringAsFixed(1)}',
      '${(crop.p * soilFert / weeks).toStringAsFixed(1)}',
      '${(crop.k * soilFert / weeks).toStringAsFixed(1)}',
    ]];
    final summary = '${crop.name} | $feddan فدان | $soil | $irrigation | ماء أسبوعي ${(crop.water * feddan * soilWater * irr * growth).toStringAsFixed(0)} م³';
    saved = [summary, ...saved].take(10).toList();
    final p = await SharedPreferences.getInstance(); await p.setStringList('schedules', saved);
    setState(() {});
  }
  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    card(Column(children: [
      DropdownButtonFormField<CropData>(value: crop, decoration: const InputDecoration(labelText: 'المحصول'), items: [for (final c in cropData) DropdownMenuItem(value: c, child: Text(c.name))], onChanged: (v) => setState(() => crop = v!)),
      const SizedBox(height: 12),
      Row(children: [Expanded(child: TextField(controller: area, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'مساحة الأرض'))), const SizedBox(width: 10),
        Expanded(child: DropdownButtonFormField<String>(value: unit, decoration: const InputDecoration(labelText: 'الوحدة'), items: [for (final u in ['فدان','قيراط','هكتار']) DropdownMenuItem(value: u, child: Text(u))], onChanged: (v) => setState(() => unit = v!)))]),
      const SizedBox(height: 12),
      TextField(controller: age, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'عمر النبات بالأيام')),
      const SizedBox(height: 12),
      Row(children: [Expanded(child: DropdownButtonFormField<String>(value: soil, decoration: const InputDecoration(labelText: 'نوع التربة'), items: [for (final s in ['طينية','رملية','صفراء']) DropdownMenuItem(value: s, child: Text(s))], onChanged: (v) => setState(() => soil = v!))), const SizedBox(width: 10),
        Expanded(child: DropdownButtonFormField<String>(value: irrigation, decoration: const InputDecoration(labelText: 'نظام الري'), items: [for (final s in ['غمر','تنقيط','رش']) DropdownMenuItem(value: s, child: Text(s))], onChanged: (v) => setState(() => irrigation = v!)))]),
      const SizedBox(height: 16),
      SizedBox(width: double.infinity, child: FilledButton(onPressed: _calc, child: const Text('احسب الآن'))),
    ])),
    if (rows.isNotEmpty) ...[
      const SizedBox(height: 16),
      card(SingleChildScrollView(scrollDirection: Axis.horizontal, child: DataTable(columns: const [DataColumn(label: Text('الأسبوع')), DataColumn(label: Text('الماء')), DataColumn(label: Text('نيتروجين كجم/فدان')), DataColumn(label: Text('فوسفور كجم/فدان')), DataColumn(label: Text('بوتاسيوم كجم/فدان'))], rows: [for (final r in rows) DataRow(cells: [for (final c in r) DataCell(Text(c))])]))),
      const Padding(padding: EdgeInsets.only(top: 8), child: Text('أرقام استرشادية تحتاج معايرة حسب المحافظة والصنف وتحليل التربة وطريقة الري.')),
    ],
    if (saved.isNotEmpty) ...[const SizedBox(height: 16), const Text('جداول محفوظة دون إنترنت', style: TextStyle(fontWeight: FontWeight.bold, color: green)), for (final s in saved) ListTile(leading: const Icon(Icons.save, color: gold), title: Text(s))],
  ]);
}

class AdvisorPage extends StatefulWidget { const AdvisorPage({super.key}); @override State<AdvisorPage> createState() => _AdvisorState(); }
class _AdvisorState extends State<AdvisorPage> {
  final q = TextEditingController(); String answer = 'اسأل مستشار حصاد عن الزراعة أو الري أو التسميد أو إصابة في محصولك.';
  bool loading = false;
  Future<void> ask() async {
    if (q.text.trim().isEmpty) return;
    if (geminiKey.isEmpty) { setState(() => answer = 'مفتاح Gemini غير مضبوط بعد.'); return; }
    setState(() => loading = true);
    try {
      final r = await http.post(Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent'),
        headers: {'Content-Type':'application/json','x-goog-api-key':geminiKey},
        body: jsonEncode({'system_instruction':{'parts':[{'text':'أنت مستشار زراعي مصري. أجب بالعربية البسيطة، بلا جرعات مبيدات محددة، ونبّه لمراجعة مهندس زراعي عند الخطر.'}]},'contents':[{'parts':[{'text':q.text}]}]}));
      final d = jsonDecode(r.body);
      setState(() => answer = d['candidates'][0]['content']['parts'][0]['text']);
    } catch (_) { setState(() => answer = 'تعذر الاتصال بالمستشار الآن.'); }
    finally { if (mounted) setState(() => loading = false); }
  }
  @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.all(16), child: Column(children: [
    Expanded(child: card(SingleChildScrollView(child: Text(answer, style: const TextStyle(fontSize: 17, height: 1.6))))),
    const SizedBox(height: 12),
    Row(children: [Expanded(child: TextField(controller: q, decoration: const InputDecoration(hintText: 'اكتب سؤالك الزراعي...', border: OutlineInputBorder()))), const SizedBox(width: 8),
      FilledButton(onPressed: loading ? null : ask, child: Text(loading ? '...' : 'اسأل'))]),
  ]));
}

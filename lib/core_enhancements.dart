import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// صفحات أساسية إضافية لتطبيق «حصاد» تعمل محليًا بالكامل:
/// مركز تنبيهات، مكتبة صور محلية/سحابية، حاسبة ربحية، مقارنة نمو،
/// ودليل التحقق من التقاوي المعتمدة.
///
/// لا ترفع أي صفحة هنا بيانات إلى خادم، ولا تستخدم أسعارًا افتراضية؛
/// كل الأرقام تأتي من مدخلات المستخدم أو من بيانات محفوظة على الجهاز.
const Color hasadGreen = Color(0xFF1B5E20);
const Color hasadBackground = Color(0xFFF5F7F5);
const Color hasadCardBorder = Color(0xFFDCE5DC);
const Color hasadSoftGreen = Color(0xFFE8F0E8);
const Color hasadMuted = Color(0xFF526158);

// ---------------------------------------------------------------------------
// أدوات رقمية عامة
// ---------------------------------------------------------------------------

/// يحوّل نصًا رقميًا (بأرقام عربية أو غربية) إلى رقم، أو null عند التعذر.
double? parseArabicNumber(String? value) {
  if (value == null) return null;
  var text = value.trim();
  if (text.isEmpty) return null;
  const arabicIndic = '٠١٢٣٤٥٦٧٨٩';
  const easternArabic = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    final arabicIndex = arabicIndic.indexOf(char);
    final easternIndex = easternArabic.indexOf(char);
    if (arabicIndex >= 0) {
      buffer.write(arabicIndex);
    } else if (easternIndex >= 0) {
      buffer.write(easternIndex);
    } else {
      buffer.write(char);
    }
  }
  text = buffer
      .toString()
      .replaceAll('٫', '.')
      .replaceAll('٬', '')
      .replaceAll('%', '')
      .replaceAll('٪', '')
      .replaceAll(' ', '');
  if (text.contains(',') && text.contains('.')) {
    text = text.replaceAll(',', '');
  } else {
    text = text.replaceAll(',', '.');
  }
  return double.tryParse(text);
}

/// يعرض الرقم بفواصل آلاف، ويختصر الكسور الصفرية.
String formatHasadNumber(double value, {int decimals = 2}) {
  final negative = value < 0;
  final absolute = value.abs();
  String text;
  if (absolute == absolute.roundToDouble() && absolute < 1e15) {
    text = absolute.toInt().toString();
  } else {
    text = absolute.toStringAsFixed(decimals);
    if (text.contains('.')) {
      text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
    }
  }
  final parts = text.split('.');
  final digits = parts.first;
  final grouped = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
    grouped.write(digits[i]);
  }
  final result = parts.length > 1 ? '$grouped.${parts[1]}' : '$grouped';
  return negative ? '-$result' : result;
}

/// معرّف ثابت من المحتوى (FNV-1a) حتى تبقى حالة القراءة/الحذف ثابتة
/// بين مرات فتح التطبيق دون الاعتماد على hashCode غير المضمون.
String stableContentId(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

String _formatDate(DateTime? date) {
  if (date == null) return '';
  return '${date.day}/${date.month}/${date.year}';
}

// ---------------------------------------------------------------------------
// التنبيهات والطقس
// ---------------------------------------------------------------------------

enum NotificationCategory { task, history, weather, system }

extension NotificationCategoryLabel on NotificationCategory {
  String get label => switch (this) {
        NotificationCategory.task => 'مهمة',
        NotificationCategory.history => 'سجل',
        NotificationCategory.weather => 'طقس',
        NotificationCategory.system => 'عام',
      };

  IconData get icon => switch (this) {
        NotificationCategory.task => Icons.task_alt,
        NotificationCategory.history => Icons.history,
        NotificationCategory.weather => Icons.cloud_outlined,
        NotificationCategory.system => Icons.notifications_outlined,
      };
}

class HasadNotification {
  const HasadNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.category,
    this.createdAt,
    this.read = false,
  });

  final String id;
  final String title;
  final String body;
  final NotificationCategory category;
  final DateTime? createdAt;
  final bool read;

  HasadNotification copyWith({bool? read}) {
    return HasadNotification(
      id: id,
      title: title,
      body: body,
      category: category,
      createdAt: createdAt,
      read: read ?? this.read,
    );
  }
}

/// بيانات طقس تمرَّر للصفحة أو يدخلها المستخدم يدويًا.
/// كل القيم اختيارية، ولا تُخترع قيم غائبة.
class WeatherSnapshot {
  const WeatherSnapshot({
    this.temperatureC,
    this.humidityPercent,
    this.windSpeedKmh,
    this.rainMm,
    this.sourceLabel,
  });

  final double? temperatureC;
  final double? humidityPercent;
  final double? windSpeedKmh;
  final double? rainMm;
  final String? sourceLabel;

  bool get hasAnyValue =>
      temperatureC != null ||
      humidityPercent != null ||
      windSpeedKmh != null ||
      rainMm != null;

  Map<String, dynamic> toJson() => {
        'temperatureC': temperatureC,
        'humidityPercent': humidityPercent,
        'windSpeedKmh': windSpeedKmh,
        'rainMm': rainMm,
        'sourceLabel': sourceLabel,
      };

  factory WeatherSnapshot.fromJson(Map<String, dynamic> json) {
    double? asDouble(Object? value) =>
        value is num ? value.toDouble() : parseArabicNumber(value?.toString());
    return WeatherSnapshot(
      temperatureC: asDouble(json['temperatureC']),
      humidityPercent: asDouble(json['humidityPercent']),
      windSpeedKmh: asDouble(json['windSpeedKmh']),
      rainMm: asDouble(json['rainMm']),
      sourceLabel: json['sourceLabel']?.toString(),
    );
  }
}

/// تنبيهات طقس نوعية مبنية فقط على القيم الممررة، بصياغة إرشادية عامة
/// دون جرعات أو توصيات محصولية محددة.
List<HasadNotification> weatherNotifications(
  WeatherSnapshot weather, {
  DateTime? now,
}) {
  if (!weather.hasAnyValue) return const [];
  final moment = now ?? DateTime.now();
  final dayKey = '${moment.year}-${moment.month}-${moment.day}';
  final source =
      (weather.sourceLabel == null || weather.sourceLabel!.trim().isEmpty)
          ? 'حسب بيانات الطقس المدخلة'
          : 'حسب بيانات الطقس (${weather.sourceLabel!.trim()})';
  final items = <HasadNotification>[];

  void add(String type, String title, String body) {
    items.add(
      HasadNotification(
        id: 'weather:$type:$dayKey:${stableContentId(body)}',
        title: title,
        body: '$body $source.',
        category: NotificationCategory.weather,
        createdAt: moment,
      ),
    );
  }

  final temperature = weather.temperatureC;
  if (temperature != null && temperature >= 38) {
    add(
      'heat',
      'حرارة مرتفعة',
      'الحرارة المسجلة ${formatHasadNumber(temperature)}°، '
          'راجع مواعيد الري وتجنب العمل الشاق وقت الظهيرة قدر الإمكان.',
    );
  } else if (temperature != null && temperature <= 5) {
    add(
      'cold',
      'برودة شديدة',
      'الحرارة المسجلة ${formatHasadNumber(temperature)}°، '
          'انتبه للمحاصيل الحساسة للبرد والصقيع وراجع حالة النباتات صباحًا.',
    );
  }

  final humidity = weather.humidityPercent;
  if (humidity != null && humidity >= 85) {
    add(
      'humidity',
      'رطوبة مرتفعة',
      'الرطوبة المسجلة ${formatHasadNumber(humidity)}%، '
          'راقب ظهور الأمراض الفطرية وحسّن التهوية بين النباتات إن أمكن.',
    );
  }

  final wind = weather.windSpeedKmh;
  if (wind != null && wind >= 40) {
    add(
      'wind',
      'رياح قوية',
      'سرعة الرياح المسجلة ${formatHasadNumber(wind)} كم/ساعة، '
          'أجّل الرش والري بالرش حتى تهدأ الرياح وراجع تثبيت النباتات الطويلة.',
    );
  }

  final rain = weather.rainMm;
  if (rain != null && rain > 0) {
    add(
      'rain',
      'أمطار مسجلة',
      'كمية المطر المدخلة ${formatHasadNumber(rain)} مم، '
          'راجع صرف الأرض قبل أي رية جديدة وتجنب دخول المعدات الثقيلة '
          'على تربة مشبعة بالماء.',
    );
  }

  if (items.isEmpty) {
    add(
      'calm',
      'طقس ضمن نطاق معتدل',
      'القيم المدخلة لا تشير إلى حرارة أو برودة أو رطوبة أو رياح شديدة، '
          'تابع خطتك المعتادة مع مراقبة المحصول.',
    );
  }
  return items;
}

/// يجمع التنبيهات المحلية من المهام والسجل المحفوظين على الجهاز
/// (بصيغتهما الحالية في التطبيق) مضافًا إليها تنبيهات الطقس إن وُجدت.
List<HasadNotification> buildLocalNotifications({
  List<String> tasks = const [],
  List<String> historyRaw = const [],
  WeatherSnapshot? weather,
  DateTime? now,
}) {
  final items = <HasadNotification>[];
  final seenTasks = <String, int>{};
  for (final task in tasks) {
    final text = task.trim();
    if (text.isEmpty) continue;
    final occurrence = (seenTasks[text] ?? 0) + 1;
    seenTasks[text] = occurrence;
    items.add(
      HasadNotification(
        id: 'task:${stableContentId(text)}:$occurrence',
        title: 'مهمة محفوظة',
        body: text,
        category: NotificationCategory.task,
      ),
    );
  }

  for (final raw in historyRaw) {
    var title = 'حدث في السجل';
    var body = raw.trim();
    DateTime? date;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final decodedTitle = decoded['title']?.toString().trim() ?? '';
        final description = decoded['description']?.toString().trim() ?? '';
        if (decodedTitle.isNotEmpty) title = decodedTitle;
        if (description.isNotEmpty) body = description;
        date = DateTime.tryParse(decoded['date']?.toString() ?? '');
      }
    } catch (_) {
      // سطر سجل قديم غير JSON: يُعرض كما هو.
    }
    if (body.isEmpty && title == 'حدث في السجل') continue;
    items.add(
      HasadNotification(
        id: 'history:${stableContentId(raw)}',
        title: title,
        body: body,
        category: NotificationCategory.history,
        createdAt: date,
      ),
    );
  }

  if (weather != null) {
    items.addAll(weatherNotifications(weather, now: now));
  }
  return items;
}

// ---------------------------------------------------------------------------
// حاسبة الربحية
// ---------------------------------------------------------------------------

/// مدخلات ربحية محصول واحد، كلها من المستخدم.
class CropProfitInput {
  const CropProfitInput({
    required this.name,
    required this.areaFeddan,
    required this.yieldPerFeddan,
    required this.pricePerUnit,
    required this.costsPerFeddan,
    this.unit = 'طن',
  });

  final String name;
  final double areaFeddan;
  final double yieldPerFeddan;
  final double pricePerUnit;
  final double costsPerFeddan;
  final String unit;

  Map<String, dynamic> toJson() => {
        'name': name,
        'areaFeddan': areaFeddan,
        'yieldPerFeddan': yieldPerFeddan,
        'pricePerUnit': pricePerUnit,
        'costsPerFeddan': costsPerFeddan,
        'unit': unit,
      };

  factory CropProfitInput.fromJson(Map<String, dynamic> json) {
    double asDouble(Object? value) =>
        value is num ? value.toDouble() : (parseArabicNumber('$value') ?? 0);
    return CropProfitInput(
      name: json['name']?.toString() ?? '',
      areaFeddan: asDouble(json['areaFeddan']),
      yieldPerFeddan: asDouble(json['yieldPerFeddan']),
      pricePerUnit: asDouble(json['pricePerUnit']),
      costsPerFeddan: asDouble(json['costsPerFeddan']),
      unit: json['unit']?.toString() ?? 'طن',
    );
  }
}

class CropProfitResult {
  const CropProfitResult({
    required this.input,
    required this.totalYield,
    required this.revenue,
    required this.totalCosts,
    required this.profit,
    required this.profitPerFeddan,
    this.marginPercent,
    this.breakEvenPrice,
    this.breakEvenYieldPerFeddan,
  });

  final CropProfitInput input;
  final double totalYield;
  final double revenue;
  final double totalCosts;
  final double profit;
  final double profitPerFeddan;

  /// صافي الربح كنسبة من الإيراد، أو null إذا كان الإيراد صفرًا.
  final double? marginPercent;

  /// سعر الوحدة الذي يغطي التكاليف تمامًا، أو null بلا إنتاج.
  final double? breakEvenPrice;

  /// إنتاجية الفدان التي تغطي تكاليفه عند السعر المدخل.
  final double? breakEvenYieldPerFeddan;
}

CropProfitResult calculateCropProfit(CropProfitInput input) {
  final totalYield = input.areaFeddan * input.yieldPerFeddan;
  final revenue = totalYield * input.pricePerUnit;
  final totalCosts = input.areaFeddan * input.costsPerFeddan;
  final profit = revenue - totalCosts;
  return CropProfitResult(
    input: input,
    totalYield: totalYield,
    revenue: revenue,
    totalCosts: totalCosts,
    profit: profit,
    profitPerFeddan: input.areaFeddan > 0 ? profit / input.areaFeddan : 0,
    marginPercent: revenue > 0 ? profit / revenue * 100 : null,
    breakEvenPrice: totalYield > 0 ? totalCosts / totalYield : null,
    breakEvenYieldPerFeddan: input.pricePerUnit > 0
        ? input.costsPerFeddan / input.pricePerUnit
        : null,
  );
}

/// يقارن نتيجتين: الفائز بصافي الربح (null عند التعادل) وقيمة الفرق.
({CropProfitResult? winner, double difference}) compareCropProfits(
  CropProfitResult first,
  CropProfitResult second,
) {
  final difference = (first.profit - second.profit).abs();
  if (difference < 0.005) return (winner: null, difference: 0);
  return (
    winner: first.profit > second.profit ? first : second,
    difference: difference,
  );
}

// ---------------------------------------------------------------------------
// ملاحظات مقارنة النمو
// ---------------------------------------------------------------------------

class GrowthNote {
  const GrowthNote({
    required this.id,
    required this.cropName,
    required this.date,
    this.stage = '',
    this.heightCm,
    this.note = '',
    this.imagePath,
  });

  final String id;
  final String cropName;
  final DateTime date;
  final String stage;
  final double? heightCm;
  final String note;

  /// مسار صورة على الجهاز فقط؛ لا تُرفع الصورة إلى أي خادم.
  final String? imagePath;

  Map<String, dynamic> toJson() => {
        'id': id,
        'cropName': cropName,
        'date': date.toIso8601String(),
        'stage': stage,
        'heightCm': heightCm,
        'note': note,
        'imagePath': imagePath,
      };

  factory GrowthNote.fromJson(Map<String, dynamic> json) {
    return GrowthNote(
      id: json['id']?.toString() ??
          stableContentId('${json['cropName']}${json['date']}'),
      cropName: json['cropName']?.toString() ?? '',
      date: DateTime.tryParse(json['date']?.toString() ?? '') ?? DateTime.now(),
      stage: json['stage']?.toString() ?? '',
      heightCm: json['heightCm'] is num
          ? (json['heightCm'] as num).toDouble()
          : parseArabicNumber(json['heightCm']?.toString()),
      note: json['note']?.toString() ?? '',
      imagePath: json['imagePath']?.toString(),
    );
  }
}

class GrowthSummary {
  const GrowthSummary({
    required this.count,
    required this.daysBetween,
    this.heightChangeCm,
  });

  final int count;
  final int daysBetween;
  final double? heightChangeCm;
}

/// ملخص مقارنة بين أول وآخر ملاحظة (حسب التاريخ) لمحصول واحد.
GrowthSummary summarizeGrowth(List<GrowthNote> notes) {
  if (notes.isEmpty) return const GrowthSummary(count: 0, daysBetween: 0);
  final sorted = [...notes]..sort((a, b) => a.date.compareTo(b.date));
  final first = sorted.first;
  final last = sorted.last;
  double? heightChange;
  if (sorted.length > 1 && first.heightCm != null && last.heightCm != null) {
    heightChange = last.heightCm! - first.heightCm!;
  }
  return GrowthSummary(
    count: sorted.length,
    daysBetween: last.date.difference(first.date).inDays,
    heightChangeCm: heightChange,
  );
}

/// نسبة إنبات عينة أدخلها المستخدم، أو null عند مدخلات غير صالحة.
double? germinationPercent({required int germinated, required int total}) {
  if (total <= 0 || germinated < 0 || germinated > total) return null;
  return germinated / total * 100;
}

// ---------------------------------------------------------------------------
// عناصر واجهة مشتركة
// ---------------------------------------------------------------------------

class _HasadPage extends StatelessWidget {
  const _HasadPage({required this.title, required this.body, this.actions});

  final String title;
  final Widget body;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: hasadBackground,
        appBar: AppBar(
          backgroundColor: hasadGreen,
          foregroundColor: Colors.white,
          title:
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          actions: actions,
        ),
        body: body,
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.white,
      elevation: 1,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: hasadCardBorder),
      ),
      child: Padding(
        padding: padding ?? const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class _CardTitle extends StatelessWidget {
  const _CardTitle(this.text, {this.icon});

  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (icon != null) ...[
          Icon(icon, color: hasadGreen),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: hasadGreen,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}

class _BodyText extends StatelessWidget {
  const _BodyText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(text, style: const TextStyle(fontSize: 15, height: 1.6));
  }
}

class _MutedText extends StatelessWidget {
  const _MutedText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(color: hasadMuted, fontSize: 13, height: 1.6),
    );
  }
}

class _HasadField extends StatelessWidget {
  const _HasadField({
    required this.controller,
    required this.label,
    this.hint,
    this.suffix,
    this.fieldKey,
    this.numeric = false,
    this.maxLines = 1,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? suffix;
  final Key? fieldKey;
  final bool numeric;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: fieldKey,
      controller: controller,
      maxLines: maxLines,
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixText: suffix,
        filled: true,
        fillColor: hasadBackground,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: hasadCardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: hasadCardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: hasadGreen, width: 1.6),
        ),
      ),
    );
  }
}

ButtonStyle _greenButtonStyle() {
  return FilledButton.styleFrom(
    backgroundColor: hasadGreen,
    foregroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
  );
}

void _showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
  );
}

const EdgeInsets _pagePadding = EdgeInsets.fromLTRB(16, 16, 16, 28);

// ---------------------------------------------------------------------------
// مركز التنبيهات
// ---------------------------------------------------------------------------

/// مركز تنبيهات محلي يجمع مهام المستخدم وسجلّه المحفوظين على الجهاز،
/// وتنبيهات طقس نوعية من بيانات تمرَّر للصفحة أو يدخلها المستخدم.
/// التعليم كمقروء والحذف يحفظان محليًا ولا يمسّان المهمة أو السجل الأصلي.
class NotificationsCenterPage extends StatefulWidget {
  const NotificationsCenterPage({super.key, this.weather});

  /// بيانات طقس من شاشة أخرى (إن توفرت). عند غيابها تُستخدم آخر بيانات
  /// أدخلها المستخدم يدويًا والمحفوظة على الجهاز.
  final WeatherSnapshot? weather;

  @override
  State<NotificationsCenterPage> createState() =>
      _NotificationsCenterPageState();
}

class _NotificationsCenterPageState extends State<NotificationsCenterPage> {
  static const _readKey = 'core_notifications_read_ids';
  static const _deletedKey = 'core_notifications_deleted_ids';
  static const _weatherKey = 'core_weather_snapshot';

  List<HasadNotification> _items = const [];
  Set<String> _readIds = {};
  Set<String> _deletedIds = {};
  bool _loading = true;
  NotificationCategory? _filter;
  bool _unreadOnly = false;

  final _temperatureController = TextEditingController();
  final _humidityController = TextEditingController();
  final _windController = TextEditingController();
  final _rainController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _temperatureController.dispose();
    _humidityController.dispose();
    _windController.dispose();
    _rainController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    var weather = widget.weather;
    if (weather == null) {
      final raw = prefs.getString(_weatherKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            weather = WeatherSnapshot.fromJson(decoded);
          }
        } catch (_) {
          weather = null;
        }
      }
    }
    final readIds = (prefs.getStringList(_readKey) ?? const []).toSet();
    final deletedIds = (prefs.getStringList(_deletedKey) ?? const []).toSet();
    final built = buildLocalNotifications(
      tasks: prefs.getStringList('tasks') ?? const [],
      historyRaw: prefs.getStringList('history_events') ?? const [],
      weather: weather,
    );
    if (!mounted) return;
    setState(() {
      _readIds = readIds;
      _deletedIds = deletedIds;
      _items = [
        for (final item in built)
          if (!deletedIds.contains(item.id))
            item.copyWith(read: readIds.contains(item.id)),
      ];
      _loading = false;
    });
  }

  Future<void> _persistState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_readKey, _readIds.toList());
    await prefs.setStringList(_deletedKey, _deletedIds.toList());
  }

  Future<void> _markRead(HasadNotification item) async {
    setState(() {
      _readIds = {..._readIds, item.id};
      _items = [
        for (final current in _items)
          current.id == item.id ? current.copyWith(read: true) : current,
      ];
    });
    await _persistState();
  }

  Future<void> _markAllRead() async {
    setState(() {
      _readIds = {..._readIds, for (final item in _items) item.id};
      _items = [for (final item in _items) item.copyWith(read: true)];
    });
    await _persistState();
    if (mounted) _showMessage(context, 'تم تعليم كل التنبيهات كمقروءة.');
  }

  Future<void> _delete(HasadNotification item) async {
    setState(() {
      _deletedIds = {..._deletedIds, item.id};
      _items = [
        for (final current in _items)
          if (current.id != item.id) current
      ];
    });
    await _persistState();
    if (mounted) {
      _showMessage(context, 'حُذف التنبيه فقط، ولم تتأثر المهمة أو السجل.');
    }
  }

  Future<void> _restoreDeleted() async {
    setState(() => _deletedIds = {});
    await _persistState();
    await _load();
    if (mounted) _showMessage(context, 'تمت استعادة التنبيهات المحذوفة.');
  }

  Future<void> _saveManualWeather() async {
    final weather = WeatherSnapshot(
      temperatureC: parseArabicNumber(_temperatureController.text),
      humidityPercent: parseArabicNumber(_humidityController.text),
      windSpeedKmh: parseArabicNumber(_windController.text),
      rainMm: parseArabicNumber(_rainController.text),
      sourceLabel: 'إدخال يدوي',
    );
    if (!weather.hasAnyValue) {
      _showMessage(context, 'ادخل قيمة طقس واحدة على الأقل أولًا.');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_weatherKey, jsonEncode(weather.toJson()));
    await _load();
    if (mounted) {
      _showMessage(
          context, 'اتحفظت بيانات الطقس على الجهاز واتحدثت التنبيهات.');
    }
  }

  List<HasadNotification> get _visibleItems {
    return [
      for (final item in _items)
        if ((_filter == null || item.category == _filter) &&
            (!_unreadOnly || !item.read))
          item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final unreadCount = _items.where((item) => !item.read).length;
    final visible = _visibleItems;
    return _HasadPage(
      title: 'مركز التنبيهات',
      actions: [
        IconButton(
          tooltip: 'تحديث',
          onPressed: _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: hasadGreen))
          : ListView(
              padding: _pagePadding,
              children: [
                _InfoCard(
                  children: [
                    _CardTitle(
                      unreadCount == 0
                          ? 'لا تنبيهات غير مقروءة'
                          : 'عندك $unreadCount تنبيه غير مقروء',
                      icon: Icons.notifications_active_outlined,
                    ),
                    const SizedBox(height: 8),
                    const _MutedText(
                      'التنبيهات هنا محلية من مهامك وسجلّك المحفوظين على '
                      'الجهاز، ومن بيانات طقس تمرر للتطبيق أو تدخلها بنفسك. '
                      'حذف التنبيه لا يحذف المهمة أو حدث السجل الأصلي.',
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('notifications_mark_all'),
                          style: _greenButtonStyle(),
                          onPressed: unreadCount == 0 ? null : _markAllRead,
                          icon: const Icon(Icons.done_all),
                          label: const Text('تعليم الكل كمقروء'),
                        ),
                        if (_deletedIds.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: _restoreDeleted,
                            icon: const Icon(Icons.restore),
                            label: const Text('استعادة المحذوفة'),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _weatherInputCard(),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('الكل'),
                      selected: _filter == null && !_unreadOnly,
                      onSelected: (_) => setState(() {
                        _filter = null;
                        _unreadOnly = false;
                      }),
                    ),
                    ChoiceChip(
                      label: const Text('غير المقروء'),
                      selected: _unreadOnly,
                      onSelected: (selected) =>
                          setState(() => _unreadOnly = selected),
                    ),
                    for (final category in NotificationCategory.values)
                      if (category != NotificationCategory.system)
                        ChoiceChip(
                          label: Text(category.label),
                          selected: _filter == category,
                          onSelected: (selected) => setState(
                            () => _filter = selected ? category : null,
                          ),
                        ),
                  ],
                ),
                const SizedBox(height: 12),
                if (visible.isEmpty)
                  const _InfoCard(
                    children: [
                      _CardTitle('لا توجد تنبيهات هنا',
                          icon: Icons.inbox_outlined),
                      SizedBox(height: 8),
                      _BodyText(
                        'أضف مهام من صفحة مزرعتي أو ادخل بيانات طقس '
                        'بالأعلى، وستظهر التنبيهات هنا.',
                      ),
                    ],
                  )
                else
                  for (final item in visible) ...[
                    _notificationCard(item),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
    );
  }

  Widget _weatherInputCard() {
    return _InfoCard(
      padding: EdgeInsets.zero,
      children: [
        ExpansionTile(
          shape: const Border(),
          collapsedShape: const Border(),
          leading: const Icon(Icons.thermostat_outlined, color: hasadGreen),
          title: const Text(
            'بيانات طقس يدوية',
            style: TextStyle(fontWeight: FontWeight.w800, color: hasadGreen),
          ),
          subtitle: const Text('اختياري: ادخل القيم اللي تعرفها فقط'),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Row(
              children: [
                Expanded(
                  child: _HasadField(
                    controller: _temperatureController,
                    label: 'الحرارة',
                    suffix: '°م',
                    numeric: true,
                    fieldKey: const Key('weather_temperature'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HasadField(
                    controller: _humidityController,
                    label: 'الرطوبة',
                    suffix: '%',
                    numeric: true,
                    fieldKey: const Key('weather_humidity'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _HasadField(
                    controller: _windController,
                    label: 'سرعة الرياح',
                    suffix: 'كم/ساعة',
                    numeric: true,
                    fieldKey: const Key('weather_wind'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HasadField(
                    controller: _rainController,
                    label: 'المطر',
                    suffix: 'مم',
                    numeric: true,
                    fieldKey: const Key('weather_rain'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('weather_save'),
              style: _greenButtonStyle(),
              onPressed: _saveManualWeather,
              icon: const Icon(Icons.cloud_done_outlined),
              label: const Text('حفظ وإنشاء تنبيهات الطقس'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _notificationCard(HasadNotification item) {
    return _InfoCard(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              backgroundColor: hasadSoftGreen,
              child: Icon(item.category.icon, color: hasadGreen),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.title,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight:
                                item.read ? FontWeight.w600 : FontWeight.w900,
                          ),
                        ),
                      ),
                      if (!item.read)
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            color: hasadGreen,
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _BodyText(item.body),
                  const SizedBox(height: 4),
                  _MutedText(
                    [
                      item.category.label,
                      if (item.createdAt != null) _formatDate(item.createdAt),
                      item.read ? 'مقروء' : 'غير مقروء',
                    ].join(' • '),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            if (!item.read)
              TextButton.icon(
                onPressed: () => _markRead(item),
                icon: const Icon(Icons.done),
                label: const Text('تعليم كمقروء'),
              ),
            const Spacer(),
            IconButton(
              tooltip: 'حذف التنبيه',
              onPressed: () => _delete(item),
              icon: const Icon(Icons.delete_outline, color: Colors.red),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// مكتبة الصور المحلية/السحابية والتراخيص
// ---------------------------------------------------------------------------

/// يعرض حالة مكتبة الصور بصدق: ما هو محفوظ على الجهاز الآن، وأن المزامنة
/// السحابية غير مفعّلة في هذه النسخة، مع شرح خطوات التفعيل عند إتاحتها
/// وملخص تراخيص. لا تدّعي الصفحة رفع أي صورة.
class CloudImageLibraryPage extends StatefulWidget {
  const CloudImageLibraryPage({
    super.key,
    this.cloudServiceAvailable = false,
    this.onOpenFullCredits,
  });

  /// تُمرَّر true فقط عندما تصبح خدمة المزامنة متاحة فعلًا في التطبيق.
  final bool cloudServiceAvailable;

  /// يفتح صفحة «مصادر الصور وتراخيصها» الكاملة إن ربطها التطبيق.
  final VoidCallback? onOpenFullCredits;

  @override
  State<CloudImageLibraryPage> createState() => _CloudImageLibraryPageState();
}

class _CloudImageLibraryPageState extends State<CloudImageLibraryPage> {
  static const _preferenceKey = 'core_cloud_sync_preference';

  bool _loading = true;
  bool _syncPreference = false;
  bool _hasLocalAccount = false;
  int _scanReports = 0;
  int _savedScans = 0;
  int _growthNotes = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _scanReports =
          (prefs.getStringList('plant_scan_reports') ?? const []).length;
      _savedScans = (prefs.getStringList('scans') ?? const []).length;
      _growthNotes =
          (prefs.getStringList('core_growth_notes') ?? const []).length;
      _hasLocalAccount = (prefs.getString('profile_id') ?? '').isNotEmpty;
      _syncPreference = prefs.getBool(_preferenceKey) ?? false;
      _loading = false;
    });
  }

  Future<void> _savePreference(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_preferenceKey, value);
    if (!mounted) return;
    setState(() => _syncPreference = value);
    _showMessage(
      context,
      'اتحفظ تفضيلك على الجهاز فقط، ولم يتم رفع أي صورة.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return _HasadPage(
      title: 'مكتبة الصور',
      actions: [
        IconButton(
          tooltip: 'تحديث',
          onPressed: _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: hasadGreen))
          : ListView(
              padding: _pagePadding,
              children: [
                _InfoCard(
                  children: [
                    const _CardTitle('الحالة الآن: محلي فقط',
                        icon: Icons.phone_android_outlined),
                    const SizedBox(height: 8),
                    _BodyText(
                      widget.cloudServiceAvailable
                          ? 'خدمة المزامنة متاحة، لكن هذه الصفحة لا ترفع '
                              'صورًا بنفسها؛ التفعيل يتم من إعدادات حسابك '
                              'وبموافقتك الصريحة.'
                          : 'المزامنة السحابية غير مفعّلة في هذه النسخة، '
                              'وصورك وتقاريرك محفوظة على جهازك فقط ولم '
                              'تُرفع إلى أي خادم من هذه الصفحة.',
                    ),
                    const SizedBox(height: 8),
                    _MutedText(
                      _hasLocalAccount
                          ? 'يوجد حساب محفوظ على هذا الجهاز.'
                          : 'لا يوجد حساب محفوظ على هذا الجهاز حتى الآن.',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _InfoCard(
                  children: [
                    const _CardTitle('المحفوظ على جهازك',
                        icon: Icons.photo_library_outlined),
                    const SizedBox(height: 10),
                    _countRow('تقارير فحص محفوظة', _scanReports),
                    _countRow('فحوصات محفوظة', _savedScans),
                    _countRow('ملاحظات مقارنة نمو', _growthNotes),
                    const SizedBox(height: 6),
                    const _MutedText(
                      'الأعداد من بيانات التطبيق المحلية على هذا الجهاز، '
                      'وقد تختلف على جهاز آخر ما دامت المزامنة غير مفعّلة.',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _InfoCard(
                  children: [
                    const _CardTitle('تفضيل المزامنة',
                        icon: Icons.cloud_outlined),
                    const SizedBox(height: 4),
                    SwitchListTile(
                      key: const Key('cloud_sync_preference'),
                      contentPadding: EdgeInsets.zero,
                      activeColor: hasadGreen,
                      title: const Text('أرغب في تفعيل المزامنة عند إتاحتها'),
                      subtitle: const Text(
                        'هذا اختيار محلي للتذكير فقط، ولا يبدأ أي رفع الآن.',
                      ),
                      value: _syncPreference,
                      onChanged: _savePreference,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _InfoCard(
                  children: [
                    const _CardTitle('خطوات التفعيل عند إتاحة الخدمة',
                        icon: Icons.cloud_upload_outlined),
                    const SizedBox(height: 10),
                    const _StepRow(1, 'سجّل الدخول بحسابك داخل التطبيق.'),
                    const _StepRow(
                        2, 'راجع شرح الخصوصية ووافق صراحة على المزامنة.'),
                    const _StepRow(3,
                        'اختر ما يُزامَن: تقارير الفحص، صور النمو، أو الكل.'),
                    const _StepRow(
                        4, 'تأكد من اتصال الإنترنت وتابع حالة الرفع بنفسك.'),
                    const _StepRow(5,
                        'يمكنك إيقاف المزامنة أو حذف النسخ السحابية في أي وقت.'),
                    const SizedBox(height: 6),
                    const _MutedText(
                      'لن تُرفع أي صورة قبل إتمام هذه الخطوات وموافقتك.',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _InfoCard(
                  children: [
                    const _CardTitle('تراخيص الصور باختصار',
                        icon: Icons.copyright_outlined),
                    const SizedBox(height: 8),
                    const _BodyText(
                      'صور مكتبة النباتات داخل التطبيق من Wikimedia Commons '
                      'بتراخيص مفتوحة، ومذكور مؤلف كل صورة وترخيصها في صفحة '
                      'مصادر الصور. صورك التي تلتقطها ملكك، ولا ترفع صور '
                      'غيرك دون إذن صاحبها.',
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('open_licenses_summary'),
                          style: _greenButtonStyle(),
                          onPressed: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    const _ImageLicensesSummaryPage(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.article_outlined),
                          label: const Text('ملخص التراخيص'),
                        ),
                        if (widget.onOpenFullCredits != null)
                          OutlinedButton.icon(
                            onPressed: widget.onOpenFullCredits,
                            icon: const Icon(Icons.list_alt_outlined),
                            label: const Text('مصادر الصور كاملة'),
                          ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _countRow(String label, int count) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text('$label: $count')),
          const Icon(Icons.check_circle_outline, color: hasadGreen, size: 20),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow(this.number, this.text);

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: hasadSoftGreen,
            child: Text(
              '$number',
              style: const TextStyle(
                color: hasadGreen,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: _BodyText(text)),
        ],
      ),
    );
  }
}

class _ImageLicensesSummaryPage extends StatelessWidget {
  const _ImageLicensesSummaryPage();

  @override
  Widget build(BuildContext context) {
    return _HasadPage(
      title: 'ملخص تراخيص الصور',
      body: ListView(
        padding: _pagePadding,
        children: const [
          _InfoCard(
            children: [
              _CardTitle('صور مكتبة النباتات', icon: Icons.eco_outlined),
              SizedBox(height: 8),
              _BodyText(
                'الصور من Wikimedia Commons بتراخيص مفتوحة، ولكل صورة '
                'مؤلف وترخيص مذكوران في صفحة «مصادر الصور وتراخيصها» '
                'داخل التطبيق. عند إعادة استخدام صورة خارج التطبيق، '
                'راجع ترخيصها الأصلي أولًا.',
              ),
            ],
          ),
          SizedBox(height: 12),
          _InfoCard(
            children: [
              _CardTitle('معنى التراخيص الشائعة',
                  icon: Icons.menu_book_outlined),
              SizedBox(height: 10),
              _LicenseRow(
                'CC BY',
                'يمكن الاستخدام مع ذكر المؤلف والمصدر والترخيص.',
              ),
              _LicenseRow(
                'CC BY-SA',
                'يمكن الاستخدام مع ذكر المؤلف، ومشاركة الأعمال المشتقة '
                    'بالترخيص نفسه.',
              ),
              _LicenseRow(
                'CC0 / ملكية عامة',
                'استخدام واسع دون اشتراط نسبة، مع بقاء ذكر المصدر '
                    'ممارسة حسنة.',
              ),
              SizedBox(height: 6),
              _MutedText(
                'هذا ملخص إرشادي مبسط، والنص الرسمي لكل ترخيص هو المرجع.',
              ),
            ],
          ),
          SizedBox(height: 12),
          _InfoCard(
            children: [
              _CardTitle('صورك وصور غيرك', icon: Icons.photo_camera_outlined),
              SizedBox(height: 8),
              _BodyText(
                'الصور التي تلتقطها بهاتفك ملكك. لا تنشر أو ترفع صور '
                'أشخاص أو أراضٍ أو مستندات تخص غيرك دون إذنهم، وانتبه '
                'لبيانات الموقع التي قد تحملها الصورة قبل مشاركتها.',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LicenseRow extends StatelessWidget {
  const _LicenseRow(this.name, this.description);

  final String name;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Chip(
            label: Text(name),
            backgroundColor: hasadSoftGreen,
            side: const BorderSide(color: hasadCardBorder),
          ),
          const SizedBox(width: 10),
          Expanded(child: _BodyText(description)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// حاسبة الربحية المقارنة
// ---------------------------------------------------------------------------

/// حاسبة ربحية تقارن محصولين بمدخلات المستخدم فقط.
/// لا توجد أسعار أو إنتاجيات افتراضية مخترعة؛ الحقول تبدأ فارغة.
class ProfitabilityPage extends StatefulWidget {
  const ProfitabilityPage({super.key});

  @override
  State<ProfitabilityPage> createState() => _ProfitabilityPageState();
}

class _CropFormControllers {
  _CropFormControllers()
      : name = TextEditingController(),
        area = TextEditingController(),
        yieldPerFeddan = TextEditingController(),
        price = TextEditingController(),
        costs = TextEditingController(),
        unit = TextEditingController(text: 'طن');

  final TextEditingController name;
  final TextEditingController area;
  final TextEditingController yieldPerFeddan;
  final TextEditingController price;
  final TextEditingController costs;
  final TextEditingController unit;

  void fill(CropProfitInput input) {
    name.text = input.name;
    area.text = formatHasadNumber(input.areaFeddan);
    yieldPerFeddan.text = formatHasadNumber(input.yieldPerFeddan);
    price.text = formatHasadNumber(input.pricePerUnit);
    costs.text = formatHasadNumber(input.costsPerFeddan);
    unit.text = input.unit;
  }

  void clear() {
    name.clear();
    area.clear();
    yieldPerFeddan.clear();
    price.clear();
    costs.clear();
    unit.text = 'طن';
  }

  void dispose() {
    name.dispose();
    area.dispose();
    yieldPerFeddan.dispose();
    price.dispose();
    costs.dispose();
    unit.dispose();
  }
}

class _ProfitabilityPageState extends State<ProfitabilityPage> {
  static const _storageKey = 'core_profitability_inputs';

  final _forms = [_CropFormControllers(), _CropFormControllers()];
  List<CropProfitResult>? _results;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    for (final form in _forms) {
      form.dispose();
    }
    super.dispose();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty || !mounted) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        setState(() {
          for (var i = 0; i < decoded.length && i < _forms.length; i++) {
            final item = decoded[i];
            if (item is Map<String, dynamic>) {
              _forms[i].fill(CropProfitInput.fromJson(item));
            }
          }
        });
      }
    } catch (_) {
      // مدخلات محفوظة تالفة: تبدأ الحقول فارغة دون تعطيل الصفحة.
    }
  }

  CropProfitInput? _readForm(int index, String fallbackName) {
    final form = _forms[index];
    final area = parseArabicNumber(form.area.text);
    final yieldPerFeddan = parseArabicNumber(form.yieldPerFeddan.text);
    final price = parseArabicNumber(form.price.text);
    final costs = parseArabicNumber(form.costs.text);
    if (area == null || area <= 0) {
      _error = 'ادخل مساحة صحيحة أكبر من صفر لـ$fallbackName.';
      return null;
    }
    if (yieldPerFeddan == null || yieldPerFeddan <= 0) {
      _error = 'ادخل إنتاجية الفدان لـ$fallbackName.';
      return null;
    }
    if (price == null || price <= 0) {
      _error = 'ادخل سعر الوحدة الذي تتوقعه أو تعاقدت عليه لـ$fallbackName.';
      return null;
    }
    if (costs == null || costs < 0) {
      _error = 'ادخل تكاليف الفدان لـ$fallbackName (يمكن أن تكون صفرًا).';
      return null;
    }
    final name = form.name.text.trim();
    final unit = form.unit.text.trim();
    return CropProfitInput(
      name: name.isEmpty ? fallbackName : name,
      areaFeddan: area,
      yieldPerFeddan: yieldPerFeddan,
      pricePerUnit: price,
      costsPerFeddan: costs,
      unit: unit.isEmpty ? 'طن' : unit,
    );
  }

  Future<void> _calculate() async {
    setState(() => _error = null);
    final first = _readForm(0, 'المحصول الأول');
    final second = first == null ? null : _readForm(1, 'المحصول الثاني');
    if (first == null || second == null) {
      setState(() => _results = null);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode([first.toJson(), second.toJson()]),
    );
    if (!mounted) return;
    setState(() {
      _results = [calculateCropProfit(first), calculateCropProfit(second)];
    });
    _showMessage(context, 'اتحسبت الربحية واتحفظت مدخلاتك على الجهاز.');
  }

  Future<void> _clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    if (!mounted) return;
    setState(() {
      for (final form in _forms) {
        form.clear();
      }
      _results = null;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return _HasadPage(
      title: 'حاسبة الربحية',
      body: ListView(
        padding: _pagePadding,
        children: [
          const _InfoCard(
            children: [
              _CardTitle('قارن محصولين بأرقامك أنت',
                  icon: Icons.calculate_outlined),
              SizedBox(height: 8),
              _BodyText(
                'ادخل المساحة وإنتاجية الفدان وسعر الوحدة وتكاليف الفدان '
                'لكل محصول. لا توجد أسعار افتراضية في الحاسبة، والنتيجة '
                'تقدير مبني على أرقامك فقط وليست سعر سوق.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          _cropFormCard(0, 'المحصول الأول'),
          const SizedBox(height: 12),
          _cropFormCard(1, 'المحصول الثاني'),
          if (_error != null) ...[
            const SizedBox(height: 12),
            _InfoCard(
              children: [
                Row(
                  children: [
                    const Icon(Icons.error_outline, color: Colors.red),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.red, height: 1.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const Key('profit_calculate'),
                  style: _greenButtonStyle(),
                  onPressed: _calculate,
                  icon: const Icon(Icons.compare_arrows),
                  label: const Text('احسب وقارن'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _clearAll,
                icon: const Icon(Icons.clear_all),
                label: const Text('مسح'),
              ),
            ],
          ),
          if (results != null) ...[
            const SizedBox(height: 12),
            _comparisonCard(results[0], results[1]),
            const SizedBox(height: 12),
            _resultCard(results[0]),
            const SizedBox(height: 12),
            _resultCard(results[1]),
          ],
        ],
      ),
    );
  }

  Widget _cropFormCard(int index, String title) {
    final form = _forms[index];
    return _InfoCard(
      children: [
        _CardTitle(title, icon: Icons.eco_outlined),
        const SizedBox(height: 12),
        _HasadField(
          controller: form.name,
          label: 'اسم المحصول',
          hint: 'اكتب اسم المحصول',
          fieldKey: Key('profit_name_$index'),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _HasadField(
                controller: form.area,
                label: 'المساحة',
                suffix: 'فدان',
                numeric: true,
                fieldKey: Key('profit_area_$index'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _HasadField(
                controller: form.yieldPerFeddan,
                label: 'إنتاجية الفدان',
                numeric: true,
                fieldKey: Key('profit_yield_$index'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _HasadField(
                controller: form.unit,
                label: 'وحدة الإنتاج',
                hint: 'طن أو أردب أو قنطار',
                fieldKey: Key('profit_unit_$index'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _HasadField(
                controller: form.price,
                label: 'سعر الوحدة',
                suffix: 'جنيه',
                numeric: true,
                fieldKey: Key('profit_price_$index'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _HasadField(
          controller: form.costs,
          label: 'تكاليف الفدان كاملة',
          hint: 'تقاوي وأسمدة وري وعمالة ونقل وكل ما تدفعه للفدان',
          suffix: 'جنيه',
          numeric: true,
          fieldKey: Key('profit_costs_$index'),
        ),
      ],
    );
  }

  Widget _comparisonCard(CropProfitResult first, CropProfitResult second) {
    final comparison = compareCropProfits(first, second);
    final winner = comparison.winner;
    return _InfoCard(
      children: [
        const _CardTitle('نتيجة المقارنة', icon: Icons.emoji_events_outlined),
        const SizedBox(height: 8),
        _BodyText(
          winner == null
              ? 'المحصولان متعادلان في صافي الربح حسب أرقامك.'
              : '${winner.input.name} أعلى في صافي الربح بفرق '
                  '${formatHasadNumber(comparison.difference)} جنيه '
                  'حسب أرقامك المدخلة.',
        ),
        const SizedBox(height: 6),
        const _MutedText(
          'راجع أيضًا احتياج كل محصول للماء والعمالة وموعد الحصاد '
          'ومخاطر التسويق قبل اتخاذ القرار؛ الربحية وحدها لا تكفي.',
        ),
      ],
    );
  }

  Widget _resultCard(CropProfitResult result) {
    final input = result.input;
    String money(double value) => '${formatHasadNumber(value)} جنيه';
    return _InfoCard(
      children: [
        _CardTitle(input.name, icon: Icons.assessment_outlined),
        const SizedBox(height: 10),
        _resultRow(
          'إجمالي الإنتاج',
          '${formatHasadNumber(result.totalYield)} ${input.unit}',
        ),
        _resultRow('الإيراد المتوقع', money(result.revenue)),
        _resultRow('إجمالي التكاليف', money(result.totalCosts)),
        _resultRow('صافي الربح', money(result.profit), bold: true),
        _resultRow('صافي ربح الفدان', money(result.profitPerFeddan)),
        _resultRow(
          'هامش الربح من الإيراد',
          result.marginPercent == null
              ? 'غير محسوب'
              : '${formatHasadNumber(result.marginPercent!)}%',
        ),
        _resultRow(
          'سعر التعادل للوحدة',
          result.breakEvenPrice == null
              ? 'غير محسوب'
              : money(result.breakEvenPrice!),
        ),
        _resultRow(
          'إنتاجية التعادل للفدان',
          result.breakEvenYieldPerFeddan == null
              ? 'غير محسوبة'
              : '${formatHasadNumber(result.breakEvenYieldPerFeddan!)} '
                  '${input.unit}',
        ),
      ],
    );
  }

  Widget _resultRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            value,
            style: TextStyle(
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: bold ? hasadGreen : null,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// مقارنة النمو عبر الزمن
// ---------------------------------------------------------------------------

/// ملاحظات نمو محلية عبر الزمن مع صورة اختيارية من الجهاز.
/// تُحفظ الملاحظات ومسار الصورة على الجهاز فقط ولا تُرفع لأي خادم.
class GrowthComparisonPage extends StatefulWidget {
  const GrowthComparisonPage({super.key});

  @override
  State<GrowthComparisonPage> createState() => _GrowthComparisonPageState();
}

class _GrowthComparisonPageState extends State<GrowthComparisonPage> {
  static const _storageKey = 'core_growth_notes';

  final _cropController = TextEditingController();
  final _stageController = TextEditingController();
  final _heightController = TextEditingController();
  final _noteController = TextEditingController();

  List<GrowthNote> _notes = const [];
  bool _loading = true;
  DateTime _selectedDate = DateTime.now();
  String? _selectedImagePath;
  String? _cropFilter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cropController.dispose();
    _stageController.dispose();
    _heightController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_storageKey) ?? const [];
    final notes = <GrowthNote>[];
    for (final item in raw) {
      try {
        final decoded = jsonDecode(item);
        if (decoded is Map<String, dynamic>) {
          notes.add(GrowthNote.fromJson(decoded));
        }
      } catch (_) {
        // ملاحظة تالفة واحدة لا توقف بقية الملاحظات.
      }
    }
    notes.sort((a, b) => b.date.compareTo(a.date));
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _loading = false;
    });
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _storageKey,
      _notes.map((note) => jsonEncode(note.toJson())).toList(),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _pickImage() async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
      );
      if (picked != null && mounted) {
        setState(() => _selectedImagePath = picked.path);
        _showMessage(context, 'اتختارت الصورة، وستبقى على جهازك فقط.');
      }
    } catch (_) {
      if (mounted) {
        _showMessage(
            context, 'تعذر فتح معرض الصور الآن، ويمكن الحفظ دون صورة.');
      }
    }
  }

  Future<void> _addNote() async {
    final crop = _cropController.text.trim();
    final stage = _stageController.text.trim();
    final note = _noteController.text.trim();
    final height = parseArabicNumber(_heightController.text);
    if (crop.isEmpty) {
      _showMessage(context, 'اكتب اسم المحصول أولًا.');
      return;
    }
    if (stage.isEmpty && note.isEmpty && height == null) {
      _showMessage(
          context, 'اكتب مرحلة النمو أو ملاحظة أو الارتفاع على الأقل.');
      return;
    }
    if (_heightController.text.trim().isNotEmpty &&
        (height == null || height < 0)) {
      _showMessage(context, 'ادخل ارتفاعًا صحيحًا بالسنتيمتر أو اتركه فارغًا.');
      return;
    }
    final entry = GrowthNote(
      id: stableContentId(
        '$crop${_selectedDate.toIso8601String()}$stage$note'
        '${DateTime.now().microsecondsSinceEpoch}',
      ),
      cropName: crop,
      date: _selectedDate,
      stage: stage,
      heightCm: height,
      note: note,
      imagePath: _selectedImagePath,
    );
    setState(() {
      _notes = [entry, ..._notes]..sort((a, b) => b.date.compareTo(a.date));
      _stageController.clear();
      _heightController.clear();
      _noteController.clear();
      _selectedImagePath = null;
    });
    await _persist();
    if (mounted) _showMessage(context, 'اتحفظت ملاحظة النمو على الجهاز.');
  }

  Future<void> _deleteNote(GrowthNote note) async {
    setState(() {
      _notes = [
        for (final item in _notes)
          if (item.id != note.id) item
      ];
      if (_cropFilter != null &&
          !_notes.any((item) => item.cropName == _cropFilter)) {
        _cropFilter = null;
      }
    });
    await _persist();
    if (mounted) _showMessage(context, 'حُذفت ملاحظة النمو من الجهاز.');
  }

  @override
  Widget build(BuildContext context) {
    final crops = <String>{
      for (final note in _notes) note.cropName,
    }.toList()
      ..sort();
    final visible = _cropFilter == null
        ? _notes
        : _notes.where((note) => note.cropName == _cropFilter).toList();
    return _HasadPage(
      title: 'مقارنة النمو',
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: hasadGreen))
          : ListView(
              padding: _pagePadding,
              children: [
                _InfoCard(
                  children: [
                    const _CardTitle('سجّل حالة المحصول عبر الزمن',
                        icon: Icons.timeline_outlined),
                    const SizedBox(height: 8),
                    const _MutedText(
                      'الملاحظات والصور المختارة تبقى على جهازك ولا تُرفع. '
                      'صوّر من النقطة نفسها كل مرة لتكون المقارنة أوضح.',
                    ),
                    const SizedBox(height: 12),
                    _HasadField(
                      controller: _cropController,
                      label: 'اسم المحصول',
                      hint: 'اكتب اسم المحصول',
                      fieldKey: const Key('growth_crop'),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _HasadField(
                            controller: _stageController,
                            label: 'مرحلة النمو',
                            hint: 'إنبات، تفريع، إزهار...',
                            fieldKey: const Key('growth_stage'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _HasadField(
                            controller: _heightController,
                            label: 'الارتفاع التقريبي',
                            suffix: 'سم',
                            numeric: true,
                            fieldKey: const Key('growth_height'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _HasadField(
                      controller: _noteController,
                      label: 'ملاحظة',
                      hint: 'لون الأوراق، الري، أي إصابة أو تغير لاحظته',
                      maxLines: 2,
                      fieldKey: const Key('growth_note'),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _pickDate,
                          icon: const Icon(Icons.calendar_month_outlined),
                          label: Text('التاريخ: ${_formatDate(_selectedDate)}'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _pickImage,
                          icon: const Icon(Icons.photo_outlined),
                          label: Text(
                            _selectedImagePath == null
                                ? 'اختيار صورة (اختياري)'
                                : 'تغيير الصورة المختارة',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: const Key('growth_add'),
                      style: _greenButtonStyle(),
                      onPressed: _addNote,
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: const Text('حفظ ملاحظة النمو'),
                    ),
                  ],
                ),
                if (crops.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('كل المحاصيل'),
                        selected: _cropFilter == null,
                        onSelected: (_) => setState(() => _cropFilter = null),
                      ),
                      for (final crop in crops)
                        ChoiceChip(
                          label: Text(crop),
                          selected: _cropFilter == crop,
                          onSelected: (selected) => setState(
                            () => _cropFilter = selected ? crop : null,
                          ),
                        ),
                    ],
                  ),
                ],
                if (_cropFilter != null && visible.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _summaryCard(_cropFilter!, visible),
                ],
                const SizedBox(height: 12),
                if (visible.isEmpty)
                  const _InfoCard(
                    children: [
                      _CardTitle('لا ملاحظات بعد', icon: Icons.spa_outlined),
                      SizedBox(height: 8),
                      _BodyText(
                        'احفظ أول ملاحظة بالأعلى، ثم أضف ملاحظة جديدة '
                        'بعد أيام لتقارن النمو بنفسك.',
                      ),
                    ],
                  )
                else
                  for (final note in visible) ...[
                    _noteCard(note),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
    );
  }

  Widget _summaryCard(String crop, List<GrowthNote> notes) {
    final summary = summarizeGrowth(notes);
    final heightText = summary.heightChangeCm == null
        ? 'ادخل الارتفاع في ملاحظتين على الأقل لحساب فرق النمو.'
        : 'فرق الارتفاع بين أول وآخر قياس: '
            '${formatHasadNumber(summary.heightChangeCm!)} سم.';
    return _InfoCard(
      children: [
        _CardTitle('ملخص نمو $crop', icon: Icons.trending_up_outlined),
        const SizedBox(height: 8),
        _BodyText(
          '${summary.count} ملاحظة خلال ${summary.daysBetween} يوم. $heightText',
        ),
      ],
    );
  }

  Widget _noteCard(GrowthNote note) {
    final imagePath = note.imagePath;
    final hasImage = imagePath != null &&
        imagePath.isNotEmpty &&
        File(imagePath).existsSync();
    return _InfoCard(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasImage)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.file(
                  File(imagePath),
                  width: 76,
                  height: 76,
                  fit: BoxFit.cover,
                ),
              )
            else
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: hasadSoftGreen,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(
                  Icons.eco_outlined,
                  color: hasadGreen,
                  size: 34,
                ),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    note.cropName,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _MutedText(
                    [
                      _formatDate(note.date),
                      if (note.stage.isNotEmpty) note.stage,
                      if (note.heightCm != null)
                        'الارتفاع ${formatHasadNumber(note.heightCm!)} سم',
                    ].join(' • '),
                  ),
                  if (note.note.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _BodyText(note.note),
                  ],
                  if (imagePath != null && imagePath.isNotEmpty && !hasImage)
                    const _MutedText(
                      'الصورة المرفقة لم تعد موجودة على الجهاز، '
                      'والملاحظة النصية محفوظة.',
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'حذف الملاحظة',
              onPressed: () => _deleteNote(note),
              icon: const Icon(Icons.delete_outline, color: Colors.red),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// دليل التحقق من التقاوي المعتمدة
// ---------------------------------------------------------------------------

/// دليل إرشادي عام للتحقق من التقاوي المعتمدة قبل الشراء والزراعة.
/// لا يذكر أسماء تجارية أو أسعارًا، والمرجع دائمًا بطاقة العبوة وجهة
/// الاعتماد المذكورة عليها والجهات الزراعية المختصة.
class CertifiedSeedsPage extends StatefulWidget {
  const CertifiedSeedsPage({super.key});

  @override
  State<CertifiedSeedsPage> createState() => _CertifiedSeedsPageState();
}

class _CertifiedSeedsPageState extends State<CertifiedSeedsPage> {
  static const _checklistKey = 'core_seeds_checklist';

  static const _checklist = <(String, String)>[
    (
      'بطاقة بيانات واضحة على العبوة',
      'اسم المحصول والصنف، وجهة الإنتاج أو الاعتماد، وبيانات يمكن '
          'الرجوع إليها عند الحاجة.',
    ),
    (
      'رقم اللوط وتاريخ الإنتاج أو الصلاحية',
      'مقروءان على البطاقة، والتاريخ ما زال مناسبًا لموسم الزراعة.',
    ),
    (
      'نسبة الإنبات والنقاوة مكتوبتان',
      'القيم مذكورة على البطاقة نفسها، لا وعود شفهية فقط من البائع.',
    ),
    (
      'عبوة سليمة ومغلقة بإحكام',
      'لا تمزق ولا إعادة خياطة مشبوهة ولا بلل أو عفن أو حشرات ظاهرة.',
    ),
    (
      'شراء من منفذ موثوق مع فاتورة',
      'احتفظ بالفاتورة وبطاقة العبوة حتى بعد الإنبات والحصاد.',
    ),
    (
      'مطابقة الصنف لميعاد الزراعة والمنطقة',
      'اسأل الإدارة الزراعية أو مهندسًا تثق به عن ملاءمة الصنف '
          'لميعادك وأرضك قبل الشراء.',
    ),
  ];

  Set<int> _checked = {};
  final _totalSeedsController = TextEditingController();
  final _germinatedController = TextEditingController();
  String? _germinationResult;

  @override
  void initState() {
    super.initState();
    _loadChecklist();
  }

  @override
  void dispose() {
    _totalSeedsController.dispose();
    _germinatedController.dispose();
    super.dispose();
  }

  Future<void> _loadChecklist() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_checklistKey) ?? const [];
    if (!mounted) return;
    setState(() {
      _checked = {
        for (final value in saved)
          if (int.tryParse(value) != null) int.parse(value),
      };
    });
  }

  Future<void> _toggleCheck(int index, bool? value) async {
    setState(() {
      _checked = {..._checked};
      if (value == true) {
        _checked.add(index);
      } else {
        _checked.remove(index);
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _checklistKey,
      _checked.map((item) => '$item').toList(),
    );
  }

  Future<void> _resetChecklist() async {
    setState(() => _checked = {});
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_checklistKey);
    if (mounted) _showMessage(context, 'اتصفّرت قائمة التحقق.');
  }

  void _calculateGermination() {
    final total = parseArabicNumber(_totalSeedsController.text)?.round();
    final germinated = parseArabicNumber(_germinatedController.text)?.round();
    if (total == null || germinated == null) {
      setState(() {
        _germinationResult = 'ادخل عدد بذور العينة وعدد ما أنبت منها.';
      });
      return;
    }
    final percent = germinationPercent(germinated: germinated, total: total);
    setState(() {
      _germinationResult = percent == null
          ? 'راجع الأعداد: المنبت لا يزيد عن إجمالي العينة، '
              'والإجمالي أكبر من صفر.'
          : 'نسبة إنبات عينتك ${formatHasadNumber(percent)}%. '
              'قارنها بالنسبة المكتوبة على بطاقة العبوة، ولا تعتمد '
              'على عينة صغيرة وحدها في الحكم النهائي.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final progress =
        _checklist.isEmpty ? 0.0 : _checked.length / _checklist.length;
    return _HasadPage(
      title: 'التقاوي المعتمدة',
      body: ListView(
        padding: _pagePadding,
        children: [
          const _InfoCard(
            children: [
              _CardTitle('يعني إيه تقاوي معتمدة؟',
                  icon: Icons.verified_outlined),
              SizedBox(height: 8),
              _BodyText(
                'هي تقاوي خضعت لفحص واعتماد من جهة مختصة، وتُباع في '
                'عبوات تحمل بطاقة بيانات بالصنف ورقم اللوط ونسب الإنبات '
                'والنقاوة. الاعتماد يقلل مخاطر الخلط وضعف الإنبات، '
                'لكنه لا يغني عن فحص العبوة وتاريخها بنفسك.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          _InfoCard(
            children: [
              const _CardTitle('قائمة التحقق قبل الشراء',
                  icon: Icons.fact_check_outlined),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: progress,
                color: hasadGreen,
                backgroundColor: hasadSoftGreen,
                borderRadius: BorderRadius.circular(16),
              ),
              const SizedBox(height: 8),
              Text(
                'أنجزت ${_checked.length} من ${_checklist.length} بنود، '
                'وتُحفظ علاماتك على الجهاز.',
              ),
              const SizedBox(height: 6),
              for (var i = 0; i < _checklist.length; i++)
                CheckboxListTile(
                  key: Key('seeds_check_$i'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  activeColor: hasadGreen,
                  value: _checked.contains(i),
                  onChanged: (value) => _toggleCheck(i, value),
                  title: Text(
                    _checklist[i].$1,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(_checklist[i].$2),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _resetChecklist,
                icon: const Icon(Icons.restart_alt),
                label: const Text('تصفير القائمة'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const _InfoCard(
            children: [
              _CardTitle('اختبار إنبات بسيط في البيت',
                  icon: Icons.science_outlined),
              SizedBox(height: 10),
              _StepRow(1, 'خذ عينة عشوائية صغيرة من أماكن مختلفة في العبوة.'),
              _StepRow(2, 'ضعها على قماش أو مناديل مبللة دون إغراقها بالماء.'),
              _StepRow(3, 'حافظ على الرطوبة وافحصها يوميًا حتى يستقر الإنبات.'),
              _StepRow(4, 'عدّ البذور المنبتة واحسب النسبة بالحاسبة التالية.'),
              SizedBox(height: 6),
              _MutedText(
                'مدة الإنبات تختلف باختلاف المحصول؛ اسأل مختصًا عن '
                'المدة المناسبة لمحصولك، والنتيجة مؤشر مساعد لا بديل '
                'عن فحص جهة الاعتماد.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          _InfoCard(
            children: [
              const _CardTitle('حاسبة نسبة إنبات العينة',
                  icon: Icons.percent_outlined),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _HasadField(
                      controller: _totalSeedsController,
                      label: 'عدد بذور العينة',
                      numeric: true,
                      fieldKey: const Key('seeds_total'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _HasadField(
                      controller: _germinatedController,
                      label: 'عدد ما أنبت',
                      numeric: true,
                      fieldKey: const Key('seeds_germinated'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const Key('seeds_calculate'),
                style: _greenButtonStyle(),
                onPressed: _calculateGermination,
                icon: const Icon(Icons.calculate_outlined),
                label: const Text('احسب النسبة'),
              ),
              if (_germinationResult != null) ...[
                const SizedBox(height: 12),
                _BodyText(_germinationResult!),
              ],
            ],
          ),
          const SizedBox(height: 12),
          const _InfoCard(
            children: [
              _CardTitle('عند الشك أو وجود مشكلة',
                  icon: Icons.support_agent_outlined),
              SizedBox(height: 8),
              _BodyText(
                'احتفظ بالعبوة والبطاقة والفاتورة، وتواصل مع جهة الاعتماد '
                'المذكورة على البطاقة أو مديرية الزراعة والإدارة الزراعية '
                'في منطقتك، واشرح المشكلة برقم اللوط وتاريخ الشراء. '
                'لا تزرع كمية كبيرة من تقاوي مشكوك فيها قبل التحقق.',
              ),
              SizedBox(height: 6),
              _MutedText(
                'هذا دليل إرشادي عام، ولا يذكر أسماء تجارية أو أسعارًا؛ '
                'المرجع النهائي بطاقة العبوة والجهات المختصة.',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

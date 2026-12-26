import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// صفحات مراحل الخطة الجديدة في تطبيق «حصاد».
///
/// كل صفحة هنا تعمل محليًا بالكامل على جهاز المستخدم وتحفظ بياناتها في
/// [SharedPreferences] فقط: لا يوجد خادم مشترك، ولا تصل البيانات إلى
/// مستخدمين آخرين، ولا توجد أسعار أو بيانات مقترحة من التطبيق — كل سعر
/// أو قيمة يظهر هنا أدخله المستخدم بنفسه.

const Color roadmapGreen = Color(0xFF1B5E20);
const Color roadmapBackground = Color(0xFFF5F7F5);
const Color roadmapInk = Color(0xFF17251A);
const Color roadmapMuted = Color(0xFF526158);
const Color _border = Color(0xFFDCE7DA);
const String _font = 'Cairo';

// ---------------------------------------------------------------------------
// أدوات حسابية نقية (قابلة للاختبار بدون واجهة)
// ---------------------------------------------------------------------------

/// يحوّل الأرقام العربية المشرقية (٠١٢٣) والفاصلة العربية إلى صيغة يقبلها
/// [double.tryParse]، ويعيد `null` إذا لم يكن النص رقمًا صالحًا.
double? parseArabicNumber(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final a = arabicDigits.indexOf(ch);
    final p = persianDigits.indexOf(ch);
    if (a >= 0) {
      buffer.write(a);
    } else if (p >= 0) {
      buffer.write(p);
    } else if (ch == '٫' || ch == ',') {
      buffer.write('.');
    } else if (ch == '٬' || ch == ' ') {
      continue;
    } else {
      buffer.write(ch);
    }
  }
  text = buffer.toString();
  return double.tryParse(text);
}

/// تطبيع نص عربي للمقارنة (أسماء محاصيل/أماكن): توحيد الهمزات والتاء
/// المربوطة والألف المقصورة وإزالة المسافات الزائدة.
String normalizeArabicText(String input) {
  return input
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp('[إأآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ـ', '');
}

/// حساب مؤشر NDVI من قيمتي الانعكاس في نطاقي الأشعة تحت الحمراء القريبة
/// (NIR) والأحمر (Red): ‏NDVI = (NIR − Red) / (NIR + Red).
///
/// يعيد `null` إذا كانت القيم غير صالحة (سالبة أو مجموعهما صفر).
double? computeNdvi({required double nir, required double red}) {
  if (nir.isNaN || red.isNaN || nir < 0 || red < 0) return null;
  final sum = nir + red;
  if (sum == 0) return null;
  return (nir - red) / sum;
}

/// تفسير حذر لقيمة NDVI. هذه نطاقات استرشادية عامة فقط؛ التفسير الدقيق
/// يعتمد على المحصول ومرحلة النمو ولون التربة ووجود سحب أو ظل.
String ndviInterpretation(double value) {
  if (value < 0) {
    return 'قيمة سالبة: غالبًا ماء أو سحب أو ظل، أو قيم إدخال غير مضبوطة. '
        'راجع القيم ومصدرها قبل أي قرار.';
  }
  if (value < 0.1) {
    return 'قيمة منخفضة جدًا: غالبًا تربة عارية أو صخور أو غطاء نباتي شبه '
        'منعدم، وقد تظهر في بداية الإنبات أيضًا.';
  }
  if (value < 0.3) {
    return 'غطاء نباتي خفيف أو نمو مبكر، وقد يشير إلى إجهاد أو نقص كثافة '
        'إذا كان المحصول في مرحلة متقدمة. قارن بقراءات سابقة لنفس القطعة.';
  }
  if (value < 0.5) {
    return 'نمو متوسط إلى جيد في الغالب، مع مراعاة مرحلة النمو ونوع المحصول.';
  }
  if (value < 0.7) {
    return 'غطاء نباتي جيد وكثيف نسبيًا في الغالب، ولا يعني وحده غياب '
        'الأمراض أو نقص العناصر.';
  }
  return 'غطاء نباتي كثيف جدًا في الغالب. القيم المرتفعة جدًا قد تتشبع '
      'ولا تُظهر فروقًا دقيقة في صحة النبات.';
}

/// تقدير تكلفة حجز من سعر أدخله صاحب المعدة/العامل وعدد الأيام.
/// يعيد `null` إذا لم يُدخل سعر.
double? bookingEstimate({double? pricePerUnit, required double units}) {
  if (pricePerUnit == null || units <= 0) return null;
  return pricePerUnit * units;
}

// ---------------------------------------------------------------------------
// التوأم الرقمي: تقدير خطر نوعي استرشادي
// ---------------------------------------------------------------------------

enum TwinScenario { heat, frost, wind, rain }

extension TwinScenarioLabel on TwinScenario {
  String get label => switch (this) {
        TwinScenario.heat => 'موجة حرارة',
        TwinScenario.frost => 'صقيع / برودة شديدة',
        TwinScenario.wind => 'رياح شديدة',
        TwinScenario.rain => 'مطر غزير',
      };
}

enum RiskLevel { low, moderate, high, severe }

extension RiskLevelLabel on RiskLevel {
  String get label => switch (this) {
        RiskLevel.low => 'خطر منخفض',
        RiskLevel.moderate => 'خطر متوسط',
        RiskLevel.high => 'خطر مرتفع',
        RiskLevel.severe => 'خطر شديد',
      };

  Color get color => switch (this) {
        RiskLevel.low => const Color(0xFF2E7D32),
        RiskLevel.moderate => const Color(0xFFEF6C00),
        RiskLevel.high => const Color(0xFFC62828),
        RiskLevel.severe => const Color(0xFF6A1B1B),
      };
}

class TwinAssessment {
  const TwinAssessment({
    required this.level,
    required this.score,
    required this.reasons,
    required this.plan,
  });

  final RiskLevel level;

  /// درجة نوعية من 0 إلى 100 لترتيب الخطورة فقط، وليست احتمالًا إحصائيًا.
  final int score;
  final List<String> reasons;
  final List<String> plan;
}

/// تقدير نوعي استرشادي لخطر سيناريو طقس على محصول، من مدخلات المستخدم.
///
/// هذا نموذج قواعد مبسط وليس تنبؤًا مؤكدًا ولا بديلًا عن نشرات الطقس
/// الرسمية أو معاينة الحقل؛ حساسية المحاصيل تختلف حسب النوع والصنف.
TwinAssessment assessTwinRisk({
  required TwinScenario scenario,
  required String crop,
  required String growthStage,
  required double soilMoisturePercent,
  double? temperatureC,
  double? windKmh,
  double? rainfallMm,
  int durationDays = 1,
}) {
  var score = 0;
  final reasons = <String>[];
  final plan = <String>[];
  final moisture = soilMoisturePercent.clamp(0, 100).toDouble();
  final sensitiveStage = growthStage == 'إزهار' ||
      growthStage == 'عقد ثمار' ||
      growthStage == 'إنبات';

  switch (scenario) {
    case TwinScenario.heat:
      final t = temperatureC;
      if (t == null) {
        score += 20;
        reasons.add('لم تُدخل درجة حرارة، فالتقدير ناقص ويحتاج قيمة متوقعة.');
      } else if (t >= 42) {
        score += 55;
        reasons.add(
            'حرارة شديدة (${t.toStringAsFixed(0)}°) ترفع النتح وإجهاد النبات.');
      } else if (t >= 38) {
        score += 40;
        reasons.add(
            'حرارة مرتفعة (${t.toStringAsFixed(0)}°) قد تسبب إجهادًا مائيًا.');
      } else if (t >= 35) {
        score += 25;
        reasons.add('حرارة أعلى من المعتاد (${t.toStringAsFixed(0)}°).');
      } else {
        score += 10;
        reasons.add(
            'الحرارة المدخلة (${t.toStringAsFixed(0)}°) ليست شديدة غالبًا.');
      }
      if (moisture < 25) {
        score += 25;
        reasons.add(
            'رطوبة التربة منخفضة (${moisture.toStringAsFixed(0)}٪) فتقل قدرة النبات على التحمل.');
      } else if (moisture < 40) {
        score += 12;
        reasons.add(
            'رطوبة التربة متوسطة إلى منخفضة (${moisture.toStringAsFixed(0)}٪).');
      }
      plan.addAll([
        'ريّ خفيف في الصباح الباكر أو آخر النهار قبل ذروة الحرارة إن أمكن.',
        'تجنب التسميد والرش وقت الظهيرة حتى لا يزيد الإجهاد.',
        'فحص الذبول المؤقت ظهرًا وعودة النبات مساءً قبل اتخاذ قرار ري إضافي.',
        'تظليل الشتلات الصغيرة مؤقتًا إن كانت متاحة وسهلة التنفيذ.',
      ]);
    case TwinScenario.frost:
      final t = temperatureC;
      if (t == null) {
        score += 20;
        reasons
            .add('لم تُدخل درجة حرارة صغرى، فالتقدير ناقص ويحتاج قيمة متوقعة.');
      } else if (t <= -2) {
        score += 55;
        reasons.add(
            'حرارة تحت الصفر بوضوح (${t.toStringAsFixed(0)}°) خطر تجمد مباشر.');
      } else if (t <= 0) {
        score += 45;
        reasons
            .add('حرارة حول الصفر (${t.toStringAsFixed(0)}°) خطر صقيع حقيقي.');
      } else if (t <= 3) {
        score += 30;
        reasons.add(
            'برودة شديدة (${t.toStringAsFixed(0)}°) قد يتشكل معها صقيع موضعي.');
      } else if (t <= 5) {
        score += 15;
        reasons.add('برودة ملحوظة (${t.toStringAsFixed(0)}°) تستدعي المتابعة.');
      } else {
        score += 5;
        reasons.add(
            'الحرارة المدخلة (${t.toStringAsFixed(0)}°) لا تشير لصقيع غالبًا.');
      }
      if (moisture < 30) {
        score += 15;
        reasons.add('التربة الجافة تبرد أسرع ليلًا، ما يزيد خطر الصقيع.');
      }
      plan.addAll([
        'ريّ خفيف قبل ليلة الصقيع إن كانت التربة جافة، فالتربة الرطبة تحتفظ بالحرارة أكثر.',
        'تغطية الشتلات والنباتات الحساسة بأغطية مناسبة قبل الغروب.',
        'تأجيل التقليم والتسميد النيتروجيني الذي يدفع نموًا غضًا حساسًا للبرد.',
        'فحص الأوراق صباحًا بعد ذوبان الصقيع قبل الحكم على حجم الضرر.',
      ]);
    case TwinScenario.wind:
      final w = windKmh;
      if (w == null) {
        score += 20;
        reasons.add('لم تُدخل سرعة رياح، فالتقدير ناقص ويحتاج قيمة متوقعة.');
      } else if (w >= 60) {
        score += 55;
        reasons.add(
            'رياح عاصفة (${w.toStringAsFixed(0)} كم/ساعة) خطر رقاد وكسر مرتفع.');
      } else if (w >= 45) {
        score += 40;
        reasons.add(
            'رياح قوية (${w.toStringAsFixed(0)} كم/ساعة) قد تسبب رقادًا وتمزق أوراق.');
      } else if (w >= 30) {
        score += 25;
        reasons.add(
            'رياح نشطة (${w.toStringAsFixed(0)} كم/ساعة) تزيد فقد الماء والاحتكاك.');
      } else if (w >= 20) {
        score += 12;
        reasons.add('رياح متوسطة (${w.toStringAsFixed(0)} كم/ساعة).');
      } else {
        score += 5;
        reasons.add(
            'الرياح المدخلة (${w.toStringAsFixed(0)} كم/ساعة) هادئة غالبًا.');
      }
      if (growthStage == 'نضج' || growthStage == 'حصاد') {
        score += 12;
        reasons.add('المحصول في مرحلة متقدمة، والرقاد الآن أصعب في التعويض.');
      }
      if (moisture > 80) {
        score += 10;
        reasons.add('تربة شديدة الرطوبة تضعف تثبيت الجذور أمام الرياح.');
      }
      plan.addAll([
        'تثبيت الدعامات والأوتاد وربط النباتات الطويلة قبل اشتداد الرياح.',
        'تأجيل الرش حتى تهدأ الرياح حتى لا يضيع المبيد أو ينجرف.',
        'فحص خطوط الري والتغطية البلاستيكية وتثبيت أطرافها.',
        'بعد العاصفة: حصر الرقاد والكسور قبل أي تدخل علاجي.',
      ]);
    case TwinScenario.rain:
      final r = rainfallMm;
      if (r == null) {
        score += 20;
        reasons.add('لم تُدخل كمية مطر، فالتقدير ناقص ويحتاج قيمة متوقعة.');
      } else if (r >= 50) {
        score += 55;
        reasons.add(
            'مطر غزير جدًا (${r.toStringAsFixed(0)} مم) خطر غمر واختناق جذور.');
      } else if (r >= 30) {
        score += 40;
        reasons.add(
            'مطر غزير (${r.toStringAsFixed(0)} مم) قد يسبب تجمع مياه وانجراف تربة.');
      } else if (r >= 15) {
        score += 25;
        reasons.add('مطر متوسط إلى غزير (${r.toStringAsFixed(0)} مم).');
      } else if (r >= 5) {
        score += 12;
        reasons.add('مطر خفيف إلى متوسط (${r.toStringAsFixed(0)} مم).');
      } else {
        score += 5;
        reasons.add(
            'كمية المطر المدخلة (${r.toStringAsFixed(0)} مم) محدودة غالبًا.');
      }
      if (moisture > 80) {
        score += 20;
        reasons.add(
            'التربة مشبعة تقريبًا (${moisture.toStringAsFixed(0)}٪) فقدرتها على امتصاص مطر جديد ضعيفة.');
      } else if (moisture > 65) {
        score += 10;
        reasons.add(
            'رطوبة التربة مرتفعة (${moisture.toStringAsFixed(0)}٪) قبل المطر.');
      }
      if (growthStage == 'حصاد') {
        score += 15;
        reasons.add('المطر وقت الحصاد يهدد جودة المحصول وتجفيفه.');
      }
      plan.addAll([
        'فتح وتنظيف مصارف الحقل قبل المطر وتصريف أي تجمعات بعده بسرعة.',
        'تأجيل الري والتسميد حتى تجف التربة نسبيًا بعد المطر.',
        'مراقبة علامات أعفان الجذور والأمراض الفطرية في الأيام التالية.',
        'تجنب دخول المعدات الثقيلة على تربة مبللة حتى لا تنضغط.',
      ]);
  }

  if (sensitiveStage && scenario != TwinScenario.wind) {
    score += 12;
    reasons.add('مرحلة «$growthStage» من المراحل الحساسة نسبيًا للإجهاد.');
  }
  if (durationDays >= 3) {
    score += 10;
    reasons.add('استمرار السيناريو $durationDays أيام يضاعف الإجهاد التراكمي.');
  } else if (durationDays == 2) {
    score += 5;
    reasons.add('استمرار السيناريو يومين يزيد الإجهاد عن يوم واحد.');
  }
  if (crop.trim().isNotEmpty) {
    reasons.add(
      'حساسية «${crop.trim()}» الفعلية تختلف حسب الصنف وعمر النبات وحالته الصحية، '
      'وهذا التقدير لا يعرف صنفك تحديدًا.',
    );
  }
  plan.add(
      'تابع نشرة طقس رسمية ومعاينة الحقل، وحدّث المدخلات إذا تغيرت التوقعات.');

  final clamped = score.clamp(0, 100);
  final level = clamped < 30
      ? RiskLevel.low
      : clamped < 55
          ? RiskLevel.moderate
          : clamped < 75
              ? RiskLevel.high
              : RiskLevel.severe;
  return TwinAssessment(
    level: level,
    score: clamped,
    reasons: reasons,
    plan: plan,
  );
}

// ---------------------------------------------------------------------------
// البورصة المحلية: نماذج ومطابقة مبدئية
// ---------------------------------------------------------------------------

class ExchangeOffer {
  const ExchangeOffer({
    required this.id,
    required this.crop,
    required this.quantityKg,
    this.pricePerKg,
    this.location = '',
    this.availableDate = '',
    this.sellerName = '',
    this.phone = '',
    this.notes = '',
    this.isOpen = true,
  });

  final String id;
  final String crop;
  final double quantityKg;

  /// سعر الكيلو كما أدخله البائع بنفسه، أو `null` إذا لم يُدخل سعرًا.
  final double? pricePerKg;
  final String location;
  final String availableDate;
  final String sellerName;
  final String phone;
  final String notes;
  final bool isOpen;

  ExchangeOffer copyWith({bool? isOpen}) => ExchangeOffer(
        id: id,
        crop: crop,
        quantityKg: quantityKg,
        pricePerKg: pricePerKg,
        location: location,
        availableDate: availableDate,
        sellerName: sellerName,
        phone: phone,
        notes: notes,
        isOpen: isOpen ?? this.isOpen,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'crop': crop,
        'quantityKg': quantityKg,
        'pricePerKg': pricePerKg,
        'location': location,
        'availableDate': availableDate,
        'sellerName': sellerName,
        'phone': phone,
        'notes': notes,
        'isOpen': isOpen,
      };

  factory ExchangeOffer.fromJson(Map<String, dynamic> json) => ExchangeOffer(
        id: '${json['id'] ?? ''}',
        crop: '${json['crop'] ?? ''}',
        quantityKg: (json['quantityKg'] as num?)?.toDouble() ?? 0,
        pricePerKg: (json['pricePerKg'] as num?)?.toDouble(),
        location: '${json['location'] ?? ''}',
        availableDate: '${json['availableDate'] ?? ''}',
        sellerName: '${json['sellerName'] ?? ''}',
        phone: '${json['phone'] ?? ''}',
        notes: '${json['notes'] ?? ''}',
        isOpen: json['isOpen'] != false,
      );
}

class ExchangeBuyRequest {
  const ExchangeBuyRequest({
    required this.id,
    required this.crop,
    required this.quantityKg,
    this.maxPricePerKg,
    this.location = '',
    this.neededDate = '',
    this.buyerName = '',
    this.phone = '',
    this.notes = '',
    this.isOpen = true,
  });

  final String id;
  final String crop;
  final double quantityKg;

  /// أقصى سعر للكيلو كما أدخله المشتري بنفسه، أو `null` إذا لم يُدخل سعرًا.
  final double? maxPricePerKg;
  final String location;
  final String neededDate;
  final String buyerName;
  final String phone;
  final String notes;
  final bool isOpen;

  ExchangeBuyRequest copyWith({bool? isOpen}) => ExchangeBuyRequest(
        id: id,
        crop: crop,
        quantityKg: quantityKg,
        maxPricePerKg: maxPricePerKg,
        location: location,
        neededDate: neededDate,
        buyerName: buyerName,
        phone: phone,
        notes: notes,
        isOpen: isOpen ?? this.isOpen,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'crop': crop,
        'quantityKg': quantityKg,
        'maxPricePerKg': maxPricePerKg,
        'location': location,
        'neededDate': neededDate,
        'buyerName': buyerName,
        'phone': phone,
        'notes': notes,
        'isOpen': isOpen,
      };

  factory ExchangeBuyRequest.fromJson(Map<String, dynamic> json) =>
      ExchangeBuyRequest(
        id: '${json['id'] ?? ''}',
        crop: '${json['crop'] ?? ''}',
        quantityKg: (json['quantityKg'] as num?)?.toDouble() ?? 0,
        maxPricePerKg: (json['maxPricePerKg'] as num?)?.toDouble(),
        location: '${json['location'] ?? ''}',
        neededDate: '${json['neededDate'] ?? ''}',
        buyerName: '${json['buyerName'] ?? ''}',
        phone: '${json['phone'] ?? ''}',
        notes: '${json['notes'] ?? ''}',
        isOpen: json['isOpen'] != false,
      );
}

class ExchangeMatch {
  const ExchangeMatch({
    required this.offer,
    required this.request,
    required this.quantityKg,
    required this.score,
    required this.reasons,
  });

  final ExchangeOffer offer;
  final ExchangeBuyRequest request;

  /// الكمية القابلة للتلبية مبدئيًا: الأصغر بين العرض والطلب.
  final double quantityKg;

  /// درجة توافق نوعية لترتيب النتائج فقط.
  final int score;
  final List<String> reasons;
}

/// مطابقة مبدئية محلية بين عروض بيع وطلبات شراء مفتوحة لنفس المحصول.
///
/// إذا أدخل الطرفان سعرًا وكان سعر العرض أعلى من أقصى سعر للمشتري تُستبعد
/// المطابقة. لا تعني المطابقة اتفاقًا ملزمًا لأي طرف.
List<ExchangeMatch> findExchangeMatches(
  List<ExchangeOffer> offers,
  List<ExchangeBuyRequest> requests,
) {
  final matches = <ExchangeMatch>[];
  for (final offer in offers.where((o) => o.isOpen && o.quantityKg > 0)) {
    for (final request in requests.where((r) => r.isOpen && r.quantityKg > 0)) {
      if (normalizeArabicText(offer.crop) !=
          normalizeArabicText(request.crop)) {
        continue;
      }
      final reasons = <String>['نفس المحصول: ${offer.crop}'];
      var score = 50;
      final price = offer.pricePerKg;
      final maxPrice = request.maxPricePerKg;
      if (price != null && maxPrice != null) {
        if (price > maxPrice) continue;
        score += 25;
        reasons.add('سعر العرض داخل الحد الأقصى الذي أدخله المشتري');
      } else if (price != null || maxPrice != null) {
        score += 5;
        reasons.add('أحد الطرفين لم يُدخل سعرًا، فيحتاج السعر لاتفاق مباشر');
      } else {
        reasons.add('لم يُدخل أي طرف سعرًا، فيحتاج السعر لاتفاق مباشر');
      }
      if (offer.location.trim().isNotEmpty &&
          normalizeArabicText(offer.location) ==
              normalizeArabicText(request.location)) {
        score += 15;
        reasons.add('نفس المكان المدخل: ${offer.location}');
      }
      final available = DateTime.tryParse(offer.availableDate);
      final needed = DateTime.tryParse(request.neededDate);
      if (available != null && needed != null) {
        if (!available.isAfter(needed)) {
          score += 10;
          reasons.add('تاريخ الإتاحة قبل تاريخ الاحتياج أو في نفس اليوم');
        } else {
          score -= 15;
          reasons.add('تاريخ الإتاحة بعد تاريخ الاحتياج المدخل');
        }
      }
      final quantity = offer.quantityKg < request.quantityKg
          ? offer.quantityKg
          : request.quantityKg;
      if (quantity >= request.quantityKg) {
        reasons.add('العرض يغطي كمية الطلب كاملة مبدئيًا');
      } else {
        reasons.add('العرض يغطي جزءًا من كمية الطلب فقط');
      }
      matches.add(ExchangeMatch(
        offer: offer,
        request: request,
        quantityKg: quantity,
        score: score.clamp(0, 100),
        reasons: reasons,
      ));
    }
  }
  matches.sort((a, b) => b.score.compareTo(a.score));
  return matches;
}

// ---------------------------------------------------------------------------
// تخزين محلي مشترك
// ---------------------------------------------------------------------------

class _LocalStore {
  static Future<List<Map<String, dynamic>>> load(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(key) ?? const <String>[];
    final items = <Map<String, dynamic>>[];
    for (final entry in raw) {
      try {
        final decoded = jsonDecode(entry);
        if (decoded is Map<String, dynamic>) items.add(decoded);
      } catch (_) {
        // عنصر تالف يُتجاهل بدل أن يعطّل الصفحة كلها.
      }
    }
    return items;
  }

  static Future<void> save(
    String key,
    List<Map<String, dynamic>> items,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      key,
      items.map(jsonEncode).toList(growable: false),
    );
  }
}

String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

String _todayText() {
  final now = DateTime.now();
  final m = now.month.toString().padLeft(2, '0');
  final d = now.day.toString().padLeft(2, '0');
  return '${now.year}-$m-$d';
}

String _fmtNum(double value) {
  if (value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(2);
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> _confirmDelete(BuildContext context, String what) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تأكيد الحذف'),
        content: Text('سيُحذف $what من هذا الجهاز نهائيًا. هل أنت متأكد؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
    ),
  );
  return result ?? false;
}

// ---------------------------------------------------------------------------
// مكوّنات واجهة مشتركة
// ---------------------------------------------------------------------------

class _RoadmapScaffold extends StatelessWidget {
  const _RoadmapScaffold({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.child,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: DefaultTextStyle.merge(
        style: const TextStyle(
          fontFamily: _font,
          color: roadmapInk,
          fontSize: 15,
          height: 1.5,
        ),
        child: Scaffold(
          backgroundColor: roadmapBackground,
          appBar: AppBar(
            backgroundColor: roadmapGreen,
            foregroundColor: Colors.white,
            elevation: 0,
            title: Row(
              children: [
                Icon(icon),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontFamily: _font,
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          fontFamily: _font,
                          fontSize: 12.5,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          body: SafeArea(child: child),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _border),
      ),
      // طبقة Material حتى تظهر تأثيرات لمس عناصر ListTile داخل البطاقة.
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Row(
        children: [
          Icon(icon, color: roadmapGreen, size: 21),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontFamily: _font,
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: roadmapGreen,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoteBox extends StatelessWidget {
  const _NoteBox(this.text, {this.icon = Icons.info_outline});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFFE082)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: const Color(0xFF8D6E00), size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.label,
    this.hint,
    this.keyboardType,
    this.maxLines = 1,
    this.fieldKey,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final TextInputType? keyboardType;
  final int maxLines;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        key: fieldKey,
        controller: controller,
        keyboardType: keyboardType,
        maxLines: maxLines,
        style: const TextStyle(fontFamily: _font, fontSize: 15),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          labelStyle: const TextStyle(fontFamily: _font),
          hintStyle: const TextStyle(fontFamily: _font, color: roadmapMuted),
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: _border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: roadmapGreen, width: 1.6),
          ),
        ),
      ),
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow({
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (optionValue, label) in options)
            ChoiceChip(
              label: Text(label, style: const TextStyle(fontFamily: _font)),
              selected: optionValue == value,
              selectedColor: roadmapGreen,
              labelStyle: TextStyle(
                fontFamily: _font,
                color: optionValue == value ? Colors.white : roadmapInk,
              ),
              backgroundColor: Colors.white,
              side: const BorderSide(color: _border),
              onSelected: (_) => onChanged(optionValue),
            ),
        ],
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.buttonKey,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final Key? buttonKey;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      key: buttonKey,
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: roadmapGreen,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 18),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        textStyle: const TextStyle(
          fontFamily: _font,
          fontSize: 16,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.buttonKey,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final Key? buttonKey;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      key: buttonKey,
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: roadmapGreen,
        side: const BorderSide(color: roadmapGreen),
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        textStyle: const TextStyle(
          fontFamily: _font,
          fontSize: 14.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.label, {this.color = roadmapGreen});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: _font,
          fontSize: 12.5,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}

Color _statusColor(String status) => switch (status) {
      'متاح' ||
      'مفتوح' ||
      'مؤكد' ||
      'مكتمل' ||
      'منجز' ||
      'تم الاستلام' =>
        const Color(0xFF2E7D32),
      'مشغول' ||
      'قيد التنفيذ' ||
      'في الطريق' ||
      'قيد التفاوض' =>
        const Color(0xFFEF6C00),
      'صيانة' || 'مرفوض' || 'ملغي' || 'مغلق' => const Color(0xFFC62828),
      _ => roadmapGreen,
    };

class _EmptyState extends StatelessWidget {
  const _EmptyState(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        children: [
          Icon(icon, size: 40, color: roadmapMuted),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: roadmapMuted),
          ),
        ],
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: CircularProgressIndicator(color: roadmapGreen),
    );
  }
}

/// قائمة منسدلة لتغيير حالة عنصر.
class _StatusMenu extends StatelessWidget {
  const _StatusMenu({
    required this.current,
    required this.options,
    required this.onChanged,
  });

  final String current;
  final List<String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'تغيير الحالة',
      icon: const Icon(Icons.more_vert, color: roadmapMuted),
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final option in options)
          PopupMenuItem<String>(
            value: option,
            child: Row(
              children: [
                if (option == current)
                  const Icon(Icons.check, size: 18, color: roadmapGreen)
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 6),
                Text(option, style: const TextStyle(fontFamily: _font)),
              ],
            ),
          ),
      ],
    );
  }
}

Widget _infoLine(IconData icon, String text) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: roadmapMuted),
        const SizedBox(width: 6),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// ١) المعدات والعمالة
// ---------------------------------------------------------------------------

class EquipmentPage extends StatefulWidget {
  const EquipmentPage({super.key});

  @override
  State<EquipmentPage> createState() => _EquipmentPageState();
}

class _EquipmentPageState extends State<EquipmentPage> {
  static const _itemsKey = 'roadmap_equipment_v1';
  static const _bookingsKey = 'roadmap_equipment_bookings_v1';
  static const _categories = [
    'جرار',
    'حصادة / درّاسة',
    'رشاشة',
    'محراث / عزاقة',
    'مقطورة نقل',
    'عمالة يومية',
    'فني ري',
    'أخرى',
  ];
  static const _itemStatuses = ['متاح', 'مشغول', 'صيانة'];
  static const _bookingStatuses = [
    'قيد الانتظار',
    'مؤكد',
    'مرفوض',
    'منجز',
    'ملغي',
  ];

  final _title = TextEditingController();
  final _provider = TextEditingController();
  final _phone = TextEditingController();
  final _location = TextEditingController();
  final _price = TextEditingController();
  final _notes = TextEditingController();
  final _search = TextEditingController();

  String _kind = 'معدة';
  String _category = _categories.first;
  String _priceUnit = 'جنيه/يوم';
  String _status = 'متاح';
  String _filter = 'الكل';
  bool _availableOnly = false;
  bool _loading = true;
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _bookings = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [
      _title,
      _provider,
      _phone,
      _location,
      _price,
      _notes,
      _search
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final items = await _LocalStore.load(_itemsKey);
    final bookings = await _LocalStore.load(_bookingsKey);
    if (!mounted) return;
    setState(() {
      _items = items;
      _bookings = bookings;
      _loading = false;
    });
  }

  Future<void> _saveItems() => _LocalStore.save(_itemsKey, _items);
  Future<void> _saveBookings() => _LocalStore.save(_bookingsKey, _bookings);

  List<Map<String, dynamic>> get _visibleItems {
    final query = normalizeArabicText(_search.text);
    return _items.where((item) {
      if (_filter != 'الكل' && item['kind'] != _filter) return false;
      if (_availableOnly && item['status'] != 'متاح') return false;
      if (query.isEmpty) return true;
      final haystack = normalizeArabicText(
        '${item['title']} ${item['category']} ${item['provider']} ${item['location']}',
      );
      return haystack.contains(query);
    }).toList();
  }

  Future<void> _addItem() async {
    if (_title.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم المعدة أو وصف العمالة أولًا.');
      return;
    }
    double? price;
    if (_price.text.trim().isNotEmpty) {
      price = parseArabicNumber(_price.text);
      if (price == null || price < 0) {
        _snack(
            context, 'السعر المدخل غير صالح. اتركه فارغًا إذا كان بالاتفاق.');
        return;
      }
    }
    setState(() {
      _items.insert(0, {
        'id': _newId(),
        'kind': _kind,
        'category': _category,
        'title': _title.text.trim(),
        'provider': _provider.text.trim(),
        'phone': _phone.text.trim(),
        'location': _location.text.trim(),
        'price': price,
        'priceUnit': _priceUnit,
        'status': _status,
        'notes': _notes.text.trim(),
        'createdAt': _todayText(),
      });
      _title.clear();
      _price.clear();
      _notes.clear();
    });
    await _saveItems();
    if (mounted) _snack(context, 'تمت الإضافة وحُفظت على هذا الجهاز.');
  }

  Future<void> _bookItem(Map<String, dynamic> item) async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final date = TextEditingController(text: _todayText());
    final days = TextEditingController(text: '1');
    final notes = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('حجز طلب: ${item['title']}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Field(
                  controller: name,
                  label: 'اسم طالب الحجز *',
                  fieldKey: const Key('booking_name'),
                ),
                _Field(
                  controller: phone,
                  label: 'رقم الهاتف',
                  keyboardType: TextInputType.phone,
                ),
                _Field(
                  controller: date,
                  label: 'تاريخ البدء (سنة-شهر-يوم)',
                  hint: 'مثال: 2026-12-30',
                  fieldKey: const Key('booking_date'),
                ),
                _Field(
                  controller: days,
                  label: 'عدد الأيام',
                  keyboardType: TextInputType.number,
                  fieldKey: const Key('booking_days'),
                ),
                _Field(controller: notes, label: 'ملاحظات', maxLines: 2),
                const Text(
                  'هذا طلب محلي يُحفظ على الجهاز فقط ولا يُرسل لصاحب المعدة؛ '
                  'تواصل معه مباشرة للتأكيد.',
                  style: TextStyle(color: roadmapMuted, fontSize: 13),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('booking_confirm'),
              style: FilledButton.styleFrom(backgroundColor: roadmapGreen),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('حفظ طلب الحجز'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    if (name.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم طالب الحجز.');
      return;
    }
    final daysValue = parseArabicNumber(days.text);
    if (daysValue == null || daysValue <= 0) {
      _snack(context, 'عدد الأيام غير صالح.');
      return;
    }
    if (date.text.trim().isNotEmpty &&
        DateTime.tryParse(date.text.trim()) == null) {
      _snack(context, 'صيغة التاريخ غير صالحة، اكتبه مثل 2026-12-30.');
      return;
    }
    final price = (item['price'] as num?)?.toDouble();
    final estimate = bookingEstimate(pricePerUnit: price, units: daysValue);
    setState(() {
      _bookings.insert(0, {
        'id': _newId(),
        'itemId': item['id'],
        'itemTitle': item['title'],
        'requester': name.text.trim(),
        'phone': phone.text.trim(),
        'date': date.text.trim(),
        'days': daysValue,
        'notes': notes.text.trim(),
        'status': 'قيد الانتظار',
        'estimate': estimate,
        'priceUnit': item['priceUnit'],
        'createdAt': _todayText(),
      });
    });
    await _saveBookings();
    if (mounted) {
      _snack(context, 'تم حفظ طلب الحجز بحالة «قيد الانتظار».');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _RoadmapScaffold(
      title: 'المعدات والعمالة',
      subtitle: 'إضافة وبحث وحجز طلبات — محليًا على جهازك',
      icon: Icons.agriculture,
      child: _loading
          ? const _Loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const _NoteBox(
                  'هذه القائمة محلية على هذا الجهاز فقط، ولا يوجد خادم مشترك '
                  'يعرضها على مستخدمين آخرين. التطبيق لا يقترح أسعارًا: أي سعر '
                  'يظهر هنا أدخله صاحب المعدة أو العامل بنفسه، وما لم يُدخل '
                  'سعر يبقى «بالاتفاق».',
                ),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(
                          Icons.add_circle_outline, 'إضافة معدة أو عمالة'),
                      _ChoiceRow<String>(
                        options: const [('معدة', 'معدة'), ('عمالة', 'عمالة')],
                        value: _kind,
                        onChanged: (v) => setState(() => _kind = v),
                      ),
                      _ChoiceRow<String>(
                        options: [for (final c in _categories) (c, c)],
                        value: _category,
                        onChanged: (v) => setState(() => _category = v),
                      ),
                      _Field(
                        controller: _title,
                        label: 'الاسم / الوصف *',
                        hint: 'مثال: جرار 75 حصان بالمحراث',
                        fieldKey: const Key('equipment_title'),
                      ),
                      _Field(
                        controller: _provider,
                        label: 'اسم صاحب المعدة / مقدم العمالة',
                        fieldKey: const Key('equipment_provider'),
                      ),
                      _Field(
                        controller: _phone,
                        label: 'رقم الهاتف',
                        keyboardType: TextInputType.phone,
                      ),
                      _Field(
                        controller: _location,
                        label: 'المكان (مركز / قرية)',
                        fieldKey: const Key('equipment_location'),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _Field(
                              controller: _price,
                              label: 'السعر (اختياري — كما تحدده أنت)',
                              hint: 'اتركه فارغًا إن كان بالاتفاق',
                              keyboardType: TextInputType.number,
                              fieldKey: const Key('equipment_price'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ChoiceRow<String>(
                              options: const [
                                ('جنيه/يوم', 'جنيه/يوم'),
                                ('جنيه/ساعة', 'جنيه/ساعة'),
                                ('جنيه/فدان', 'جنيه/فدان'),
                              ],
                              value: _priceUnit,
                              onChanged: (v) => setState(() => _priceUnit = v),
                            ),
                          ),
                        ],
                      ),
                      _ChoiceRow<String>(
                        options: [for (final s in _itemStatuses) (s, s)],
                        value: _status,
                        onChanged: (v) => setState(() => _status = v),
                      ),
                      _Field(controller: _notes, label: 'ملاحظات', maxLines: 2),
                      SizedBox(
                        width: double.infinity,
                        child: _PrimaryButton(
                          label: 'إضافة وحفظ محليًا',
                          icon: Icons.save_outlined,
                          buttonKey: const Key('equipment_add'),
                          onPressed: _addItem,
                        ),
                      ),
                    ],
                  ),
                ),
                const _SectionTitle(Icons.search, 'البحث والتصفح'),
                _Field(
                  controller: _search,
                  label: 'ابحث بالاسم أو النوع أو المكان',
                  fieldKey: const Key('equipment_search'),
                ),
                // البحث فوري عند الكتابة.
                _SearchListener(
                    controller: _search, onChanged: () => setState(() {})),
                _ChoiceRow<String>(
                  options: const [
                    ('الكل', 'الكل'),
                    ('معدة', 'معدات'),
                    ('عمالة', 'عمالة'),
                  ],
                  value: _filter,
                  onChanged: (v) => setState(() => _filter = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'المتاح فقط',
                    style: TextStyle(fontFamily: _font),
                  ),
                  value: _availableOnly,
                  activeColor: roadmapGreen,
                  onChanged: (v) => setState(() => _availableOnly = v),
                ),
                if (_visibleItems.isEmpty)
                  const _EmptyState(
                    Icons.agriculture_outlined,
                    'لا توجد عناصر مطابقة. أضف أول معدة أو عمالة من النموذج بالأعلى، '
                    'أو غيّر كلمة البحث والتصفية.',
                  )
                else
                  for (final item in _visibleItems) _itemCard(item),
                const SizedBox(height: 8),
                const _SectionTitle(
                    Icons.event_note_outlined, 'طلبات الحجز وحالتها'),
                if (_bookings.isEmpty)
                  const _EmptyState(
                    Icons.event_busy_outlined,
                    'لا توجد طلبات حجز بعد. اضغط «حجز طلب» على أي عنصر بالأعلى.',
                  )
                else
                  for (final booking in _bookings) _bookingCard(booking),
              ],
            ),
    );
  }

  Widget _itemCard(Map<String, dynamic> item) {
    final price = (item['price'] as num?)?.toDouble();
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                item['kind'] == 'عمالة'
                    ? Icons.groups_outlined
                    : Icons.agriculture,
                color: roadmapGreen,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${item['title']}',
                  style: const TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _StatusChip(
                '${item['status']}',
                color: _statusColor('${item['status']}'),
              ),
              _StatusMenu(
                current: '${item['status']}',
                options: _itemStatuses,
                onChanged: (status) async {
                  setState(() => item['status'] = status);
                  await _saveItems();
                },
              ),
            ],
          ),
          _infoLine(
              Icons.category_outlined, '${item['kind']} — ${item['category']}'),
          if ('${item['provider']}'.isNotEmpty)
            _infoLine(Icons.person_outline, 'المقدم: ${item['provider']}'),
          if ('${item['phone']}'.isNotEmpty)
            _infoLine(Icons.phone_outlined, '${item['phone']}'),
          if ('${item['location']}'.isNotEmpty)
            _infoLine(Icons.place_outlined, '${item['location']}'),
          _infoLine(
            Icons.payments_outlined,
            price == null
                ? 'السعر بالاتفاق — لم يُدخل صاحب العنصر سعرًا'
                : 'السعر المدخل: ${_fmtNum(price)} ${item['priceUnit']}',
          ),
          if ('${item['notes']}'.isNotEmpty)
            _infoLine(Icons.notes_outlined, '${item['notes']}'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _PrimaryButton(
                  label: 'حجز طلب',
                  icon: Icons.event_available_outlined,
                  onPressed: () => _bookItem(item),
                ),
              ),
              const SizedBox(width: 10),
              _SecondaryButton(
                label: 'حذف',
                icon: Icons.delete_outline,
                onPressed: () async {
                  if (!await _confirmDelete(context, 'هذا العنصر')) return;
                  setState(() => _items.remove(item));
                  await _saveItems();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bookingCard(Map<String, dynamic> booking) {
    final estimate = (booking['estimate'] as num?)?.toDouble();
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.event_note_outlined, color: roadmapGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${booking['itemTitle']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _StatusChip(
                '${booking['status']}',
                color: _statusColor('${booking['status']}'),
              ),
              _StatusMenu(
                current: '${booking['status']}',
                options: _bookingStatuses,
                onChanged: (status) async {
                  setState(() => booking['status'] = status);
                  await _saveBookings();
                },
              ),
            ],
          ),
          _infoLine(
              Icons.person_outline, 'طالب الحجز: ${booking['requester']}'),
          if ('${booking['phone']}'.isNotEmpty)
            _infoLine(Icons.phone_outlined, '${booking['phone']}'),
          _infoLine(
            Icons.calendar_month_outlined,
            'البدء: ${booking['date']} — المدة: ${_fmtNum((booking['days'] as num).toDouble())} يوم',
          ),
          _infoLine(
            Icons.payments_outlined,
            estimate == null
                ? 'لا تقدير تكلفة لأن العنصر بلا سعر مدخل (بالاتفاق)'
                : 'تقدير من السعر المدخل × الأيام: ${_fmtNum(estimate)} جنيه تقريبًا، '
                    'والتأكيد النهائي مع صاحب العنصر',
          ),
          if ('${booking['notes']}'.isNotEmpty)
            _infoLine(Icons.notes_outlined, '${booking['notes']}'),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _SecondaryButton(
              label: 'حذف الطلب',
              icon: Icons.delete_outline,
              onPressed: () async {
                if (!await _confirmDelete(context, 'طلب الحجز هذا')) return;
                setState(() => _bookings.remove(booking));
                await _saveBookings();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// يستمع لتغيّر نص البحث ويعيد بناء الصفحة (بحث فوري).
class _SearchListener extends StatefulWidget {
  const _SearchListener({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  State<_SearchListener> createState() => _SearchListenerState();
}

class _SearchListenerState extends State<_SearchListener> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(widget.onChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(widget.onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

// ---------------------------------------------------------------------------
// ٢) تنسيق الفيلات والحدائق المنزلية
// ---------------------------------------------------------------------------

class LandscapingPage extends StatefulWidget {
  const LandscapingPage({super.key});

  @override
  State<LandscapingPage> createState() => _LandscapingPageState();
}

class _LandscapingPageState extends State<LandscapingPage> {
  static const _key = 'roadmap_landscaping_v1';
  static const _services = [
    'تصميم حديقة',
    'زراعة وتنفيذ',
    'صيانة دورية',
    'شبكة ري',
    'تقليم وتشكيل',
    'نجيلة طبيعية / صناعية',
  ];
  static const _statuses = [
    'جديد',
    'تم التواصل',
    'معاينة',
    'عرض سعر',
    'قيد التنفيذ',
    'مكتمل',
    'ملغي',
  ];

  final _client = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _area = TextEditingController();
  final _date = TextEditingController();
  final _budget = TextEditingController();
  final _description = TextEditingController();
  final _search = TextEditingController();

  String _service = _services.first;
  String _statusFilter = 'الكل';
  bool _loading = true;
  List<Map<String, dynamic>> _requests = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [
      _client,
      _phone,
      _address,
      _area,
      _date,
      _budget,
      _description,
      _search,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final requests = await _LocalStore.load(_key);
    if (!mounted) return;
    setState(() {
      _requests = requests;
      _loading = false;
    });
  }

  Future<void> _save() => _LocalStore.save(_key, _requests);

  List<Map<String, dynamic>> get _visible {
    final query = normalizeArabicText(_search.text);
    return _requests.where((r) {
      if (_statusFilter != 'الكل' && r['status'] != _statusFilter) return false;
      if (query.isEmpty) return true;
      return normalizeArabicText(
        '${r['client']} ${r['service']} ${r['address']}',
      ).contains(query);
    }).toList();
  }

  Future<void> _addRequest() async {
    if (_client.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم العميل أولًا.');
      return;
    }
    double? area;
    if (_area.text.trim().isNotEmpty) {
      area = parseArabicNumber(_area.text);
      if (area == null || area <= 0) {
        _snack(context, 'مساحة الحديقة غير صالحة.');
        return;
      }
    }
    double? budget;
    if (_budget.text.trim().isNotEmpty) {
      budget = parseArabicNumber(_budget.text);
      if (budget == null || budget < 0) {
        _snack(context, 'الميزانية المدخلة غير صالحة.');
        return;
      }
    }
    if (_date.text.trim().isNotEmpty &&
        DateTime.tryParse(_date.text.trim()) == null) {
      _snack(context, 'صيغة التاريخ غير صالحة، اكتبه مثل 2026-12-30.');
      return;
    }
    setState(() {
      _requests.insert(0, {
        'id': _newId(),
        'service': _service,
        'client': _client.text.trim(),
        'phone': _phone.text.trim(),
        'address': _address.text.trim(),
        'areaM2': area,
        'preferredDate': _date.text.trim(),
        'budget': budget,
        'description': _description.text.trim(),
        'status': 'جديد',
        'followUps': <String>[],
        'createdAt': _todayText(),
      });
      _client.clear();
      _description.clear();
      _budget.clear();
    });
    await _save();
    if (mounted) _snack(context, 'تم حفظ الطلب محليًا بحالة «جديد».');
  }

  String? _nextStatus(String current) {
    final index = _statuses.indexOf(current);
    if (index < 0 || index >= _statuses.length - 2) return null;
    return _statuses[index + 1];
  }

  Future<void> _addFollowUp(Map<String, dynamic> request) async {
    final note = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إضافة متابعة'),
          content: _Field(
            controller: note,
            label: 'نص المتابعة',
            hint: 'مثال: تمت المعاينة واتفقنا على موعد التنفيذ',
            maxLines: 3,
            fieldKey: const Key('landscaping_followup_text'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('landscaping_followup_confirm'),
              style: FilledButton.styleFrom(backgroundColor: roadmapGreen),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('حفظ المتابعة'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || note.text.trim().isEmpty || !mounted) return;
    setState(() {
      final followUps = List<String>.from(
        (request['followUps'] as List?)?.map((e) => '$e') ?? const [],
      );
      followUps.insert(0, '${_todayText()}: ${note.text.trim()}');
      request['followUps'] = followUps;
    });
    await _save();
    if (mounted) _snack(context, 'أُضيفت المتابعة.');
  }

  @override
  Widget build(BuildContext context) {
    return _RoadmapScaffold(
      title: 'تنسيق الحدائق والفيلات',
      subtitle: 'طلبات تصميم وزراعة وصيانة ومتابعتها — محليًا',
      icon: Icons.yard_outlined,
      child: _loading
          ? const _Loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const _NoteBox(
                  'الطلبات تُحفظ على هذا الجهاز فقط ولا تُرسل لأي شركة أو '
                  'منفّذ. الميزانية إن ظهرت فهي ما أدخله العميل بنفسه، '
                  'والتطبيق لا يقترح أسعار تنفيذ.',
                ),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(
                          Icons.design_services_outlined, 'طلب خدمة جديد'),
                      _ChoiceRow<String>(
                        options: [for (final s in _services) (s, s)],
                        value: _service,
                        onChanged: (v) => setState(() => _service = v),
                      ),
                      _Field(
                        controller: _client,
                        label: 'اسم العميل *',
                        fieldKey: const Key('landscaping_client'),
                      ),
                      _Field(
                        controller: _phone,
                        label: 'رقم الهاتف',
                        keyboardType: TextInputType.phone,
                      ),
                      _Field(
                        controller: _address,
                        label: 'العنوان (فيلا / حي / مدينة)',
                        fieldKey: const Key('landscaping_address'),
                      ),
                      _Field(
                        controller: _area,
                        label: 'مساحة الحديقة بالمتر المربع (اختياري)',
                        keyboardType: TextInputType.number,
                        fieldKey: const Key('landscaping_area'),
                      ),
                      _Field(
                        controller: _date,
                        label: 'التاريخ المفضل للبدء (سنة-شهر-يوم)',
                        hint: 'مثال: 2026-12-30',
                      ),
                      _Field(
                        controller: _budget,
                        label: 'ميزانية العميل بالجنيه (اختياري — كما يحددها)',
                        keyboardType: TextInputType.number,
                        fieldKey: const Key('landscaping_budget'),
                      ),
                      _Field(
                        controller: _description,
                        label: 'وصف المطلوب',
                        hint:
                            'مثال: تصميم مدخل فيلا بنباتات قليلة الماء وممر حجري',
                        maxLines: 3,
                        fieldKey: const Key('landscaping_description'),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: _PrimaryButton(
                          label: 'حفظ الطلب محليًا',
                          icon: Icons.save_outlined,
                          buttonKey: const Key('landscaping_add'),
                          onPressed: _addRequest,
                        ),
                      ),
                    ],
                  ),
                ),
                const _SectionTitle(
                    Icons.list_alt_outlined, 'الطلبات ومتابعتها'),
                _Field(
                  controller: _search,
                  label: 'ابحث باسم العميل أو الخدمة أو العنوان',
                  fieldKey: const Key('landscaping_search'),
                ),
                _SearchListener(
                    controller: _search, onChanged: () => setState(() {})),
                _ChoiceRow<String>(
                  options: [
                    ('الكل', 'الكل'),
                    for (final s in _statuses) (s, s),
                  ],
                  value: _statusFilter,
                  onChanged: (v) => setState(() => _statusFilter = v),
                ),
                if (_visible.isEmpty)
                  const _EmptyState(
                    Icons.yard_outlined,
                    'لا توجد طلبات مطابقة. أنشئ طلب تصميم أو زراعة أو صيانة '
                    'من النموذج بالأعلى.',
                  )
                else
                  for (final request in _visible) _requestCard(request),
              ],
            ),
    );
  }

  Widget _requestCard(Map<String, dynamic> request) {
    final area = (request['areaM2'] as num?)?.toDouble();
    final budget = (request['budget'] as num?)?.toDouble();
    final followUps =
        (request['followUps'] as List?)?.map((e) => '$e').toList() ?? const [];
    final next = _nextStatus('${request['status']}');
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.yard_outlined, color: roadmapGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${request['service']} — ${request['client']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _StatusChip(
                '${request['status']}',
                color: _statusColor('${request['status']}'),
              ),
              _StatusMenu(
                current: '${request['status']}',
                options: _statuses,
                onChanged: (status) async {
                  setState(() => request['status'] = status);
                  await _save();
                },
              ),
            ],
          ),
          if ('${request['phone']}'.isNotEmpty)
            _infoLine(Icons.phone_outlined, '${request['phone']}'),
          if ('${request['address']}'.isNotEmpty)
            _infoLine(Icons.place_outlined, '${request['address']}'),
          if (area != null)
            _infoLine(
                Icons.square_foot_outlined, 'المساحة: ${_fmtNum(area)} م²'),
          if ('${request['preferredDate']}'.isNotEmpty)
            _infoLine(
              Icons.calendar_month_outlined,
              'التاريخ المفضل: ${request['preferredDate']}',
            ),
          _infoLine(
            Icons.payments_outlined,
            budget == null
                ? 'لم يُدخل العميل ميزانية'
                : 'ميزانية العميل المدخلة: ${_fmtNum(budget)} جنيه',
          ),
          if ('${request['description']}'.isNotEmpty)
            _infoLine(Icons.notes_outlined, '${request['description']}'),
          if (followUps.isNotEmpty) ...[
            const SizedBox(height: 6),
            const Text(
              'المتابعات:',
              style:
                  TextStyle(fontWeight: FontWeight.bold, color: roadmapGreen),
            ),
            for (final note in followUps) _infoLine(Icons.history, note),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (next != null)
                _PrimaryButton(
                  label: 'الخطوة التالية: $next',
                  icon: Icons.arrow_forward,
                  onPressed: () async {
                    setState(() => request['status'] = next);
                    await _save();
                    if (mounted) _snack(context, 'أصبحت الحالة «$next».');
                  },
                ),
              _SecondaryButton(
                label: 'إضافة متابعة',
                icon: Icons.add_comment_outlined,
                onPressed: () => _addFollowUp(request),
              ),
              _SecondaryButton(
                label: 'حذف',
                icon: Icons.delete_outline,
                onPressed: () async {
                  if (!await _confirmDelete(context, 'طلب الخدمة هذا')) return;
                  setState(() => _requests.remove(request));
                  await _save();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// ٣) الاستشعار عن بُعد وNDVI
// ---------------------------------------------------------------------------

class RemoteSensingPage extends StatefulWidget {
  const RemoteSensingPage({super.key});

  @override
  State<RemoteSensingPage> createState() => _RemoteSensingPageState();
}

class _RemoteSensingPageState extends State<RemoteSensingPage> {
  static const _plotsKey = 'roadmap_rs_plots_v1';
  static const _readingsKey = 'roadmap_rs_readings_v1';
  static const _sources = [
    'إدخال يدوي من المستخدم',
    'جهاز قياس / تطبيق خارجي',
    'قراءة مستقبلية من Sentinel-2',
  ];

  final _plotName = TextEditingController();
  final _plotCrop = TextEditingController();
  final _lat = TextEditingController();
  final _lng = TextEditingController();
  final _boundary = TextEditingController();
  final _area = TextEditingController();
  final _nir = TextEditingController();
  final _red = TextEditingController();
  final _readingDate = TextEditingController(text: _todayText());

  String _source = _sources.first;
  String? _selectedPlotId;
  double? _result;
  bool _loading = true;
  List<Map<String, dynamic>> _plots = [];
  List<Map<String, dynamic>> _readings = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [
      _plotName,
      _plotCrop,
      _lat,
      _lng,
      _boundary,
      _area,
      _nir,
      _red,
      _readingDate,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final plots = await _LocalStore.load(_plotsKey);
    final readings = await _LocalStore.load(_readingsKey);
    if (!mounted) return;
    setState(() {
      _plots = plots;
      _readings = readings;
      _selectedPlotId = plots.isEmpty ? null : '${plots.first['id']}';
      _loading = false;
    });
  }

  Future<void> _savePlots() => _LocalStore.save(_plotsKey, _plots);
  Future<void> _saveReadings() => _LocalStore.save(_readingsKey, _readings);

  /// تحليل حدود مبسطة بصيغة: خط عرض,خط طول; خط عرض,خط طول; ...
  List<(double, double)>? _parseBoundary(String text) {
    final points = <(double, double)>[];
    for (final part in text.split(';')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      final pieces = trimmed.split(',');
      if (pieces.length != 2) return null;
      final lat = parseArabicNumber(pieces[0]);
      final lng = parseArabicNumber(pieces[1]);
      if (lat == null || lng == null) return null;
      if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
      points.add((lat, lng));
    }
    return points;
  }

  Future<void> _addPlot() async {
    if (_plotName.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم القطعة أولًا.');
      return;
    }
    final lat = parseArabicNumber(_lat.text);
    final lng = parseArabicNumber(_lng.text);
    if (lat == null || lat < -90 || lat > 90) {
      _snack(context, 'خط العرض غير صالح (من -90 إلى 90).');
      return;
    }
    if (lng == null || lng < -180 || lng > 180) {
      _snack(context, 'خط الطول غير صالح (من -180 إلى 180).');
      return;
    }
    var boundary = const <(double, double)>[];
    if (_boundary.text.trim().isNotEmpty) {
      final parsed = _parseBoundary(_boundary.text);
      if (parsed == null || parsed.length < 3) {
        _snack(
          context,
          'الحدود غير صالحة: اكتب 3 نقاط على الأقل بصيغة '
          'خط عرض,خط طول وافصل بينها بفاصلة منقوطة.',
        );
        return;
      }
      boundary = parsed;
    }
    double? area;
    if (_area.text.trim().isNotEmpty) {
      area = parseArabicNumber(_area.text);
      if (area == null || area <= 0) {
        _snack(context, 'المساحة المدخلة غير صالحة.');
        return;
      }
    }
    final id = _newId();
    setState(() {
      _plots.insert(0, {
        'id': id,
        'name': _plotName.text.trim(),
        'crop': _plotCrop.text.trim(),
        'lat': lat,
        'lng': lng,
        'boundary': [
          for (final (pLat, pLng) in boundary) {'lat': pLat, 'lng': pLng},
        ],
        'areaFeddan': area,
        'createdAt': _todayText(),
      });
      _selectedPlotId = id;
      _plotName.clear();
      _boundary.clear();
    });
    await _savePlots();
    if (mounted) _snack(context, 'حُفظت القطعة محليًا.');
  }

  void _compute() {
    final nir = parseArabicNumber(_nir.text);
    final red = parseArabicNumber(_red.text);
    if (nir == null || red == null) {
      _snack(context, 'أدخل قيمتي NIR وRed كأرقام أولًا.');
      return;
    }
    final value = computeNdvi(nir: nir, red: red);
    if (value == null) {
      _snack(
        context,
        'القيم غير صالحة لحساب NDVI: يجب ألا تكون سالبة وألا يكون مجموعهما صفرًا.',
      );
      setState(() => _result = null);
      return;
    }
    setState(() => _result = value);
  }

  Future<void> _saveReading() async {
    final value = _result;
    if (value == null) {
      _snack(context, 'احسب NDVI أولًا ثم احفظ القراءة.');
      return;
    }
    final plot =
        _plots.where((p) => '${p['id']}' == _selectedPlotId).firstOrNull;
    if (plot == null) {
      _snack(context, 'أضف قطعة واخترها أولًا لحفظ القراءة عليها.');
      return;
    }
    if (_readingDate.text.trim().isNotEmpty &&
        DateTime.tryParse(_readingDate.text.trim()) == null) {
      _snack(context, 'صيغة تاريخ القراءة غير صالحة، اكتبه مثل 2026-12-30.');
      return;
    }
    setState(() {
      _readings.insert(0, {
        'id': _newId(),
        'plotId': plot['id'],
        'plotName': plot['name'],
        'nir': parseArabicNumber(_nir.text),
        'red': parseArabicNumber(_red.text),
        'ndvi': value,
        'source': _source,
        'date': _readingDate.text.trim(),
        'createdAt': _todayText(),
      });
    });
    await _saveReadings();
    if (mounted) _snack(context, 'حُفظت القراءة على قطعة «${plot['name']}».');
  }

  @override
  Widget build(BuildContext context) {
    return _RoadmapScaffold(
      title: 'الاستشعار عن بُعد',
      subtitle: 'قطع وقراءات NDVI من قيم تدخلها بنفسك',
      icon: Icons.satellite_alt_outlined,
      child: _loading
          ? const _Loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const _NoteBox(
                  'لا توجد بيانات أقمار صناعية وهمية هنا. صور Sentinel-2 '
                  'الحقيقية تحتاج حسابًا لدى Copernicus ومفتاح وصول وخادمًا '
                  'يعالج الصور ويحسب المؤشرات، وهذا غير مفعّل في التطبيق '
                  'حاليًا. ما يعمل الآن: تسجيل قطعة بإحداثياتها، وحساب NDVI '
                  'من قيمتي NIR وRed تدخلهما أنت من مصدر تعرفه، وحفظ القراءة '
                  'لمقارنتها بقراءات لاحقة لنفس القطعة.',
                  icon: Icons.satellite_alt_outlined,
                ),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(Icons.map_outlined, 'إضافة قطعة أرض'),
                      _Field(
                        controller: _plotName,
                        label: 'اسم القطعة *',
                        hint: 'مثال: حوض البرسيم الشمالي',
                        fieldKey: const Key('rs_plot_name'),
                      ),
                      _Field(
                        controller: _plotCrop,
                        label: 'المحصول الحالي',
                        fieldKey: const Key('rs_plot_crop'),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: _Field(
                              controller: _lat,
                              label: 'خط العرض *',
                              hint: 'مثال: 28.11',
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                              fieldKey: const Key('rs_lat'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _Field(
                              controller: _lng,
                              label: 'خط الطول *',
                              hint: 'مثال: 30.75',
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                              fieldKey: const Key('rs_lng'),
                            ),
                          ),
                        ],
                      ),
                      _Field(
                        controller: _boundary,
                        label: 'حدود مبسطة (اختياري): نقاط الزوايا',
                        hint: '28.11,30.75; 28.12,30.75; 28.12,30.76',
                        maxLines: 2,
                        fieldKey: const Key('rs_boundary'),
                      ),
                      _Field(
                        controller: _area,
                        label: 'المساحة بالفدان كما تعرفها (اختياري)',
                        keyboardType: TextInputType.number,
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: _PrimaryButton(
                          label: 'حفظ القطعة محليًا',
                          icon: Icons.save_outlined,
                          buttonKey: const Key('rs_add_plot'),
                          onPressed: _addPlot,
                        ),
                      ),
                    ],
                  ),
                ),
                const _SectionTitle(Icons.landscape_outlined, 'قطعي المحفوظة'),
                if (_plots.isEmpty)
                  const _EmptyState(
                    Icons.map_outlined,
                    'لا توجد قطع محفوظة بعد. أضف قطعة بإحداثياتها من النموذج بالأعلى.',
                  )
                else
                  for (final plot in _plots) _plotCard(plot),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(
                          Icons.eco_outlined, 'حساب NDVI من قيم مدخلة'),
                      const Text(
                        'المعادلة: NDVI = (NIR − Red) ÷ (NIR + Red). أدخل قيم '
                        'الانعكاس كما حصلت عليها من مصدرك (غالبًا بين 0 و1). '
                        'إذا كانت قيمك مضروبة في معامل قياس فالنسبة تظل '
                        'صحيحة ما دام المعامل واحدًا للقيمتين.',
                        style: TextStyle(color: roadmapMuted),
                      ),
                      const SizedBox(height: 10),
                      if (_plots.isEmpty)
                        const Text(
                          'أضف قطعة أولًا حتى تُحفظ القراءة عليها.',
                          style: TextStyle(color: roadmapMuted),
                        )
                      else
                        _ChoiceRow<String>(
                          options: [
                            for (final p in _plots)
                              ('${p['id']}', '${p['name']}'),
                          ],
                          value: _selectedPlotId ?? '${_plots.first['id']}',
                          onChanged: (v) => setState(() => _selectedPlotId = v),
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: _Field(
                              controller: _nir,
                              label: 'قيمة NIR *',
                              hint: 'مثال: 0.45',
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              fieldKey: const Key('rs_nir'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _Field(
                              controller: _red,
                              label: 'قيمة Red *',
                              hint: 'مثال: 0.08',
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              fieldKey: const Key('rs_red'),
                            ),
                          ),
                        ],
                      ),
                      _Field(
                        controller: _readingDate,
                        label: 'تاريخ القراءة (سنة-شهر-يوم)',
                        fieldKey: const Key('rs_reading_date'),
                      ),
                      _ChoiceRow<String>(
                        options: [for (final s in _sources) (s, s)],
                        value: _source,
                        onChanged: (v) => setState(() => _source = v),
                      ),
                      if (_source == _sources.last)
                        const _NoteBox(
                          'تنبيه: اختيار «قراءة مستقبلية من Sentinel-2» لا يجلب '
                          'أي بيانات الآن؛ القيم ما تزال مدخلة يدويًا حتى يتوفر '
                          'حساب ومفتاح وخادم معالجة.',
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: _PrimaryButton(
                              label: 'احسب NDVI',
                              icon: Icons.calculate_outlined,
                              buttonKey: const Key('rs_compute'),
                              onPressed: _compute,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _SecondaryButton(
                              label: 'احفظ القراءة',
                              icon: Icons.bookmark_add_outlined,
                              buttonKey: const Key('rs_save_reading'),
                              onPressed: _saveReading,
                            ),
                          ),
                        ],
                      ),
                      if (_result != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: _border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'NDVI = ${_result!.toStringAsFixed(3)}',
                                key: const Key('rs_result'),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: roadmapGreen,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(ndviInterpretation(_result!)),
                              const SizedBox(height: 6),
                              const Text(
                                'تفسير حذر: قارن دائمًا بقراءات سابقة لنفس القطعة '
                                'ونفس مرحلة النمو، وانتبه للسحب والظل ولون التربة '
                                'واختلاف مصدر القيم. المؤشر وحده لا يشخّص مرضًا '
                                'ولا نقص عنصر بعينه.',
                                style: TextStyle(color: roadmapMuted),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const _SectionTitle(Icons.history, 'القراءات المحفوظة'),
                if (_readings.isEmpty)
                  const _EmptyState(
                    Icons.eco_outlined,
                    'لا توجد قراءات محفوظة بعد. احسب NDVI بالأعلى ثم احفظ القراءة.',
                  )
                else
                  for (final reading in _readings) _readingCard(reading),
              ],
            ),
    );
  }

  Widget _plotCard(Map<String, dynamic> plot) {
    final boundary = (plot['boundary'] as List?) ?? const [];
    final area = (plot['areaFeddan'] as num?)?.toDouble();
    final selected = '${plot['id']}' == _selectedPlotId;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                selected ? Icons.check_circle : Icons.landscape_outlined,
                color: roadmapGreen,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${plot['name']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (selected) const _StatusChip('مختارة للقراءة'),
            ],
          ),
          if ('${plot['crop']}'.isNotEmpty)
            _infoLine(Icons.grass_outlined, 'المحصول: ${plot['crop']}'),
          _infoLine(
            Icons.place_outlined,
            'الإحداثيات المدخلة: ${plot['lat']} ، ${plot['lng']}',
          ),
          _infoLine(
            Icons.polyline_outlined,
            boundary.isEmpty
                ? 'بلا حدود مسجلة (نقطة مركز فقط)'
                : 'حدود مبسطة من ${boundary.length} نقاط زاوية',
          ),
          if (area != null)
            _infoLine(Icons.square_foot_outlined,
                'المساحة المدخلة: ${_fmtNum(area)} فدان'),
          const SizedBox(height: 8),
          Row(
            children: [
              _SecondaryButton(
                label: 'اختيار للقراءة',
                icon: Icons.radio_button_checked,
                onPressed: () =>
                    setState(() => _selectedPlotId = '${plot['id']}'),
              ),
              const SizedBox(width: 10),
              _SecondaryButton(
                label: 'حذف القطعة',
                icon: Icons.delete_outline,
                onPressed: () async {
                  if (!await _confirmDelete(
                    context,
                    'هذه القطعة (قراءاتها المحفوظة ستبقى)',
                  )) {
                    return;
                  }
                  setState(() {
                    _plots.remove(plot);
                    if (_selectedPlotId == '${plot['id']}') {
                      _selectedPlotId =
                          _plots.isEmpty ? null : '${_plots.first['id']}';
                    }
                  });
                  await _savePlots();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _readingCard(Map<String, dynamic> reading) {
    final ndvi = (reading['ndvi'] as num).toDouble();
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.eco_outlined, color: roadmapGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${reading['plotName']} — NDVI ${ndvi.toStringAsFixed(3)}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'حذف القراءة',
                icon: const Icon(Icons.delete_outline, color: roadmapMuted),
                onPressed: () async {
                  if (!await _confirmDelete(context, 'هذه القراءة')) return;
                  setState(() => _readings.remove(reading));
                  await _saveReadings();
                },
              ),
            ],
          ),
          _infoLine(
            Icons.calendar_month_outlined,
            'التاريخ: ${reading['date']} — المصدر: ${reading['source']}',
          ),
          _infoLine(
            Icons.input_outlined,
            'القيم المدخلة: NIR = ${reading['nir']} ، Red = ${reading['red']}',
          ),
          Text(ndviInterpretation(ndvi)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// ٤) البورصة الزراعية المحلية
// ---------------------------------------------------------------------------

class ExchangePage extends StatefulWidget {
  const ExchangePage({super.key});

  @override
  State<ExchangePage> createState() => _ExchangePageState();
}

class _ExchangePageState extends State<ExchangePage> {
  static const _offersKey = 'roadmap_exchange_offers_v1';
  static const _requestsKey = 'roadmap_exchange_requests_v1';
  static const _contractsKey = 'roadmap_exchange_contracts_v1';
  static const _trackingKey = 'roadmap_exchange_tracking_v1';
  static const _contractStatuses = [
    'مسودة',
    'قيد التفاوض',
    'متفق مبدئيًا',
    'ملغي',
  ];
  static const _trackingStages = [
    'تجهيز',
    'تحميل',
    'في الطريق',
    'وصل',
    'تم الاستلام',
  ];

  final _offerCrop = TextEditingController();
  final _offerQty = TextEditingController();
  final _offerPrice = TextEditingController();
  final _offerLocation = TextEditingController();
  final _offerDate = TextEditingController();
  final _offerSeller = TextEditingController();
  final _offerPhone = TextEditingController();
  final _offerNotes = TextEditingController();

  final _buyCrop = TextEditingController();
  final _buyQty = TextEditingController();
  final _buyPrice = TextEditingController();
  final _buyLocation = TextEditingController();
  final _buyDate = TextEditingController();
  final _buyBuyer = TextEditingController();
  final _buyPhone = TextEditingController();
  final _buyNotes = TextEditingController();

  String _tab = 'عروض البيع';
  String _offerUnit = 'طن';
  String _buyUnit = 'طن';
  bool _loading = true;
  List<ExchangeOffer> _offers = [];
  List<ExchangeBuyRequest> _requests = [];
  List<Map<String, dynamic>> _contracts = [];
  List<Map<String, dynamic>> _tracking = [];
  List<ExchangeMatch>? _matches;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [
      _offerCrop,
      _offerQty,
      _offerPrice,
      _offerLocation,
      _offerDate,
      _offerSeller,
      _offerPhone,
      _offerNotes,
      _buyCrop,
      _buyQty,
      _buyPrice,
      _buyLocation,
      _buyDate,
      _buyBuyer,
      _buyPhone,
      _buyNotes,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final offers = await _LocalStore.load(_offersKey);
    final requests = await _LocalStore.load(_requestsKey);
    final contracts = await _LocalStore.load(_contractsKey);
    final tracking = await _LocalStore.load(_trackingKey);
    if (!mounted) return;
    setState(() {
      _offers = offers.map(ExchangeOffer.fromJson).toList();
      _requests = requests.map(ExchangeBuyRequest.fromJson).toList();
      _contracts = contracts;
      _tracking = tracking;
      _loading = false;
    });
  }

  Future<void> _saveOffers() =>
      _LocalStore.save(_offersKey, _offers.map((o) => o.toJson()).toList());
  Future<void> _saveRequests() => _LocalStore.save(
        _requestsKey,
        _requests.map((r) => r.toJson()).toList(),
      );
  Future<void> _saveContracts() => _LocalStore.save(_contractsKey, _contracts);
  Future<void> _saveTracking() => _LocalStore.save(_trackingKey, _tracking);

  double? _quantityKg(String text, String unit) {
    final value = parseArabicNumber(text);
    if (value == null || value <= 0) return null;
    return unit == 'طن' ? value * 1000 : value;
  }

  String _qtyText(double kg) => kg >= 1000
      ? '${_fmtNum(kg / 1000)} طن (${_fmtNum(kg)} كجم)'
      : '${_fmtNum(kg)} كجم';

  Future<void> _addOffer() async {
    if (_offerCrop.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم المحصول أولًا.');
      return;
    }
    final qtyKg = _quantityKg(_offerQty.text, _offerUnit);
    if (qtyKg == null) {
      _snack(context, 'كمية العرض غير صالحة.');
      return;
    }
    double? price;
    if (_offerPrice.text.trim().isNotEmpty) {
      price = parseArabicNumber(_offerPrice.text);
      if (price == null || price < 0) {
        _snack(context, 'سعر الكيلو المدخل غير صالح.');
        return;
      }
    }
    if (_offerDate.text.trim().isNotEmpty &&
        DateTime.tryParse(_offerDate.text.trim()) == null) {
      _snack(context, 'صيغة تاريخ الإتاحة غير صالحة، اكتبه مثل 2026-12-30.');
      return;
    }
    setState(() {
      _offers.insert(
        0,
        ExchangeOffer(
          id: _newId(),
          crop: _offerCrop.text.trim(),
          quantityKg: qtyKg,
          pricePerKg: price,
          location: _offerLocation.text.trim(),
          availableDate: _offerDate.text.trim(),
          sellerName: _offerSeller.text.trim(),
          phone: _offerPhone.text.trim(),
          notes: _offerNotes.text.trim(),
        ),
      );
      _matches = null;
      _offerQty.clear();
      _offerPrice.clear();
      _offerNotes.clear();
    });
    await _saveOffers();
    if (mounted) _snack(context, 'حُفظ عرض البيع محليًا.');
  }

  Future<void> _addRequest() async {
    if (_buyCrop.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم المحصول أولًا.');
      return;
    }
    final qtyKg = _quantityKg(_buyQty.text, _buyUnit);
    if (qtyKg == null) {
      _snack(context, 'كمية الطلب غير صالحة.');
      return;
    }
    double? price;
    if (_buyPrice.text.trim().isNotEmpty) {
      price = parseArabicNumber(_buyPrice.text);
      if (price == null || price < 0) {
        _snack(context, 'أقصى سعر مدخل غير صالح.');
        return;
      }
    }
    if (_buyDate.text.trim().isNotEmpty &&
        DateTime.tryParse(_buyDate.text.trim()) == null) {
      _snack(context, 'صيغة تاريخ الاحتياج غير صالحة، اكتبه مثل 2026-12-30.');
      return;
    }
    setState(() {
      _requests.insert(
        0,
        ExchangeBuyRequest(
          id: _newId(),
          crop: _buyCrop.text.trim(),
          quantityKg: qtyKg,
          maxPricePerKg: price,
          location: _buyLocation.text.trim(),
          neededDate: _buyDate.text.trim(),
          buyerName: _buyBuyer.text.trim(),
          phone: _buyPhone.text.trim(),
          notes: _buyNotes.text.trim(),
        ),
      );
      _matches = null;
      _buyQty.clear();
      _buyPrice.clear();
      _buyNotes.clear();
    });
    await _saveRequests();
    if (mounted) _snack(context, 'حُفظ طلب الشراء محليًا.');
  }

  Future<void> _createContractDraft(ExchangeMatch match) async {
    final agreedPrice = match.offer.pricePerKg ?? match.request.maxPricePerKg;
    setState(() {
      _contracts.insert(0, {
        'id': _newId(),
        'crop': match.offer.crop,
        'quantityKg': match.quantityKg,
        'pricePerKg': agreedPrice,
        'sellerName': match.offer.sellerName,
        'buyerName': match.request.buyerName,
        'deliveryDate': match.request.neededDate.isNotEmpty
            ? match.request.neededDate
            : match.offer.availableDate,
        'location': match.offer.location.isNotEmpty
            ? match.offer.location
            : match.request.location,
        'status': 'مسودة',
        'createdAt': _todayText(),
      });
      _tab = 'العقود الآجلة';
    });
    await _saveContracts();
    if (mounted) {
      _snack(context, 'أُنشئت مسودة عقد آجل غير ملزمة قانونيًا.');
    }
  }

  Future<void> _startTracking(Map<String, dynamic> contract) async {
    setState(() {
      _tracking.insert(0, {
        'id': _newId(),
        'contractId': contract['id'],
        'crop': contract['crop'],
        'quantityKg': contract['quantityKg'],
        'stage': _trackingStages.first,
        'locationNote': '',
        'updatedAt': _todayText(),
        'history': ['${_todayText()}: بدء التتبع اليدوي — مرحلة «تجهيز»'],
      });
      _tab = 'التتبع';
    });
    await _saveTracking();
    if (mounted) _snack(context, 'بدأ تتبع يدوي للشحنة.');
  }

  @override
  Widget build(BuildContext context) {
    return _RoadmapScaffold(
      title: 'البورصة الزراعية',
      subtitle: 'عروض وطلبات ومطابقة وعقود مسودة وتتبع — محليًا',
      icon: Icons.storefront_outlined,
      child: _loading
          ? const _Loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const _NoteBox(
                  'بورصة محلية على هذا الجهاز فقط: لا يوجد خادم مشترك، فالعروض '
                  'والطلبات لا تصل إلى بائعين أو مشترين آخرين. التطبيق لا '
                  'يقترح أسعارًا؛ كل سعر هنا أدخله صاحبه. مسودات العقود '
                  'الآجلة غير ملزمة قانونيًا وليست عقودًا رسمية.',
                ),
                _ChoiceRow<String>(
                  options: const [
                    ('عروض البيع', 'عروض البيع'),
                    ('طلبات الشراء', 'طلبات الشراء'),
                    ('المطابقة', 'المطابقة'),
                    ('العقود الآجلة', 'العقود الآجلة'),
                    ('التتبع', 'التتبع'),
                  ],
                  value: _tab,
                  onChanged: (v) => setState(() => _tab = v),
                ),
                switch (_tab) {
                  'طلبات الشراء' => _buySection(),
                  'المطابقة' => _matchingSection(),
                  'العقود الآجلة' => _contractsSection(),
                  'التتبع' => _trackingSection(),
                  _ => _offersSection(),
                },
              ],
            ),
    );
  }

  Widget _offersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle(Icons.sell_outlined, 'عرض بيع جديد'),
              _Field(
                controller: _offerCrop,
                label: 'المحصول *',
                hint: 'مثال: قصب سكر / بنجر سكر / قمح',
                fieldKey: const Key('exchange_offer_crop'),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Field(
                      controller: _offerQty,
                      label: 'الكمية *',
                      keyboardType: TextInputType.number,
                      fieldKey: const Key('exchange_offer_qty'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _ChoiceRow<String>(
                      options: const [('طن', 'طن'), ('كجم', 'كجم')],
                      value: _offerUnit,
                      onChanged: (v) => setState(() => _offerUnit = v),
                    ),
                  ),
                ],
              ),
              _Field(
                controller: _offerPrice,
                label: 'سعر الكيلو بالجنيه (اختياري — كما تحدده أنت)',
                keyboardType: TextInputType.number,
                fieldKey: const Key('exchange_offer_price'),
              ),
              _Field(
                controller: _offerLocation,
                label: 'مكان التسليم / التحميل',
                fieldKey: const Key('exchange_offer_location'),
              ),
              _Field(
                controller: _offerDate,
                label: 'تاريخ الإتاحة (سنة-شهر-يوم)',
                hint: 'مثال: 2026-12-30',
              ),
              _Field(controller: _offerSeller, label: 'اسم البائع'),
              _Field(
                controller: _offerPhone,
                label: 'رقم الهاتف',
                keyboardType: TextInputType.phone,
              ),
              _Field(
                controller: _offerNotes,
                label: 'ملاحظات الجودة / الفرز',
                maxLines: 2,
              ),
              SizedBox(
                width: double.infinity,
                child: _PrimaryButton(
                  label: 'حفظ عرض البيع محليًا',
                  icon: Icons.save_outlined,
                  buttonKey: const Key('exchange_add_offer'),
                  onPressed: _addOffer,
                ),
              ),
            ],
          ),
        ),
        const _SectionTitle(Icons.list_alt_outlined, 'عروض البيع المحفوظة'),
        if (_offers.isEmpty)
          const _EmptyState(
            Icons.sell_outlined,
            'لا توجد عروض بيع بعد. أضف عرضًا من النموذج بالأعلى.',
          )
        else
          for (final offer in _offers)
            _Card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.grass_outlined, color: roadmapGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${offer.crop} — ${_qtyText(offer.quantityKg)}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      _StatusChip(
                        offer.isOpen ? 'مفتوح' : 'مغلق',
                        color: _statusColor(offer.isOpen ? 'مفتوح' : 'مغلق'),
                      ),
                    ],
                  ),
                  _infoLine(
                    Icons.payments_outlined,
                    offer.pricePerKg == null
                        ? 'لم يُدخل البائع سعرًا (بالاتفاق)'
                        : 'سعر الكيلو المدخل: ${_fmtNum(offer.pricePerKg!)} جنيه',
                  ),
                  if (offer.location.isNotEmpty)
                    _infoLine(Icons.place_outlined, offer.location),
                  if (offer.availableDate.isNotEmpty)
                    _infoLine(
                      Icons.calendar_month_outlined,
                      'متاح من: ${offer.availableDate}',
                    ),
                  if (offer.sellerName.isNotEmpty)
                    _infoLine(
                        Icons.person_outline, 'البائع: ${offer.sellerName}'),
                  if (offer.phone.isNotEmpty)
                    _infoLine(Icons.phone_outlined, offer.phone),
                  if (offer.notes.isNotEmpty)
                    _infoLine(Icons.notes_outlined, offer.notes),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      _SecondaryButton(
                        label: offer.isOpen ? 'إغلاق العرض' : 'إعادة فتح العرض',
                        icon: offer.isOpen
                            ? Icons.lock_outline
                            : Icons.lock_open_outlined,
                        onPressed: () async {
                          setState(() {
                            final index = _offers.indexOf(offer);
                            _offers[index] =
                                offer.copyWith(isOpen: !offer.isOpen);
                            _matches = null;
                          });
                          await _saveOffers();
                        },
                      ),
                      _SecondaryButton(
                        label: 'حذف',
                        icon: Icons.delete_outline,
                        onPressed: () async {
                          if (!await _confirmDelete(context, 'عرض البيع هذا')) {
                            return;
                          }
                          setState(() {
                            _offers.remove(offer);
                            _matches = null;
                          });
                          await _saveOffers();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _buySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle(
                  Icons.shopping_cart_outlined, 'طلب شراء جديد'),
              _Field(
                controller: _buyCrop,
                label: 'المحصول *',
                hint: 'مثال: قصب سكر / بنجر سكر / قمح',
                fieldKey: const Key('exchange_buy_crop'),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Field(
                      controller: _buyQty,
                      label: 'الكمية المطلوبة *',
                      keyboardType: TextInputType.number,
                      fieldKey: const Key('exchange_buy_qty'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _ChoiceRow<String>(
                      options: const [('طن', 'طن'), ('كجم', 'كجم')],
                      value: _buyUnit,
                      onChanged: (v) => setState(() => _buyUnit = v),
                    ),
                  ),
                ],
              ),
              _Field(
                controller: _buyPrice,
                label: 'أقصى سعر للكيلو بالجنيه (اختياري — كما تحدده أنت)',
                keyboardType: TextInputType.number,
                fieldKey: const Key('exchange_buy_price'),
              ),
              _Field(
                controller: _buyLocation,
                label: 'مكان الاستلام المفضل',
                fieldKey: const Key('exchange_buy_location'),
              ),
              _Field(
                controller: _buyDate,
                label: 'تاريخ الاحتياج (سنة-شهر-يوم)',
                hint: 'مثال: 2026-12-30',
              ),
              _Field(controller: _buyBuyer, label: 'اسم المشتري'),
              _Field(
                controller: _buyPhone,
                label: 'رقم الهاتف',
                keyboardType: TextInputType.phone,
              ),
              _Field(controller: _buyNotes, label: 'ملاحظات', maxLines: 2),
              SizedBox(
                width: double.infinity,
                child: _PrimaryButton(
                  label: 'حفظ طلب الشراء محليًا',
                  icon: Icons.save_outlined,
                  buttonKey: const Key('exchange_add_request'),
                  onPressed: _addRequest,
                ),
              ),
            ],
          ),
        ),
        const _SectionTitle(Icons.list_alt_outlined, 'طلبات الشراء المحفوظة'),
        if (_requests.isEmpty)
          const _EmptyState(
            Icons.shopping_cart_outlined,
            'لا توجد طلبات شراء بعد. أضف طلبًا من النموذج بالأعلى.',
          )
        else
          for (final request in _requests)
            _Card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.grass_outlined, color: roadmapGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${request.crop} — ${_qtyText(request.quantityKg)}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      _StatusChip(
                        request.isOpen ? 'مفتوح' : 'مغلق',
                        color: _statusColor(request.isOpen ? 'مفتوح' : 'مغلق'),
                      ),
                    ],
                  ),
                  _infoLine(
                    Icons.payments_outlined,
                    request.maxPricePerKg == null
                        ? 'لم يُدخل المشتري أقصى سعر (بالاتفاق)'
                        : 'أقصى سعر مدخل: ${_fmtNum(request.maxPricePerKg!)} جنيه/كجم',
                  ),
                  if (request.location.isNotEmpty)
                    _infoLine(Icons.place_outlined, request.location),
                  if (request.neededDate.isNotEmpty)
                    _infoLine(
                      Icons.calendar_month_outlined,
                      'مطلوب بحلول: ${request.neededDate}',
                    ),
                  if (request.buyerName.isNotEmpty)
                    _infoLine(
                        Icons.person_outline, 'المشتري: ${request.buyerName}'),
                  if (request.phone.isNotEmpty)
                    _infoLine(Icons.phone_outlined, request.phone),
                  if (request.notes.isNotEmpty)
                    _infoLine(Icons.notes_outlined, request.notes),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      _SecondaryButton(
                        label:
                            request.isOpen ? 'إغلاق الطلب' : 'إعادة فتح الطلب',
                        icon: request.isOpen
                            ? Icons.lock_outline
                            : Icons.lock_open_outlined,
                        onPressed: () async {
                          setState(() {
                            final index = _requests.indexOf(request);
                            _requests[index] =
                                request.copyWith(isOpen: !request.isOpen);
                            _matches = null;
                          });
                          await _saveRequests();
                        },
                      ),
                      _SecondaryButton(
                        label: 'حذف',
                        icon: Icons.delete_outline,
                        onPressed: () async {
                          if (!await _confirmDelete(
                              context, 'طلب الشراء هذا')) {
                            return;
                          }
                          setState(() {
                            _requests.remove(request);
                            _matches = null;
                          });
                          await _saveRequests();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _matchingSection() {
    final matches = _matches;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionTitle(
                  Icons.compare_arrows_outlined, 'المطابقة المبدئية'),
              Text(
                'تقارن المطابقة العروض والطلبات المفتوحة لنفس المحصول، '
                'وتستبعد ما يتجاوز فيه سعر العرض أقصى سعر أدخله المشتري. '
                'المطابقة ترتيب استرشادي فقط ولا تلزم أي طرف.',
                style: const TextStyle(color: roadmapMuted),
              ),
              const SizedBox(height: 10),
              Text(
                'عروض مفتوحة: ${_offers.where((o) => o.isOpen).length} — '
                'طلبات مفتوحة: ${_requests.where((r) => r.isOpen).length}',
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: _PrimaryButton(
                  label: 'تشغيل المطابقة المبدئية',
                  icon: Icons.play_arrow_outlined,
                  buttonKey: const Key('exchange_run_matching'),
                  onPressed: () => setState(
                    () => _matches = findExchangeMatches(_offers, _requests),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (matches == null)
          const _EmptyState(
            Icons.compare_arrows_outlined,
            'اضغط «تشغيل المطابقة المبدئية» لعرض التوافقات بين عروضك وطلباتك المحفوظة.',
          )
        else if (matches.isEmpty)
          const _EmptyState(
            Icons.search_off_outlined,
            'لا توجد مطابقة حاليًا: تأكد أن المحصول واحد في العرض والطلب، '
            'وأنهما مفتوحان، وأن سعر العرض لا يتجاوز أقصى سعر للمشتري إن أُدخل.',
          )
        else
          for (final match in matches)
            _Card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.handshake_outlined, color: roadmapGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${match.offer.crop} — ${_qtyText(match.quantityKg)}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      _StatusChip('توافق ${match.score}٪'),
                    ],
                  ),
                  _infoLine(
                    Icons.sell_outlined,
                    'العرض: ${_qtyText(match.offer.quantityKg)}'
                    '${match.offer.pricePerKg == null ? ' — بلا سعر مدخل' : ' بسعر مدخل ${_fmtNum(match.offer.pricePerKg!)} جنيه/كجم'}'
                    '${match.offer.sellerName.isEmpty ? '' : ' — ${match.offer.sellerName}'}',
                  ),
                  _infoLine(
                    Icons.shopping_cart_outlined,
                    'الطلب: ${_qtyText(match.request.quantityKg)}'
                    '${match.request.maxPricePerKg == null ? ' — بلا أقصى سعر مدخل' : ' بأقصى سعر مدخل ${_fmtNum(match.request.maxPricePerKg!)} جنيه/كجم'}'
                    '${match.request.buyerName.isEmpty ? '' : ' — ${match.request.buyerName}'}',
                  ),
                  for (final reason in match.reasons)
                    _infoLine(Icons.check_circle_outline, reason),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: _PrimaryButton(
                      label: 'إنشاء مسودة عقد آجل من هذه المطابقة',
                      icon: Icons.description_outlined,
                      onPressed: () => _createContractDraft(match),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _contractsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _NoteBox(
          'مسودات العقود الآجلة هنا أداة تنظيم وتفاوض فقط: غير ملزمة '
          'قانونيًا، وليست عقودًا رسمية ولا بديلًا عن توثيق الاتفاق '
          'والتوقيع خارج التطبيق عند الحاجة.',
          icon: Icons.gavel_outlined,
        ),
        const _SectionTitle(Icons.description_outlined, 'مسودات العقود الآجلة'),
        if (_contracts.isEmpty)
          const _EmptyState(
            Icons.description_outlined,
            'لا توجد مسودات بعد. شغّل المطابقة ثم أنشئ مسودة من أي توافق.',
          )
        else
          for (final contract in _contracts)
            _Card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.description_outlined,
                          color: roadmapGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${contract['crop']} — '
                          '${_qtyText((contract['quantityKg'] as num).toDouble())}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      _StatusChip(
                        '${contract['status']}',
                        color: _statusColor('${contract['status']}'),
                      ),
                      _StatusMenu(
                        current: '${contract['status']}',
                        options: _contractStatuses,
                        onChanged: (status) async {
                          setState(() => contract['status'] = status);
                          await _saveContracts();
                        },
                      ),
                    ],
                  ),
                  _infoLine(
                    Icons.people_outline,
                    'البائع: ${'${contract['sellerName']}'.isEmpty ? 'غير مدخل' : contract['sellerName']} — '
                    'المشتري: ${'${contract['buyerName']}'.isEmpty ? 'غير مدخل' : contract['buyerName']}',
                  ),
                  _infoLine(
                    Icons.payments_outlined,
                    contract['pricePerKg'] == null
                        ? 'السعر غير متفق عليه بعد (لم يُدخل في العرض أو الطلب)'
                        : 'سعر الكيلو من المدخلات: '
                            '${_fmtNum((contract['pricePerKg'] as num).toDouble())} جنيه — '
                            'إجمالي تقريبي '
                            '${_fmtNum((contract['pricePerKg'] as num).toDouble() * (contract['quantityKg'] as num).toDouble())} جنيه',
                  ),
                  if ('${contract['deliveryDate']}'.isNotEmpty)
                    _infoLine(
                      Icons.calendar_month_outlined,
                      'تاريخ التسليم المقترح: ${contract['deliveryDate']}',
                    ),
                  if ('${contract['location']}'.isNotEmpty)
                    _infoLine(Icons.place_outlined, '${contract['location']}'),
                  const Text(
                    'مسودة غير ملزمة قانونيًا.',
                    style: TextStyle(color: roadmapMuted, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      _PrimaryButton(
                        label: 'بدء تتبع شحنة',
                        icon: Icons.local_shipping_outlined,
                        onPressed: () => _startTracking(contract),
                      ),
                      _SecondaryButton(
                        label: 'حذف المسودة',
                        icon: Icons.delete_outline,
                        onPressed: () async {
                          if (!await _confirmDelete(
                              context, 'مسودة العقد هذه')) {
                            return;
                          }
                          setState(() => _contracts.remove(contract));
                          await _saveContracts();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _trackingSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _NoteBox(
          'التتبع يدوي بالكامل: تحدّث المرح والمكان بنفسك، ولا يوجد '
          'تتبع GPS مباشر أو اتصال بشركة نقل.',
          icon: Icons.local_shipping_outlined,
        ),
        const _SectionTitle(Icons.local_shipping_outlined, 'الشحنات المتتبعة'),
        if (_tracking.isEmpty)
          const _EmptyState(
            Icons.local_shipping_outlined,
            'لا توجد شحنات بعد. ابدأ التتبع من أي مسودة عقد آجل.',
          )
        else
          for (final shipment in _tracking) _trackingCard(shipment),
      ],
    );
  }

  Widget _trackingCard(Map<String, dynamic> shipment) {
    final stageIndex = _trackingStages.indexOf('${shipment['stage']}');
    final history =
        (shipment['history'] as List?)?.map((e) => '$e').toList() ?? const [];
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_shipping_outlined, color: roadmapGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${shipment['crop']} — '
                  '${_qtyText((shipment['quantityKg'] as num).toDouble())}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _StatusChip(
                '${shipment['stage']}',
                color: _statusColor('${shipment['stage']}'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < _trackingStages.length; i++)
                _StatusChip(
                  _trackingStages[i],
                  color: i <= stageIndex ? roadmapGreen : roadmapMuted,
                ),
            ],
          ),
          const SizedBox(height: 8),
          _infoLine(
            Icons.update_outlined,
            'آخر تحديث يدوي: ${shipment['updatedAt']}'
            '${'${shipment['locationNote']}'.isEmpty ? '' : ' — ${shipment['locationNote']}'}',
          ),
          for (final entry in history) _infoLine(Icons.history, entry),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (stageIndex >= 0 && stageIndex < _trackingStages.length - 1)
                _PrimaryButton(
                  label: 'المرحلة التالية: ${_trackingStages[stageIndex + 1]}',
                  icon: Icons.arrow_forward,
                  onPressed: () async {
                    final next = _trackingStages[stageIndex + 1];
                    setState(() {
                      shipment['stage'] = next;
                      shipment['updatedAt'] = _todayText();
                      final updated = List<String>.from(history);
                      updated.insert(
                        0,
                        '${_todayText()}: أصبحت المرحلة «$next» (تحديث يدوي)',
                      );
                      shipment['history'] = updated;
                    });
                    await _saveTracking();
                  },
                ),
              _SecondaryButton(
                label: 'تحديث المكان يدويًا',
                icon: Icons.edit_location_alt_outlined,
                onPressed: () => _updateTrackingLocation(shipment),
              ),
              _SecondaryButton(
                label: 'حذف',
                icon: Icons.delete_outline,
                onPressed: () async {
                  if (!await _confirmDelete(context, 'سجل التتبع هذا')) return;
                  setState(() => _tracking.remove(shipment));
                  await _saveTracking();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _updateTrackingLocation(Map<String, dynamic> shipment) async {
    final note = TextEditingController(text: '${shipment['locationNote']}');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تحديث مكان الشحنة يدويًا'),
          content: _Field(
            controller: note,
            label: 'المكان الحالي كما تعرفه',
            hint: 'مثال: خرجت من ملوي في اتجاه المصنع',
            maxLines: 2,
            fieldKey: const Key('exchange_tracking_location'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('exchange_tracking_location_confirm'),
              style: FilledButton.styleFrom(backgroundColor: roadmapGreen),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('حفظ التحديث'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      shipment['locationNote'] = note.text.trim();
      shipment['updatedAt'] = _todayText();
      final history = List<String>.from(
        (shipment['history'] as List?)?.map((e) => '$e') ?? const [],
      );
      history.insert(
        0,
        '${_todayText()}: تحديث مكان يدوي — ${note.text.trim()}',
      );
      shipment['history'] = history;
    });
    await _saveTracking();
    if (mounted) _snack(context, 'حُفظ تحديث المكان.');
  }
}

// ---------------------------------------------------------------------------
// ٥) التوأم الرقمي الاسترشادي
// ---------------------------------------------------------------------------

class DigitalTwinPage extends StatefulWidget {
  const DigitalTwinPage({super.key});

  @override
  State<DigitalTwinPage> createState() => _DigitalTwinPageState();
}

class _DigitalTwinPageState extends State<DigitalTwinPage> {
  static const _key = 'roadmap_digital_twin_v1';
  static const _stages = [
    'إنبات',
    'نمو خضري',
    'إزهار',
    'عقد ثمار',
    'نضج',
    'حصاد',
  ];

  final _crop = TextEditingController();
  final _temperature = TextEditingController();
  final _wind = TextEditingController();
  final _rainfall = TextEditingController();
  final _duration = TextEditingController(text: '1');

  TwinScenario _scenario = TwinScenario.heat;
  String _stage = _stages[1];
  double _moisture = 45;
  TwinAssessment? _assessment;
  List<bool> _planChecks = [];
  bool _loading = true;
  List<Map<String, dynamic>> _saved = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [_crop, _temperature, _wind, _rainfall, _duration]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final saved = await _LocalStore.load(_key);
    if (!mounted) return;
    setState(() {
      _saved = saved;
      _loading = false;
    });
  }

  Future<void> _save() => _LocalStore.save(_key, _saved);

  void _assess() {
    if (_crop.text.trim().isEmpty) {
      _snack(context, 'اكتب اسم المحصول أولًا.');
      return;
    }
    double? optionalNumber(TextEditingController controller, String label) {
      if (controller.text.trim().isEmpty) return null;
      final value = parseArabicNumber(controller.text);
      if (value == null) {
        _snack(context, '$label غير صالحة كرقم.');
      }
      return value;
    }

    final temperature = optionalNumber(_temperature, 'درجة الحرارة');
    if (_temperature.text.trim().isNotEmpty && temperature == null) return;
    final wind = optionalNumber(_wind, 'سرعة الرياح');
    if (_wind.text.trim().isNotEmpty && wind == null) return;
    final rainfall = optionalNumber(_rainfall, 'كمية المطر');
    if (_rainfall.text.trim().isNotEmpty && rainfall == null) return;
    final durationValue = parseArabicNumber(_duration.text);
    if (durationValue == null || durationValue < 1) {
      _snack(context, 'مدة السيناريو بالأيام غير صالحة.');
      return;
    }
    final assessment = assessTwinRisk(
      scenario: _scenario,
      crop: _crop.text.trim(),
      growthStage: _stage,
      soilMoisturePercent: _moisture,
      temperatureC: temperature,
      windKmh: wind,
      rainfallMm: rainfall,
      durationDays: durationValue.round(),
    );
    setState(() {
      _assessment = assessment;
      _planChecks = List<bool>.filled(assessment.plan.length, false);
    });
  }

  Future<void> _saveAssessment() async {
    final assessment = _assessment;
    if (assessment == null) {
      _snack(context, 'قيّم الخطر أولًا ثم احفظ التقييم.');
      return;
    }
    setState(() {
      _saved.insert(0, {
        'id': _newId(),
        'crop': _crop.text.trim(),
        'stage': _stage,
        'scenario': _scenario.label,
        'moisture': _moisture,
        'temperature': parseArabicNumber(_temperature.text),
        'wind': parseArabicNumber(_wind.text),
        'rainfall': parseArabicNumber(_rainfall.text),
        'durationDays': parseArabicNumber(_duration.text)?.round() ?? 1,
        'level': assessment.level.label,
        'score': assessment.score,
        'reasons': assessment.reasons,
        'plan': assessment.plan,
        'planChecks': _planChecks,
        'createdAt': _todayText(),
      });
    });
    await _save();
    if (mounted) _snack(context, 'حُفظ التقييم وخطة الطوارئ محليًا.');
  }

  @override
  Widget build(BuildContext context) {
    return _RoadmapScaffold(
      title: 'التوأم الرقمي',
      subtitle: 'سيناريوهات طقس وتقدير خطر نوعي وخطة طوارئ',
      icon: Icons.psychology_outlined,
      child: _loading
          ? const _Loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const _NoteBox(
                  'تحذير: هذا نموذج استرشادي مبسط يعمل بقواعد عامة على '
                  'مدخلاتك، وليس تنبؤًا مؤكدًا ولا بديلًا عن نشرات الطقس '
                  'الرسمية أو معاينة الحقل أو رأي مهندس زراعي يعرف محصولك '
                  'وصنفه. لا توجد بيانات طقس حية أو وهمية هنا: كل قيمة '
                  'تدخلها أنت من توقعات تثق بها.',
                  icon: Icons.warning_amber_outlined,
                ),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _SectionTitle(
                          Icons.tune_outlined, 'مدخلات السيناريو'),
                      _Field(
                        controller: _crop,
                        label: 'المحصول *',
                        hint: 'مثال: بنجر السكر',
                        fieldKey: const Key('twin_crop'),
                      ),
                      const Text(
                        'مرحلة النمو:',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      _ChoiceRow<String>(
                        options: [for (final s in _stages) (s, s)],
                        value: _stage,
                        onChanged: (v) => setState(() => _stage = v),
                      ),
                      const Text(
                        'سيناريو الطقس:',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      _ChoiceRow<TwinScenario>(
                        options: [
                          for (final s in TwinScenario.values) (s, s.label),
                        ],
                        value: _scenario,
                        onChanged: (v) => setState(() => _scenario = v),
                      ),
                      _Field(
                        controller: _temperature,
                        label: _scenario == TwinScenario.frost
                            ? 'الحرارة الصغرى المتوقعة (°م)'
                            : 'الحرارة العظمى المتوقعة (°م)',
                        hint:
                            'اتركها فارغة إن لم تعرفها، وسيُذكر أن التقدير ناقص',
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        fieldKey: const Key('twin_temperature'),
                      ),
                      _Field(
                        controller: _wind,
                        label: 'سرعة الرياح المتوقعة (كم/ساعة)',
                        keyboardType: TextInputType.number,
                        fieldKey: const Key('twin_wind'),
                      ),
                      _Field(
                        controller: _rainfall,
                        label: 'كمية المطر المتوقعة (مم)',
                        keyboardType: TextInputType.number,
                        fieldKey: const Key('twin_rainfall'),
                      ),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'رطوبة التربة التقريبية:',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          _StatusChip('${_moisture.round()}٪'),
                        ],
                      ),
                      Slider(
                        key: const Key('twin_moisture'),
                        value: _moisture,
                        min: 0,
                        max: 100,
                        divisions: 20,
                        activeColor: roadmapGreen,
                        label: '${_moisture.round()}٪',
                        onChanged: (v) => setState(() => _moisture = v),
                      ),
                      const Text(
                        'قدّرها من ملمس التربة أو جهاز قياس إن توفر؛ هي تقدير '
                        'تقريبي يؤثر في النتيجة.',
                        style: TextStyle(color: roadmapMuted, fontSize: 13),
                      ),
                      const SizedBox(height: 10),
                      _Field(
                        controller: _duration,
                        label: 'مدة السيناريو بالأيام',
                        keyboardType: TextInputType.number,
                        fieldKey: const Key('twin_duration'),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: _PrimaryButton(
                          label: 'تقدير الخطر ووضع خطة طوارئ',
                          icon: Icons.analytics_outlined,
                          buttonKey: const Key('twin_assess'),
                          onPressed: _assess,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_assessment != null) _assessmentCard(_assessment!),
                const _SectionTitle(Icons.history, 'التقييمات المحفوظة'),
                if (_saved.isEmpty)
                  const _EmptyState(
                    Icons.psychology_outlined,
                    'لا توجد تقييمات محفوظة بعد. قيّم سيناريو بالأعلى ثم احفظه '
                    'لمتابعة خطة الطوارئ.',
                  )
                else
                  for (final entry in _saved) _savedCard(entry),
              ],
            ),
    );
  }

  Widget _assessmentCard(TwinAssessment assessment) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_outlined, color: assessment.level.color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${assessment.level.label} — درجة نوعية ${assessment.score}/100',
                  key: const Key('twin_result'),
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: assessment.level.color,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: assessment.score / 100,
            minHeight: 10,
            borderRadius: BorderRadius.circular(16),
            color: assessment.level.color,
            backgroundColor: assessment.level.color.withOpacity(0.15),
          ),
          const SizedBox(height: 6),
          const Text(
            'الدرجة لترتيب الخطورة نوعيًا فقط، وليست احتمال حدوث ضرر.',
            style: TextStyle(color: roadmapMuted, fontSize: 13),
          ),
          const SizedBox(height: 10),
          const Text(
            'لماذا هذا التقدير؟',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: roadmapGreen,
              fontSize: 16,
            ),
          ),
          for (final reason in assessment.reasons)
            _infoLine(Icons.info_outline, reason),
          const SizedBox(height: 10),
          const Text(
            'خطة الطوارئ (علّم ما نفذته):',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: roadmapGreen,
              fontSize: 16,
            ),
          ),
          for (var i = 0; i < assessment.plan.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: roadmapGreen,
              title: Text(
                assessment.plan[i],
                style: const TextStyle(fontFamily: _font),
              ),
              value: i < _planChecks.length && _planChecks[i],
              onChanged: (v) => setState(() {
                if (i < _planChecks.length) _planChecks[i] = v ?? false;
              }),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: _PrimaryButton(
              label: 'حفظ التقييم والخطة محليًا',
              icon: Icons.bookmark_add_outlined,
              buttonKey: const Key('twin_save'),
              onPressed: _saveAssessment,
            ),
          ),
        ],
      ),
    );
  }

  Widget _savedCard(Map<String, dynamic> entry) {
    final plan =
        (entry['plan'] as List?)?.map((e) => '$e').toList() ?? const [];
    final checks =
        (entry['planChecks'] as List?)?.map((e) => e == true).toList() ??
            List<bool>.filled(plan.length, false);
    final done = checks.where((c) => c).length;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.psychology_outlined, color: roadmapGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${entry['crop']} — ${entry['scenario']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _StatusChip('${entry['level']} (${entry['score']}/100)'),
              IconButton(
                tooltip: 'حذف التقييم',
                icon: const Icon(Icons.delete_outline, color: roadmapMuted),
                onPressed: () async {
                  if (!await _confirmDelete(context, 'هذا التقييم')) return;
                  setState(() => _saved.remove(entry));
                  await _save();
                },
              ),
            ],
          ),
          _infoLine(
            Icons.calendar_month_outlined,
            'حُفظ في ${entry['createdAt']} — مرحلة النمو: ${entry['stage']} — '
            'رطوبة التربة المدخلة: ${(entry['moisture'] as num?)?.round() ?? '—'}٪',
          ),
          _infoLine(
            Icons.checklist_outlined,
            'نُفذ من خطة الطوارئ: $done من ${plan.length}',
          ),
          for (var i = 0; i < plan.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: roadmapGreen,
              title: Text(plan[i], style: const TextStyle(fontFamily: _font)),
              value: i < checks.length && checks[i],
              onChanged: (v) async {
                setState(() {
                  final updated = List<bool>.from(checks);
                  while (updated.length < plan.length) {
                    updated.add(false);
                  }
                  updated[i] = v ?? false;
                  entry['planChecks'] = updated;
                });
                await _save();
              },
            ),
        ],
      ),
    );
  }
}

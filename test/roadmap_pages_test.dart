import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/roadmap_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget page) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: page,
  );
}

Future<void> _pumpPage(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_wrap(page));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _enter(
  WidgetTester tester,
  Key key,
  String text,
) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.enterText(finder, text);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('حسابات نقية', () {
    test('parseArabicNumber يقبل الأرقام العربية والفاصلة', () {
      expect(parseArabicNumber('٤٥'), 45);
      expect(parseArabicNumber('٠٫٤٥'), closeTo(0.45, 1e-9));
      expect(parseArabicNumber('1,5'), 1.5);
      expect(parseArabicNumber('-2'), -2);
      expect(parseArabicNumber(''), isNull);
      expect(parseArabicNumber('ليس رقمًا'), isNull);
    });

    test('normalizeArabicText يوحّد الصيغ للمقارنة', () {
      expect(normalizeArabicText('  بنجر  السكر '), 'بنجر السكر');
      expect(normalizeArabicText('قمحٌ'), isNotEmpty);
      expect(
        normalizeArabicText('إنتاجية'),
        normalizeArabicText('انتاجيه'),
      );
    });

    test('computeNdvi يحسب القيمة ويرفض المدخلات غير الصالحة', () {
      expect(computeNdvi(nir: 0.45, red: 0.08), closeTo(0.698, 0.001));
      expect(computeNdvi(nir: 0.1, red: 0.1), 0);
      expect(computeNdvi(nir: 0, red: 0), isNull);
      expect(computeNdvi(nir: -0.1, red: 0.2), isNull);
      expect(computeNdvi(nir: 0.2, red: -0.1), isNull);
      // معامل قياس واحد للقيمتين لا يغيّر النتيجة.
      expect(
        computeNdvi(nir: 4500, red: 800),
        closeTo(computeNdvi(nir: 0.45, red: 0.08)!, 1e-9),
      );
    });

    test('ndviInterpretation يعطي تفسيرًا حذرًا لكل نطاق', () {
      expect(ndviInterpretation(-0.2), contains('سالبة'));
      expect(ndviInterpretation(0.05), contains('تربة عارية'));
      expect(ndviInterpretation(0.2), contains('خفيف'));
      expect(ndviInterpretation(0.4), contains('متوسط'));
      expect(ndviInterpretation(0.6), contains('جيد'));
      expect(ndviInterpretation(0.85), contains('كثيف جدًا'));
    });

    test('bookingEstimate بلا سعر مدخل لا يخترع تكلفة', () {
      expect(bookingEstimate(pricePerUnit: null, units: 3), isNull);
      expect(bookingEstimate(pricePerUnit: 500, units: 3), 1500);
      expect(bookingEstimate(pricePerUnit: 500, units: 0), isNull);
    });

    test('assessTwinRisk: حرارة شديدة مع تربة جافة خطر مرتفع أو شديد', () {
      final assessment = assessTwinRisk(
        scenario: TwinScenario.heat,
        crop: 'بنجر السكر',
        growthStage: 'إزهار',
        soilMoisturePercent: 15,
        temperatureC: 44,
        durationDays: 3,
      );
      expect(assessment.score, greaterThanOrEqualTo(75));
      expect(assessment.level, RiskLevel.severe);
      expect(assessment.reasons, isNotEmpty);
      expect(assessment.plan.length, greaterThan(3));
    });

    test('assessTwinRisk: ظروف معتدلة خطر منخفض', () {
      final assessment = assessTwinRisk(
        scenario: TwinScenario.heat,
        crop: 'قمح',
        growthStage: 'نمو خضري',
        soilMoisturePercent: 55,
        temperatureC: 30,
      );
      expect(assessment.level, RiskLevel.low);
    });

    test('assessTwinRisk: صقيع ورياح ومطر وغياب القيم يُذكر كنقص', () {
      final frost = assessTwinRisk(
        scenario: TwinScenario.frost,
        crop: 'بطاطس',
        growthStage: 'إنبات',
        soilMoisturePercent: 20,
        temperatureC: -3,
      );
      expect(frost.level, RiskLevel.severe);

      final wind = assessTwinRisk(
        scenario: TwinScenario.wind,
        crop: 'قمح',
        growthStage: 'حصاد',
        soilMoisturePercent: 85,
        windKmh: 65,
      );
      expect(wind.score, greaterThanOrEqualTo(75));

      final rain = assessTwinRisk(
        scenario: TwinScenario.rain,
        crop: 'قصب سكر',
        growthStage: 'حصاد',
        soilMoisturePercent: 90,
        rainfallMm: 60,
      );
      expect(rain.level, RiskLevel.severe);

      final missing = assessTwinRisk(
        scenario: TwinScenario.rain,
        crop: 'ذرة',
        growthStage: 'نمو خضري',
        soilMoisturePercent: 50,
      );
      expect(
        missing.reasons.join(' '),
        contains('لم تُدخل كمية مطر'),
      );
    });

    test('findExchangeMatches يطابق نفس المحصول ويستبعد تجاوز السعر', () {
      final offers = [
        const ExchangeOffer(
          id: 'o1',
          crop: 'بنجر السكر',
          quantityKg: 20000,
          pricePerKg: 2,
          location: 'ملوي',
          availableDate: '2026-12-28',
        ),
        const ExchangeOffer(
          id: 'o2',
          crop: 'بنجر السكر',
          quantityKg: 5000,
          pricePerKg: 9,
        ),
        const ExchangeOffer(
          id: 'o3',
          crop: 'قمح',
          quantityKg: 5000,
          pricePerKg: 1,
        ),
        const ExchangeOffer(
          id: 'o4',
          crop: 'بنجر السكر',
          quantityKg: 5000,
          pricePerKg: 1,
          isOpen: false,
        ),
      ];
      final requests = [
        const ExchangeBuyRequest(
          id: 'r1',
          crop: 'بنجر السكر',
          quantityKg: 15000,
          maxPricePerKg: 2.5,
          location: 'ملوي',
          neededDate: '2026-12-30',
        ),
      ];
      final matches = findExchangeMatches(offers, requests);
      expect(matches, hasLength(1));
      expect(matches.single.offer.id, 'o1');
      expect(matches.single.quantityKg, 15000);
      expect(matches.single.score, greaterThan(50));
    });

    test('findExchangeMatches بلا أسعار لا يستبعد ويذكر الحاجة لاتفاق', () {
      final matches = findExchangeMatches(
        [const ExchangeOffer(id: 'o1', crop: 'ذرة', quantityKg: 1000)],
        [const ExchangeBuyRequest(id: 'r1', crop: 'ذرة', quantityKg: 3000)],
      );
      expect(matches, hasLength(1));
      expect(matches.single.quantityKg, 1000);
      expect(matches.single.reasons.join(' '), contains('اتفاق'));
    });

    test('نماذج البورصة تحفظ وتسترجع من JSON', () {
      const offer = ExchangeOffer(
        id: 'o1',
        crop: 'قصب سكر',
        quantityKg: 30000,
        pricePerKg: 1.5,
        location: 'دير مواس',
      );
      final restored = ExchangeOffer.fromJson(
        jsonDecode(jsonEncode(offer.toJson())) as Map<String, dynamic>,
      );
      expect(restored.crop, offer.crop);
      expect(restored.quantityKg, offer.quantityKg);
      expect(restored.pricePerKg, offer.pricePerKg);
      expect(restored.isOpen, isTrue);

      const request = ExchangeBuyRequest(
        id: 'r1',
        crop: 'قصب سكر',
        quantityKg: 10000,
      );
      final restoredRequest = ExchangeBuyRequest.fromJson(
        jsonDecode(jsonEncode(request.toJson())) as Map<String, dynamic>,
      );
      expect(restoredRequest.maxPricePerKg, isNull);
      expect(restoredRequest.quantityKg, 10000);
    });
  });

  group('صفحات الواجهة', () {
    testWidgets('EquipmentPage: إضافة وبحث وحجز وحالة محفوظة محليًا',
        (tester) async {
      await _pumpPage(tester, const EquipmentPage());
      expect(find.text('المعدات والعمالة'), findsOneWidget);
      expect(find.textContaining('لا يوجد خادم مشترك'), findsOneWidget);

      await _enter(tester, const Key('equipment_title'), 'جرار اختبار');
      await _enter(tester, const Key('equipment_provider'), 'صاحب الجرار');
      await _enter(tester, const Key('equipment_location'), 'ملوي');
      await _enter(tester, const Key('equipment_price'), '٥٠٠');
      await _tapVisible(tester, find.byKey(const Key('equipment_add')));
      expect(find.text('جرار اختبار'), findsOneWidget);
      expect(find.textContaining('500 جنيه/يوم'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('roadmap_equipment_v1'), hasLength(1));

      // البحث يخفي غير المطابق ثم يعيده.
      await _enter(tester, const Key('equipment_search'), 'حصادة');
      expect(find.text('جرار اختبار'), findsNothing);
      await _enter(tester, const Key('equipment_search'), 'جرار');
      expect(find.text('جرار اختبار'), findsOneWidget);

      // حجز طلب.
      await _tapVisible(tester, find.text('حجز طلب'));
      await _enter(tester, const Key('booking_name'), 'طالب الحجز');
      await _enter(tester, const Key('booking_days'), '2');
      await _tapVisible(tester, find.byKey(const Key('booking_confirm')));
      expect(find.textContaining('قيد الانتظار'), findsWidgets);
      expect(find.textContaining('1000 جنيه'), findsOneWidget);
      expect(
        prefs.getStringList('roadmap_equipment_bookings_v1'),
        hasLength(1),
      );
    });

    testWidgets('EquipmentPage: بلا سعر يظهر «بالاتفاق» ولا سعر مخترع',
        (tester) async {
      await _pumpPage(tester, const EquipmentPage());
      await _enter(tester, const Key('equipment_title'), 'عمالة حصاد');
      await _tapVisible(tester, find.byKey(const Key('equipment_add')));
      expect(
        find.textContaining('السعر بالاتفاق'),
        findsOneWidget,
      );
    });

    testWidgets('LandscapingPage: طلب وخطوة تالية ومتابعة', (tester) async {
      await _pumpPage(tester, const LandscapingPage());
      expect(find.text('تنسيق الحدائق والفيلات'), findsOneWidget);

      await _tapVisible(tester, find.text('صيانة دورية'));
      await _enter(tester, const Key('landscaping_client'), 'عميل فيلا');
      await _enter(tester, const Key('landscaping_address'), 'المنيا الجديدة');
      await _enter(tester, const Key('landscaping_area'), '300');
      await _tapVisible(tester, find.byKey(const Key('landscaping_add')));
      expect(find.textContaining('صيانة دورية — عميل فيلا'), findsOneWidget);
      expect(find.text('جديد'), findsWidgets);

      await _tapVisible(tester, find.textContaining('الخطوة التالية'));
      expect(find.text('تم التواصل'), findsWidgets);

      await _tapVisible(tester, find.text('إضافة متابعة'));
      await _enter(
        tester,
        const Key('landscaping_followup_text'),
        'تم الاتصال وتحديد المعاينة',
      );
      await _tapVisible(
        tester,
        find.byKey(const Key('landscaping_followup_confirm')),
      );
      expect(find.textContaining('تم الاتصال وتحديد المعاينة'), findsWidgets);

      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('roadmap_landscaping_v1')!;
      final decoded = jsonDecode(saved.single) as Map<String, dynamic>;
      expect(decoded['status'], 'تم التواصل');
      expect((decoded['followUps'] as List), hasLength(1));
    });

    testWidgets(
        'RemoteSensingPage: قطعة وحساب NDVI وحفظ قراءة وتنبيه Sentinel-2',
        (tester) async {
      await _pumpPage(tester, const RemoteSensingPage());
      expect(find.textContaining('Sentinel-2'), findsWidgets);
      expect(find.textContaining('لا توجد بيانات أقمار صناعية وهمية'),
          findsOneWidget);

      await _enter(tester, const Key('rs_plot_name'), 'قطعة اختبار');
      await _enter(tester, const Key('rs_plot_crop'), 'بنجر السكر');
      await _enter(tester, const Key('rs_lat'), '28.11');
      await _enter(tester, const Key('rs_lng'), '30.75');
      await _enter(
        tester,
        const Key('rs_boundary'),
        '28.11,30.75; 28.12,30.75; 28.12,30.76',
      );
      await _tapVisible(tester, find.byKey(const Key('rs_add_plot')));
      expect(find.textContaining('حدود مبسطة من 3 نقاط'), findsOneWidget);

      await _enter(tester, const Key('rs_nir'), '0.45');
      await _enter(tester, const Key('rs_red'), '0.08');
      await _tapVisible(tester, find.byKey(const Key('rs_compute')));
      expect(find.byKey(const Key('rs_result')), findsOneWidget);
      expect(find.textContaining('NDVI = 0.698'), findsOneWidget);
      expect(find.textContaining('تفسير حذر'), findsOneWidget);

      await _tapVisible(tester, find.byKey(const Key('rs_save_reading')));
      expect(find.textContaining('قطعة اختبار — NDVI'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('roadmap_rs_plots_v1'), hasLength(1));
      final readings = prefs.getStringList('roadmap_rs_readings_v1')!;
      final decoded = jsonDecode(readings.single) as Map<String, dynamic>;
      expect(decoded['ndvi'], closeTo(0.698, 0.001));
    });

    testWidgets('RemoteSensingPage: إحداثيات غير صالحة تُرفض', (tester) async {
      await _pumpPage(tester, const RemoteSensingPage());
      await _enter(tester, const Key('rs_plot_name'), 'قطعة خاطئة');
      await _enter(tester, const Key('rs_lat'), '200');
      await _enter(tester, const Key('rs_lng'), '30');
      await _tapVisible(tester, find.byKey(const Key('rs_add_plot')));
      expect(find.textContaining('خط العرض غير صالح'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('roadmap_rs_plots_v1'), isNull);
    });

    testWidgets('ExchangePage: عرض وطلب ومطابقة ومسودة عقد وتتبع',
        (tester) async {
      await _pumpPage(tester, const ExchangePage());
      expect(find.text('البورصة الزراعية'), findsOneWidget);
      expect(find.textContaining('لا يوجد خادم مشترك'), findsOneWidget);

      await _enter(tester, const Key('exchange_offer_crop'), 'بنجر السكر');
      await _enter(tester, const Key('exchange_offer_qty'), '20');
      await _enter(tester, const Key('exchange_offer_price'), '2');
      await _enter(tester, const Key('exchange_offer_location'), 'ملوي');
      await _tapVisible(tester, find.byKey(const Key('exchange_add_offer')));
      expect(find.textContaining('بنجر السكر — 20 طن'), findsOneWidget);

      await _tapVisible(tester, find.text('طلبات الشراء'));
      await _enter(tester, const Key('exchange_buy_crop'), 'بنجر السكر');
      await _enter(tester, const Key('exchange_buy_qty'), '15');
      await _enter(tester, const Key('exchange_buy_price'), '2.5');
      await _enter(tester, const Key('exchange_buy_location'), 'ملوي');
      await _tapVisible(tester, find.byKey(const Key('exchange_add_request')));
      expect(find.textContaining('بنجر السكر — 15 طن'), findsOneWidget);

      await _tapVisible(tester, find.text('المطابقة'));
      await _tapVisible(
        tester,
        find.byKey(const Key('exchange_run_matching')),
      );
      expect(find.textContaining('توافق'), findsOneWidget);
      expect(find.textContaining('يغطي كمية الطلب كاملة'), findsOneWidget);

      await _tapVisible(
        tester,
        find.text('إنشاء مسودة عقد آجل من هذه المطابقة'),
      );
      expect(find.textContaining('غير ملزمة قانونيًا'), findsWidgets);
      expect(find.textContaining('بنجر السكر — 15 طن'), findsOneWidget);

      await _tapVisible(tester, find.text('بدء تتبع شحنة'));
      expect(find.textContaining('التتبع يدوي بالكامل'), findsOneWidget);
      expect(find.text('تجهيز'), findsWidgets);

      await _tapVisible(tester, find.textContaining('المرحلة التالية'));
      expect(find.text('تحميل'), findsWidgets);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('roadmap_exchange_offers_v1'), hasLength(1));
      expect(
        prefs.getStringList('roadmap_exchange_requests_v1'),
        hasLength(1),
      );
      expect(
        prefs.getStringList('roadmap_exchange_contracts_v1'),
        hasLength(1),
      );
      final tracking = prefs.getStringList('roadmap_exchange_tracking_v1')!;
      final decoded = jsonDecode(tracking.single) as Map<String, dynamic>;
      expect(decoded['stage'], 'تحميل');
    });

    testWidgets('DigitalTwinPage: تقدير خطر وخطة طوارئ وحفظ مع تحذير',
        (tester) async {
      await _pumpPage(tester, const DigitalTwinPage());
      expect(find.text('التوأم الرقمي'), findsOneWidget);
      expect(find.textContaining('ليس تنبؤًا مؤكدًا'), findsOneWidget);

      await _enter(tester, const Key('twin_crop'), 'بنجر السكر');
      await _enter(tester, const Key('twin_temperature'), '44');
      await _enter(tester, const Key('twin_duration'), '3');
      await _tapVisible(tester, find.byKey(const Key('twin_assess')));
      expect(find.byKey(const Key('twin_result')), findsOneWidget);
      expect(find.text('خطة الطوارئ (علّم ما نفذته):'), findsOneWidget);
      expect(find.textContaining('ليست احتمال حدوث ضرر'), findsOneWidget);

      await _tapVisible(tester, find.byKey(const Key('twin_save')));
      expect(find.textContaining('نُفذ من خطة الطوارئ'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('roadmap_digital_twin_v1')!;
      final decoded = jsonDecode(saved.single) as Map<String, dynamic>;
      expect(decoded['crop'], 'بنجر السكر');
      expect(decoded['score'], greaterThan(50));
    });

    testWidgets('DigitalTwinPage: بلا محصول لا يقيّم', (tester) async {
      await _pumpPage(tester, const DigitalTwinPage());
      await _tapVisible(tester, find.byKey(const Key('twin_assess')));
      expect(find.textContaining('اكتب اسم المحصول'), findsOneWidget);
      expect(find.byKey(const Key('twin_result')), findsNothing);
    });
  });
}

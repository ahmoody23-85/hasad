import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/core_enhancements.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget page) {
  return MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: page,
  );
}

/// سطح عرض كبير حتى تُبنى كل عناصر القوائم في الاختبار.
void _bigSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 4200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  group('أدوات رقمية', () {
    test('تقرأ الأرقام العربية والفواصل', () {
      expect(parseArabicNumber('١٢٣٤'), 1234);
      expect(parseArabicNumber('2,5'), 2.5);
      expect(parseArabicNumber('1,250.5'), 1250.5);
      expect(parseArabicNumber('٣٫٥'), 3.5);
      expect(parseArabicNumber(''), isNull);
      expect(parseArabicNumber('نص'), isNull);
    });

    test('تنسق الأرقام بفواصل آلاف', () {
      expect(formatHasadNumber(5000), '5,000');
      expect(formatHasadNumber(1234567.5), '1,234,567.5');
      expect(formatHasadNumber(-250), '-250');
      expect(formatHasadNumber(0), '0');
    });

    test('معرف المحتوى ثابت ومختلف باختلاف النص', () {
      expect(stableContentId('ري البنجر'), stableContentId('ري البنجر'));
      expect(stableContentId('ري البنجر'), isNot(stableContentId('ري القمح')));
    });
  });

  group('التنبيهات المحلية والطقس', () {
    test('تجمع المهام والسجل وتتجاهل الفارغ', () {
      final items = buildLocalNotifications(
        tasks: ['ري البنجر صباح الخميس', '  '],
        historyRaw: [
          jsonEncode({
            'type': 'task_done',
            'title': 'إتمام مهمة',
            'description': 'عزيق الذرة',
            'date': '2026-12-20T08:00:00.000',
          }),
          'سطر سجل قديم',
        ],
      );
      expect(items, hasLength(3));
      expect(items.first.category, NotificationCategory.task);
      expect(items.first.body, 'ري البنجر صباح الخميس');
      expect(items[1].title, 'إتمام مهمة');
      expect(items[1].createdAt?.day, 20);
      expect(items[2].body, 'سطر سجل قديم');
    });

    test('تنبيهات طقس نوعية من القيم الممررة فقط', () {
      final items = weatherNotifications(
        const WeatherSnapshot(
          temperatureC: 40,
          humidityPercent: 90,
          windSpeedKmh: 45,
          rainMm: 3,
        ),
        now: DateTime(2026, 12, 26),
      );
      final titles = items.map((item) => item.title).toSet();
      expect(
        titles,
        containsAll(
          ['حرارة مرتفعة', 'رطوبة مرتفعة', 'رياح قوية', 'أمطار مسجلة'],
        ),
      );
      expect(items.every((item) => item.body.contains('حسب بيانات الطقس')),
          isTrue);
    });

    test('لا تنبيهات طقس بلا بيانات، وتنبيه اعتدال عند قيم هادئة', () {
      expect(weatherNotifications(const WeatherSnapshot()), isEmpty);
      final calm = weatherNotifications(
        const WeatherSnapshot(temperatureC: 24, humidityPercent: 50),
        now: DateTime(2026, 12, 26),
      );
      expect(calm, hasLength(1));
      expect(calm.single.title, 'طقس ضمن نطاق معتدل');
    });
  });

  group('حسابات الربحية', () {
    test('تحسب الإيراد والتكاليف وصافي الربح والتعادل', () {
      final result = calculateCropProfit(
        const CropProfitInput(
          name: 'محصول تجريبي',
          areaFeddan: 2,
          yieldPerFeddan: 3,
          pricePerUnit: 1000,
          costsPerFeddan: 500,
        ),
      );
      expect(result.totalYield, 6);
      expect(result.revenue, 6000);
      expect(result.totalCosts, 1000);
      expect(result.profit, 5000);
      expect(result.profitPerFeddan, 2500);
      expect(result.marginPercent, closeTo(83.33, 0.01));
      expect(result.breakEvenPrice, closeTo(166.67, 0.01));
      expect(result.breakEvenYieldPerFeddan, 0.5);
    });

    test('المقارنة تحدد الأعلى والفرق والتعادل', () {
      CropProfitResult resultFor(double price) => calculateCropProfit(
            CropProfitInput(
              name: 'محصول $price',
              areaFeddan: 1,
              yieldPerFeddan: 1,
              pricePerUnit: price,
              costsPerFeddan: 100,
            ),
          );
      final comparison = compareCropProfits(resultFor(500), resultFor(300));
      expect(comparison.winner?.input.pricePerUnit, 500);
      expect(comparison.difference, 200);
      expect(compareCropProfits(resultFor(300), resultFor(300)).winner, isNull);
    });

    test('خسارة عند تجاوز التكاليف للإيراد', () {
      final result = calculateCropProfit(
        const CropProfitInput(
          name: 'خاسر',
          areaFeddan: 1,
          yieldPerFeddan: 1,
          pricePerUnit: 100,
          costsPerFeddan: 250,
        ),
      );
      expect(result.profit, -150);
      expect(result.marginPercent, -150);
    });
  });

  group('النمو والإنبات', () {
    test('ملخص النمو يحسب الأيام وفرق الارتفاع', () {
      final summary = summarizeGrowth([
        GrowthNote(
          id: '2',
          cropName: 'ذرة',
          date: DateTime(2026, 12, 20),
          heightCm: 55,
        ),
        GrowthNote(
          id: '1',
          cropName: 'ذرة',
          date: DateTime(2026, 12, 10),
          heightCm: 30,
        ),
      ]);
      expect(summary.count, 2);
      expect(summary.daysBetween, 10);
      expect(summary.heightChangeCm, 25);
    });

    test('نسبة الإنبات وحدودها', () {
      expect(germinationPercent(germinated: 18, total: 20), 90);
      expect(germinationPercent(germinated: 21, total: 20), isNull);
      expect(germinationPercent(germinated: 0, total: 0), isNull);
    });
  });

  group('واجهات الصفحات', () {
    testWidgets('مركز التنبيهات: تعليم كمقروء وحذف يحفظان محليًا',
        (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({
        'tasks': ['ري البنجر صباح الخميس'],
        'history_events': [
          jsonEncode({
            'type': 'task_done',
            'title': 'إتمام مهمة',
            'description': 'عزيق الذرة',
            'date': '2026-12-20T08:00:00.000',
          }),
        ],
      });
      await tester.pumpWidget(_wrap(const NotificationsCenterPage()));
      await tester.pumpAndSettle();

      expect(find.text('عندك 2 تنبيه غير مقروء'), findsOneWidget);
      expect(find.text('ري البنجر صباح الخميس'), findsOneWidget);

      await tester.tap(find.text('تعليم كمقروء').first);
      await tester.pumpAndSettle();
      expect(find.text('عندك 1 تنبيه غير مقروء'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('core_notifications_read_ids'), hasLength(1));
      // المهمة الأصلية لا تُمس عند تعليم التنبيه أو حذفه.
      expect(prefs.getStringList('tasks'), ['ري البنجر صباح الخميس']);

      await tester.tap(find.byTooltip('حذف التنبيه').first);
      await tester.pumpAndSettle();
      expect(
          prefs.getStringList('core_notifications_deleted_ids'), hasLength(1));
      expect(prefs.getStringList('tasks'), ['ري البنجر صباح الخميس']);
    });

    testWidgets('مركز التنبيهات: إدخال طقس يدوي ينشئ تنبيه حرارة',
        (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_wrap(const NotificationsCenterPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('بيانات طقس يدوية'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('weather_temperature')),
        '40',
      );
      await tester.tap(find.byKey(const Key('weather_save')));
      await tester.pumpAndSettle();

      expect(find.text('حرارة مرتفعة'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('core_weather_snapshot'), isNotNull);
    });

    testWidgets('مكتبة الصور: حالة محلية صادقة وصفحة تراخيص', (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({
        'plant_scan_reports': ['{}', '{}'],
        'scans': ['فحص'],
        'core_growth_notes': <String>[],
      });
      await tester.pumpWidget(_wrap(const CloudImageLibraryPage()));
      await tester.pumpAndSettle();

      expect(find.text('الحالة الآن: محلي فقط'), findsOneWidget);
      expect(
          find.textContaining('المزامنة السحابية غير مفعّلة'), findsOneWidget);
      expect(find.text('تقارير فحص محفوظة: 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('open_licenses_summary')));
      await tester.pumpAndSettle();
      expect(find.text('ملخص تراخيص الصور'), findsWidgets);
      expect(find.textContaining('Wikimedia Commons'), findsOneWidget);
    });

    testWidgets('حاسبة الربحية: مقارنة بمدخلات المستخدم وحفظ محلي',
        (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_wrap(const ProfitabilityPage()));
      await tester.pumpAndSettle();

      Future<void> fillCrop(
        int index, {
        required String name,
        required String area,
        required String yieldValue,
        required String price,
        required String costs,
      }) async {
        await tester.enterText(find.byKey(Key('profit_name_$index')), name);
        await tester.enterText(find.byKey(Key('profit_area_$index')), area);
        await tester.enterText(
            find.byKey(Key('profit_yield_$index')), yieldValue);
        await tester.enterText(find.byKey(Key('profit_price_$index')), price);
        await tester.enterText(find.byKey(Key('profit_costs_$index')), costs);
      }

      await fillCrop(0,
          name: 'بنجر',
          area: '2',
          yieldValue: '3',
          price: '1000',
          costs: '500');
      await fillCrop(1,
          name: 'قمح', area: '2', yieldValue: '2', price: '900', costs: '600');
      await tester.tap(find.byKey(const Key('profit_calculate')));
      await tester.pumpAndSettle();

      // بنجر: إيراد 6000 وتكاليف 1000 وصافي 5000.
      // قمح: إيراد 3600 وتكاليف 1200 وصافي 2400. الفرق 2600.
      expect(find.textContaining('بنجر أعلى في صافي الربح بفرق 2,600 جنيه'),
          findsOneWidget);
      expect(find.text('5,000 جنيه'), findsOneWidget);
      expect(find.text('2,400 جنيه'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('core_profitability_inputs'), isNotNull);
    });

    testWidgets('حاسبة الربحية: ترفض الحساب دون مدخلات', (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_wrap(const ProfitabilityPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('profit_calculate')));
      await tester.pumpAndSettle();
      expect(find.textContaining('ادخل مساحة صحيحة'), findsOneWidget);
    });

    testWidgets('مقارنة النمو: حفظ ملاحظة محليًا وعرضها', (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_wrap(const GrowthComparisonPage()));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('growth_crop')), 'ذرة');
      await tester.enterText(find.byKey(const Key('growth_stage')), 'تفريع');
      await tester.enterText(find.byKey(const Key('growth_height')), '30');
      await tester.enterText(
        find.byKey(const Key('growth_note')),
        'الأوراق خضراء ولا إصابة ظاهرة',
      );
      await tester.tap(find.byKey(const Key('growth_add')));
      await tester.pumpAndSettle();

      expect(find.text('الأوراق خضراء ولا إصابة ظاهرة'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('core_growth_notes') ?? const [];
      expect(saved, hasLength(1));
      expect(jsonDecode(saved.single)['cropName'], 'ذرة');
    });

    testWidgets('التقاوي المعتمدة: قائمة تحقق وحاسبة إنبات', (tester) async {
      _bigSurface(tester);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(_wrap(const CertifiedSeedsPage()));
      await tester.pumpAndSettle();

      expect(find.text('يعني إيه تقاوي معتمدة؟'), findsOneWidget);
      await tester.tap(find.byKey(const Key('seeds_check_0')));
      await tester.pumpAndSettle();
      expect(find.textContaining('أنجزت 1 من 6'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('core_seeds_checklist'), ['0']);
      await tester.enterText(find.byKey(const Key('seeds_total')), '20');
      await tester.enterText(find.byKey(const Key('seeds_germinated')), '18');
      await tester.tap(find.byKey(const Key('seeds_calculate')));
      await tester.pumpAndSettle();
      expect(find.textContaining('نسبة إنبات عينتك 90%'), findsOneWidget);
    });
  });
}

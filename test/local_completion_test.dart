import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/local_completion.dart';
import 'package:hasad/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget app(Widget child) {
  return MaterialApp(
    locale: const Locale('ar', 'EG'),
    supportedLocales: const [Locale('ar', 'EG')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('بدائل التشخيص', () {
    test('تنظف وتزيل التكرار والأساسي وتحد الثقة باحتمالين', () {
      final alternatives = normalizeScanAlternatives(
        [
          {'disease_name': 'اللفحة المبكرة', 'confidence': 95},
          {'disease_name': 'نقص البوتاسيوم', 'confidence': 55},
          {'disease_name': 'نقص البوتاسيوم', 'confidence': 54},
          {'disease_name': 'الندوة المتأخرة', 'confidence': 60},
          {'disease_name': 'احتمال ثالث', 'confidence': 50},
        ],
        primaryName: 'اللفحة المبكرة',
        primaryConfidence: 72,
      );
      expect(alternatives, hasLength(2));
      expect(alternatives.first.name, 'الندوة المتأخرة');
      expect(alternatives.first.confidence, 60);
      expect(
        scanNeedsClearerPhoto(confidence: 72, alternatives: alternatives),
        isTrue,
      );
    });

    test('لا تخترع بدائل عند غيابها وتطلب صورة عند انخفاض الثقة', () {
      expect(
        normalizeScanAlternatives(
          null,
          primaryName: 'سليم',
          primaryConfidence: 90,
        ),
        isEmpty,
      );
      expect(
        scanNeedsClearerPhoto(confidence: 65, alternatives: const []),
        isTrue,
      );
    });

    test('نتيجة الفحص تحمل البدائل وعلامة الصورة الأوضح', () {
      final result = GeminiPlantScannerService.normalizeScanResult('''
        {
          "crop_name": "طماطم",
          "is_healthy": false,
          "disease_name": "اللفحة المبكرة",
          "severity": "متوسطة",
          "confidence": 68,
          "treatment_steps": ["اعزل الورق المصاب."],
          "alternatives": [
            {
              "disease_name": "نقص البوتاسيوم",
              "confidence": 61,
              "reason": "تشابه احتراق الحواف",
              "distinguishing_check": "افحص توزيع البقع"
            }
          ]
        }
      ''');
      expect(result['alternatives'], hasLength(1));
      expect(result['needs_clearer_photo'], isTrue);
    });
  });

  group('أمان ومزامنة', () {
    test('تنقية payload تزيل الأسرار وبيانات الاتصال', () {
      final safe = sanitizeSensitivePayload({
        'title': 'حدث',
        'password': 'secret',
        'nested': {'api_key': 'x', 'phone': '0100', 'value': 3},
      }) as Map<String, dynamic>;
      expect(safe.containsKey('password'), isFalse);
      expect((safe['nested'] as Map).containsKey('api_key'), isFalse);
      expect((safe['nested'] as Map).containsKey('phone'), isFalse);
      expect((safe['nested'] as Map)['value'], 3);
    });

    test('إزالة تكرار الطابور والتراجع الأسي محدود', () {
      final queue = dedupeSyncQueue([
        {
          'client_event_id': 'a',
          'created_at': '2026-12-26T10:00:00Z',
          'payload': {'v': 1},
        },
        {
          'client_event_id': 'a',
          'created_at': '2026-12-26T11:00:00Z',
          'payload': {'v': 2},
        },
        {
          'client_event_id': 'b',
          'created_at': '2026-12-26T09:00:00Z',
          'payload': {},
        },
      ]);
      expect(queue, hasLength(2));
      expect(queue.first['client_event_id'], 'b');
      expect(syncBackoff(0).inMinutes, 2);
      expect(syncBackoff(20).inMinutes, 360);
    });

    test('طابور حذف الحساب يحفظ الطلب محليًا', () async {
      final queue = AccountDeletionQueue();
      await queue.enqueue(ownerId: 'user-1', lastError: 'offline');
      final loaded = await queue.load();
      expect(loaded?.ownerId, 'user-1');
      expect(loaded?.status, 'pending_local');
      await queue.clear();
      expect(await queue.load(), isNull);
    });
  });

  group('فحص مؤجل', () {
    test('ينسخ الصورة ويحفظ المهمة ويحذفها', () async {
      final temp = await Directory.systemTemp.createTemp('hasad-pending-');
      addTearDown(() => temp.delete(recursive: true));
      final source = File('${temp.path}/leaf.jpg');
      await source.writeAsBytes([1, 2, 3, 4]);
      final store = PendingScanStore(baseDirectory: temp);
      final job = await store.enqueue(source, note: 'اصفرار بعد الري');
      expect(await File(job.imagePath).exists(), isTrue);
      expect((await store.load()).single.note, 'اصفرار بعد الري');
      await store.remove(job.id);
      expect(await store.load(), isEmpty);
      expect(await File(job.imagePath).exists(), isFalse);
    });
  });

  group('مجتمع وأسعار', () {
    test('الإشراف المحلي يرفض الهاتف والجرعة المحددة', () {
      final result = moderateCommunityText(
        'مشكلة في الطماطم',
        'كلمني على 01012345678 ورش 50 مل لكل لتر بسرعة',
      );
      expect(result.needsEdit, isTrue);
      expect(result.reasons.join(' '), contains('الموبايل'));
    });

    test('رصد السعر يحتاج مصدرًا وتاريخًا غير مستقبلي', () {
      final invalid = LocalPriceReport(
        id: '1',
        product: 'طماطم',
        priceMin: 20,
        priceMax: 10,
        unit: 'كيلو',
        market: 'سوق العبور',
        governorate: 'القاهرة',
        source: '',
        observedAt: DateTime.now().add(const Duration(days: 3)),
      );
      final errors = validateLocalPriceReport(invalid).join(' ');
      expect(errors, contains('الحد الأدنى'));
      expect(errors, contains('مصدر'));
      expect(errors, contains('المستقبل'));
      expect(
        priceFreshnessLabel(
          DateTime(2026, 12, 20),
          now: DateTime(2026, 12, 26),
        ),
        contains('6 أيام'),
      );
    });

    testWidgets('حفظ سؤال مجتمع محلي للمراجعة دون رد خبير مزيف',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? queuedKind;
      await tester.pumpWidget(app(CommunityPage(
        onQueueSync: (kind, payload) async => queuedKind = kind,
      )));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('community_title')),
        'اصفرار أوراق الطماطم بعد الري',
      );
      await tester.enterText(
        find.byKey(const Key('community_body')),
        'ظهر اصفرار على الأوراق السفلية بعد الري بيومين، والأرض طينية والصرف متوسط.',
      );
      await tester.ensureVisible(find.byKey(const Key('community_save')));
      await tester.tap(find.byKey(const Key('community_save')));
      await tester.pumpAndSettle();
      expect(queuedKind, 'community_question');
      expect(find.textContaining('بانتظار مراجعة المشرف'), findsWidgets);
      expect(find.textContaining('رد خبير معتمد'), findsNothing);
    });

    testWidgets('حفظ رصد سعر محلي بانتظار الاعتماد', (tester) async {
      String? queuedKind;
      await tester.pumpWidget(app(SingleChildScrollView(
        child: LocalPriceReportsSection(
          onQueueSync: (kind, payload) async => queuedKind = kind,
        ),
      )));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('price_product')), 'طماطم');
      await tester.enterText(find.byKey(const Key('price_min')), '12');
      await tester.enterText(
          find.byKey(const Key('price_market')), 'سوق العبور');
      await tester.enterText(
        find.byKey(const Key('price_source')),
        'لوحة أسعار السوق',
      );
      await tester.ensureVisible(find.byKey(const Key('price_save')));
      await tester.tap(find.byKey(const Key('price_save')));
      await tester.pumpAndSettle();
      expect(queuedKind, 'price_observation');
      expect(find.textContaining('بانتظار الاعتماد'), findsWidgets);
    });
  });

  group('حاسبة ومكتبة', () {
    test('الحاسبة تعرض الإجمالي وتخصم تحليل التربة المدخل فقط', () {
      final estimate = calculateIrrigationEstimate(
        baseWeeklyWaterPerFeddan: 240,
        nitrogenKgPerFeddanSeason: 90,
        phosphorusKgPerFeddanSeason: 30,
        potassiumKgPerFeddanSeason: 40,
        cropDurationDays: 140,
        areaFeddan: 2,
        ageDays: 70,
        soil: 'صفراء',
        irrigation: 'غمر',
        soilNitrogenCreditKgPerFeddan: 20,
      );
      expect(estimate.weeklyWaterM3, closeTo(552, .01));
      expect(estimate.nitrogenKgPerFeddanWeek, closeTo(3.5, .01));
      expect(estimate.nitrogenKgTotalWeek, closeTo(7, .01));
      expect(estimate.warnings.join(' '), contains('تحليل التربة'));
    });

    testWidgets('بطاقة جودة المكتبة والمفضلة تعملان', (tester) async {
      await tester.pumpWidget(app(const SingleChildScrollView(
        child: Column(
          children: [
            LibraryQualityCard(
              total: 10,
              withImage: 8,
              withDiseaseImage: 4,
              withPlantingGuide: 9,
              withWeedsGuide: 7,
            ),
            PlantFavoriteButton(plantName: 'القمح'),
          ],
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.text('8 من 10 (80%)'), findsOneWidget);
      await tester.tap(find.byTooltip('إضافة إلى المفضلة'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('library_favorite_plants_v1'),
        contains('القمح'),
      );
    });
  });
}

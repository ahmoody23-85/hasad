import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'farm_log_crops': [
        jsonEncode({
          'id': '1',
          'plant': 'بنجر السكر',
          'category': 'محاصيل حقلية',
          'area': '2',
          'unit': 'فدان',
          'plantingDate': DateTime.now().toIso8601String(),
          'ops': [
            {
              'id': 'op1',
              'type': 'ري',
              'title': 'ري بنجر السكر',
              'date': DateTime.now().toIso8601String(),
              'done': false,
            },
          ],
        }),
      ],
    });
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(360, 800),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(const HasadApp());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('home leads with photo search, weather secondary, RTL',
      (tester) async {
    await pumpApp(tester);

    // الفكرة الأساسية على القمة: البحث بالصورة قبل الطقس والمجموعات.
    expect(find.text('ابحث بالصورة'), findsOneWidget);
    expect(find.text('صوّر الآن'), findsOneWidget);
    expect(find.text('اختر صورة'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('ابحث بالصورة')).dy,
      lessThan(tester.getTopLeft(find.text('افحص واسأل')).dy),
    );
    expect(find.text('افحص واسأل'), findsOneWidget);
    // الطقس في موضع ثانوي أسفل، يظهر بعد التمرير.
    await tester.scrollUntilVisible(find.textContaining('طقس اليوم'), 220,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('طقس اليوم'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('أسعار المحاصيل'), 180,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('أسعار المحاصيل'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1600));
    await tester.pumpAndSettle();
    expect(find.text('محاصيلي'), findsOneWidget);
    expect(find.byType(BottomNavigationBar), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.text('محاصيلي'))),
      TextDirection.rtl,
    );
  });

  for (final size in [
    const Size(320, 640),
    const Size(360, 800),
    const Size(390, 844),
    const Size(430, 932),
  ]) {
    for (final textScale in [1.0, 1.3, 1.6]) {
      testWidgets(
          'home layout fits ${size.width}x${size.height} at text $textScale',
          (tester) async {
        await pumpApp(tester, size: size, textScale: textScale);

        final heroTitle = find.text('ابحث بالصورة');
        expect(heroTitle, findsOneWidget);
        expect(
          tester.getTopLeft(heroTitle).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy),
        );

        final prices = find.text('أسعار المحاصيل');
        await tester.scrollUntilVisible(
          prices,
          160,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final pricesText = tester.widget<Text>(prices);
        expect(pricesText.maxLines, 2);
        expect(pricesText.overflow, isNull);
        expect(tester.takeException(), isNull);

        final tiles = find.byType(GestureDetector).evaluate().where((e) {
          final rect = tester.getRect(find.byWidget(e.widget));
          return rect.width > 60 && rect.height > 100;
        }).toList();
        expect(tiles.length, greaterThanOrEqualTo(4));

        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, 4000),
        );
        await tester.pumpAndSettle();
        expect(find.text('ابحث بالصورة'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('home service cards open real sections', (tester) async {
    await pumpApp(tester);

    await tester.scrollUntilVisible(find.text('محاصيلي'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('محاصيلي'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('محاصيلي'));
    await tester.pumpAndSettle();
    expect(find.text('مزارعي ومحاصيلي'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('الرئيسية'),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('جدول الري'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('جدول الري'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('جدول الري'));
    await tester.pumpAndSettle();
    expect(find.text('محاصيلك ومواعيد عملياتها'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('التسميد'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('التسميد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('التسميد'));
    await tester.pumpAndSettle();
    expect(find.text('احسب احتياج محصولك'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('أسعار المحاصيل'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('أسعار المحاصيل'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('أسعار المحاصيل'));
    await tester.pumpAndSettle();
    expect(find.text('أسعار بمصدر وتاريخ، من غير تخمين'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('camera opens scan and advisor field is not covered',
      (tester) async {
    await pumpApp(tester);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text('صوّر النبات للتعرف عليه وفحصه'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('مستشار حصاد'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.widgetWithText(TextField, 'اكتب سؤالك الزراعي...'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 640), const Size(360, 800)]) {
    testWidgets('no overflow at ${size.width}x${size.height} with large text',
        (tester) async {
      await pumpApp(tester, size: size, textScale: 1.3);
      await tester.scrollUntilVisible(find.text('محاصيلي'), 180,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('محاصيلي'), findsOneWidget);

      await tester.tap(find.descendant(
        of: find.byType(BottomNavigationBar),
        matching: find.text('مزرعتي'),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.descendant(
        of: find.byType(BottomNavigationBar),
        matching: find.text('حسابي'),
      ));
      await tester.pumpAndSettle();
      expect(find.text('حساب المزارع'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('calculator rejects invalid area instead of misleading rows',
      (tester) async {
    await pumpApp(tester);
    await tester.scrollUntilVisible(find.text('التسميد'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('التسميد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('التسميد'));
    await tester.pumpAndSettle();

    final areaField = find.widgetWithText(TextField, 'مساحة الأرض');
    await tester.enterText(areaField, '٠');
    await tester.tap(find.text('احسب الآن'));
    await tester.pumpAndSettle();

    expect(find.text('اكتب مساحة أكبر من صفر وعمر نبات صحيحًا بالأيام.'),
        findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scanner shows camera gallery note and voice button',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugin.csdcorp.com/speech_to_text'),
      (call) async => false,
    );
    await pumpApp(tester, size: const Size(360, 800));
    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('افحص نباتك'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(PlantScannerScreen), findsOneWidget);
    expect(find.text('التقاط صورة'), findsOneWidget);
    expect(find.text('من المعرض'), findsOneWidget);
    expect(find.text('ملاحظات المزارع'), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    await tester.tap(find.byIcon(Icons.mic));
    await tester.pumpAndSettle();
    await tester.drag(
        find.descendant(
            of: find.byType(PlantScannerScreen),
            matching: find.byType(ListView)),
        const Offset(0, -420));
    await tester.pumpAndSettle();
    expect(find.textContaining('بإيدك'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('scanner JSON keys and severity are normalized safely', () {
    final result = GeminiPlantScannerService.normalizeScanResult(
      '{"crop_name":"طماطم","is_healthy":false,"disease_name":"ندوة مبكرة","severity":"شديدة","confidence":"85%","treatment_steps":"اعزل الأوراق المصابة؛ راجع مهندسًا زراعيًا","prevention_tip":"حافظ على التهوية"}',
    );
    expect(result['crop_name'], 'طماطم');
    expect(result['is_healthy'], isFalse);
    expect(result['severity'], 'عالية');
    expect(result['confidence'], 85);
    expect(result['treatment_steps'], hasLength(2));
    expect(result['prevention_tip'], 'حافظ على التهوية');
  });

  test('Egypt plant library is broad and unique', () {
    final names = plantLibrary.map((p) => p.name).toSet();
    expect(names.length, plantLibrary.length);
    expect(names.length, greaterThanOrEqualTo(85));
    expect(
        names, containsAll(['الخرشوف', 'النعناع', 'السودان جراس', 'الكانولا']));
  });

  test('spoken Arabic is simple and removes English terms', () {
    final spoken = simpleSpokenArabic(
      '**الخلاصة:** رش النبات عند الحاجة. النسبة 85% ونقص NPK واضح.\n1. شيل الورق التعبان\n2. راجع مهندس زراعي',
    );
    expect(spoken, contains('85 في المية'));
    expect(spoken, contains('النيتروجين والفوسفور والبوتاسيوم'));
    expect(spoken, contains('الخطوة 1. شيل الورق التعبان.'));
    expect(spoken, isNot(contains('NPK')));
    expect(spoken, isNot(contains('*')));
  });

  testWidgets('advisor replay speaks even when automatic voice is off',
      (tester) async {
    final spoken = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('hasad/tts'),
      (call) async {
        if (call.method == 'speak') {
          spoken.add((call.arguments as Map)['text'].toString());
          return true;
        }
        return true;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('hasad/tts'), null);
    });

    await pumpApp(tester);
    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('مستشار حصاد'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('اسمع تاني'), findsOneWidget);

    // أوقف الرد الصوتي التلقائي، ثم تأكد أن زر الإعادة ما زال يعمل.
    await tester.tap(find.byTooltip('إيقاف الرد الصوتي'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('اسمع تاني'));
    await tester.pumpAndSettle();

    expect(spoken, hasLength(1));
    expect(spoken.single, contains('أهلًا بيك في حصاد'));
    expect(tester.takeException(), isNull);
  });
}

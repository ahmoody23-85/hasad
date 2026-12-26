import 'dart:convert';

import 'package:flutter/material.dart';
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

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const HasadApp());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> openChip(
    WidgetTester tester,
    String chip,
    String expectedTitle,
  ) async {
    final finder = find.text(chip);
    await tester.scrollUntilVisible(
      finder,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
    expect(find.text(expectedTitle), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('كل أقسام الخطة تفتح من الرئيسية وترجع بلا أخطاء',
      (tester) async {
    await pumpApp(tester);

    await openChip(tester, 'مكتبة النباتات', 'مكتبة النباتات');
    await openChip(tester, 'سجلّي الزراعي', 'سجلّي الزراعي');
    await openChip(tester, 'بورصة حصاد', 'البورصة الزراعية');
    await openChip(tester, 'المعدات والعمالة', 'المعدات والعمالة');
    await openChip(tester, 'لاندسكيب وحدائق', 'تنسيق الحدائق والفيلات');
    await openChip(tester, 'خريطة آفات المنطقة', 'خريطة آفات المنطقة');
    await openChip(tester, 'الاستشعار عن بعد', 'الاستشعار عن بُعد');
    await openChip(tester, 'التوأم الرقمي', 'التوأم الرقمي');
    await openChip(tester, 'ربحية المحصول', 'حاسبة الربحية');
    await openChip(tester, 'مقارنة النمو', 'مقارنة النمو');
    await openChip(tester, 'التقاوي المعتمدة', 'التقاوي المعتمدة');
    await openChip(tester, 'مكتبة الصور', 'مكتبة الصور');
  });

  testWidgets('التنبيهات والأسعار وعرض المحصول والحساب تعمل', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.byTooltip('التنبيهات'));
    await tester.pumpAndSettle();
    expect(find.text('مركز التنبيهات'), findsWidgets);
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
    expect(find.textContaining('المصدر:'), findsWidgets);
    await tester.tap(find.textContaining('اعرض محصولك للبيع'));
    await tester.pumpAndSettle();
    expect(find.text('اعرض محصولك للبيع'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('حسابي'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('حساب المزارع'), findsOneWidget);
    await tester.tap(find.text('إنشاء حساب أو تسجيل الدخول'));
    await tester.pumpAndSettle();
    expect(find.text('حساب حصاد'), findsOneWidget);
    expect(find.text('إنشاء الحساب'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('مزرعتي والمهام والسجل والفحص والمستشار تعمل', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('مزرعتي'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('مزارعي ومحاصيلي'), findsOneWidget);

    await tester.tap(find.text('المهام'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('السجل'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.byType(PlantScannerScreen), findsOneWidget);
    expect(find.text('التقاط صورة'), findsOneWidget);
    expect(find.text('من المعرض'), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('مستشار حصاد'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('اسمع تاني'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

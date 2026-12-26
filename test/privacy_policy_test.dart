import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hasad/privacy_policy.dart';

void main() {
  testWidgets('privacy page shows deletion and advisory sections',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: PrivacyPolicyPage(),
        ),
      ),
    );
    expect(find.text('سياسة الخصوصية وحذف البيانات'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('حذف الحساب والبيانات'), 300);
    expect(find.text('حذف الحساب والبيانات'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('المحتوى الإرشادي'), 120,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('المحتوى الإرشادي'), findsOneWidget);
  });
}

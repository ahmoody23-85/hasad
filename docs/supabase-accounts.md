# حسابات حصاد على Supabase

## الحالة الحالية

- مشروع Supabase باسم `hasad` موجود.
- رابط المشروع: `https://snujberpivddlplutgsz.supabase.co`
- ملف الجداول جاهز في `supabase/schema.sql` لكنه لم يُشغّل بعد.
- التطبيق يحتوي شاشات إنشاء حساب وتسجيل دخول برقم الموبايل وكلمة المرور، وطبقة خدمة REST قابلة للربط.
- الحسابات السحابية لا تعمل قبل تشغيل الجداول، وتفعيل Phone Auth في Supabase، وتمرير المفتاح العام عند البناء.

## خطوات التفعيل

1. افتح مشروع `hasad` في Supabase.
2. افتح **SQL Editor**، والصق محتوى `supabase/schema.sql`، ثم اضغط **Run**.
3. افتح **Authentication → Providers → Phone** وفعّل تسجيل الدخول برقم الهاتف وكلمة المرور حسب إعدادات المشروع ومزود الرسائل المتاح.
4. من **Project Settings → API** انسخ **anon/public key** فقط. لا تستخدم `service_role` أو أي مفتاح سري داخل التطبيق.
5. ابنِ نسخة تجريبية بالمفتاح العام:

```bash
flutter build apk --release \
  --dart-define=SUPABASE_URL=https://snujberpivddlplutgsz.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<anon-public-key>
```

6. اختبر إنشاء حساب مزارع، تسجيل الخروج والدخول، ثم التأكد من ظهور صف في جدول `profiles` وأن سياسات RLS تمنع رؤية بيانات مستخدم آخر.

## ملاحظات أمان قبل Google Play

- لا تضع مفتاح Gemini أو `service_role` في التطبيق المنشور؛ انقل طلبات Gemini إلى Supabase Edge Function أو خادم وسيط.
- خزّن جلسة المستخدم في تخزين آمن، لا في `SharedPreferences`.
- أضف سياسة خصوصية عربية وصفحة حذف حساب وبيانات.
- فعّل حدود استخدام لكل مستخدم ومراجعة مهندس زراعي للتشخيصات المهمة.

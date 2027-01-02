#!/usr/bin/env python3
"""يلخص تغييرات آخر دفعة ويراجعها باستخدام Gemini API.

المفتاح يأتي من متغير البيئة GEMINI_API_KEY (سرّ المستودع في GitHub Actions)،
ولا يُكتب أبدًا في الكود.
"""

import json
import os
import sys
import urllib.error
import urllib.request

MAX_DIFF_CHARS = 30_000


def main() -> int:
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if not api_key:
        print(
            "المفتاح غير موجود: أضف سرًّا باسم GEMINI_API_KEY في "
            "Settings ← Secrets and variables ← Actions ← New repository secret",
            file=sys.stderr,
        )
        return 1

    diff = ""
    if len(sys.argv) > 1 and os.path.exists(sys.argv[1]):
        with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
            diff = f.read()[:MAX_DIFF_CHARS]

    extra = os.environ.get("EXTRA_PROMPT", "").strip()
    prompt = (
        "أنت مساعد مراجعة كود. لخّص التغييرات التالية بالعربية في نقاط قصيرة، "
        "واذكر أي ملاحظات أو أخطاء محتملة واقتراحات تحسين عملية. "
        "لا تخترع معلومات غير موجودة في التغييرات.\n"
    )
    if extra:
        prompt += f"\nطلب إضافي من صاحب المستودع: {extra}\n"
    prompt += f"\n--- التغييرات (diff) ---\n{diff or '(لا توجد تغييرات نصية)'}"

    model = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash-lite").strip()
    # gemini-2.5-flash لم يعد متاحًا للمشاريع الجديدة ويعيد 404؛
    # البديل الحالي له هو gemini-3.5-flash-lite.
    if model == "gemini-2.5-flash":
        model = "gemini-3.5-flash-lite"
    url = (
        "https://generativelanguage.googleapis.com/v1beta/models/"
        f"{model}:generateContent"
    )
    body = json.dumps(
        {"contents": [{"parts": [{"text": prompt}]}]}
    ).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=body,
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": api_key,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            data = json.load(response)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:1000]
        print(
            f"فشل الاتصال بـ Gemini API: HTTP {exc.code} {exc.reason} "
            f"(الموديل: {model}) {detail}",
            file=sys.stderr,
        )
        return 1
    except Exception as exc:  # noqa: BLE001 - نعرض السبب من غير المفتاح
        print(f"فشل الاتصال بـ Gemini API: {exc}", file=sys.stderr)
        return 1

    try:
        text = data["candidates"][0]["content"]["parts"][0]["text"]
    except (KeyError, IndexError, TypeError):
        print(f"رد غير متوقع من Gemini: {json.dumps(data)[:500]}", file=sys.stderr)
        return 1

    print(text)
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as f:
            f.write("## ملخص ومراجعة Gemini\n\n")
            f.write(text + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

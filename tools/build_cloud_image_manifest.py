#!/usr/bin/env python3
"""Build a Supabase Storage manifest from the local licensed image library.

This script does not upload anything and needs no credentials. Upload the
listed files to the public `plant-library` bucket at `storage_path`, then
insert the same rows into `public.plant_images` (see supabase/schema.sql).
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
INDEX = ROOT / "image-library" / "index.json"
OUT = ROOT / "flutter" / "supabase" / "image_library_manifest.json"

data = json.loads(INDEX.read_text(encoding="utf-8"))
rows = []
for image in data.get("الصور", []):
    local = image.get("الملف") or image.get("الملف_المحلي") or image.get("local_file") or ""
    name = Path(local).name
    crop_id = (Path(local).parent.name if local else None) or image.get("معرف_المحصول") or image.get("crop_id") or "unknown"
    rows.append({
        "crop_id": crop_id,
        "crop_name_ar": image.get("المحصول") or image.get("crop_name_ar"),
        "category": image.get("الفئة") or image.get("category"),
        "condition": image.get("الحالة_أو_المرض") or image.get("الحالة") or image.get("condition"),
        "description_ar": image.get("الوصف") or image.get("description"),
        "local_file": local,
        "storage_bucket": "plant-library",
        "storage_path": f"{crop_id}/{name}",
        "source_url": image.get("رابط_صفحة_المصدر") or image.get("رابط_المصدر") or image.get("source_url"),
        "original_url": image.get("الرابط_الأصلي") or image.get("original_url"),
        "author": image.get("المؤلف") or image.get("author"),
        "license": image.get("الترخيص") or image.get("license"),
        "license_url": image.get("رابط_الترخيص") or image.get("license_url"),
        "accessed_at": image.get("تاريخ_الوصول") or image.get("accessed_at"),
        "sha256": image.get("sha256") or image.get("بصمة_SHA256"),
    })

OUT.write_text(json.dumps({
    "generated_from": "image-library/index.json",
    "image_count": len(rows),
    "bucket": "plant-library",
    "images": rows,
}, ensure_ascii=False, indent=2), encoding="utf-8")
print(f"Wrote {len(rows)} rows to {OUT}")

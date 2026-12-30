# OutlastPort — Phase 1

نواة بورت/غلاف أصلي (Native Port / Wrapper) لتشغيل **نسخة الكمبيوتر (Windows/x86) من Outlast** على iPadOS ARM64 عبر Metal، مع هدف ذاكرة صارم <= 1.81 GB.

> **ملاحظة مهمة:** نسخة الكمبيوتر هي ثنائيات `PE32/PE32+` (x86/x64) تعتمد على DirectX/WilUnity/Win32. هذه المرحلة لا تشغّل اللعبة، بل تبني نواة التحليل والتحميل وطبقةMetal/المنصة، وتفحص ملفات النسخة المختارة وتصدر تقريراً بالمكتبات والأحجام. تشغيل الكود الأصلي x86 على ARM64 يتطلب إما إعادة بناء/ترجمة ENGINE أو محاكي/ترجمة ثنائية (وهو خارج نطاق "الغلاف الأصلي"). لذلك يُفضّل في المراحل القادمة استخدام ملفات الأصول/الحزم (CookedPCConsole / UPK / PAK / TFC) وإعادة تنفيذ طبقة المحرك (UE3) بلغة ARM64 + Metal، أو توفير نسخة ARM64 (Switch/Android) للرموز التنفيذية.

## شجرة المشروع

```
.
├── CMakeLists.txt
├── .github/workflows/build_ios.yml
├── ios/
│   ├── Info.plist
│   └── LaunchScreen.storyboard
├── src/
│   ├── core/
│   │   ├── logger.h
│   │   └── logger.cpp
│   ├── loader/
│   │   ├── binary_inspector.h
│   │   ├── binary_inspector.cpp
│   │   └── inspector_main.cpp
│   ├── graphics/metal_shim/
│   │   ├── metal_shim.h
│   │   ├── metal_shim.mm
│   │   └── metal_shim_stub.cpp
│   ├── platform/
│   │   ├── ios_paths.h
│   │   ├── ios_paths.mm
│   │   ├── ios_paths_desktop.cpp
│   │   ├── audio.h / audio.mm / audio_stub.cpp
│   │   └── input.h / input.mm / input_stub.cpp
│   └── app/
│       └── ios_app.mm
```

## الاستخدام على iPad

1. انسخ مجلد اللعبة (نسخة الكمبيوتر) إلى `Files → On My iPad → OutlastPort → Outlast/` بحيث يحتوي على `Binaries/Win64/OLGame.exe` و `OLGame/CookedPCConsole/...` (أو ضع الملفات مباشرة في Documents للتجربة).
2. شغّل التطبيق. سيكتب فوراً:
   - `Documents/outlast_port.log` — سجل الأحداث والأخطاء والمكتبات المفقودة/فشل التخصيص.
   - `Documents/outlast_inspector_report.txt` — تقرير تفصيلي بالأحجام والصيغ وتبعيات PE/ELF/Mach-O.

## البناء بدون Mac

طريقتان (كلتاهما تعمل مع مستودع GitHub `modey219`):

1. **GitHub Actions (مجاني للمستودعات العامة):** يدفع `git push` سير العمل `.github/workflows/build_ios.yml` على `macos-latest` لإنتاج:
   - `OutlastPort-unsigned-arm64.ipa` (غير موقّع، ARM64 فقط)
   - سجل الفحص `outlast_port.log` وتقرير المفتّش من اختبار دخاني على macOS

2. **Codemagic (موصى به إذا كان Actions لا يعمل عندك):** أضفت `codemagic.yaml` الذي يبني نفس الـ `.ipa` بدون توقيع. اربط مستودع `modey219/...` في Codemagic واختر `ios-unsigned-arm64`، ثم حمّل الـ Artifact من تبويب Build.

> ملاحظة: GitHub Actions مجاني بالكامل للمستودعات العامة (`public`). إذا كان مستودعك `private` فقد تصل لحد الدقائق، وحينها Codemagic هو البديل الأسهل.

## ميزانية الذاكرة (iPad 9 / A13 / 3GB)

| البند | السقف |
|---|---|
| إجمالي التطبيق | 1810 MB |
| الخامات + الـ mipmaps | 768 MB |
| Buffers (Mesh/Vertex/Index) | 256 MB |
| Render Targets | 256 MB |
| Streaming/IO | 256 MB |
| متفرقات | 128 MB |
| هامش أمان | 146 MB |

تُطبّق `MetalShim::ClampTextureToBudget` تقليص الأبعاد وعدد الـ mipmaps تلقائياً قبل التخصيص، وتُسجّل كل عملية رفض في `outlast_port.log`.

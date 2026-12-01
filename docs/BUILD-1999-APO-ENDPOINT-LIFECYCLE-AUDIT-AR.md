# تدقيق دورة حياة APO واختيار Endpoint — خط أساس Build 1999

تاريخ التدقيق: 2026-12-01  
فرع العمل: `research/build-1999-endpoint-lifecycle`  
الفرع المصدر: `research/apo-endpoint-lifecycle`  
Commit نقطة الانطلاق: `6c7065d06c22aac0c781e16128b1a4834b70c530`

## الغرض وحدود التغيير

هذا الفرع مخصص لدراسة وتحسين ارتباط MicBridgeAPO بجهاز الالتقاط ودورة حياة كائن APO داخل Windows Audio Engine. يظل تصميم الجسر كما هو: التقاط الخام ثم الإرسال إلى Cantabile عبر ReaStream بالمعرف `APO_MIC_RAW`، واستقبال المعالج بالمعرف `APO_MIC_FX` وإعادته على Endpoint الميكروفون الأصلي.

لا يشمل هذا العمل إعادة تصميم UDP/ReaStream أو إضافة VST أو تغيير إعدادات Cantabile أو IDs. ولا يغيّر فرع الإصدار المستقر أو Registry الجهاز أو يثبت أي حزمة.

## الملفات التي تمت مراجعتها

| الملف | SHA-256 Git blob |
|---|---|
| `MicBridgeAPO/MicBridgeAPO/src/MicBridgeAPO.cpp` | `7d02a0e5cffadbe13e69993246e974674459eedb` |
| `MicBridgeAPO/MicBridgeAPO/install.ps1` | `8ab4a60a5d6cc213d645e7f74e508bc346a96b53` |
| `MicBridgeAPO/MicBridgeAPO/tools/Inspect-ApoEndpoint.ps1` | `60f08c9fb62c0b32488c66bf61e8f2cd1e12cb9b` |
| `MicBridgeAPO/MicBridgeAPO/tests/apo_com_smoke.cpp` | تمت مراجعته على هذا الفرع |

## نتائج مؤكدة من المصدر

### 1. اختيار جهاز الالتقاط في المثبّت

- المعامل الحالي هو `-DeviceName`، وقيمته الافتراضية `AT2040USB`.
- يمسح المثبّت أجهزة Capture ذات `DeviceState = 1`، ثم يقارن الاسم بمطابقة جزئية `-like "*$DeviceName*"` على قيم الخصائص النصية.
- يتوقف إذا لم يجد تطابقًا أو وجد أكثر من تطابق. عند النجاح يستخدم GUID الخاص بمفتاح الجهاز الذي عثر عليه.
- لا يوجد في واجهة المثبّت الحالية معامل صريح `-EndpointId` يتيح اختيار GUID مباشرة.
- لذلك اختيار الجهاز يتم في مرحلة التثبيت، وليس بواسطة DLL وهي تعمل. يجب عدم جعل DLL تختار Endpoint من خلال تعداد الأجهزة أو مطابقة أسماء.

### 2. تسجيل EFX الحالي

- يكتب المثبّت `PKEY_CompositeFX_EndpointEffectClsid`، قيمة الخاصية `{D04E05A6-594B-4fb6-A80D-01AF5EED7D1D},15`، كقائمة `REG_MULTI_SZ`.
- يبني القائمة من حالة Endpoint الحالية، يحتفظ بمؤثرات الشركة المصنّعة، يزيل تكرار CLSID الخاص بـMicBridge ثم يضيفه.
- يترك قيمة EFX القديمة المفردة عند الفهرس `7` دون تعديل.
- يكتب `PKEY_FX_Association` عند الفهرس `0`. إذا كانت القيمة موجودة مسبقًا يحتفظ بها، وإلا يستخدم `KSNODETYPE_ANY` (GUID صفري).
- وفق توثيق Microsoft، قيمة Association تتم مقارنتها مع `KSPINDESCRIPTOR.Category` عند نهاية مسار الإشارة. و`KSNODETYPE_ANY` تعني التوافق مع أي KS node type. لذلك الاحتفاظ بقيمة سابقة ليس مضمون الملاءمة لكل Endpoint؛ يجب فحص قيمتها الفعلية ومقارنتها بفئة pin قبل تغيير هذا السلوك. لا يُجرى أي تعديل Registry يدويًا.

### 3. فجوة سياق Endpoint داخل Initialize

- الفئة تنفذ `IAudioSystemEffects2` بالإضافة إلى واجهات APO الأساسية.
- `Initialize` الحالي يتحقق من `APOInitBaseStruct` و`cbSize` وCLSID، ثم يضبط `m_initialized = true`.
- لا يفسر حاليًا `APOInitSystemEffects` أو `APOInitSystemEffects2`، ولا يقرأ `pDeviceCollection`، ولا يستخرج Endpoint ID، ولا يسجل `AudioProcessingMode` أو `InitializeForDiscoveryOnly`.
- توثيق Microsoft لـ`APOInitSystemEffects2` يذكر أن `pDeviceCollection` يحتوي مجموعة الأجهزة، وأن آخر عنصر فيها هو IMMDevice الخاص بالـEndpoint الذي يجري تهيئة APO له. كما يحتوي على وضع المعالجة وعلامة تهيئة الاكتشاف فقط.
- هذه فرصة واضحة لإضافة تشخيص موثوق لهوية الـEndpoint الذي أنشأ Windows كائن APO من أجله، دون أن يعدد DLL الأجهزة أو يختار بينها.
- يجب التعامل مع مؤشرات COM في بيانات التهيئة كمؤشرات مستعارة: لا يتم تحرير `pDeviceCollection`، ويُحرر فقط مرجع IMMDevice الذي يعيده `Item`، وتحرر سلسلة `GetId` باستخدام `CoTaskMemFree`.
- لا ينبغي افتراض أن غياب سياق النظام يعني فشل التفعيل قبل قياس شكل وحجم payload الفعلي على Windows. التوافق مع payload الأساسي القديم يظل قرارًا مقصودًا ومختبرًا، لا تخمينًا.

### 4. GetEffectsList ليس سبب فشل مثبتًا

- يعيد `GetEffectsList` حاليًا `S_OK` مع `ppEffectsIds = nullptr` و`pcEffects = 0`.
- توثيق Microsoft ينص صراحة على أن هذا سلوك صالح عندما لا توجد مؤثرات معلنة. لذلك لا نغير القائمة أو نضيف GUID اعتباطيًا لمعالجة مشكلة التنشيط.
- تجاهل Event مناسب فقط ما دام APO لا يملك قائمة Effects متغيرة تحتاج إلى إشعار؛ يجب إبقاء هذا القرار منفصلًا عن هوية Endpoint.

### 5. دورة الحياة الحالية

- `ClassFactory::CreateInstance` يدعم COM aggregation بشرط طلب inner `IUnknown`، مع تسجيل مراحل الإنشاء وQueryInterface.
- `LockForProcess` يتحقق من اتصال واحد دخلًا وواحد خرجًا، ومن صيغ Float32، ثم يستدعي `StartBridge()`.
- `UnlockForProcess` يستدعي `StopBridge()` ويسجل ملخص المعالجة.
- لذلك نجاح `Initialize` وحده لا يثبت دخول APO في مسار الصوت؛ `LockForProcess` ثم أول `APOProcess` يظلان أدلة أقوى على التشغيل الفعلي.
- اختبار `apo_com_smoke` الحالي يغطي COM aggregation والواجهات وGetEffectsList والتفاوض على الصيغ، لكنه لا يختبر payload كاملًا من نوع `APOInitSystemEffects2` ولا يثبت استخراج Endpoint ID.

## خطة التنفيذ

### المرحلة 1 — إثبات سياق التهيئة

1. إضافة تحليل دفاعي لـ`APOInitSystemEffects` / `APOInitSystemEffects2` عند توفر الحجم الصحيح.
2. استخراج Endpoint ID من آخر IMMDevice في `pDeviceCollection` وتسجيله في سجل APO مع وضع المعالجة وعلامة DiscoveryOnly.
3. عدم تغيير اختيار الجهاز أو بدء/إيقاف الجسر بناءً على هذا السياق في أول تعديل؛ الهدف الأول هو القياس والتشخيص دون تغيير سلوك الصوت.
4. توسيع COM smoke test ليغطي payload كاملًا مع COM test doubles لمجموعة الأجهزة والـEndpoint، بالإضافة إلى حالات المؤشر/المجموعة الفارغة.
5. بناء واختبار CI على نفس commit قبل اعتماد أي تعديل.

### المرحلة 2 — اختيار Endpoint بصورة دقيقة

1. إضافة مسار اختيار اختياري بالـEndpoint GUID إلى المثبّت، مع التحقق من وجود الجهاز ونوعه وحالته وعدم الالتباس.
2. الإبقاء على `-DeviceName` للتوافق، لكن عدم اعتباره هوية ثابتة.
3. جعل السجلات تربط بين GUID الذي اختاره المثبّت والـGUID الذي مرره Windows إلى APO في Initialize.
4. مراجعة `PKEY_FX_Association` مقابل فئة KS pin الفعلية قبل أي تغيير في قيمته أو طريقة حفظ القيمة السابقة.

### المرحلة 3 — اختبار Audio Engine الفعلي

- إثبات التسلسل: CoCreateInstance / QueryInterface / Initialize / format negotiation / LockForProcess / APOProcess / UnlockForProcess / destruction.
- تمييز كائن DiscoveryOnly عن كائن Streaming، وعدم اعتبار إنشاء كائن ثم تدميره فشلًا دون دليل إضافي.
- لا تغيير إلى SFX ولا تغيير في IDs أو النقل ولا تثبيت على جهاز المستخدم ضمن هذا الفرع دون موافقة منفصلة.

## المراجع الرسمية

- Microsoft — APOInitSystemEffects2: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/ns-audioenginebaseapo-apoinitsystemeffects2
- Microsoft — APOInitSystemEffects: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/ns-audioenginebaseapo-apoinitsystemeffects
- Microsoft — IAudioSystemEffects2::GetEffectsList: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nf-audioenginebaseapo-iaudiosystemeffects2-geteffectslist
- Microsoft — Implementing Audio Processing Objects (registration, Association, failure monitoring): https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects
- Microsoft — PKEY_CompositeFX_EndpointEffectClsid: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/pkey-compositefx-endpointeffectclsid

## حالة التنفيذ

- [x] إنشاء فرع بحث مستقل من `research/apo-endpoint-lifecycle`.
- [x] مراجعة المصدر الحالي للمثبّت وAPO واختبار COM.
- [x] توثيق فجوة سياق Endpoint والحقائق المؤكدة حول EFX وGetEffectsList.
- [ ] تنفيذ استخراج Endpoint ID من Initialize.
- [ ] إضافة اختبارات payload الكامل وDiscoveryOnly.
- [ ] تشغيل Build وCTest والتحقق من commit ونتائج CI.
- [ ] اختبار Audio Engine على جهاز المستخدم بموافقة منفصلة.

هذا الملف سجل تدقيق حي؛ يجب تحديثه مع كل تغيير مصدر ونتيجة اختبار، وعدم كتابة نتيجة غير منفذة على أنها ناجحة.


## تحديث التنفيذ — 2026-12-01

### التغييرات التي أُدخلت على فرع البحث

1. في `src/MicBridgeAPO.cpp` أضيف دعم قراءة سياق Windows المعروف من `APOInitSystemEffects` و`APOInitSystemEffects2`.
2. عند وجود مجموعة الأجهزة، يطلب APO عدد الأجهزة ثم يأخذ آخر عنصر وفق عقد Microsoft، ويقرأ `IMMDevice::GetId` ويسجل Endpoint ID. لا يجري أي تعداد للأجهزة من النظام ولا يختار جهازًا.
3. يسجل APO وضع المعالجة و`InitializeForDiscoveryOnly` عندما يكون payload من نوع v2.
4. تمت إضافة مطابقة دقيقة لحجم payload المعروف قبل تفسيره. هذا يمنع تفسير بنية أحدث مختلفة الترتيب على أنها `APOInitSystemEffects2`. الأحجام غير المعروفة لا تُفسر كأنها v1/v2؛ يسجل APO أن السياق غير معروف ويتابع التهيئة الأساسية دون قراءة حقول غير مؤكدة.
5. إذا كانت نسخة APO مهيأة للاكتشاف فقط، فإن `LockForProcess` لا يبدأ عمال UDP/Bridge. تبقى مرحلة اكتشاف التأثيرات منفصلة عن تشغيل مسار الصوت.
6. أضيفت إلى `tests/apo_com_smoke.cpp` حالات payload v1 وv2 وحالة payload أطول غير معروف. هذه الاختبارات تمرر مجموعة أجهزة فارغة/NULL، لذلك لا تثبت بعد استخراج GUID من IMMDevice حقيقي.

### ملاحظة توافق مهمة

توثيق Microsoft يحدد `APOInitBaseStruct.cbSize` على أنه الحجم الكلي لبنية التهيئة. الكود الحالي يتحقق من أن الحجم لا يتجاوز `cbDataSize`، ويطابق نوعي v1/v2 باستخدام `cbDataSize == sizeof(...)`. لم نفرض بعد مساواة `base->cbSize` مع `cbDataSize` لأن هذا تغيير إضافي يحتاج اختبارات من عينات Windows الفعلية. لا ينبغي اعتبار اختبار COM الحالي بديلاً عن قياس payload الذي يمرره Audio Engine.

### commits التنفيذ

- `cd293349c62c5dd3a55a66d2416f05af60809595` — إضافة ملف التدقيق.
- `fca380d7927c217fd6bdc9a1fbe0876d4c108b1d` — قراءة سياق Endpoint في Initialize.
- `3b282b35f6b5883c5cf8ae4948ed7a904d340c72` — مطابقة أحجام بنى system-effects المعروفة بدقة لتجنب تفسير بنية أحدث على أنها v2.
- `3f96f007a5bab1a8c711cb42b61ba5b5ce358301` — إضافة اختبارات payload v1/v2 والحجم غير المعروف.
- `27d982f4be5435615b13825d306aea5be679815f` — منع تشغيل الجسر في نسخة DiscoveryOnly.

### بوابة التحقق المتبقية

لم يُعلن نجاح بناء أو اختبار Windows بعد هذه التغييرات. يجب فحص نتيجة GitHub Actions المرتبطة بآخر commit، وإصلاح أي فشل قبل اعتبار هذه المرحلة مكتملة. وبعد نجاح CI، يلزم اختبار Audio Engine حيّ على الجهاز لإثبات أن Endpoint ID المسجل يطابق AT2040USB، وأن نسخة Streaming تدخل `LockForProcess` ثم `APOProcess`، بينما نسخة DiscoveryOnly لا تبدأ الجسر.


### نتيجة تحقق CI الجزئية — 2026-12-01

- Workflow run `46576269402`، Build run رقم `2005`، على commit المصدر `27d982f4be5435615b13825d306aea5be679815f`.
- `Configure`: نجاح.
- `Build`: نجاح.
- `Run Windows APO COM smoke test`: نجاح، ويشمل اختبارات payload الخاصة بـ `APOInitSystemEffects` و`APOInitSystemEffects2` والحجم الأطول غير المعروف.
- بقية اختبارات workflow كانت لا تزال قيد التنفيذ عند تسجيل هذه الملاحظة؛ لذلك لا نسجل نجاح CI الكامل بعد.
- حدث فشل بناء سابق على commit `fca380d` بسبب عدم تضمين تصريح `StringCchCopyW`؛ أضيف `strsafe.h` في التعديل اللاحق، وأثبت Build 2005 نجاح التجميع بعد الإصلاح.
- commit رأس الفرع الحالي `ad9fed784074aabf3276049e423e05108fb08c64` هو تحديث توثيق فقط بعد commit المصدر الذي اجتاز Build واختبار APO COM؛ لا يتضمن تغييرًا إضافيًا في كود APO.


## مراجعة APO على نمط Equalizer APO 3.0.5 — تحديث 2026-12-01

تمت مراجعة مراحل COM/Audio Processing Object في المصدر الحالي قبل التعديل. الاستفادة هنا من فصل المراحل والتحقق المرحلي، لا نسخ كود Equalizer APO:

1. **Initialize / activation gate:** كان الكود يقبل payload أطول غير معروف ثم يترك مسار الجسر قابلاً للتشغيل عند LockForProcess. أصبح رأس APOInit يشترط الآن أن يساوي `cbSize` حجم البيانات الفعلي، وأضيف علم داخلي يسمح بتشغيل الجسر فقط مع payload نظام مؤثرات معروف الحجم (v1 أو v2). الـpayload غير المعروف يمكن أن يكمل التهيئة التشخيصية، لكنه لا يشغّل عمال UDP؛ يبقى APO في pass-through الآمن.
2. **Format negotiation:** استمر رفض الصيغ غير Float32، مع فحص layout بين input/output. أضيف فحص layout نفسه في LockForProcess، وليس الاعتماد على أن تفاوض الصيغ السابق كافٍ؛ يسجل الرفض سبب اختلاف معدل العينة/القنوات/عمق البت/BlockAlign/ChannelMask.
3. **LockForProcess:** يظل تشغيل الجسر بعد قبول الاتصالات والصيغ فقط. DiscoveryOnly لا يشغل الجسر. فشل تهيئة UDP يبقى degraded/pass-through ولا يُحوّل إلى فشل COM غير مفسر.
4. **UnlockForProcess:** يبقى إيقاف العمال قبل تحرير حالة القفل، مع ملخص عدادات المعالجة. لم يُنقل أي I/O أو تخصيص إلى APOProcess.
5. **GetEffectsList / COM:** لا تغيير في معنى القائمة الفارغة؛ `S_OK` مع صفر effects ما زال سلوكاً مقصوداً لهذا APO، ولا نعتبره سبب رفض.

### التغييرات المصدرية

- `7c0369928bc5c83c5bda82da883116d9c7dc2c6b` — تشديد التحقق من رأس Initialize وإضافة fail-closed activation gate للـpayload غير المعروف، وإضافة تحقق layout في LockForProcess.
- `9ba0c040320007afb54fc689ce473f4a1194fa08` — تعديل اختبار COM ليستخدم APOInitSystemEffects v1 بوصفه payload معروفاً في اختبار المسار المقبول.
- CI check المرتبط بالـcommit أعلاه بدأ، لكنه كان `in_progress` عند كتابة هذا التحديث. لا نسجل نجاح Build/CTest أو بقية workflow قبل ظهور النتيجة النهائية.

### ما لم يُنفذ بعد

- لا يوجد حتى الآن اختبار حي يمرر IMMDeviceCollection حقيقية أو يثبت Endpoint ID الفعلي من Audio Engine.
- لم نضف دعم APOInitSystemEffects3؛ يجب فحص تعريف SDK المتاح وترتيب حقوله قبل ذلك.
- لم ننفذ بعد MMDevice endpoint picker أو baseline/transaction الشامل الموصوف في وثيقة اختيار الجهاز.
- لا تغيير على ReaStream IDs أو خوارزمية الإرسال/الاستقبال أو إعدادات Cantabile.
- لا تثبيت ولا كتابة Registry ولا إعادة تشغيل خدمة الصوت.


## تحديث تنفيذ تفاوض صيغ الصوت — 2026-12-01

### ما تغير في المصدر

- أزيل قيد Float32-only من قبول صيغ Windows. أصبح التحقق يقبل PCM signed integer بعمق 16 و24 و32 بت، وIEEE Float32، سواء بصيغة WAVEFORMATEX القياسية أو WAVEFORMATEXTENSIBLE عندما يكون SubFormat صحيحاً.
- في WAVEFORMATEXTENSIBLE يتم التحقق من valid bits وchannel mask وعدد القنوات وblock alignment وaverage bytes/sec. تدعم طبقة التحويل 24 valid bits داخل حاوية 32-bit مع محاذاة valid bits إلى البتات العليا، بالإضافة إلى 24-bit packed.
- أضيفت طبقة تحويل بلا تخصيصات داخل مسار المعالجة: فك عينات Windows إلى Float32 interleaved، تمرير Float32 إلى مسار ReaStream الحالي، ثم إعادة ترميز الناتج إلى نفس صيغة Windows التي تم التفاوض عليها.
- حافظنا عمداً على APO_FLAG_INPLACE وMUST_MATCH وعلى تطابق صيغة الدخل والخرج؛ لذلك لا ندّعي أن APO يقبل input/output media types مختلفين. هذا يمنع تغيير عقد Audio Engine قبل دراسة مسار non-in-place منفصل.
- التخصيص الوحيد لمصفوفة Float32 interleaved يحدث في LockForProcess، وليس APOProcess. عند عدم نشاط الجسر يبقى المرور المباشر كما هو، مع نسخ bytes دون إعادة quantization متى كان buffer منفصلاً.
- ReaStream ما زال Float32 وبنفس البروتوكول ومعرّفي الإرسال والاستقبال الحاليين. لا تغيير في Cantabile أو إعدادات المستخدم.
- PCM integer output يقتصر على مدى الصيغة ويقرب إلى أقرب قيمة صحيحة؛ لا يوجد TPDF dither في هذا التعديل. بالتالي يحدث quantization الطبيعي عند إعادة إخراج PCM integer، ولا نصف ذلك بأنه lossless.

### الاختبارات المضافة

- تفاوض COM يقبل PCM16 وPCM24 packed بالإضافة إلى Float32.
- اختبارات تحويل PCM16 تشمل minimum/maximum/zero round-trip.
- اختبارات تحويل PCM24 packed تشمل sign extension وround-trip.
- أضيفت أيضاً اختبارات حدود PCM32 signed، مع اختبار 24 valid bits داخل 32-bit container.
- اختبارات WAVEFORMATEXTENSIBLE ذات 24 valid bits داخل 32-bit container تشمل sign handling وround-trip.
- هذه اختبارات Windows APO COM smoke؛ لا تثبت بعد سلوك Audio Engine الحي أو جميع تنسيقات الأجهزة الفعلية.

### حدود التحقق

ظهر Build ناجح على commit `976d6d8efca9199eef1ba43be5d940b5cf442510`، لكن اختبار APO COM smoke كشف خطأً في متجه اختبار 24-in-32 (كانت bytes لا تمثل قيمة MSB-aligned الصحيحة). صُحح المتجه في commit `7ae17a9b448c3be80d0d35c4f6f9593da6b8c72`، وبدأ workflow رقم `2026` للتحقق من التصحيح. لا نسجل نجاح CTest أو workflow الكامل قبل انتهاء هذا التشغيل. كما لم يتم تثبيت DLL أو تعديل Registry أو إعادة تشغيل خدمة الصوت على جهاز المستخدم.

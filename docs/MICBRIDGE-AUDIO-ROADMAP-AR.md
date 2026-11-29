# خطة استعادة تشغيل MicBridgeAPO — مرجع العمل

> هذا الملف هو سجل الخطة التنفيذية الحي. عند استئناف العمل، اقرأه أولًا ثم تحقق من HEAD وCI والكود الفعلي. حدّثه في نفس الفرع عند تغيير الأولويات أو اكتشاف حقائق جديدة.

## الحالة الحالية

- تاريخ آخر تحديث: 2026-11-29.
- الفرع الوحيد المسموح للتطوير: `release/practical-stability`.
- HEAD الذي سبق تحديث هذا السجل مباشرة: `2fd15d90bef2539779aa7e36ae2ef8d8e2fc7593`؛ سيصبح commit هذا التوثيق هو HEAD التالي.
- commit السابق الذي أضاف دعم `IAudioSystemEffects2`: `c50714513d5e1447d1b88b624364609d07b743be`.
- CI run #1856، ID `46198106192`، على commit `c507145...`: نجاح البناء واختبار COM وبقية خطوات workflow. هذا لا يثبت تشغيل APO على endpoint فعلي.
- النسخة المثبتة التي أظهرتها سجلات المستخدم: v0.1.15، DLL SHA-256 `F38AC04346FFFCBD884920AD483CBBE3BDA9ED4565FC23C9C1F883E7291CD5C6`. لا تفترض أن هذه النسخة تتضمن تغييرات الفرع الأحدث.
- لا يوجد إذن ضمن هذه الخطة لإنشاء إصدار موقع أو تشغيل signed-release أو تثبيت DLL أو تغيير Registry/Audio endpoint.

## الهدف الأول — جعل APO يدخل مسار صوت Windows فعليًا

لا نعتبر المشكلة محلولة بمجرد تحميل DLL داخل `audiodg.exe`. الإثبات المطلوب بالترتيب:

1. `DllGetClassObject` وطلب COM للـCLSID الصحيح.
2. نجاح إنشاء الكائن مع COM aggregation.
3. نجاح QueryInterface لكل واجهات APO المطلوبة، بما فيها `IAudioSystemEffects2`.
4. استدعاء `Initialize` بنجاح.
5. قبول تنسيق الصوت ونجاح `LockForProcess`.
6. ظهور استدعاءات `APOProcess` وتزايد عدد الإطارات.
7. بدء خيطي UDP وظهور إرسال/استقبال عينات فعلية، مع ظهور الصوت المعالج على الميكروفون.

### ما تم إصلاحه أو اختباره

- إصلاح COM aggregation في APO factory والكائن الداخلي، مع اختبار COM مخصص.
- إضافة `IAudioSystemEffects2` إلى واجهات الكائن ودعم QueryInterface وتنفيذ `GetEffectsList` بقائمة فارغة صحيحة، وإضافة اختبارات للواجهة والقائمة.
- Workflow #1856 نجح، بما في ذلك Windows APO COM smoke test.
- لا يزال اختبار الجهاز الحقيقي مطلوبًا بعد إعداد حزمة جديدة موقعة وموافقة مستقلة على تثبيتها.

### التشخيص السابق الذي يجب عدم فقده

- سجل التشغيل القديم من v0.1.15 أظهر تحميل DLL في `audiodg.exe`، لكن لم يظهر `Initialize` أو `LockForProcess` أو `APOProcess` خلال فحص المستخدم.
- قبل إضافة `IAudioSystemEffects2` ظهر QueryInterface للـIID `{BAFE99D2-7436-44CE-9E0E-4D89AFBFFF56}` مع `E_NOINTERFACE`. الإصلاح موجود في الفرع، لكن لا يوجد بعد سجل جهاز يؤكد اختفاء هذا الفشل.
- فحص 60 ثانية أظهر DLL محمّلًا في audiodg دون أحداث lifecycle جديدة؛ لا يثبت وحده أن المصنع لم يُستدعَ مطلقًا.
- تجربة Windows Enhancements عطّلت وأعادت قيمة `Disable_SysFx`، لكنها لم تغيّر PID الخاص بـaudiodg أو تحميل DLL خلال مدة التجربة.
- إعدادات endpoint التي رُصدت حينها كانت تشير إلى Composite EFX CLSID الصحيح. أعد القراءة قبل أي استنتاج جديد.

## الهدف الثاني — سلوك التشغيل والإيقاف المقصود

هذه متطلبات قبول وليست وصفًا للسلوك الحالي:

- `MicBridge.ini [Bridge] Enabled=1` هو المفتاح العام الذي يسمح بتشغيل MicBridge.
- زر إيقاف المعالجة يوقف المؤثرات ويخرج عمدًا من مسار المعالجة بانتقال سريع وانسيابي عبر Blender.
- زر التشغيل يعيد إدخال المؤثرات ومسار المعالجة بانتقال سريع وانسيابي ما دام المفتاح العام Enabled=1.
- يجب الفصل بين أمر المستخدم المقصود وبين fallback الطارئ الناتج عن Dropout.
- لا تخلط بين تعطيل MicBridge وبين تعطيل كل Windows System Effects على endpoint.

### السلوك الحالي الذي كشفه فحص المصدر

- واجهة `MicBridgeUI.ps1` تكتب `control.ini` بقيمة Enabled فقط.
- APO يقرأ `control.ini` من خيط الاستقبال كل 250ms.
- في `APOProcess`، إذا كان `m_userEnabled=false`، يجري passthrough مباشر قبل استدعاء `m_blender.Process`. لذلك الزر الحالي لا يستخدم Blender للانتقال السلس، ولا يثبت أنه يزيل APO من Windows graph.
- لا تغيّر هذا المسار قبل إثبات التنشيط الأساسي؛ لا تجعل واجهة الزر أو إعادة بناء endpoint سببًا لتشويش تشخيص التنشيط.

## الهدف الثالث — Dropout الحقيقي واستعادة الصوت

متطلبات القبول:

- لا يتم التحويل إلى الخام بسبب نسبة CPU أو تأخير عابر طالما أن عينات المعالجة ما زالت تصل ضمن نافذة التحمل.
- عند نفاد عينات المعالجة فعليًا، انتقال سريع جدًا إلى الميكروفون الخام.
- العودة إلى المعالجة بسرعة فور عودة العينات واستقرارها، مع hysteresis قصيرة تمنع التذبذب المتكرر.
- إذا انهار محرك المعالجة أو أصبح مسار Blender غير صالح، يسمح بالتمرير الخام الآمن دون انتظار Blender غير القابل للاستخدام.
- لا تستخدم crossfade يعتمد على عينات wet غير متاحة. عند نفادها، لا يمكن ضمان مزج فعلي إلا باستخدام آخر عينة/مخزن صالح ضمن حد قصير وآمن.

### السلوك الحالي الذي يحتاج قياسًا

- Blender يهيئ نفسه عندما يصل المخزن إلى `jitter_`.
- إذا كان primed ثم أصبح المتاح أقل من كتلة APO واحدة (`avail < frames`)، يلغي priming فورًا ويزيد عداد underrun.
- يهبط كسب wet إلى الصفر بمعدل `1/ramp_` ويزيد dry عند fallback.
- عند عودة المخزن إلى `jitter_`، يعيد priming ويرفع wet تدريجيًا.
- هذه الآلية لا تعتمد مباشرة على CPU usage، لكن شرط underrun قد يكون حساسًا للانخفاض القصير في المخزن. لا تعدّل thresholds قبل إضافة اختبارات زمنية/حالات تثبت أثر التعديل.

## خطة التنفيذ المرتبة

### المرحلة A — استكمال إثبات التنشيط (الأولوية الحالية)
- [ ] مراجعة متطلبات Windows Audio Engine APO registration وواجهات APO الفعلية مقابل `RegProps()` وبيانات التسجيل المثبتة.
- [ ] مراجعة تسلسل QueryInterface المتوقع من Audio Engine مع سجلات الجهاز بعد الإصلاح.
- [ ] مراجعة نتيجة `GetEffectsList` وملاءمتها لنوع EFX المسجل؛ لا تغيّرها اعتمادًا على التخمين.
- [ ] إضافة/تحسين اختبارات smoke التي تغطي واجهات APO وaggregation وتهيئة التنسيق وLockForProcess حيث يمكن ذلك دون جهاز صوت.
- [ ] بناء CI والتحقق من أن آخر commit على الفرع هو نفسه الذي اجتاز الاختبارات.
- [ ] تجهيز خطة اختبار runtime read-only محددة قبل أي تثبيت.
- [ ] طلب موافقة منفصلة قبل signed-release أو التثبيت على جهاز Windows.

**بوابة الخروج من المرحلة A:** سجل جهاز جديد يثبت Initialize وLockForProcess وAPOProcess؛ ثم إثبات إرسال/استقبال UDP أثناء تدفق صوت حي.

### المرحلة B — إصلاح الزر
- [ ] تصميم state machine مستقلة لأمر المستخدم: Running / UserStopping / Bypassed / UserStarting.
- [ ] تطبيق ramp سريع وانسيابي من Blender عند إيقاف المستخدم، دون تمرير فوري يتجاوز Blender.
- [ ] عند التشغيل، إعادة priming لمخزن wet ثم ramp إلى المعالجة، مع بقاء master Enabled=1 شرطًا.
- [ ] تحديد ما إذا كان المطلوب هو bypass داخل APO أم إزالة/إعادة إدخال APO في Windows graph. لا تستخدم Registry أو تعطيل System Effects كحل قبل إثبات أثره وسلامته.
- [ ] اختبار التبديل المتكرر وعدم النقرات أو الصمت أو توقف صوت Windows.

### المرحلة C — تحسين Dropout
- [ ] اختبارات تغطي فقد حزمة واحدة، نقصًا قصيرًا بالمخزن، starvation مستمرًا، عودة التدفق، overrun وانقطاع محرك المعالجة.
- [ ] فصل starvation الحقيقي عن jitter الطبيعي باستخدام thresholds زمنية وhysteresis مدروسة.
- [ ] الحفاظ على استجابة سريعة جدًا للانقطاع الحقيقي والعودة.
- [ ] قياس زمن الانتقال، عدد الانقطاعات الكاذبة، مدة fallback، ومدة الاستعادة.

### المرحلة D — تحقق end-to-end
- [ ] اختبار الميكروفون مع Cantabile/ReaStream على الجهاز.
- [ ] تأكيد الصوت المعالج سمعيًا وقياسيًا، لا بمجرد وجود DLL أو sockets.
- [ ] اختبار إيقاف/تشغيل الزر، Dropout، crash/restart، واستعادة الصوت.
- [ ] مراجعة السجلات والـstatus counters ثم تحديث هذا الملف بالنتائج.

## قواعد السلامة والنشر

- العمل فقط على `release/practical-stability`، وعدم تعديل `main`.
- لا tags أو GitHub Releases أو signed-release أو توقيع محلي دون موافقة صريحة منفصلة.
- لا تطلب أو تستخدم PFX أو كلمة مرور الشهادة.
- لا تثبيت، ولا تعديل Registry أو Audio endpoint أو مخازن الثقة دون موافقة صريحة منفصلة.
- لا قتل `audiodg.exe` أو خدمات الصوت يدويًا.
- لا تعتبر CI أو COM smoke دليلًا على عمل الصوت الحقيقي.
- كل تغيير مصدر يجب أن يتبعه build/test، ثم قراءة الملف والـcommit للتحقق.
- عند تعديل هذه الخطة، اذكر التاريخ وسبب التغيير ونتيجة الاختبار.

## نقطة الاستئناف للمحادثة التالية

1. اقرأ هذا الملف.
2. تحقق من HEAD الحالي للفرع ومن آخر workflow run ونتيجته.
3. اقرأ المصدر الحالي، لا تعتمد على مقتطفات قديمة.
4. ابدأ بالمرحلة A فقط إلى أن يثبت دخول APO إلى المسار الصوتي.
5. حدّث هذا الملف عند كل محطة، واكتب commit وCI والاختبارات والفجوات.

## نتائج تدقيق تسجيل APO ومراجع Windows — 2026-11-29

- راجعت `RegProps()`: CLSID هو نفسه المستخدم في COM وComposite EFX، وعدد واجهات التسجيل 1، و`iidAPOInterfaceList[0]` هو `IAudioProcessingObject`. قيم Flags في المصدر تتطابق عدديًا مع قيمة التسجيل 15 التي ظهرت في تقرير الجهاز.
- راجعت `install.ps1`: يكتب `APOInterface0` إلى IID الخاص بـ`IAudioProcessingObject`، ويسجل COM InprocServer32، ويضع CLSID في `PKEY_CompositeFX_EndpointEffectClsid` كـREG_MULTI_SZ. هذا يتوافق مبدئيًا مع شكل التسجيل الموثق، وليس دليلًا على أن Audio Engine فعّله.
- المصدر الحالي ينفذ `IsInputFormatSupported` و`IsOutputFormatSupported` و`LockForProcess`، ويسجل قبول/رفض الصيغة. لذلك الخطوة الحاسمة بعد نشر DLL بالإصلاحات هي قراءة HRESULTs الفعلية لهذه المراحل، لا تعديل القيم عشوائيًا.
- Microsoft توضح أن `GetEffectsList` يجوز أن يعيد `ppEffectsIds=NULL` و`pcEffects=0` إذا لم تكن هناك تأثيرات معلنة؛ لذلك القائمة الفارغة وحدها ليست سببًا مثبتًا لتعطيل APO. كما توضح أن `PKEY_CompositeFX_EndpointEffectClsid` قائمة MultiSZ لتأثيرات EFX. 
- Microsoft توضح أن Audio Engine يتتبع فشل إدراج APO عبر نتائج `CoCreateInstance` و`IsInputFormatSupported` و`IsOutputFormatSupported` و`LockForProcess`، وأن تكرار الفشل قد يعطّل System Effects. راقب نتيجة كل مرحلة قبل التفكير في أي تعديل تسجيل.
- المراجع:
  - https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/nf-audioenginebaseapo-iaudiosystemeffects2-geteffectslist
  - https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/pkey-compositefx-endpointeffectclsid
  - https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects
  - https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/ns-audioenginebaseapo-apoinitsystemeffects2
- الاستنتاج الحالي: لا يوجد حتى الآن خطأ تسجيل ثابت مثبت من قراءة المصدر والقيم السابقة. العائق المتبقي هو إثبات أن DLL الذي يحتوي إصلاحي aggregation وIAudioSystemEffects2 يصل إلى مراحل Initialize/format/LockForProcess على الجهاز. لا نغيّر Registry أو Audio graph لتجاوز هذه البوابة.



## إصلاح دورة حياة الملفات المؤقتة ومشغّل التثبيت — 2026-11-29

- أضيفت وحدة مستقلة `tools/MicBridge.InstallerFileLifecycle.psm1` لإدارة ملفات `.MicBridgeAPO.publish.<GUID>.bak` فقط. تتحقق من أن الملف ابن مباشر لمجلد التثبيت، ومن عدم كونه reparse point، ومن نمط الاسم، ومن تطابق SHA-256 مع بصمة DLL الأصلية المسجلة في snapshot.
- حذف النسخة المؤقتة لم يعد شرطًا لنجاح نشر DLL: يتحقق المثبت أولًا من بصمة DLL المنشورة، ثم يسجل النسخة القديمة في `ProgramData\MicBridgeAPO\pending-file-cleanup.json` ويحاول حذفها. الفشل ينتج `WARN` مع إبقاء الملف في قائمة التنظيف المؤجل، ولا يدخل بمفرده مسار rollback.
- تعاد محاولة التنظيف المؤجل في بداية التثبيت التالي بعد الحصول على قفل عملية MicBridge. لا يجري حذف ملفات خارج مجلد التثبيت أو خارج نمط ملفات النشر، ولا تُحذف الملفات إذا اختلفت بصمتها عن سجل المعاملة. النسخة الدائمة في `dll-backups` وآليات rollback لم تتغير.
- تم تحديث `install.bat`: يعرض بصمتي الناشر الثابتتين ويطلب تأكيدًا صريحًا بعد المقارنة المستقلة، ثم يستدعي `install.ps1` بمسار مطلق مرتبط بمجلد BAT وبالمعامل `-PublisherSignatureVerified`. المثبت يعيد فحص توقيع جميع ملفات PowerShell وmanifest وبصمات الملفات قبل طلب UAC.
- تم تعديل إعادة الرفع إلى Administrator لتنتظر العملية المرتفعة وتعيد رمز خروجها، وأضيف `exit 1` لمسار فشل التثبيت كي لا يبلغ BAT عن نجاح زائف.
- أضيف اختبار مؤقت `Test-MBInstallerFileLifecycle.ps1` يغطي الحذف الطبيعي، فشل الحذف بسبب handle يمنع delete-sharing، إعادة المحاولة بعد تحريره، رفض بصمة غير مطابقة، ورفض المسارات الخارجية. أضيف الاختبار إلى build وsigned-release workflows، وأدرجت وحدة lifecycle في تجميع الحزمة قبل توقيع ملفات PowerShell والـmanifest.
- تم تحديث اختبارات static trust/provenance ودليل `INSTALL-TRUST-AR.md`.
- **لم تُشغّل أي Workflow بعد هذه التعديلات**، ولم يتم توقيع أو إنشاء حزمة أو تثبيت أي شيء. اختبارات PowerShell الجديدة موجودة في المصدر لكنها لم تُنفذ بعد؛ يلزم أن يجتازها CI في تشغيل build عادي قبل اعتبار التغيير متحققًا.
- حد أمني مهم: الوحدة تعزل مسؤولية التنظيف داخل المثبت لكنها لا تمنع Windows أو برامج الحماية/مرشحات الملفات من رفض الحذف. عند الرفض تحفظ الملف وتؤجل المحاولة؛ لا تغيّر ACL ولا تتجاوز حماية النظام.

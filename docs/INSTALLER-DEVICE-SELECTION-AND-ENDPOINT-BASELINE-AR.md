# تصميم التثبيت واختيار جهاز الالتقاط وحفظ حالة Endpoint

الحالة: مواصفة تنفيذ معتمدة مبدئيًا على فرع البحث  
التاريخ: 2026-12-01  
الفرع: `research/build-1999-endpoint-lifecycle`

## الهدف

تغيير تجربة MicBridgeAPO من تثبيت مرتبط باسم ميكروفون افتراضي إلى تجربة من مرحلتين واضحتين:

1. تثبيت ملفات البرنامج وتسجيل COM/APO العامة، دون تعديل أي Capture Endpoint.
2. عرض أجهزة Capture التي يكتشفها Windows، يختار المستخدم واحدًا منها، ثم تُقرأ حالته وتُحفظ نسخة أصلية قابلة للتحقق والاستعادة قبل تعديل FxProperties أو إعدادات System Effects الخاصة به.

لا يُسمح بربط APO على كل الميكروفونات تلقائيًا. الاختيار صريح لجهاز واحد في كل عملية ربط، ويمكن دعم أجهزة متعددة مستقبلًا بمعاملات منفصلة ومعاملة مستقلة لكل Endpoint.

## تسلسل التثبيت المستهدف

### المرحلة A — تثبيت التطبيق دون ربط Endpoint

- التحقق من توقيع الحزمة وملفاتها كما هو مطبق حاليًا.
- تثبيت DLL وملفات UI/الإزالة وملفات الإعداد.
- تسجيل CLSID وAudioEngine APO العامين.
- لا تُعدّل أي قيمة تحت `MMDevices\Audio\Capture\{EndpointId}\FxProperties`.
- لا تغيّر `PKEY_AudioEndpoint_Disable_SysFx` في هذه المرحلة.
- لا تُنشأ نسخة Endpoint baseline قبل اختيار جهاز.

إذا كانت الحزمة تتطلب اختيار الجهاز في نفس جلسة المعالج، تظهر شاشة الاختيار بعد إتمام تثبيت التطبيق وقبل إنهاء المعالج، وليس في بداية العملية.

### المرحلة B — اكتشاف أجهزة Capture

المصدر المفضل هو Core Audio MMDevice API، وليس البحث النصي في أسماء مفاتيح Registry:

- إنشاء `IMMDeviceEnumerator`.
- استدعاء `EnumAudioEndpoints(eCapture, DEVICE_STATEMASK_ALL, ...)` لجلب الأجهزة النشطة والمعطلة وغير الموجودة/غير الموصولة عند الحاجة للعرض والتشخيص.
- لكل عنصر: قراءة `IMMDevice::GetId`، و`IMMDevice::GetState`، وخصائص `IPropertyStore` مثل FriendlyName وواجهة الجهاز والشركة المصنّعة عند توفرها.
- عرض الحالة بوضوح؛ لا تسمح بالربط إلا لجهاز `DEVICE_STATE_ACTIVE` في النسخة الأولى.
- الاحتفاظ بـEndpoint ID كسلسلة كاملة opaque identity. لا تستخرج GUID فرعيًا من الاسم ولا تعتمد على FriendlyName كمعرّف.
- إعادة التحقق من Endpoint ID وحالته بعد ضغط المستخدم على اختيار/متابعة؛ فقد يفصل المستخدم الجهاز أثناء المعالج.

يُحتفظ بمسار `-DeviceName` القديم مؤقتًا للتوافق الآلي فقط، لكنه لا يعود الاختيار الافتراضي في واجهة المستخدم ولا يُستخدم إذا كان يطابق أكثر من جهاز.

### المرحلة C — جمع Baseline قبل أي تعديل

بعد اختيار المستخدم وإعادة التحقق من الهوية:

1. قراءة خصائص MMDevice العامة عبر `IPropertyStore` للعرض والتشخيص فقط.
2. قراءة حالة Registry الفعلية للـEndpoint المحدد وFxProperties، بما في ذلك وجود المفتاح ونوع كل قيمة ووجودها الفعلي وبياناتها.
3. حفظ قيم EFX الحالية:
   - `{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},7` — legacy single EFX.
   - `{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},15` — Composite EFX list.
   - `{D04E05A6-594B-4FB6-A80D-01AF5EED7D1D},0` — FX Association.
4. حفظ `PKEY_AudioEndpoint_Disable_SysFx` من موقعه الصحيح ضمن خصائص Endpoint، مع نوعه الأصلي ووجوده وقيمته. لا تفترض أن غيابه يساوي صفرًا.
5. حفظ SDDL لمفتاح Endpoint ومفتاح FxProperties، مع توثيق ما إذا كان المفتاح موجودًا أصلًا.
6. حفظ معلومات التعريف: Endpoint ID، FriendlyName، DeviceState، Instance/Interface IDs المتاحة، وقت الالتقاط، إصدار Windows، إصدار MicBridge، commit/package identity.
7. كتابة ملف baseline ذريًا، ثم إعادة قراءته والتحقق من schema وEndpoint ID والـSHA-256 قبل السماح بأي كتابة Registry.
8. لا تُستبدل النسخة الأصلية الأولى عند التحديث. لكل عملية ربط/تغيير لاحقة سجل transaction منفصل، وتبقى النسخة الأصلية immutable.

يجب تخزين Registry value data بطريقة تحفظ النوع بدقة (DWORD/QWORD/String/ExpandString/Binary/MultiString) وتميز بين القيمة غير الموجودة والقيمة الموجودة ذات البيانات الفارغة. لا يكفي تحويل كل شيء إلى نص.

## المرحلة D — تحليل الفجوات وخطة التغيير

قبل التعديل يُنشأ Change Plan واضح ومراجعته ممكنة:

- ما القيمة الموجودة؟
- ما القيمة المطلوبة؟
- لماذا هي مطلوبة؟
- هل ستُضاف أم ستُحدّث؟
- هل تتعارض مع APO آخر أو إعداد vendor؟
- هل يمكن استعادة القيمة الأصلية بدقة؟

التغييرات المسموح بها مبدئيًا:

- إضافة CLSID الخاص بـMicBridge إلى Composite EFX list مع إزالة تكراره فقط، والإبقاء على كل CLSIDs الأخرى وترتيبها.
- عدم تغيير legacy EFX index 7 إلا إذا أثبتت اختبارات توافق Windows المطلوبة ضرورة ذلك.
- فحص Association الحالي وعدم استبداله آليًا بقيمة صفرية. إذا لم توجد قيمة، يجب تحديد Association الصحيحة من topology/KS pin أو إيقاف الربط مع تشخيص السبب؛ لا تستخدم KSNODETYPE_ANY كحل عام غير مثبت.
- أي تغيير في `PKEY_AudioEndpoint_Disable_SysFx` يجب أن يكون صريحًا ومحدودًا بالـEndpoint المختار، ومسبوقًا بحفظ قيمته الأصلية.

## سياسة System Effects / Enhancements

- `PKEY_AudioEndpoint_Disable_SysFx` يحدد هل System Effects في shared-mode endpoint stream مفعلة أم معطلة.
- القيمة 0 تعني ENABLED والقيمة 1 تعني DISABLED في تمثيل Endpoint المعتاد؛ يجب التعامل معها كـDWORD والتحقق من القيم الفعلية، لا كقيمة Boolean نصية.
- هذه الخاصية ليست مرادفًا لكل مفاتيح "Enhancements" في كل واجهات تعريفات الصوت، وتوثيق Microsoft يحدد نطاقها على local/global effects الخاصة بالـadapter.
- لا تفعّلها على كل أجهزة النظام ولا تكتبها قبل baseline.
- في معالج MicBridge: إذا كانت System Effects معطلة على الجهاز المختار، يعرض المعالج أن ربط APO لن يعمل ما دامت معطلة، ويطلب موافقة المستخدم على تمكينها. عند الموافقة فقط، تُسجل القيمة الأصلية وتُكتب قيمة التمكين.
- بعد إعادة تهيئة Audio Engine، أعد قراءة الخاصية. إذا أعاد Windows ضبطها إلى disabled، لا تدخل في حلقة فرض القيمة؛ سجل الحالة وافحص فشل APO counts/أسباب Audio Engine. Microsoft توثق أن Windows قد يعطل System Effects بعد تكرار فشل APO.
- يجب أن تعرض الواجهة بوضوح أن استعادة الحالة الأصلية عند الإزالة قد تعيد System Effects إلى وضعها السابق، بما فيه التعطيل.

## المرحلة E — تطبيق Transaction والتحقق

- كل Endpoint binding له transaction directory وjournal يربطانه بـEndpoint ID الدقيق.
- سجل كل خطوة قبل تنفيذها وبعدها؛ استخدم read-back للتحقق من النوع والبيانات.
- لا تغيّر ACL/Owner إلا عند الضرورة المثبتة، واحفظ SDDL الأصلي وأعده في rollback.
- عند فشل أي خطوة، نفذ rollback كاملًا للـEndpoint المحدد فقط. إذا فشل rollback، احتفظ بكل journal/snapshot/locks كما هي وامنع معاملة جديدة على نفس الحالة.
- بعد نجاح التسجيل، اطلب إعادة تهيئة Audio Engine/إعادة فتح stream بطريقة مدروسة، ثم راقب COM activation وInitialize وLockForProcess وAPOProcess.
- لا تعتبر مجرد وجود CLSID في FxProperties دليلاً على عمل المعالجة.

## الإزالة وتغيير الجهاز

- إزالة MicBridge تعيد فقط القيم التي غيّرها MicBridge، وباستخدام baseline/transaction المرتبطين بنفس Endpoint ID.
- لا تستعد قيمة من نسخة جهاز آخر حتى لو تطابق الاسم.
- إذا اختار المستخدم جهازًا آخر لاحقًا، تُنشأ baseline مستقلة له وتظل حالة الجهاز السابق محفوظة حتى يفصل الربط عنه.
- فصل الميكروفون أو إعادة تسميته لا يغير الهوية؛ Endpoint ID هو مفتاح الربط. إذا أنشأ Windows Endpoint ID جديدًا بعد إعادة تثبيت التعريف، يعامل كجهاز جديد ويتطلب اختيارًا وbaseline جديدين.

## ملاحظات على التنفيذ الحالي

- `install.ps1` الحالي يطلب `-DeviceName='AT2040USB'` ويكتشف الجهاز بمطابقة جزئية للاسم قبل تثبيت ملفات البرنامج.
- توجد بالفعل بنية نسخ احتياطي وtransaction/rollback قوية لثلاث قيم FxProperties وبعض SDDL وتسجيل COM، لكنها لا تحقق بعد baseline شاملًا لكل خصائص Endpoint ولا تحفظ `PKEY_AudioEndpoint_Disable_SysFx` كجزء من نموذج حالة الجهاز.
- لذلك يجب عدم إضافة كتابة عشوائية لمفتاح Enhancements إلى النص الحالي. المطلوب هو توسيع نموذج baseline والـtransaction أولًا، ثم نقل نقطة اختيار الجهاز إلى ما بعد تثبيت التطبيق.
- ملف `Inspect-ApoEndpoint.ps1` الحالي أداة تشخيص Registry؛ لا يغني عن واجهة اكتشاف MMDevice API.

## خطة التطوير المقترحة

1. بناء وحدة اكتشاف أجهزة Capture باستخدام MMDevice API تعرض كل الحالات وتعيد Endpoint ID والخصائص.
2. إنشاء واجهة اختيار تعرض الأجهزة النشطة فقط كخيارات قابلة للربط، وتعرض الأجهزة الأخرى مع سبب عدم قابليتها للاختيار.
3. توسيع schema baseline/transaction ليحفظ قيم Endpoint/System Effects والأنواع والوجود والـSDDL والهوية والـhash.
4. فصل InstallApplication عن BindSelectedEndpoint في المثبّت، مع بقاء rollback آمناً في حال فشل مرحلة الربط.
5. إضافة change-plan preview وموافقة المستخدم على تمكين System Effects إذا كانت معطلة.
6. إضافة اختبارات PowerShell/Windows fixtures لكل أنواع Registry values، وقيم مفقودة، وComposite list، وAssociation، وSysFx، وتغير Endpoint بين discovery والتطبيق.
7. تشغيل Build وCTest/PowerShell tests على CI قبل أي تثبيت حقيقي.

## مراجع Microsoft

- MMDevice EnumAudioEndpoints: https://learn.microsoft.com/en-us/windows/win32/api/mmdeviceapi/nf-mmdeviceapi-immdeviceenumerator-enumaudioendpoints
- Device Properties / IPropertyStore: https://learn.microsoft.com/en-us/windows/win32/coreaudio/device-properties
- PKEY_AudioEndpoint_Disable_SysFx: https://learn.microsoft.com/en-us/windows/win32/coreaudio/pkey-audioendpoint-disable-sysfx
- APOInitSystemEffects2 endpoint context: https://learn.microsoft.com/en-us/windows/win32/api/audioenginebaseapo/ns-audioenginebaseapo-apoinitsystemeffects2
- APO failure monitoring and Endpoint_Disable_SysFx: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects

## بوابة السلامة

لا يُسمح بتطبيق هذه الخطة على جهاز المستخدم أو تغيير Registry أو إعادة تشغيل خدمات الصوت أو تثبيت حزمة قبل اكتمال الاختبارات وموافقة المستخدم الصريحة على مرحلة الربط وتمكين System Effects.

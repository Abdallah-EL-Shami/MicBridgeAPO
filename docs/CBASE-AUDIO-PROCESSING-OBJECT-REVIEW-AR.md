# مراجعة CBaseAudioProcessingObject ودورة حياة MicBridgeAPO

تاريخ المراجعة: 2026-12-01  
فرع المراجعة: `research/build-2012-format-negotiation`  
الأساس الذي تمت مراجعته: `b73efd3f3b7b3f5f673aaa744abbfba0240c8381` (Build 2046 ناجح)

## الخلاصة التنفيذية

لا ينبغي تحويل MicBridgeAPO إلى الوراثة من `CBaseAudioProcessingObject` بمجرد إضافة include وتغيير الأب. MicBridgeAPO يقبل PCM16 وPCM24 وPCM32 وFloat32، ويحوّل التنسيقات إلى Float32 داخلياً. أما القاعدة القياسية فمصممة افتراضياً لتنسيق IEEE Float32، وتحتوي على تحقق/تخزين اتصال يجب فهمه وتخصيصه قبل إعادة استخدامها مع PCM.

القرار الحالي: الإبقاء على التنفيذ اليدوي في الفرع التجريبي، وعدم تغيير الوراثة حتى يكتمل اختبار توافق مستقل يثبت أن تنفيذ القاعدة يمكن تخصيصه دون كسر عقد PCM أو COM.

## مقارنة التنفيذ الحالي مع القاعدة

### MicBridgeAPO الحالي

في `src/MicBridgeAPO.cpp`:

- ينفذ `IAudioProcessingObject` و`IAudioProcessingObjectRT` و`IAudioProcessingObjectConfiguration` يدوياً.
- ينفذ واجهتي `IAudioSystemEffects` و`IAudioSystemEffects2` بصورة منفصلة.
- `Initialize()` يتحقق من رأس payload ويفرق بين System Effects v1 وv2 وDiscovery-only.
- `IsInputFormatSupported()` و`IsOutputFormatSupported()` يتحققان من التنسيقين، ويشترطان توافقهما في وضع In-Place؛ عند النجاح يعيدان التنسيق المطلوب مع AddRef.
- `LockForProcess()` يتحقق من الاتصال والتنسيقات ومعدلات العينات والقنوات وعدد الإطارات، ثم يحجز مخازن Float32 قبل المعالجة.
- `UnlockForProcess()` يوقف الجسر ويحرر مخازن المعالجة.
- `APOProcess()` يتعامل مع BUFFER_INVALID وBUFFER_SILENT وBUFFER_VALID، ويفك تنسيق Windows إلى Float32، ثم يرمّز الخرج إلى التنسيق المتفاوض عليه.
- ReaStream والجسر الداخلي يظلان Float32؛ لا يتغير بروتوكول الحزم بسبب تنسيق Windows.

### CBaseAudioProcessingObject

تعريف Windows SDK في `BaseAudioProcessingObject.h` يبين أن القاعدة ترث من:

- `IAudioProcessingObject`
- `IAudioProcessingObjectRT`
- `IAudioProcessingObjectConfiguration`

وتجعل `APOProcess()` دالة pure virtual يجب على الفئة المشتقة تنفيذها. كما توفر تطبيقات افتراضية لدوال مثل `Initialize()` و`LockForProcess()` و`UnlockForProcess()` و`IsInputFormatSupported()` و`IsOutputFormatSupported()`، وتوفر دالة افتراضية قابلة للتجاوز:

`ValidateAndCacheConnectionInfo()`

وتحتوي القاعدة أيضاً على `ValidateDefaultAPOFormat()` و`IsFormatTypeSupported()` وحقولاً مخزنة لمعلومات الاتصال.

**تنبيه PCM:** تعريف الرأس القياسي يحدد افتراضات التنسيق الافتراضي على أنها IEEE Float، 4 بايت للحاوية، و32 valid bits. لذلك لا يجوز افتراض أن تنفيذ التحقق والتخزين الافتراضي يقبل PCM لمجرد أن MicBridge يملك محول PCM. يلزم تجاوز التحقق/التخزين وتفاوض التنسيق والتحقق من السلوك الفعلي للقاعدة.

كما أن القاعدة لا تحل محل واجهات System Effects: يجب أن تبقى واجهات `IAudioSystemEffects` و`IAudioSystemEffects2` وطرقها مثل `GetEffectsList()` مدعومة بشكل مستقل وفق التسجيل المطلوب.

## مقارنة Equalizer APO 3.0.5

مراجعة `EqualizerAPO.cpp` و`EqualizerAPO.h` في المرجع 3.0.5 أكدت أن Equalizer APO يرث من `CBaseAudioProcessingObject`، ويستدعي تنفيذ القاعدة في `LockForProcess()` و`UnlockForProcess()`، ويستدعي القاعدة في مسار `IsInputFormatSupported()` عندما لا يوجد APO فرعي. كما ينفذ `APOProcess()` بنفسه.

هذا نمط مفيد للاستفادة من القاعدة، لكنه ليس دليلاً على أن سلوكها الافتراضي مناسب لتحويل PCM في MicBridge. لا ينبغي نسخ كود GPL أو نقل تنفيذه إلى المشروع دون مراجعة الترخيص.

## شروط أي انتقال مستقبلي إلى القاعدة

قبل اعتماد الوراثة، يجب إنشاء تجربة منفصلة/فرع اختبار تحقق مما يلي:

1. توفر `BaseAudioProcessingObject.h` ومكتبة التنفيذ المطابقة في بيئة البناء الفعلية، وليس مجرد وجود الرأس في SDK قديم.
2. تحديد مصدر الربط الصحيح للقاعدة وإصدار SDK المستهدف.
3. تنفيذ `ValidateAndCacheConnectionInfo()` مخصص يقبل التنسيقات التي يصفها `mb_audio::Describe()`، ويتحقق من قيود In-Place ومطابقة القنوات/المعدل/عدد الإطارات.
4. تجاوز `IsInputFormatSupported()` و`IsOutputFormatSupported()` للحفاظ على سلوك PCM وFloat32 الحالي، وعدم تمرير التنسيق إلى default Float32 validation دون قصد.
5. اختبار `Initialize()` و`LockForProcess()` و`UnlockForProcess()` و`APOProcess()`، وCOM identity وaggregation وواجهات System Effects.
6. مقارنة نتائج دورة الحياة قبل/بعد مع جميع اختبارات PCM16 وPCM24 packed وPCM24-in-32 وPCM32 وFloat32، ومعدلات 44100/48000/96000 Hz.
7. عدم اعتماد التغيير إلا إذا نجحت اختبارات APO COM، ثم اختبار Windows Audio Engine الحقيقي لاحقاً.

## ما لا تثبته اختبارات CI

Build 2046 نجح، بما في ذلك البناء واختبار APO COM smoke واختبارات الاسترجاع والتثبيت الثابتة. هذا يثبت نجاح الاختبارات الآلية المحددة فقط؛ لا يثبت أن Windows Audio Engine فعّل APO على الميكروفون الحقيقي أو أن كل تنسيقات Control Panel تم التفاوض عليها فعلياً.

## المراجع

- Microsoft Learn: https://learn.microsoft.com/en-us/windows-hardware/drivers/audio/implementing-audio-processing-objects
- Windows SDK header reference: https://github.com/tpn/winsdk-10/blob/master/Include/10.0.10240.0/um/baseaudioprocessingobject.h
- Microsoft SYSVAD Swap APO: https://github.com/microsoft/Windows-driver-samples/tree/main/audio/sysvad/APO/SwapAPO
- Equalizer APO 3.0.5 source: https://github.com/Mixomo/EqAPO64_with_VST3_support/tree/3.0.5/EqualizerAPO

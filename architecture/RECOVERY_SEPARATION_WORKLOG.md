# سجل عمل مؤقت — مراجعة وفصل Recovery

- الفرع: `diagnostics/apo-warning-forwarding-20261228`
- نقطة البداية: `324b5e7d69fc5f918f45188c43443f292d721a04`
- الحالة العامة: **P-03 إلى P-11 مكتملة وفق الأدلة المدرجة في جدول الخطة وسجل التحقق؛ P-12 قيد التنفيذ لتوحيد الحالات والأدلة وتوثيق الإغلاق النهائي.**
- الغرض: سجل عمل مرحلي ملزم لتوثيق الجرد والخطة والقرارات وحالة كل قسم. يجب تحديث هذا الملف في commit مستقل/متماسك بعد إكمال كل قسم، مع ذكر الأدلة والاختبارات ونتيجة GitHub Actions.
- النطاق: فصل Recovery الحالية إلى مكوّن مستقل واضح المسؤوليات، مع الحفاظ على السلوك الصحيح وعدم إضعاف الاختبارات.

## قواعد لا تتغير أثناء هذا العمل

1. لا تعديل في كود الإنتاج قبل إكمال الجرد ومراجعة هذه الخطة واعتمادها.
2. خطوة واحدة في كل مرة؛ لا تبدأ القسم التالي قبل نجاح فحوصات القسم الحالي.
3. لا بناء محلي؛ التحقق عبر GitHub Actions فقط، وفحص جميع Jobs ونتائج الاختبارات والسجلات.
4. قبل تعديل أي ملف: جلب محتواه وSHA من الفرع الحالي؛ وعند إنشاء commit استخدم parent SHA الحالي وحدث الفرع بشرط expected SHA.
5. لا تنشئ فرعًا جديدًا ولا تدمج إلى main ولا تعِد كتابة تاريخ Git.
6. لا تضعف الاختبارات، ولا تجعل فشل تحميل Journal يعني عدم وجود عمليات معلقة.
7. عند فشل Recovery يبقى السجل الأصلي Pending؛ لا حذف ولا استبدال ولا إنشاء عملية جديدة فوقه.
8. Recovery تستخدم OperationId وIntent الأصليين وتكون قابلة لإعادة المحاولة بعد restart.
9. لا تنفذ Registry mutation قبل نجاح Recovery Gate.
10. لا توسع النطاق إلى تغييرات DLL/APOProcess/UI أو Vendor protection أو اختبارات Baseline failure injection قبل إغلاق هذا العمل.

## ملاحظات مؤكدة من المراجعة الأولية

- `EndpointBindingManager::Attach` يستدعي `EndpointRecoveryEngine::RecoverPendingOperation` قبل تنفيذ Attach. النتيجة `Failed` تمنع الاستمرار، لكن دلالة `Recovered` ومسار مواصلة Attach يحتاجان إلى قرار صريح واختبار.
- `EndpointBindingManager::Detach` يستدعي Recovery أولًا؛ عند `Recovered` يرجع Success، وعند `NoPending` يستدعي `RestoreEndpointToBaseline`.
- `EndpointRecoveryEngine::RecoverPendingOperation` يقرأ السجلات ويتحقق من endpoint uniqueness وشكل OperationId واسم المفتاح المؤقت ونوع العملية ومدى stage، لكن يجب التحقق هل هذه المعلومات تؤثر فعليًا في اختيار مسار الاستعادة.
- `RestoreEndpointToBaseline` تنفذ معظم استعادة Detach: تحميل Baseline والتحقق منها، قراءة Registry، التقاط شجرة القيم غير المملوكة، تحديد قيم الاستعادة، استدعاء `BeginRecovery(..., Detach, ...)`، تعديل Registry، استعادة ACL، التحقق النهائي، ثم `Complete`.
- لذلك فالمشكلة ليست بالضرورة أن `BeginRecovery` ينشئ سجلًا جديدًا؛ النقطة التي يجب حسمها هي أن Recovery لا تمرر حاليًا Intent الأصلي إلى مسار التنفيذ ولا تختار المسار بوضوح حسب Kind وStage.
- بعض اختبارات ACL تستخدم `SimulateAclRecovery` كنموذج اختبار مستقل ولا تستدعي Recovery production engine؛ يجب فصل تغطية النموذج عن تغطية الإنتاج.
- فشل Actions #889 شمل اختبارات `micbridge_windows_endpoint_registry_tests` و`micbridge_endpoint_operation_journal_tests`. لا يجوز الاكتفاء بتعديل FakeJournal لإسكات الفشل قبل إصلاح التصميم.

## سجل الجرد — الحالة

| ID | القسم | الحالة | المطلوب إغلاقه |
|---|---|---|---|
| I-01 | جرد Attach وDetach وكل نقاط دخول Recovery | قيد التنفيذ — مسارات C++ الرئيسية محددة، ويستكمل التحقق من المسارات الثانوية | توثيق كل call site، ترتيب الفحوصات، النتائج، وما يحدث قبل/بعد Recovery |
| I-02 | جرد EndpointRecoveryEngine | مكتمل مبدئيًا من ناحية التنفيذ؛ ربطه بمصفوفة الاختبارات ضمن I-06 | constructor، التحقق، اختيار السجل، تعدد السجلات، الأخطاء، نتائج Recovery |
| I-03 | جرد RestoreEndpointToBaseline | مكتمل مبدئيًا من ناحية التنفيذ؛ تفصيل stage transitions ضمن I-04/I-06 | تقسيمها إلى preflight، journal coordination، mutations، ACL، verification، finalize |
| I-04 | جرد Journal interface وFile implementation | مكتمل مبدئيًا؛ توجد تناقضات عقدية مسجلة أدناه | Begin/BeginRecovery/UpdateStage/LoadPendingRecords/LoadPending/Complete، atomicity وidentity |
| I-05 | جرد كل Fake/Test Journal implementations | مكتمل للجرد المباشر في clean/tests: FakeOperationJournal وFakeJournal وFakeRecoveryJournal | حصر كل implementations وتحديد أيها لا يحاكي pending records أو stages |
| I-06 | جرد اختبارات Attach/Detach/Recovery/ACL/Journal | قيد التنفيذ — حُصرت الاختبارات الرئيسية وفُحصت نتائج #889 | ربط كل اختبار بمسار إنتاج حقيقي أو نموذج منفصل وتحديد الفجوات |
| I-07 | مراجعة السلوك السابق للفصل | مكتمل لتسلسل commits من 0432626 إلى 324b5e7 | مقارنة commit السابق للفصل مع الحالي لتحديد السلوك الذي يجب الحفاظ عليه |

## مصفوفة حالات Recovery الواجب استكمالها

لا تعتبر هذه المصفوفة نهائية حتى يكتمل I-01 إلى I-07:

| العملية الأصلية | المرحلة | الحالة المطلوبة من المراجعة |
|---|---|---|
| Attach | IntentPersisted | تحديد هل حصلت أي Registry mutations، ثم اختيار مسار آمن |
| Attach | بعد mutations جزئية | استعادة Baseline الأصلية مع صون التغييرات الخارجية |
| Attach | مرحلة متقدمة/rollback جزئي | استكمال أو إعادة الاستعادة idempotently باستخدام نفس OperationId |
| Detach | IntentPersisted | استكمال Detach الأصلية دون Begin جديد |
| Detach | بعد كتابة CompositeFX أو association | إعادة المحاولة والتحقق من القيم مع الحفاظ على vendor chain |
| Detach | ACL restore جزئي | استعادة ACL الأصلية والتحقق من النتيجة قبل إكمال Journal |
| Detach | BaselineKeyRestored | تطبيق ترتيب finalize المعتمد ثم تنظيف marker اليتيم عند الحاجة |
| أي نوع | سجل مفقود/غير صالح/متعدد أو Load failure | Fail closed دون Registry mutation |
| أي نوع | فشل Registry أو Journal | إبقاء السجل الأصلي Pending وإعادة المحاولة بنفس الهوية |

## الخطة التنفيذية المقترحة — لا يبدأ التنفيذ قبل المراجعة

| ID | القسم | الحالة | شروط الإغلاق |
|---|---|---|---|
| P-01 | إكمال جرد كل مواضع Recovery وJournal وFakes والاختبارات | قيد التنفيذ | قائمة ملفات/دوال/استدعاءات كاملة مع SHAs، لا مواضع مجهولة |
| P-02 | إعداد مخطط تسلسل Attach/Detach/Recovery الحالي | لم يبدأ | مخططان واضحان يحددان كل Registry mutation وJournal transition |
| P-03 | اعتماد عقد النتائج والمسؤوليات | مكتمل — قرار معتمد وموثق أدناه | تعريف دقيق لـNoPending/Recovered/Failed، ودلالة Attach بعد Recovery |
| P-04 | اعتماد Recovery state machine حسب Kind + Stage | مكتمل — المصفوفة وقواعد الانتقال موثقة أدناه | كل مرحلة لها preconditions/actions/postconditions وفشل آمن |
| P-05 | فصل التنسيق عن تنفيذ الاستعادة | مكتمل — Actions #958: portable-core 15/15 وwindows-apo-release 16/16؛ جميع مراحل Executor من IntentPersisted حتى Complete/Marker cleanup قابلة للاستئناف | Recovery تستقبل Intent الأصلي؛ لا تبدأ Journal operation جديدة ولا تبدل OperationId؛ كل Kind/Stage ينفذ مساره الصحيح |
| P-06 | جعل Attach وDetach يستخدمان Recovery Gate | مكتمل — Actions #964 و#969 و#970 (rerun) و#971؛ startup aggregate gate، إلزام Journal في production، عدم تكرار Detach المستردة، cleanup للـorphan marker، وعدم إعادة مسح inventory بعد startup gate | لا عملية جديدة ولا Registry mutation قبل معالجة pending بنجاح |
| P-07 | تحديث File Journal وواجهته عند الحاجة | مكتمل في #949: Complete بالهوية المركبة (EndpointId+OperationId+Kind+Stage)، UpdateStage(expectedStage,nextStage)، تسلسل writers بقفل endpoint، واختبارات mismatch/restart/concurrency | الحفاظ على atomicity، التوافق المتماسك مع call sites، وعدم إسقاط pending record |
| P-08 | تحديث جميع Fake implementations | مكتمل مع تغييرات العقد في #949؛ تم تحديث Fakes المباشرة في endpoint_binding_tests وwindows_endpoint_registry_tests | Load/Begin/BeginRecovery/UpdateStage/Complete تمثل السلوك الفعلي |
| P-09 | إضافة/تحديث اختبارات الإنتاج | مكتمل — Actions #978 (`53174633743`): portable-core 15/15 وwindows-apo-release 16/16؛ تكامل Kind/Stage وJournal الدائم نجح في المسارين | Attach pending، Detach pending، كل stages، load failure، invalid/multiple records، restart/retry، same OperationId |
| P-10 | مراجعة الاختبارات القديمة وعدم إضعافها | مكتمل — تدقيق baseline `324b5e7` مقابل `fca386a`؛ لم يُحذف أي test source أو CTest target قديم، وكل مجموعات Registry/ACL/ownership غير المرتبطة بتغيير Startup بقيت مطابقة | الاختبارات القديمة محفوظة؛ تغييرات Startup موثقة كاستبدال سلوكي مقصود لا كتخفيف assertions |
| P-11 | GitHub Actions والتحقق النهائي | مكتمل — Actions #978 (`53174633743`): جميع Jobs ناجحة؛ portable-core 15/15 وwindows-apo-release 16/16، وتمت مراجعة logs | جميع Jobs ناجحة، مراجعة logs، وتسجيل run IDs والنتائج |
| P-12 | إغلاق السجل المؤقت | لم يبدأ | تحديث الحالات والأدلة والقرارات، وتوثيق commit النهائي؛ لا حذف السجل دون موافقة |

## المسؤوليات المستهدفة مبدئيًا

- **Attach/Detach:** طلبات المستخدم/المستدعي فقط، مع Recovery Gate قبل أي mutation.
- **Recovery Gate:** يمنع بدء عملية جديدة عند وجود سجل غير معالج أو تعذر قراءة Journal.
- **EndpointRecoveryEngine:** تحميل السجل والتحقق من سلامته وتحديد المسار حسب Intent الأصلي وStage، دون تنفيذ منطق Attach/Detach كامل داخله.
- **Recovery executor / restore workflow:** تنفيذ الاستعادة أو الاستكمال idempotently باستخدام السجل الأصلي وOperationId الأصلي.
- **Registry operations:** primitives محايدة لتنفيذ التغييرات والتحقق من النتائج والملكية، دون الاعتماد على كون الاستدعاء Attach عاديًا أو Recovery.
- **Journal:** مصدر durable للحقيقة عن العملية ومرحلتها؛ لا يتم Complete إلا بعد تحقق postconditions.

هذه مسؤوليات مقترحة وليست API نهائية؛ يجب تعديلها إذا كشف الجرد عن عقود قائمة يجب الحفاظ عليها.

## قرار P-03 المعتمد — عقد النتائج والمسؤوليات

هذا القسم يحسم معنى النتائج وحدود المسؤوليات قبل تغيير الـState Machine أو نقل أي كود. وهو لا يدّعي أن التنفيذ الحالي يحقق هذه الدلالات بعد؛ التنفيذ سيجري في الأقسام اللاحقة.

### عقد `RecoveryResult`

- `NoPending`: لا يُعاد إلا بعد نجاح `LoadPendingRecords` والتحقق من اكتمال وصحة الـinventory، وعدم وجود أي سجل للـendpoint المطلوب. لا تعني فشل التحميل أو غياب Journal.
- `Recovered`: يوجد سجل Pending واحد صالح للـendpoint، ونُفذ مسار الاستعادة الخاص بالـIntent الأصلي، وتحققت كل postconditions المطلوبة، وأُغلق السجل الأصلي durable. لا تعني مجرد نجاح استدعاء Restore عام.
- `Failed`: تشمل endpoint غير صالح، أو Journal pointer غير متاح في مسار إنتاج يتطلب Journal، أو فشل/نقص inventory، أو سجل تالف/مكرر/غير مدعوم، أو فشل أي precondition/mutation/verification/finalization. يجب ألا يتبعها أي Registry mutation جديد من Attach/Detach.

### دلالة النتائج على Attach وDetach

| المستدعي | NoPending | Recovered | Failed |
|---|---|---|---|
| Attach | يسمح ببدء Attach جديدة بعد تحقق بقية الشروط | تعني أن العملية القديمة أُعيدت إلى Baseline وأُغلقت؛ بعدها فقط يسمح ببدء Attach جديدة بسجل وOperationId جديدين | يوقف Attach قبل أي Registry mutation أو إنشاء Journal جديد |
| Detach | ينفذ Detach عادية واحدة بإنشاء Intent جديد | يعيد Success لأن الاستعادة المعلقة حققت طلب Detach الحالي؛ لا ينفذ Restore ثانية | يعيد الفشل ويحتفظ بالسجل الأصلي |
| Startup recovery | لا يوجد عمل لهذا endpoint | يعتبر endpoint مستعادًا؛ لا يستدعي Detach ثانية بعد استلام النتيجة | يوقف startup gate ويمنع أوامر mutation |

### قواعد حدود المسؤوليات

1. `StartupRecoveryService` مسؤول عن gate عند بدء التشغيل، ولا يحول Intent إلى endpoint IDs ثم يعيد تنفيذ Detach بصورة عمياء. يجب أن يتعامل مع Recovery service بعقد واحد يعيد النتيجة لكل سجل أصلي.
2. `EndpointBindingManager` مسؤول عن طلب Attach/Detach وعن منع العملية الجديدة حتى تنجح Recovery Gate؛ لا يقرر كيف تُستعاد مرحلة داخلية.
3. `EndpointRecoveryEngine` مسؤول عن تحميل inventory والتحقق من uniqueness وIntegrity وIntent وStage، ثم اختيار مسار recovery. لا يملك Registry mutation logic.
4. `EndpointRecoveryExecutor`/Restorer مسؤول عن تنفيذ مسار المرحلة باستخدام `EndpointOperationIntent` الأصلي و`OperationId` نفسه؛ لا يستدعي `Begin` لإنشاء عملية جديدة أثناء Recovery.
5. `IEndpointOperationJournal` مسؤول عن durable identity/stage/completion. الإكمال يجب أن يكون مرتبطًا بهوية السجل الذي تم استرداده، وليس endpoint وحده؛ إصلاح عقد `Complete` يظل ضمن P-07 بعد تصميم P-04/P-05.
6. Registry adapter ينفذ primitives محايدة، ويظل fail-closed عند تعذر إثبات هوية المفتاح/الملكية أو وجود replacement.
7. لا يُسمح لـ`journal_ == nullptr` أن يُفسر على أنه `NoPending` في مسار production mutation. يجب أن يثبت P-06/P-07 كيف يتم فرض ذلك مع الحفاظ على test seams الضرورية.

### حدود P-03 وما لم يتغير بعد

- هذا القرار يحسم semantics والمسؤوليات فقط؛ لم يتغير C++ production code أو public API في P-03.
- لا تزال مصفوفة `Kind + Stage` التفصيلية موضوع P-04، بما فيها المراحل غير المتسقة حاليًا مع تنفيذ production وعدم وجود `UpdateStage` production calls.
- تمرير Intent الأصلي إلى executor، منع `BeginRecovery` من إخفاء العملية الأصلية، وربط `Complete` بـOperationId ستنفذ في P-05/P-07 بعد اعتماد state machine.
- تحديث Fakes والاختبارات مؤجل إلى P-08/P-09؛ لا يجوز اعتبار نتائج Actions القديمة نجاحًا.

## شروط القبول النهائية

- لا توجد Recovery logic مكررة أو متداخلة بصورة غير محددة بين Attach وDetach والمحرك.
- لا يبدأ Attach/Detach جديد إذا فشلت Recovery أو تعذر إثبات سلامة السجل.
- Recovery لا تنشئ OperationId جديدًا ولا تستبدل intent الأصلي.
- الاستعادة idempotent وقابلة لإعادة المحاولة بعد restart لكل نوع ومرحلة.
- السجلات غير الصالحة أو المتعددة أو غير القابلة للقراءة تفشل مغلقًا.
- فشل أي mutation أو verification أو Journal update يبقي العملية Pending.
- لا يتم المساس ببيانات الأطراف الأخرى أو استبدال مفاتيح Registry خارج ملكية MicBridge.
- جميع اختبارات الإنتاج والاختبارات القديمة ذات الصلة تنجح دون إضعاف.
- جميع GitHub Actions المطلوبة تنجح.


## نتائج المراجعة التفصيلية — 2026-12-31

### 1) خريطة مواضع الدخول والاستدعاء

| الموضع | الملف / SHA | الدور الحالي |
|---|---|---|
| CLI bootstrap | `clean/src/app/micbridge_clean_main.cpp` — `b08bbd67295786896732974c63b94d111b6420cb` | ينشئ WindowsBindingAdapter، يأخذ EndpointOperationMutex، ثم يشغل StartupRecoveryService قبل attach/detach/uninstall |
| Startup coordinator | `clean/src/app/apo_command_service.cpp` — `a2efc51064ec5dd8cec7cc7331973671fb4790b4` | يقرأ قائمة IDs عبر LoadPending، ثم يستدعي binding.Detach لكل endpoint ويتوقف عند أول فشل |
| Startup interfaces | `clean/src/app/apo_command_service.h` — `8fba8c97ea05860e4467288f7832c0477e5666d5` | يفصل IStartupRecoveryJournal وIEndpointBinding عن StartupRecoveryService |
| Endpoint operations | `clean/src/device/endpoint_binding_manager.cpp` — `779f128d29591dac8a80e8dcd57a14c4711cc4b7` | Attach وDetach يستدعيان EndpointRecoveryEngine قبل مسار العملية الاعتيادي |
| Recovery coordinator | الملف نفسه | EndpointRecoveryEngine يتحقق من السجل ثم يفوض دائمًا إلى RestoreEndpointToBaseline |
| Restore executor | الملف نفسه | RestoreEndpointToBaseline يحتوي preflight، snapshot، mutations، ACL restore، postcondition checks، وJournal.Complete |
| Production journal | `clean/src/platform/windows/endpoint_operation_journal.cpp` — `35b2fabb1b35d15b85337a27efa3cfe2f032c430` | MBJNL002 v2، enumeration، typed begin/recovery، monotonic stage update، completion |
| Production Registry adapter | `clean/src/platform/windows/windows_endpoint_registry.cpp` — `ee4afb25597559aa8a9adb37470d8fddcfc62c39` | يستخدم Intent في Attach validation ويطبق عمليات الملكية/المقابض؛ لا يستدعي Recovery ولا يحدّث Journal stages |
| Build wiring | `clean/CMakeLists.txt` — `7abc67952b34a6acbfa3c2d9a813c2cb0fa35263` | endpoint_binding_manager.cpp جزء من micbridge_core؛ لا يوجد ملف/target مستقل لـRecovery حاليًا |
| CLI binding adapter | `clean/src/app/micbridge_clean_main.cpp` | WindowsBindingAdapter يربط FileEndpointBaselineStore وFileEndpointOperationJournal وWindowsEndpointRegistry وEndpointBindingManager |
| Uninstall | `clean/src/app/apo_command_service.cpp` | يمر على endpoints التي تحتوي MicBridge CLSID ويستدعي binding.Detach لكل endpoint؛ ثم يتحقق من خلو القائمة قبل COM unregister |

### 2) التسلسل الحالي كما ينفذ فعليًا

**Startup / CLI**
1. إنشاء EndpointOperationMutex والحصول عليه قبل أي عملية.
2. حل مسار البرنامج وProgramData.
3. إنشاء WindowsBindingAdapter، الذي يملك Journal وBaselineStore وRegistry وBindingManager.
4. StartupRecoveryService يستدعي LoadPending على journal.
5. LoadPending يحول LoadPendingRecords إلى endpoint IDs فقط؛ لا ينقل Intent/Kind/Stage إلى StartupRecoveryService.
6. لكل ID، يستدعي binding.Detach.
7. Detach يستدعي EndpointRecoveryEngine مرة أخرى؛ إذا أعاد Recovered يرجع Success، وإذا NoPending ينفذ restore جديدًا، وإذا Failed يوقف العملية.
8. بعد startup recovery الناجحة فقط ينفذ CLI attach/detach/uninstall.

**Attach**
1. يتحقق من endpoint ID.
2. يستدعي RecoveryEngine.
3. Failed يوقف Attach؛ NoPending وRecovered يسمحان بمتابعة Attach.
4. يتحقق من نشاط endpoint، يحمل baseline أو يلتقطه ويحفظه مرة واحدة.
5. يقرأ Association وCompositeFX ويبني التغييرات.
6. يعيد التحقق من نشاط endpoint.
7. Journal.Begin(Attach) يثبت IntentPersisted.
8. PrepareAttachSecurity ثم كتابة Association وCompositeFX والتحقق من readback.
9. RestoreAttachSecurity.
10. Journal.Complete.

**Detach بدون Pending**
1. Detach يستدعي RecoveryEngine؛ NoPending.
2. RestoreEndpointToBaseline يحمل baseline ويتحقق من الأنواع وfx_values_captured وACL target.
3. ينفذ read-only security preflight ويقرأ القيم الحالية ويلتقط الشجرة الحية غير المملوكة.
4. يحسب Association وCompositeFX المراد استعادتهما مع الحفاظ على التغييرات الخارجية.
5. BeginRecovery(Detach) ينشئ Intent جديدًا أو يستأنف سجلًا متوافقًا.
6. يكتب/يحذف CompositeFX ثم يستعيد Association عند تحقق شرط الملكية/المطابقة.
7. ينظف FxProperties فقط إذا baseline تقول إنه لم يكن موجودًا، ويجب أن يكون فارغًا.
8. يستعيد Parent ACL ثم FxProperties ACL إذا كانت موجودة أصلًا.
9. يتحقق من القيم ومن الشجرة غير المملوكة ومن حالة وجود FxProperties.
10. Complete.

**Recovery مع Pending**
1. LoadPendingRecords يقرأ كل سجلات .mbtxn؛ فشل أي سجل تالف يفشل العملية كلها.
2. RecoveryEngine يبحث عن سجل endpoint ويمنع وجود سجلين مطابقين.
3. يتحقق من OperationId length، اسم temp key، kind، ومدى stage.
4. لا يمرر intent المطابق إلى RestoreEndpointToBaseline؛ يستدعيها باستخدام endpoint فقط.
5. RestoreEndpointToBaseline ينفذ نفس مسار Detach العام ويستدعي BeginRecovery(Detach).
6. File journal يسمح لـBeginRecovery(Detach) باستئناف Pending Attach دون تغيير السجل الأصلي، لكن executor لا يعرف أصل العملية أو مرحلتها.
7. إذا نجحت الاستعادة، Complete؛ إذا فشلت يبقى السجل.

### 3) Journal contract والنتائج

- `JournalDiskRecord` هو MBJNL002 v2 بحجم 342 byte ويتضمن endpoint وoperation GUID وkind وstage وtemporary key name وCRC32.
- `WriteRecordAtomic`: ينشئ ملف temp فريدًا، يكتب السجل، FlushFileBuffers، ثم MoveFileEx مع WRITE_THROUGH؛ flush لمجلد الأب best-effort.
- `UpdateStage`: يتحقق من endpoint وOperationId ويمنع الرجوع للخلف، لكنه لا يفرض انتقالات مسموحة محددة؛ يكتب record ذريًا.
- `LoadPendingRecords`: يقرأ جميع ملفات .mbtxn ويرفض inventory كاملًا عند أي سجل تالف.
- `BeginRecovery`: يقبل Detach فقط؛ يمكنه استئناف سجل Attach موجود، ويعيد السجل الأصلي دون تحويل Kind.
- `Complete`: يتحقق من endpoint فقط ثم يحذف مسار الملف. لا يستقبل OperationId ولا يتحقق من العملية التي تمت قراءتها عند الحذف؛ يلزم حسم identity/TOCTOU قبل اعتماد العقد النهائي.
- الواجهة الافتراضية `LoadPendingRecords` ترجع false fail-closed. هذا آمن للإنتاج لكنه يجعل أي Fake لم يطبقها يفشل Recovery قبل بلوغ registry logic.
- overload القديم `Begin(endpoint)` يكتب Kind=Unspecified عند FileEndpointOperationJournal، بينما RecoveryEngine يقبل Attach/Detach فقط. لا يظهر استخدامه في مسار الإنتاج الحالي، لكن عقد التوافق يحتاج توضيحًا.
- ParseRecord يقبل legacy V1 ويعيد intent بلا OperationId/Kind، بينما RecoveryEngine يرفضه بسبب شرط OperationId length 38. تعليق ReadJournal الذي يقول إن V1 قابل للقراءة لاستعادة Detach محافظة لا يطابق سلوك RecoveryEngine الحالي.

### 4) تناقضات وفجوات عالية الأهمية

1. **Intent الأصلي غير مستخدم في التنفيذ:** RecoveryEngine يختار السجل لكنه لا يمرره إلى RestoreEndpointToBaseline؛ بالتالي Kind وStage لا يغيران مسار التنفيذ.
2. **Stage لا يتقدم في الإنتاج:** لم نجد أي استدعاء إنتاجي لـUpdateStage. الاستدعاءات الموجودة ضمن اختبارات Journal فقط. Production Journal يبقى عمليًا عند IntentPersisted حتى Complete.
3. **تعريف BaselineKeyRestored متناقض:** تعليق enum يقول إن marker تمت إزالته، بينما TestBaselineFinalizeOrderSurvivesRestartBeforeOrphanMarkerCleanup يثبت هذه المرحلة والـmarker ما زال موجودًا، ثم يكمل Journal وبعد ذلك ينظف marker اليتيم. يجب تصحيح المعنى إلى أن Baseline منشور ومتحقق منه والـmarker لا يزال موجودًا.
4. **FakeJournal في windows_endpoint_registry_tests غير مكتمل:** لا يطبق LoadPendingRecords ولا BeginRecovery ولا UpdateStage؛ لذلك RecoveryEngine يفشل مغلقًا مباشرة قبل تنفيذ اختبارات Registry المقصودة. في #889 ظهرت 38 assertion failures في هذا الملف، وتشمل اختبارات replacement/marker/Attach security.
5. **FakeOperationJournal في endpoint_binding_tests لا يحاكي BeginRecovery الحقيقي:** يطبق LoadPendingRecords، لكن BeginRecovery الافتراضي يستدعي Begin(Detach) الذي يعيد بناء/استبدال سجل الاختبار بدل الحفاظ على Attach intent الأصلي كما يفعل File journal. لا يجوز اعتماد اختبار restart/recovery منه قبل إصلاح المحاكاة.
6. **ACL simulated tests ليست production integration:** SimulateAclRecovery يطبق ACL في FaultInjectedAclStore مستقل ثم يكمل Journal؛ لا يستدعي WindowsEndpointRegistry أو EndpointRecoveryEngine أو RestoreEndpointToBaseline.
7. **Legacy V1 mismatch:** parser يقبل السجل لكن RecoveryEngine يرفضه؛ إما توثيق رفضه صراحةً أو تنفيذ recovery path متوافق بعد قرار واضح. لا نخلط هذا مع Baseline MBEPB001–005.
8. **Complete identity:** Complete(endpoint) لا يثبت OperationId/Kind/Stage المتوقعة، ولا يحمي قراءة السجل وحذفه من استبدال الملف بين المرحلتين. يلزم قرار تصميمي واختبار replacement خاص بملف Journal.
9. **Startup coordinator تكرار orchestration:** StartupRecoveryService يحول السجلات إلى IDs ثم يستدعي Detach، الذي يعيد تحميل كامل inventory عبر RecoveryEngine. نحتاج تحديد هل تبقى StartupRecoveryService كـgate أعلى أم يندمج orchestration في Recovery service واحدة.
10. **No journal behavior:** RecoveryEngine يرجع NoPending عندما journal_ == nullptr؛ ينبغي تحديد أن null journal مسموح فقط في test/non-mutating paths أم يجب fail closed قبل mutations.

### 5) كل Journal/Test doubles التي عثرنا عليها

| النوع | الملف | الملاحظة |
|---|---|---|
| FileEndpointOperationJournal | `clean/src/platform/windows/endpoint_operation_journal.cpp` | production implementation |
| FakeOperationJournal | `clean/tests/endpoint_binding_tests.cpp` | pending records موجودة؛ BeginRecovery الافتراضي لا يحافظ على original intent |
| FakeJournal | `clean/tests/windows_endpoint_registry_tests.cpp` | لا يطبق LoadPendingRecords؛ يتسبب في fail-closed قبل اختبارات registry |
| FakeRecoveryJournal | `clean/tests/apo_command_service_tests.cpp` | fake مختلف لـIStartupRecoveryJournal، وليس IEndpointOperationJournal |
| CrashRegistry / CrashBaselineStore | `clean/tests/endpoint_operation_journal_tests.cpp` | fakes للـRegistry/Baseline؛ الاختبارات تستخدم FileEndpointOperationJournal الحقيقي |

### 6) الاختبارات الموجودة وفجواتها

- `endpoint_binding_tests.cpp`: اختبارات Attach/Detach، vendor chain، association conflicts، inactive endpoints، process restart، retry، ACL restore، nested unowned values، missing FxProperties، وفشل security restore.
- `endpoint_operation_journal_tests.cpp`: interrupted Attach، failed recovery retry، detach rollback/retry، interrupted detach، نماذج ACL simulated، baseline finalize ordering، OperationId/atomic stage update، truncated journal fail-closed.
- `windows_endpoint_registry_tests.cpp`: replacement key/Class/marker tampering، ownership lifecycle، retained handles، security override failure/recovery. لكن FakeJournal الحالي يمنع الوصول إلى هذه المسارات.
- `apo_command_service_tests.cpp`: startup recovery loop، empty journal، journal load failure، stop on first detach failure، Attach/Detach/Uninstall orchestration.
- `windows_registry_ownership_transaction_tests.cpp`: Registry ownership وreplacement وmarker cleanup؛ ليس بديلًا عن اختبار Recovery orchestration.
- CMake يسجل endpoint binding وendpoint journal وwindows endpoint registry وownership transaction tests كاختبارات منفصلة.

### 7) المسار الموازي القديم في PowerShell

- توجد modules: `endpoint_detach_executor.psm1`, `endpoint_detach_journal.psm1`, `endpoint_detach_plan.psm1`, `endpoint_registry_rollback.psm1`.
- لها journal مستقل JSON مع .previous fallback، lock file، per-step Pending/Running/Completed، dependency plan، وsnapshot محفوظ.
- الاختبارات `Test-CleanEndpointDetach.ps1`, `Test-CleanEndpointDetachCrashRecovery.ps1`, `Test-CleanEndpointDetachExecutor.ps1`, `Test-CleanEndpointDetachJournalFallback.ps1` تختبر هذا المسار.
- هذه modules ليست ضمن مصادر CMake الخاصة بـMicBridgeClean ولا ضمن مسار WindowsBindingAdapter الحالي؛ لذلك تسجل كمسار legacy/test-only منفصل حتى يثبت وجود caller production آخر. لا تدمج في C++ Recovery Engine تلقائيًا.

### 8) Actions #889 — دليل فشل حالي

- Commit tested: `324b5e7d69fc5f918f45188c43443f292d721a04`.
- Run ID: `53022363366`, run #889, conclusion: failure.
- `windows-apo-release` job ID `164178421361`: build succeeded; CTest failed in `micbridge_windows_endpoint_registry_tests` (38 failures) and `micbridge_endpoint_operation_journal_tests` (one failure).
- `portable-core` job ID `164178421734`: legacy regression checks and clean build succeeded; CTest failed in the same two test executables.
- The Windows endpoint registry failures align with FakeJournal not implementing LoadPendingRecords: the default interface method returns false, so RecoveryEngine stops before the registry behavior those tests intend to verify. This is a test-double contract defect, not evidence that registry ownership assertions should be weakened.
- The remaining journal test failure is `TestFailedRecoveryKeepsJournalForRetry` ("recovery reports a temporary registry restore failure"). Its exact production-path cause remains unresolved and must be debugged independently after the architecture and test doubles are corrected; do not attribute it to FakeJournal.
- All other registered CTest cases in these two jobs passed. Do not mark P-11 complete until a later full successful Actions run.

### 9) Commit history / extraction review

- `5e65cb4`: introduced LoadPendingRecords as pure virtual.
- `6651923`: updated FakeOperationJournal with pending record inventory.
- `f960a76`: changed LoadPendingRecords to default fail-closed false for compatibility with existing adapters.
- `624fc1b`: extracted RestoreEndpointToBaseline and added EndpointRecoveryEngine logic.
- `83eeb30`: declared EndpointRecoveryEngine in the public device header.
- `c64ddbf`: wired RecoveryEngine before Attach.
- `324b5e7`: added forward declaration to resolve definition ordering.
- Compare from `0432626` to current worklog commit showed nine commits ahead, no commits behind; code changes in this extraction window affected endpoint_binding_manager.cpp/.h, endpoint_operation_journal.h, and endpoint_binding_tests.cpp, besides this worklog.
- The extraction is structural only so far: engine and restore executor still live in endpoint_binding_manager.cpp; CMake has no independent recovery source yet.


## مصفوفة Recovery النهائية المقترحة — للمراجعة والاعتماد

> هذه المصفوفة تصف السلوك المستهدف، وليست وصفًا لما يفعله الإنتاج الآن. لا يبدأ التنفيذ حتى يعتمد المستخدم هذه الحدود. كل الحالات تستخدم نفس OperationId والسجل الأصلي، ولا تنشئ Begin جديدًا أثناء Recovery.

| العملية الأصلية | Stage المسجل | فحص ما قبل التنفيذ | الإجراء المستهدف | شرط إكمال المرحلة / Journal |
|---|---|---|---|---|
| Attach | IntentPersisted | إثبات سلامة السجل وBaseline وغياب سجل آخر للـendpoint | استعادة الحالة الأصلية بشكل محافظ؛ إزالة آثار Attach التي ما زالت مملوكة لـMicBridge فقط، مع صون تغييرات الأطراف الأخرى | لا Complete إلا بعد تحقق قيم Association/CompositeFX وACL وحالة FxProperties |
| Attach | TemporaryKeyCreated | إثبات هوية المؤقت من OperationId + Class/Marker، وعدم استهداف FxProperties بديل | استكمال بناء مفتاح Baseline المؤقت أو تنظيف المؤقت المملوك ثم إعادة البناء بأمان | لا نشر قبل اكتمال القيم الخام وClass وACL والتحقق منها |
| Attach | TemporaryKeyValidated | إعادة التحقق من المؤقت ومحتواه وملكيته، وفحص أن FxProperties الهدف غير مستبدل | نشر المفتاح ذريًا إذا كان الهدف يسمح بذلك؛ إذا ظهر مفتاح خارجي، توقف دون استبداله | بعد النشر والتحقق، سجل TemporaryKeyPublished ذريًا |
| Attach | TemporaryKeyPublished | فتح المفتاح المنشور والتحقق من Class والقيم والـACL والهوية | استكمال استعادة بقية baseline values/security والتحقق من عدم تغيير غير المملوك | سجل BaselineKeyRestored فقط بعد تحقق الحالة كاملة |
| Attach | BaselineKeyRestored | التحقق من أن baseline منشور، والـmarker المؤقت ما زال مرتبطًا بالعملية | إكمال Journal أولًا، ثم تنظيف marker اليتيم وحده بعد إثبات ملكيته | Complete/Finalize durable قبل marker cleanup؛ لا لمس لـFxProperties بعد Complete |
| Detach | IntentPersisted | فحص Baseline والسجل وحالة Registry الحية | بدء استعادة Detach من baseline، مع إزالة MicBridge فقط والمحافظة على vendor chain والـassociation الخارجي | تحقق كامل قبل الانتقال |
| Detach | TemporaryKeyCreated | إثبات المؤقت والـmarker وارتباطهما بالـOperationId | استكمال بناء مفتاح FxProperties الأصلي أو تنظيف مؤقت مملوك بأمان وإعادة بنائه | لا تكتب فوق أي مفتاح خارجي |
| Detach | TemporaryKeyValidated | التحقق من كل القيم/الأنواع/raw bytes وClass وACL في المؤقت | نشر المؤقت إلى FxProperties ذريًا إذا ظل الهدف غير موجود وبلا منافس | سجل TemporaryKeyPublished بعد التحقق من المفتاح المنشور |
| Detach | TemporaryKeyPublished | تحقق مستقل من المفتاح المنشور والقيم والأمان | استكمال بقية استعادة baseline والتحقق من الشجرة الحية غير المملوكة | لا انتقال قبل تحقق كل postconditions |
| Detach | BaselineKeyRestored | Baseline منشور ومتحقق، marker المؤقت باقٍ | إكمال Journal durable أولًا، ثم إزالة marker اليتيم فقط | هذا هو ترتيب الإغلاق المعتمد سابقًا |
| أي نوع | Journal غير قابل للقراءة/CRC غير صحيح/سجل متعدد لنفس Endpoint | لا يمكن إثبات Intent فريد | رفض Recovery دون أي Registry mutation | تبقى السجلات كما هي ويبلغ فشل |
| أي نوع | فشل Registry/ACL/verification/Journal write | تحديد آخر سجل durable صالح | إيقاف العملية والاحتفاظ بالسجل والـmarker/المؤقت اللازم للاسترداد | إعادة المحاولة لاحقًا بنفس OperationId |
| أي نوع | سجل MBJNL V1 بلا OperationId | لا توجد هوية عملية قابلة للتحقق | Fail closed دون Registry mutation؛ لا توليد OperationId بديل | معالجة يدوية/قرار migration منفصل، وليس تحويلًا ضمنيًا |

### تفسير المراحل المقترح

- `IntentPersisted`: سجل العملية الأصلي durable قبل أي Registry mutation.
- `TemporaryKeyCreated`: تم إنشاء مفتاح الاستعادة المؤقت المرتبط بالـOperationId، ولم يثبت اكتمال محتواه بعد.
- `TemporaryKeyValidated`: اكتملت كتابة baseline في المؤقت، وتم التحقق من class/marker والقيم الخام/ACL.
- `TemporaryKeyPublished`: تم نشر المفتاح المؤقت إلى اسم FxProperties المستهدف والتحقق من هوية المفتاح المنشور.
- `BaselineKeyRestored`: اكتملت استعادة baseline والتحقق من القيم وACL والحالة النهائية؛ marker المؤقت لا يزال موجودًا إلى أن يكتمل Journal.
- التعليق الحالي في enum الذي يقول إن marker أزيل في BaselineKeyRestored غير صحيح وفق ترتيب crash-recovery المعتمد؛ يجب تصحيحه ضمن تغيير مستقل ومتناسق.

### قاعدة توجيه Kind وStage

- `Kind` يحدد سبب العملية الأصلية: Attach غير مكتمل يعني rollback إلى baseline؛ Detach غير مكتمل يعني استكمال restore إلى baseline.
- `Stage` يحدد أي آثار استعادة مؤقتة قد تكون موجودة وما إذا كان يجب إنشاؤها أو التحقق منها أو نشرها أو إنهاء Journal.
- في كلا النوعين، النتيجة النهائية هي baseline الأصلية، لكن يجب ألا يساوي ذلك تجاهل Kind/Stage: كل زوج (Kind, Stage) يحدد preconditions وفحوص الملكية وخطوة الاستكمال.
- لا يستنتج Recovery نجاحًا من مجرد وصول Registry إلى شكل يبدو صحيحًا؛ يلزم تطابق هوية المفتاح والـOperationId وpostconditions وسجل Journal.

## تصميم الفصل النهائي المقترح — بانتظار موافقة المستخدم

### المسؤوليات والحدود

1. **EndpointBindingManager**
   - يبقى facade لطلبات Attach وDetach.
   - لا يقرأ ملفات Journal ولا يفسر Stage.
   - يطلب Recovery Gate للـendpoint قبل بدء أي عملية جديدة.
   - بعد NoPending فقط يبدأ Attach/Detach جديدة.
   - إذا استردت Recovery عملية Detach قائمة، يعيد Detach نتيجة نجاح؛ أما Attach فيجب أن يقرر صراحةً هل يواصل Attach جديدًا بعد استعادة Attach السابقة إلى baseline. المقترح: نعم، لكن عبر عملية Attach جديدة بعد إغلاق السجل القديم، مع baseline نفسها غير المستبدلة.

2. **EndpointRecoveryService (الوحدة المستقلة الجديدة)**
   - واجهة مقترحة: `RecoverEndpoint(endpoint_id)` و`RecoverAllPending()`.
   - يقرأ inventory مرة واحدة، ويتحقق من سلامته وتفرّد السجل لكل endpoint.
   - يختار مسار الاسترداد وفق Kind + Stage.
   - لا ينشئ OperationId ولا يستبدل Intent ولا ينفذ Attach عاديًا.
   - يعيد نتيجة واضحة: NoPending / RecoveredAttachRollback / RecoveredDetach / Failed مع سبب داخلي قابل للتشخيص.

3. **EndpointRecoveryExecutor**
   - ينفذ خطوات الاستعادة الفعلية باستخدام intent الأصلي.
   - يطبق state machine أعلاه؛ يحدث Journal بعد كل حد durable.
   - لا يستدعي EndpointBindingManager ولا يمر عبر Detach العام الذي ينشئ BeginRecovery ضمنيًا.
   - يستدعي Registry primitives المحايدة فقط.

4. **EndpointBaselineRestorer**
   - يحمل baseline immutable ويتحقق من سلامتها.
   - يطبق restore logic المشترك: values، FxProperties temporary publication، ACL، unowned tree checks، final verification.
   - يأخذ operation intent صراحةً كي يربط temporary key وJournal transitions بالـOperationId نفسه.
   - لا يملك قرار startup orchestration أو نوع الأمر.

5. **EndpointOperationJournal**
   - يبقى durable source of truth.
   - API المقترحة:
     - `LoadPendingRecords(out records)`
     - `Begin(endpoint, kind, out intent)`
     - `UpdateStage(endpoint, operationId, expectedStage, nextStage)`
     - `Complete(endpoint, operationId, expectedKind, expectedStage)`
     - `BeginRecovery` يلغى من executor بعد نقل استئناف السجل إلى API لا تنشئ intent جديدًا؛ أو يبقى كـvalidated resume operation صريح لا يغيّر أي حقل.
   - Complete يجب أن يتحقق من OperationId وKind/Stage على نفس الملف/هوية الملف قبل الحذف، مع حماية من الاستبدال بين القراءة والحذف. لا يكفي endpoint وحده.
   - الانتقالات تكون allowlist صريحة وليست مجرد منع الرجوع للخلف.
   - لا حذف سجل pending عند فشل كتابة أو تحقق؛ atomic publish يحافظ على آخر سجل سليم.

6. **StartupRecoveryService**
   - يصبح orchestration رفيعًا: ينادي RecoverAllPending مرة واحدة قبل CLI action.
   - لا يحول intent إلى endpoint IDs ثم يعيد استدعاء Detach؛ هذا يسبب تحميل inventory وتنفيذ recovery مرتين.
   - يوقف startup عند أي Failed/invalid record.
   - لا ينفذ Registry operations مباشرة.

7. **WindowsEndpointRegistry**
   - يبقى طبقة Registry primitives: retained handles، ownership/Class/Marker validation، create/rename/delete guarded، values/security read/write.
   - لا يقرر Attach مقابل Detach ولا يقرأ Journal.
   - كل mutation يستهدف handle/key identity التي تم التحقق منها، لا إعادة فتح اسم قد يشير إلى replacement.

### مخطط التدفق المستهدف

```text
CLI startup
  -> acquire EndpointOperationMutex
  -> StartupRecoveryService.RecoverAllPending
       -> Journal.LoadPendingRecords (complete validated inventory)
       -> for each unique endpoint:
            -> RecoveryService.RecoverEndpoint(intent)
                 -> validate immutable Baseline
                 -> select (Kind, Stage) recovery path
                 -> RecoveryExecutor
                      -> Registry primitives + ownership checks
                      -> Journal.UpdateStage after each durable boundary
                      -> verify full postconditions
                      -> Journal.Complete(endpoint, OperationId, Kind, Stage)
                      -> orphan marker cleanup only after durable completion
  -> if all recovered: execute requested CLI action
  -> otherwise: stop; preserve pending journal

Attach/Detach request
  -> EndpointBindingManager facade
  -> Recovery Gate for endpoint
       -> Failed: stop
       -> Recovered:
            Attach: begin a new Attach only after old intent is completed
            Detach: return Success (requested end state achieved)
       -> NoPending: execute requested operation
  -> Begin new typed intent before first Registry mutation
  -> operation-specific executor
  -> verified completion
```

### قرارات API/compatibility التي يجب حسمها قبل أول commit إنتاجي

- فصل recovery headers/sources في `clean/src/device/recovery/` أو `clean/src/device/endpoint_recovery_*.{h,cpp}` مع إضافة CMake source؛ الأسماء النهائية بعد فحص conventions.
- هل يحتفظ `EndpointRecoveryEngine` بالاسم الحالي كواجهة facade مؤقتة أم يستبدل بـ`EndpointRecoveryService`.
- تغيير `Complete(endpoint)` إلى completion keyed by OperationId؛ تحديث كل fakes/call sites في commit متماسك واحد.
- هل يدعم MBJNL V1 recovery أم يرفضه رسميًا؛ المقترح fail-closed لأنه لا يحتوي OperationId يمكن إثباته، ولا نولد identity جديدة.
- معنى `journal == nullptr`: المقترح لا يسمح به في أي production mutating path؛ test doubles يجب أن تقدم journal صريحًا أو تستخدم fixture غير منتجة لا تنفذ mutations.
- لا نضيف stage transitions قبل أن يحدد executor بالضبط أي Registry primitive ينتج كل durable boundary؛ لا نسجل مرحلة قبل اكتمالها والتحقق منها.
- إصلاح FakeJournal وFakeOperationJournal ليحاكيا typed Begin/BeginRecovery/Load/Update/Complete، مع tests خاصة بالـreplacement والـOperationId.
- التحقيق في فشل TestFailedRecoveryKeepsJournalForRetry مستقلًا، وعدم افتراض أنه سيختفي بإصلاح FakeJournal.

### ترتيب التنفيذ المقترح بعد الموافقة

| ID | القسم | العمل | شرط الإغلاق |
|---|---|---|---|
| P-02 | مخططات التدفق والمصفوفة | اعتماد هذا القسم وتثبيت دلالات Kind/Stage | موافقة المستخدم على المصفوفة |
| P-03 | العقود والنتائج | تعريف RecoveryResult وأسباب الفشل وواجهة journal keyed identity | مراجعة call sites وFakes قبل تعديل API |
| P-04 | State machine | تنفيذ pure transition planner واختبار كل Kind/Stage/invalid input دون Registry mutation | اختبارات انتقال كاملة |
| P-05 | فصل executor/restorer | نقل restore logic دون تغيير السلوك أولًا، ثم تمرير intent | build/tests خضراء مع عدم اختلاف السلوك |
| P-06 | Recovery Gate | توحيد startup/per-endpoint orchestration وإزالة تكرار scan/detach | tests تثبت عدم بدء عملية جديدة عند pending |
| P-07 | Journal | تحديث stage transitions وComplete identity/atomicity | crash/replacement tests |
| P-08 | Fakes | تحديث كل test doubles إلى العقد النهائي | لا fail-closed غير مقصود ولا Fake ناقص |
| P-09 | Integration tests | تغطية كل زوج Kind/Stage، restart/retry، corrupt/multiple, replacement | جميع الحالات مثبتة |
| P-10 | Regression | الحفاظ على كل اختبارات registry/ACL/vendor chain | لا اختبار محذوف أو assertion مخفف |
| P-11 | Actions | تشغيل كل workflows ومراجعة جميع jobs/logs | نجاح كامل موثق |
| P-12 | إغلاق السجل | تحديث statuses والـcommits والأدلة | إغلاق بعد نجاح كامل فقط |


## قرار P-04 — Recovery State Machine حسب Kind + Stage

**النطاق:** اعتماد آلة حالات نقية تحدد مسار الاستعادة من الزوج `(EndpointOperationKind, EndpointOperationStage)`. هذا القسم يثبت القرار والسلوك المطلوب؛ لا ينفذ Registry mutations ولا يضيف stage transitions إلى الإنتاج. تنفيذ planner وربطه بالـexecutor يأتي ضمن P-05/P-07 حتى لا نسجل مراحل لا تقابل حدودًا durable موجودة فعليًا.

### قواعد عامة

1. لا يُسمح بأي Registry mutation قبل نجاح قراءة inventory كاملًا والتحقق من CRC/format ووجود سجل واحد فقط للـendpoint وصحة EndpointId وOperationId وTemporaryKeyName وKind وStage.
2. `Unspecified` وأي قيمة enum غير معروفة وMBJNL V1 الذي لا يحمل OperationId canonical تُرفض fail-closed. لا تُنشأ هوية بديلة ولا يُعاد تفسيرها كـAttach أو Detach.
3. كل مسار يستخدم Intent الأصلي وOperationId الأصلي؛ Recovery لا تستدعي Begin ولا BeginRecovery لإنشاء عملية جديدة.
4. لا تتقدم Stage إلا بعد اكتمال الأثر المقابل والتحقق منه. فشل تحديث Journal يبقي آخر Stage durable صالحًا، ويوقف أي خطوة تعتمد على المرحلة الجديدة.
5. `BaselineKeyRestored` تعني أن مفتاح Baseline منشور ومتحقق منه، وأن ownership marker المؤقت ما زال موجودًا؛ لا تعني إزالة marker. ترتيب الإغلاق: Complete/Finalize durable أولًا، ثم تنظيف marker اليتيم وحده بعد التحقق من ملكيته.
6. إذا لم يمكن إثبات هوية المفتاح المؤقت أو المفتاح المنشور أو ظهرت replacement، تتوقف العملية دون استبدال/حذف المفتاح الخارجي، ويبقى Journal pending.
7. لا يعاد إنشاء Vendor descendants ولا يعاد نسخ شجرة قديمة فوق تغييرات خارجية. تظل حماية الشجرة الحية وفحوص unowned values شرطًا لكل مسار.

### جدول المسارات

| Kind | Stage | Preconditions | Action | Postconditions / next durable stage |
|---|---|---|---|---|
| Attach | IntentPersisted | Baseline immutable صالح؛ inventory فريد؛ لا يوجد أثر مؤقت متعارض | Roll back آثار Attach إلى Baseline مع الحفاظ على أي تغييرات خارجية غير مملوكة | تحقق القيم وACL وحالة FxProperties؛ إذا تطلبت استعادة FxProperties المؤقتة يبدأ TemporaryKeyCreated |
| Attach | TemporaryKeyCreated | المؤقت موجود أو غيابه قابل للتفسير من crash point؛ Class/Marker/OperationId متطابقة | استئناف بناء المؤقت أو إعادة بنائه فقط إذا ثبتت ملكيته؛ نسخ قيم Baseline الخام وClass وACL | لا نشر قبل التحقق الكامل؛ ثم TemporaryKeyValidated |
| Attach | TemporaryKeyValidated | كل قيم Baseline وأنواعها وraw bytes وClass وACL مطابقة؛ المؤقت مملوك للعملية | فحص أن FxProperties target ما زال غير موجود/هو الهدف المتوقع، ثم Registry rename ذري للمؤقت | التحقق من المفتاح المنشور؛ ثم TemporaryKeyPublished |
| Attach | TemporaryKeyPublished | المفتاح المنشور يطابق الهوية والمحتوى وACL؛ لا replacement | استكمال rollback لبقية آثار Attach، وفحص الشجرة غير المملوكة | Baseline كامل متحقق؛ ثم BaselineKeyRestored |
| Attach | BaselineKeyRestored | Baseline المنشور والقيم/ACL متحققة؛ marker لا يزال يثبت العملية | Finalize سجل Attach الأصلي durable، ثم تنظيف marker اليتيم وحده | Journal غير pending؛ النتيجة Recovered، وبعدها يمكن لطلب Attach الحالي إنشاء Intent جديد |
| Detach | IntentPersisted | Baseline immutable صالح؛ inventory فريد؛ snapshot حي صالح | تنفيذ Detach الأصلي: إزالة MicBridge فقط، استعادة القيم الأصلية، صون Vendor/association الخارجي | تحقق القيم وACL وحالة FxProperties؛ إذا احتاجت استعادة المفتاح المؤقت يبدأ TemporaryKeyCreated |
| Detach | TemporaryKeyCreated | شروط هوية المؤقت نفسها في Attach | استئناف/إعادة بناء المؤقت من Baseline الأصلي دون لمس target خارجي | اكتمال نسخ القيم الخام وClass وACL ثم TemporaryKeyValidated |
| Detach | TemporaryKeyValidated | تطابق محتوى المؤقت وملكيته بالكامل | نشر المؤقت ذريًا إلى FxProperties بعد التحقق من عدم وجود منافس | تحقق المفتاح المنشور ثم TemporaryKeyPublished |
| Detach | TemporaryKeyPublished | المفتاح المنشور سليم ومملوك لمسار الاستعادة | استكمال استعادة Association/CompositeFX وACL والتحقق من الشجرة الحية غير المملوكة | كل Baseline postconditions متحققة ثم BaselineKeyRestored |
| Detach | BaselineKeyRestored | Baseline منشور ومتحقق والـmarker باقٍ | إكمال Journal الأصلي durable ثم تنظيف marker اليتيم فقط | النتيجة Recovered؛ طلب Detach الحالي يرجع Success دون استعادة ثانية |
| أي Kind | Stage غير معروف أو Kind غير مدعوم أو inventory غير موثوق | لا يوجد intent قابل للإثبات | رفض فوري دون Registry access/mutation | Failed؛ الاحتفاظ بكل السجلات والآثار |
| أي Kind | أي Stage مع فشل Registry/ACL/verification/Journal | آخر durable stage معروف فقط | إيقاف التنفيذ؛ لا تخمين ولا rollback غير موثق ولا حذف journal/temp key | Failed؛ retry بنفس OperationId بعد restart |

### انتقالات Stage المسموح بها

- `IntentPersisted -> TemporaryKeyCreated`: فقط بعد إنشاء المؤقت وربط ownership marker/Key Class بالعملية وتثبيت intent الذي يتيح Recovery تفسيره.
- `TemporaryKeyCreated -> TemporaryKeyValidated`: فقط بعد اكتمال القيم الخام وClass وACL والتحقق منها.
- `TemporaryKeyValidated -> TemporaryKeyPublished`: فقط بعد rename ذري ناجح والتحقق من الهوية والمحتوى عند الاسم النهائي.
- `TemporaryKeyPublished -> BaselineKeyRestored`: فقط بعد استكمال كل استعادة القيم والأمان والتحقق من الشجرة والحالة النهائية.
- `BaselineKeyRestored -> Complete`: ليست Stage جديدة؛ هي إغلاق durable للسجل الأصلي، ثم orphan-marker cleanup.
- لا يسمح بالقفز إلى الأمام أو الرجوع للخلف أو تكرار انتقال لا يطابق حالة durable؛ أي transition غير مدرج يُرفض.

### دلالة Kind

- Attach pending: Recovery تنفذ rollback لآثار Attach وتعيد endpoint إلى Baseline؛ لا تعتبر نجاح Attach القديمة.
- Detach pending: Recovery تستكمل Detach الأصلية وتعيد endpoint إلى Baseline.
- النتيجة النهائية لكليهما Baseline، لكن intent يحدد سبب العملية، وسياسة التعامل مع القيم الحية/التغييرات الخارجية، والنتيجة التي يراها caller.
- بعد Recovered لعملية Attach قد يبدأ Attach جديد بطلب المستخدم فقط وبـOperationId جديد. بعد Recovered لعملية Detach لا تُنفذ استعادة ثانية.

### اختبارات P-04 المطلوبة قبل ربط planner بالإنتاج

1. اختبار كل زوج مدعوم من Kind وStage (10 حالات).
2. رفض Unspecified وenum values غير المعروفة وV1 بلا OperationId.
3. رفض temporary key name غير المطابق للـOperationId.
4. إثبات أن التخطيط pure ولا يستدعي Registry أو Journal ولا يغير أي بيانات.
5. اختبار الانتقالات الخمسة المسموحة ورفض القفز/الرجوع/الانتقال بعد BaselineKeyRestored.
6. اختبار crash interpretation لكل Stage: لا تعتبر مرحلة أحدث من آخر سجل durable.
7. تغطية replacement/ownership تبقى اختبارات تنفيذ في P-05/P-09 ولا يستعاض عنها باختبارات planner.

### حدود الإغلاق

- P-04 يثبت القرار والمصفوفة فقط؛ لا يدعي وجود planner production ولا Stage updates حاليًا.
- لم تتغير ملفات C++ أو CMake أو الاختبارات في هذا القسم.
- P-05 سيضيف pure planner واختباراته أولًا ثم يمرر Intent الأصلي إلى executor في تغيير منفصل متماسك.
- P-07 سيضيف allowlist transitions وComplete keyed by OperationId بعد تثبيت call sites وFakes.

## حالة المراجعة بعد هذه الجولة

- I-01 إلى I-07: جرد أولي مكتمل بما يكفي لتقديم التصميم؛ بعض التفاصيل الثانوية تظل تحققًا أثناء إعداد تغييرات الأقسام.
- P-01: مكتمل مبدئيًا — خريطة الملفات والاستدعاءات والفجوات محفوظة.
- P-02: معتمد سابقًا.
- P-03: مكتمل — عقد النتائج والمسؤوليات موثق.
- P-04: مكتمل — State Machine حسب Kind + Stage موثقة؛ لا تغييرات إنتاجية.
- P-05: قيد التنفيذ؛ Pure Planner بُني واجتاز اختباره. تم تشخيص إخفاقات #890 وإضافة إصلاح محدد لعقد FakeJournal وتمرير سبب فشل Recovery. بانتظار Actions للتحقق قبل متابعة Executor.
- P-06 إلى P-12: لم يبدأ التنفيذ.
- لا توجد تغييرات في كود الإنتاج ضمن هذه الجولة.

## سجل التحديثات

| التاريخ | التحديث | الحالة |
|---|---|---|
| 2026-12-31 | إنشاء سجل مؤقت قبل أي تعديل لفصل Recovery؛ نقطة البداية commit 324b5e7 | مفتوح |
| 2026-12-31 | إكمال جرد أولي عميق لـAttach/Detach/Recovery/Journal/Startup وFakes والاختبارات، وتوثيق فشل Actions #889 والفجوات المؤكدة | المراجعة مستمرة؛ لا تغييرات إنتاجية |
| 2026-12-31 | إضافة مصفوفة Recovery حسب Kind/Stage وتصميم الفصل المقترح وتدفق startup/request وترتيب التنفيذ | P-02 مقدم للمراجعة؛ لا تغييرات إنتاجية |
| 2026-12-31 | اعتماد عقد النتائج والمسؤوليات P-03، ثم تثبيت Recovery State Machine حسب Kind + Stage وقواعد الانتقال والاختبارات المطلوبة P-04 | P-03 وP-04 موثقان؛ لا تغييرات إنتاجية ولا ادعاء باجتياز Actions جديد |


### P-05 / الخطوة الفرعية 1 — Pure Recovery Planner

- أضيف `device/endpoint_recovery_plan.h/.cpp` كطبقة قرار نقية لا تستدعي Registry أو Journal ولا تنفذ I/O.
- الخطة تتحقق من EndpointId غير الفارغ، OperationId بصيغة GUID canonical، تطابق اسم المفتاح المؤقت مع OperationId، وKind/Stage المدعومين.
- تربط كل Stage بإجراء Recovery واضح، وتحفظ Kind الأصلي لتمييز Attach rollback عن Detach completion.
- أضيف `endpoint_recovery_plan_tests` لتغطية الأزواج العشرة (Kind × Stage) ورفض المدخلات غير الصالحة والتحقق من عدم تغيير output عند الفشل.
- صحح تعليق `BaselineKeyRestored`: يبقى Ownership Marker إلى ما بعد Journal finalization.
- لم يتم بعد تمرير Intent إلى executor أو ربط planner بـEndpointRecoveryEngine؛ ذلك جزء لاحق من P-05 بعد نجاح هذه الخطوة.
- لا يوجد ادعاء بنجاح بناء أو اختبارات قبل GitHub Actions.


### تشخيص إخفاقات #890 والإصلاح المحدد

- إخفاقات Registry الـ38 ليست 38 عيبًا مستقلًا في Registry ownership. جميعها تحدث لأن `FakeJournal` في `windows_endpoint_registry_tests.cpp` لم يطبق `LoadPendingRecords`؛ التنفيذ الافتراضي fail-closed يعيد false، فيوقف Recovery Gate قبل وصول الاختبارات إلى منطق replacement/marker/ACL الذي تريد اختباره.
- تم تحديث FakeJournal ليحاكي سجلًا typed واحدًا، ويدعم `LoadPendingRecords`، ويحافظ على Intent الأصلي عند `BeginRecovery` بدل استبدال Attach pending بـDetach جديد. `Complete` يتحقق من endpoint ويمسح السجل بعد نجاحه.
- إخفاق Journal الواحد سببه فقدان سبب فشل الاستعادة: `EndpointRecoveryEngine` كان يختزل كل `BindingResult` إلى `RecoveryResult::Failed`، ثم كان Attach/Detach يعيدان `BaselineFailure` حتى عندما كان السبب `RegistryFailure`. أضيف مخرج اختياري `failure_reason` إلى Recovery API، وأصبح manager يعيد السبب الأصلي دون تغيير نتيجة Recovery العامة.
- لم تتغير assertions ولم يتم تجاوز Recovery Gate أو تجاهل Journal. لم يتم تعديل Registry ownership logic.
- ما زال السلوك الخاص بـ`journal == nullptr` في مسار الاختبارات القديمة قائمًا مؤقتًا؛ إغلاقه fail-closed يتطلب ترحيل fixtures التي تنشئ managers بلا Journal، وهو نطاق منفصل يجب عدم خلطه بإصلاح #890.
- لا يُعلن الإصلاح ناجحًا قبل إعادة Actions.

### P-05 / تحقق GitHub Actions — run #890

- Commit المختبر: `105a6bddb860aafe688bcbedf431ad35dd3ba491`.
- Run ID: `53030481496`; النتيجة النهائية: **failure**.
- Job `windows-apo-release` (Job ID `164205389211`):
  - بناء التطبيق وAPO وكل test executables نجح.
  - `micbridge_endpoint_recovery_plan_tests`: **Passed**.
  - `micbridge_windows_endpoint_registry_tests`: **Failed — 38 assertions**، منها رفض foreign replacement وClass/Marker/OperationId mismatch، وإبقاء Journal pending، وإعادة محاولة Fx override/ACL restoration.
  - `micbridge_endpoint_operation_journal_tests`: **Failed — assertion واحد**: "recovery reports a temporary registry restore failure".
  - CTest: 14/16 passed.
- Job `portable-core` (Job ID `164205389713`):
  - Configure/build نجحا.
  - `micbridge_endpoint_recovery_plan_tests`: **Passed**.
  - `micbridge_windows_endpoint_registry_tests`: **Failed — نفس مجموعة 38 assertions**.
  - `micbridge_endpoint_operation_journal_tests`: **Failed — نفس assertion الواحد**.
  - CTest: 13/15 passed.
- الاستنتاج المحدود: لا توجد أخطاء compile/link في Planner، واختباره الجديد نجح في بيئتي البناء. أما فشلا Registry/Journal فهما في اختبارات قائمة ولا يثبت log أنهما سببهما Planner؛ الـPlanner غير مربوط بمحرك الإنتاج. نمط الفشل يطابق مجموعة الإخفاقات المسجلة في #889، لذا يجب التعامل معها كفجوة سابقة قائمة والتحقق من السبب قبل أي إصلاح.
- لم تُعد الاختبارات ولم تُخفف assertions ولم يُجر أي تعديل إنتاجي لمعالجة هذه الإخفاقات.
- قرار سير العمل: **P-05 متوقف**. لا ننتقل إلى فصل Executor أو نغيّر Fakes قبل تشخيص هذه الإخفاقات وربط كل assertion بمسار الإنتاج/Journal الصحيح. يجب إصلاح السبب الحقيقي مع الحفاظ على شروط replacement/ownership وpending-on-failure.

| 2026-12-31 | فحص GitHub Actions #890 للـPure Planner؛ نجح build واختبار Planner في Windows وPortable، وفشلت اختبارات Registry (38) وJournal (1) في كلا المسارين | P-05 متوقف؛ لا انتقال إلى Executor قبل تشخيص الإخفاقات القائمة |

### P-05 / إصلاح #890

- تحديث `EndpointRecoveryEngine::RecoverPendingOperation` لإرجاع سبب `BindingResult` الأصلي عبر out parameter اختياري.
- Attach وDetach يحتفظان الآن بالتمييز بين RegistryFailure وBaselineFailure عند فشل Recovery.
- تحديث FakeJournal في Windows Registry tests ليقدم inventory صالحًا ويحافظ على pending intent الأصلي عند BeginRecovery.
- لا توجد تغييرات في شروط Registry ownership أو عدد assertions.
- الحالة: بانتظار GitHub Actions؛ لا انتقال إلى Executor حتى اجتيازها.

| 2026-12-31 | تشخيص وإصلاح عقد FakeJournal وتمرير سبب فشل Recovery بدل طمسه؛ لا تغيير في Registry ownership أو assertions | P-05 بانتظار إعادة Actions |


### P-05 / معالجة فشل Actions #896

- فشل `windows-apo-release` بسبب MSVC C2360/C2361: متغير `EndpointBaselineRestorer restorer` داخل `case RecoveryAction::RestoreBaseline` كان يعبر حدود switch دون scope. الإصلاح يحصر case في كتلة محلية `{}` ولا يغير dispatch أو السلوك.
- فشل `portable-core` لأن `Test-CleanDiagnosticLogging.ps1` كان يبحث عن مراحل Detach المنقولة داخل `endpoint_binding_manager.cpp` فقط. تم تعديل مصدر الفحص ليجمع نص `endpoint_binding_manager.cpp` و`endpoint_baseline_restorer.cpp` قبل تطبيق نفس قائمة markers؛ لم تُحذف أي marker ولم تُخفف شروط الاختبار.
- بقية اختبارات UI وDetach وRegistry rollback وJournal fallback وprocess-crash recovery وintegrated executor وAPO real-time contract نجحت في #896.
- لم تُجر أي تغييرات على Registry أو Journal أو APO runtime behavior.

### P-05 / الخطوة الفرعية 5 — استخراج EndpointBaselineRestorer

- تحقق Actions #895 للالتزام `d7eef5c7212b5673b8720f1622ec8f8aa5a2d63b` بنجاح كامل؛ انتهى `windows-apo-release` و`portable-core` وجميع خطوات البناء والاختبارات المسجلة بنتيجة success.
- نُقل تنفيذ استعادة Baseline من `endpoint_binding_manager.cpp` إلى `endpoint_baseline_restorer.h/.cpp` ضمن الصنف `EndpointBaselineRestorer`.
- أصبح كل من `EndpointRecoveryExecutor` و`EndpointBindingManager::Detach` يستدعيان Restorer مباشرة؛ لم تعد هناك دالة استعادة عامة مشتركة مخفية داخل ملف المدير.
- احتُفظ بتسلسل التنفيذ الحالي: تحميل Baseline والتحقق منه، فحوص ACL والقراءة المسبقة، إنشاء/استخدام Journal intent، تغييرات Registry، استعادة ACL، التحقق من القيم والشجرة والمفتاح، ثم Journal completion.
- مسار Recovery يمرر الـIntent الأصلي إلى Restorer كما هو؛ لا ينشئ Restorer عملية جديدة أثناء Recovery. مسار Detach الصريح يظل وحده قادرًا على إنشاء typed Detach intent.
- نُقلت نسخة داخلية من مساعدات المقارنة والتحقق اللازمة إلى وحدة Restorer؛ بقيت مساعدات Attach في ملف المدير دون تغيير. لم يتغير Registry adapter أو Journal contract أو ترتيب mutation.
- لا يعني هذا إكمال P-05: مراحل `TemporaryKeyCreated` و`TemporaryKeyValidated` و`TemporaryKeyPublished` و`BaselineKeyRestored` ما زالت تحتاج dispatch وتنفيذًا stage-specific واختبارات crash/restart. تبقى Fail-Closed إلى حين ذلك، ولا انتقال إلى P-06/P-07.

### P-05 / الخطوة الفرعية 4 — استخراج Recovery Executor إلى وحدة مستقلة

- تحقق Actions #894 للالتزام `18bc6064a62753f2b01b631065f44ca46561941c` بنجاح كامل على Windows وPortable؛ جميع Jobs والاختبارات المسجلة انتهت بنجاح.
- نُقل `EndpointRecoveryExecutor` من `endpoint_binding_manager.cpp` إلى `endpoint_recovery_executor.h/.cpp`، وأضيف المصدر إلى `micbridge_core`.
- بقي `EndpointRecoveryEngine` مسؤولًا عن inventory validation وبناء RecoveryPlan، وأصبح استدعاء التنفيذ عبر الوحدة المستقلة.
- لا تغيير في Registry operations أو Journal contract أو behavior الحالي؛ `RestoreBaseline` عند `IntentPersisted` ما زال المسار المدعوم، والمراحل الأربع الأخرى ما زالت Fail-Closed.
- هذه خطوة فصل بنيوي فقط، ولا تعني أن تنفيذ State Machine اكتمل. الخطوة التالية داخل P-05 هي استخراج منطق `RestoreEndpointToBaseline` إلى `EndpointBaselineRestorer` مع الحفاظ على preflight/mutation/verification/finalization الحالية دون تغيير سلوكها، ثم توصيل Executor بها.
- لا انتقال إلى P-06 أو P-07 قبل إغلاق P-05.

### P-05 / الخطوة الفرعية 3 — Recovery Executor وحدود الإجراءات المدعومة

- أُضيف حد تنفيذي مستقل داخل `clean/src/device/endpoint_binding_manager.cpp`: يظل `EndpointRecoveryEngine` مسؤولًا عن تحميل Inventory والتحقق من السجل وبناء الخطة، بينما يستقبل `EndpointRecoveryExecutor` الـIntent الأصلي والـRecoveryPlan ويتحقق من تطابق الهوية والنوع والمرحلة قبل dispatch.
- أصبح `RecoveryPlan.action` مستخدمًا فعليًا في switch صريح.
- الإجراء الوحيد المنفذ حاليًا هو `RestoreBaseline` عند `IntentPersisted`؛ هذه المرحلة تسبق أول Registry mutation في Attach وDetach، ولذلك يمكن استعادة Baseline الأصلية باستخدام OperationId الأصلي.
- الإجراءات `ResumeTemporaryKeyConstruction` و`PublishValidatedTemporaryKey` و`FinishPublishedBaselineRestore` و`FinalizeJournalThenCleanupMarker` ترفض Fail-Closed قبل استدعاء Restorer أو أي Registry mutation. لم تُربط بعد بواجهات استعادة المفتاح المؤقت/النشر/تنظيف Marker، ولا يُدّعى أنها مدعومة.
- أضيف اختبار يمر على Kind × المراحل الأربع غير المدعومة، ويثبت عدم تنفيذ Registry mutation، وعدم استدعاء Begin أو BeginRecovery أو Complete، وبقاء السجل الأصلي Pending بنفس OperationId وKind وStage.
- أضيف عداد mutation إلى FakeRegistry لرصد الكتابة والحذف وتغييرات ACL/إنشاء المفتاح، دون تغيير شروط الاختبارات القائمة.
- لم تتغير Registry ownership implementation أو دلالات Attach/Detach العادية. لم يحدث بناء محلي؛ التحقق المطلوب GitHub Actions.
- إغلاق P-05 ما زال مشروطًا بتطبيق وتنفيذ الإجراءات الأربع المتبقية واختبار crash/restart لكل مرحلة؛ هذه الخطوة تثبت فصل المسؤوليات وFail-Closed فقط.

### P-05 / الخطوة الفرعية 2 — تمرير Intent الأصلي إلى مسار الاستعادة

- تحقق GitHub Actions للالتزام `cd19e86e2414f41bb5c44a77ddd96e85c93e43aa`: run **#891** نجح بالكامل؛ كل خطوات Windows وPortable انتهت بنجاح.
- التدقيق أكد أن Recovery كان يقرأ Intent الأصلي من inventory ثم يستدعي Restorer دون تمريره؛ وكان Restorer يعيد استدعاء `BeginRecovery`، فيكرر مسؤولية Journal داخل التنفيذ.
- التغيير الحالي يمرر Intent الأصلي كما هو من `EndpointRecoveryEngine` إلى `RestoreEndpointToBaseline`، ويشغّل `BuildRecoveryPlan` للتحقق من صلاحيته قبل أي Registry mutation.
- Recovery لا يستدعي `Begin` أو `BeginRecovery` ولا ينشئ OperationId جديدًا ولا يحول Attach إلى Detach.
- Detach جديد، بعد اكتمال read-only preflight وقبل أول Registry mutation، ينشئ Intent typed جديدًا عبر `Begin(..., Detach, ...)` ويتحقق من هويته وخطوته.
- أضيف اختبار يثبت أن Recovery لعملية Attach معلقة لا يبدأ Journal operation جديدة، ولا يستدعي BeginRecovery، ويكمل بنفس OperationId الأصلي.
- لم تتغير Registry ownership logic أو Attach/Detach value semantics أو assertions القائمة.
- `Complete(endpoint)` ما زال endpoint-keyed في هذه الخطوة؛ تحويله إلى هوية OperationId وإغلاق atomicity ضمن P-07 كما هو مخطط، ولا ندعي اكتماله هنا.
- الحالة: التعديل أُعدّ للتحقق عبر GitHub Actions؛ لا يُعلن نجاحه قبل مراجعة جميع Jobs والـlogs.


### P-05 / Actions #892 — فشل اختبارات بعد تمرير Intent الأصلي

- Run #892 للالتزام `b8ecfa3db1daa2fa214e6040f0d4a88eb0e1fd1c`:
  - Windows: بناء التطبيق وDLL وكل test executables نجح؛ CTest فشل في `micbridge_endpoint_binding_tests` (5 assertions) و`micbridge_windows_endpoint_registry_tests` (assertion واحد).
  - Portable: build نجح؛ نفس الاختبارين فشلا، وبقية الاختبارات نجحت.
- التشخيص:
  1. توقعات عدد `Begin` كانت تعكس السلوك القديم الذي يبدأ Journal operation ثانية عند إعادة المحاولة. بعد فصل Recovery، إعادة المحاولة يجب أن تستهلك السجل الأصلي دون Begin إضافي؛ لذلك العدد الصحيح يبقى 2 في سيناريو Detach الجديد الذي فشل إكماله ثم أُعيد، ويبقى 1 في سيناريو Attach المعلق الذي استعادته Detach.
  2. اختبار جديد كان يصطنع سجل Attach معلّقًا بعد Attach ناجح، ويستخدم مرحلة `TemporaryKeyCreated` رغم أن حالة Registry لم تُنشأ عبر هذه المرحلة. فشل هذا السيناريو الاصطناعي لا يثبت خللًا في مسار الاستعادة؛ استُبدل بالاختبار القائم `TestAttachRetainsJournalWhenSecurityRestoreFails` الذي يترك Attach حقيقيًا معلّقًا بسبب فشل استعادة ACL، ثم يعيد تشغيل Detach ويثبت الحفاظ على OperationId.
  3. اختبار Windows كان يتوقع `begin_calls == 2` رغم أن العملية الثانية أصبحت Recovery للسجل نفسه؛ العدد الصحيح 1، مع بقاء شرط `complete_calls == 1` ونجاح تحقق manager.
- الإصلاح لا يحذف assertions ولا يخفف شروط Registry/ACL/Journal؛ بل يحدّث عدد الاستدعاءات المتوقع ويضيف تحققًا صريحًا من عدم استدعاء `BeginRecovery` ومن اكتمال OperationId الأصلي.
- لا تغيير في كود الإنتاج ضمن إصلاح #892 هذا.
- الحالة: بانتظار GitHub Actions على commit الإصلاح؛ لا يُعلن P-05 ناجحًا قبل نجاح كل Jobs.


### P-05 / تحقق GitHub Actions #897 ومراجعة Registry primitives

- تحقق run **#897** (Run ID: `53057279949`) للالتزام `04a39a4ebe3b44938620430d9f63dbdbd43a5284` بنجاح كامل؛ انتهى كل من `windows-apo-release` و`portable-core` بنتيجة success.
- شمل النجاح بناء التطبيق وAPO ورفع DLL وحزمة التحديث، واختبارات COM/Core وUI وDetach وRecovery وRegistry rollback وJournal recovery وprocess-crash recovery وintegrated executor، وفحص diagnostic logging parity.
- أصلح commit `04a39a4` نطاق متغير switch في Executor، كما وسّع اختبار diagnostic logging ليقرأ الملفين اللذين انتقل بينهما التنفيذ؛ لم تتغير شروط الاختبارات أو Registry behavior.

#### نتائج تدقيق التنفيذ بعد #897

- `EndpointRecoveryExecutor` ما زال ينفذ `RestoreBaseline` فقط عند `IntentPersisted`، ويرفض المراحل الأربع الأخرى Fail-Closed.
- واجهة `IEndpointRegistry` الحالية لا تقدم عمليات lifecycle للمفتاح المؤقت (إنشاء/ملء/تحقق/نشر/تنظيف Marker)؛ الموجود فيها هو واجهات القراءة والكتابة المعتادة، التقاط شجرة FxProperties، وفحوص/استعادة ACL.
- توجد بالفعل primitives منخفضة المستوى في `registry_ownership_transaction`:
  - إنشاء مفتاح مع Marker مستقل داخل Registry Transaction، مع Class يحدده المستدعي وOperationId من Journal.
  - نشر المفتاح المؤقت باستخدام Handle المفتاح المفتوح نفسه، بعد التحقق من Class وMarker وOperationId، مع رفض استبدال وجهة موجودة.
  - إزالة Marker المنشور بعد تحقق Class والهوية، أو إزالة Marker يتيم بعد اكتمال Journal دون فتح FxProperties.
- اختبارات الوحدة الحالية تغطي استبدال اسم المفتاح المؤقت قبل rename، ورفض النشر فوق FxProperties موجود، وصون المفتاح البديل. لكنها لا تثبت بعد نسخ شجرة Baseline كاملة إلى المؤقت (القيم raw bytes والـClass وOwner/Group/DACL)، ولا تغطي المراحل المتقدمة كمسار Recovery متكامل مع crash/restart.
- تدفق `EndpointBindingManager::Attach` الحالي و`EndpointBaselineRestorer` لا يستدعيان `UpdateStage`; لذلك لا توجد حتى الآن كتابة إنتاجية للانتقالات المتقدمة بعد `IntentPersisted`. لا يكفي إضافة dispatch للمراحل من دون ربط كل انتقال بحد Registry durable والتحقق من postconditions.
- لا يجوز استخدام هذه primitives مباشرة من Executor؛ يجب تقديم واجهة محايدة عبر `IEndpointRegistry` واختبارات Fake/Windows تثبت نفس شروط الملكية والـhandles.

#### الخطوة الفرعية التالية داخل P-05

- بناء واجهة وطبقة Windows لتهيئة مفتاح الاستعادة المؤقت من `EndpointBaseline::registry_tree` عند الحاجة لإعادة إنشاء FxProperties كان موجودًا في Baseline ثم أصبح مفقودًا.
- يجب أن تحفظ التهيئة Class الأصلي والقيم بجميع أنواعها وraw bytes وOwner/Group/DACL لكل عقدة لازمة، وأن تربط المفتاح والـMarker بالـOperationId الأصلي.
- لا تنشئ هذه الخطوة مفتاحًا بديلًا إذا كان FxProperties موجودًا؛ وجود هدف أو replacement غير متوقع يظل Fail-Closed ولا يسمح بالكتابة فوقه.
- لا يتم توصيل dispatch المتقدم قبل نجاح اختبارات إنشاء/ملء/تحقق المؤقت، بما فيها الفشل الجزئي وإعادة المحاولة بنفس OperationId. لا تغيير في مسار Attach/Detach العادي في هذه الخطوة.
- لا تزال P-05 قيد التنفيذ؛ لا انتقال إلى P-06 أو P-07.

| 2027-01-01 | تحقق #897 بنجاح وتدقيق Registry primitives وواجهات Journal/Registry؛ تحديد فجوة إنشاء/ملء Baseline temporary key وغياب Stage updates في التدفق الحالي | P-05 مستمر؛ لا تغييرات إنتاجية |


### P-05 — primitive إنشاء جذر Baseline المؤقت

- أضيف إلى `IEndpointRegistry` عقد `CreateBaselineTemporaryKey`، وإلى `WindowsEndpointRegistry` تنفيذ Windows الخاص به.
- العقد يقبل Baseline وIntent الأصليين؛ ويرفض EndpointId/OperationId/temp-name/Kind/Stage غير المتطابقة، ويرفض Baseline لا يثبت وجود FxProperties أصلًا أو لا يحتوي Registry tree snapshot صالحًا.
- التنفيذ يتحقق أن FxProperties النهائي غير موجود، ويستخرج Class الأصلي من عقدة الجذر في Baseline، ثم ينشئ فقط `MBAPO-Txn-{OperationId}` مع Ownership Marker مستقل عبر Registry ownership transaction القائمة.
- لا ينشئ OperationId جديدًا، ولا يكتب فوق مفتاح موجود، ولا يلمس FxProperties النهائي، ولا ينسخ القيم أو ACL، ولا ينشر المؤقت، ولا يغيّر Journal Stage.
- هذه واجهة/primitive أولية معزولة؛ لم يتم توصيلها بالـExecutor أو مسار Attach/Detach. لا تعتبر المراحل المتقدمة مدعومة بعد. يجب أن تغطي الاختبارات إنشاء الجذر والـClass/Marker والرفض عند وجود FxProperties أو temp/marker سابق قبل إضافة population.


### P-05 — primitive فتح والتحقق من هوية المفتاح المؤقت والـMarker (غير موصول)

- أضيفت إلى `registry_ownership_transaction` واجهة `OpenValidatedOwnedTemporaryKeyForOperation` لفتح المفتاح المؤقت والـMarker والاحتفاظ بالمقبضين بعد التحقق من Registry Class وEndpointId وOperationId.
- تهيئة المخرجات إلى null، وإغلاق كلا المقبضين عند أي فشل، وتسليم المقبضين للمستدعي فقط بعد نجاح جميع الفحوص. ملكية المقابض تنتقل إلى المستدعي ويجب إغلاقهما بواسطة `RegCloseKey`.
- الفتح يتم مرة واحدة لكل مسار، ثم التحقق من الهوية باستخدام المقابض المفتوحة نفسها؛ لا يعاد فتح المسارات بعد التحقق في هذه الدالة.
- هذه primitive منخفضة المستوى فقط: لم تُضف بعد إلى عقد `IEndpointRegistry` ولم تُوصل بـExecutor أو Attach/Detach، ولم تنفذ population أو Journal stage update أو publication.
- **حالة التحقق:** لم تجر بعد اختبارات Windows المخصصة لهذه الواجهة ولا GitHub Actions run مرتبط مؤكد. لذلك لا تعتبر الخطوة مكتملة ولا يجوز الانتقال إلى نسخ Baseline حتى إضافة اختبارات النجاح وClass/Marker mismatch وreplacement/final-key preservation وتشغيل جميع Jobs.


### P-05 — عقد RAII لفتح المفتاح المؤقت والتحقق من ملكيته

- أضيف عقد محايد `IEndpointTemporaryKeyLease` وواجهة `IEndpointRegistry::OpenValidatedBaselineTemporaryKey`. يحتفظ الـlease بمقبضي الجذر المؤقت والـMarker حتى تدميره، وتغلقهما طبقة Windows تلقائيًا.
- أضيف تنفيذ Windows يتحقق من EndpointId وOperationId واسم `MBAPO-Txn-{OperationId}` وKind/Stage ووجود Baseline tree snapshot، ويستخرج Registry Class من جذر Baseline. يرفض وجود FxProperties النهائي، ثم يفتح المفتاح المؤقت والـMarker ويتحقق من Class وMarker identity عبر المقابض التي يعيدها.
- أضيفت اختبارات Windows للنجاح، وClass mismatch، وEndpointId/OperationId mismatch على primitive، ورفض OperationId مختلف عبر العقد المحايد، واستبدال اسم المفتاح بعد فتحه لإثبات أن الـlease يحتفظ بمقبض الأصل ولا يتحول إلى replacement.
- لم يتم توصيل العقد بـExecutor أو Attach/Detach، ولم يحدث population أو Journal stage update أو publication أو حذف للمؤقت/Marker عند الفشل.
- لا تزال هناك فجوة اختبارية: لا يوجد حتى الآن hook يحقن الاستبدال بين فتح المسار والتحقق داخل primitive نفسها، ولا إثبات ربط ذري بين هوية Marker ومقبض المفتاح عبر object identity مستقل. الاختبارات الحالية تثبت الرفض عند mismatch وتثبت ثبات المقبض بعد إرجاعه، لكنها لا تغطي كل interleavings الممكنة. لا نعتبر هذه الجزئية مكتملة قبل معالجة هذا الحد والتحقق من Windows tests.


### P-05 / إصلاح #916 — إبقاء Population Fail-Closed حتى تنفيذها واختبارها

- فشل #916 بسبب إعلان `WindowsEndpointTemporaryKeyLease::PopulateAndValidate` كـoverride دون تعريف؛ ظهر تحذير MSVC C5046 ثم LNK2001 عند ربط التطبيق واختبارات Registry.
- أزيل الإعلان غير المنفذ من Windows lease، ليستخدم العقد الافتراضي في `IEndpointTemporaryKeyLease` الذي يعيد `false` صراحةً. هذا يحافظ على Fail-Closed ولا يوهم بأن نسخ Baseline أو التحقق منه أصبح مدعومًا.
- لا تغيير في إنشاء المفتاح المؤقت أو فتحه أو التحقق من Class/Marker/OperationId، ولا Registry mutation أو Journal stage update أو publication.
- لا تزال خطوة Population منفصلة وغير منفذة؛ تتطلب تنفيذ النسخ idempotently والتحقق من raw bytes/native types/classes/Owner/Group/DACL واختبارات الفشل الجزئي وإعادة المحاولة قبل أي توصيل إنتاجي.


### P-05 — إصلاح فشل #920 في التحقق بعد تطبيق ACL

- فشل #920 في اختباري إعادة المحاولة بعد أن نجحت كتابة القيم. السبب أن التحقق النهائي كان يعيد فتح المفاتيح الفرعية من الجذر بعد تطبيق DACL الأصلي؛ قد يمنع DACL المستعاد هذا الفتح، رغم أن الـlease كان قد فتح مقابض العقد مسبقًا بحقوق كافية.
- تغير التحقق النهائي ليقرأ كل عقدة من المقبض الثابت الذي احتفظ به الـlease قبل تطبيق ACL. يجري التحقق المباشر من Class وOwner/Group/DACL والقيم وأسمائها وأنواعها وraw bytes وعدد/أسماء المفاتيح الفرعية دون إعادة فتح المسارات.
- يحافظ هذا على ترتيب ACL الأصلي ولا يخفف ACL ولا يستبدل البيانات، ويعالج سبب فشل التحقق دون المساس بالمفتاح النهائي أو Journal.
- #918 كان خطأ ترتيب commits: تعريف hook في cpp سبق إعلان النوع في header؛ #919 أضاف الإعلان وأصبح البناء ناجحًا. هذا الإصلاح مخصص لفشل الاختبارات في #920.
- الحالة: بانتظار Actions للتحقق من Windows وPortable وجميع الاختبارات.


### P-05 — تصحيح اختبار ACL في Population بعد #920–#922

- سجلات #920 و#921 و#922 تؤكد فشل assertion واحد فقط في `micbridge_windows_endpoint_registry_tests`: إعادة المحاولة بعد الفشل الجزئي. بقية اختبارات كل Job ناجحة.
- سبب إعداد الاختبار: كان يستخدم `MakeDescriptor()` بمالك ومجموعة `SYSTEM` (`O:SYG:SY...`) ثم يطلب من عملية الاختبار إسناد Owner=SYSTEM إلى مفاتيح HKCU. هذا يعتمد على صلاحية SeRestorePrivilege/سياق تشغيل خاص، ولا يمثل عقد اختبار محمولًا بين Windows وPortable runners. الفشل يقع عند إعادة تطبيق Owner/Group، وليس بسبب بيانات Registry.
- أضيف descriptor خاص بالاختبار مشتق من TokenUser وTokenPrimaryGroup للعملية الحالية، مع DACL تسمح للمستخدم الحالي. لا يتغير كود الإنتاج ولا تُخفف متطلبات التحقق؛ يظل الاختبار يتحقق من Owner وGroup وDACL الفعلية، وكل raw bytes وأنواع القيم وأسماء المفاتيح.
- لم يتم تعديل assertion أو تحويل الفشل إلى نجاح متوقع. الحالة: بانتظار تشغيل Actions جديد.


### P-05 — تحقق #923 وإغلاق اختبارات Population الأساسية

- اجتاز الالتزام `55b78020bff4d3b30de183a24bd1d6d83b55083f` Actions #923؛ نجح `windows-apo-release` و`portable-core` وكل الاختبارات، بما فيها فشل أول قيمة وفشل منتصف النسخ ثم إعادة فتح lease وإكمال النسخ بنفس OperationId.
- تم تأكيد أن هذه النتيجة تخص Population فقط: لا نشر إلى FxProperties النهائي، ولا Journal stage update، ولا اتصال بـAttach/Detach أو Recovery Executor.
- أضيفت اختبارات Windows إضافية لحالتين: قيمة موجودة متعارضة داخل المؤقت، ومفتاح فرعي خارجي غير متوقع يحتوي بيانات. يجب أن ترفض Population الحالة وتثبت أن القيمة/المفتاح الخارجي بقي كما هو، وأن FxProperties النهائي لم ينشأ.
- لا تعتبر P-05 مغلقة بعد؛ الخطوة التالية بعد نجاح هذه الاختبارات هي إضافة حد Registry مستقل لنشر المؤقت المتحقق منه، مع الاحتفاظ بهوية OperationId وClass/Marker ورفض target replacement، ثم اختباره منفصلًا قبل أي Stage transition أو dispatch.
- الحالة: اختبارات الحفاظ على البيانات الخارجية بانتظار Actions.


### P-05 — إصلاح فشل #926

- #926 فشل في كلا Job بسبب C3861: دالة `PublishValidatedTemporaryKeyHandleForOperation` استُدعيت من Windows lease لكن تعريفها وإعلانها لم يكونا موجودين فعليًا في ملف transaction؛ التعديل السابق لم يطابق موضع الإدراج الحقيقي.
- أضيف الإعلان إلى `registry_ownership_transaction.h` والتنفيذ إلى `.cpp` قبل دوال النشر المعتمدة على المسارات. التنفيذ يتحقق من Class وMarker وEndpointId وOperationId عبر المقابض المحتفظ بها، ثم يستخدم `NtRenameKey` على المقبض المؤقت نفسه؛ أي وجهة موجودة ترفضها عملية rename ولا تستبدلها.
- صُحح كذلك محرف نهاية السلسلة في buffer تعداد المفاتيح الفرعية إلى `L'\0'` بدل literal متعدد المحارف.
- لا تغيير في Journal أو Attach/Detach أو Recovery dispatch. الحالة: بانتظار Actions.


### P-05 — اختبارات نشر lease بعد #928

- اجتاز #928 كلا المسارين `windows-apo-release` و`portable-core` بعد إضافة تعريف/إعلان primitive النشر بالمقبض المحتفظ به.
- أضيف الآن اختبار lease مباشر لحالتي النشر: (1) النشر الناجح بعد Population مع التحقق من النوع والـraw bytes والتكرار idempotent، و(2) إنشاء FxProperties خارجي بعد فتح الـlease والتحقق من المؤقت وقبل النشر؛ يجب أن يرفض rename النشر ويحافظ على قيمة الطرف الخارجي بايتًا ببايت.
- الاختبار يثبت أيضًا أن النشر قبل Population مرفوض. لا يحدّث Journal ولا يغير Stage ولا ينفذ marker cleanup أو dispatch.
- الحالة: بانتظار Actions؛ لا تغلق خطوة النشر قبل نجاح هذه الاختبارات.


### P-05 — إغلاق خطوة نشر Baseline عبر lease بعد #929

- اجتاز #929 الالتزام `313c27813009d540a547faa2c8d2477ab172eca8`؛ نجح `windows-apo-release` و`portable-core` وجميع الاختبارات.
- اختبار النشر الإيجابي يثبت رفض النشر قبل Population، ثم نجاح Population والتحقق، ثم النشر بالمقبض المحتفظ به، والتحقق من ظهور `FxProperties` بالقيمة والنوع والـraw bytes الأصلية، مع idempotency عند تكرار الاستدعاء على الـlease نفسه.
- اختبار التعارض يفتح lease ويتحقق من المؤقت، ثم ينشئ `FxProperties` خارجيًا قبل النشر ويضع فيه قيمة Binary. النشر يرفض الوجهة الموجودة، وتثبت إعادة القراءة أن القيمة الخارجية بقيت بالنوع والبايتات نفسها. لم يتم استبدال المفتاح الخارجي.
- النشر يستخدم مقابض temporary وmarker المحتفظ بها، ويتحقق من Class وEndpointId وOperationId، ويجري rename ذريًا بالمقبض. لا يعيد فتح مسار المؤقت ولا ينفذ حذفًا أو overwrite.
- **الحالة: مكتملة كقدرة Registry معزولة ومختبرة.** Population والنشر لا يزالان غير موصولين بـAttach/Detach أو Recovery Executor، ولا يحدث أي Journal stage update أو Journal Complete أو marker cleanup ضمن هذه الخطوة.
- أي ملاحظات أقدم في هذا السجل تقول إن Population أو النشر غير منفذين أصبحت superseded بهذه الأقسام الأحدث؛ لا تعتبر وصفًا للحالة الحالية.


### P-07 — إكمال Journal بالهوية المركبة (بعد #944)

- أضيف overload صريح `Complete(endpoint, operationId, kind, stage)` إلى عقد Journal.
- تنفيذ Windows يقرأ السجل من المقبض المفتوح نفسه، ويتحقق من EndpointId وOperationId وKind وStage قبل نقل ملف السجل إلى tombstone المرتبط بالعملية؛ أي اختلاف يترك السجل دون تغيير.
- استدعاءا Attach وEndpointBaselineRestorer يستخدمان الآن الهوية المركبة. تم تحديث Fake Journals واختبارات مسارات الإكمال.
- اختبارات Journal ترفض Kind وStage غير المطابقين، ثم تتحقق من نجاح الإكمال فقط مع تطابق الحقول الأربعة.
- لم تُشغّل Actions على هذا التغيير بعد. ما زال UpdateStage بحاجة إلى expected-stage لمنع التحديث بناءً على قراءة قديمة؛ لذلك P-07 وP-05 غير مغلقين بعد.


#### P-07 — توافق الإكمال مع السجلات القديمة غير المصنفة (إصلاح #945)

- كشف #945 أن اختبارات استعادة ACL تستخدم `Begin(endpoint)`، الذي ينشئ سجلًا صالحًا بنوع `Unspecified`.
- الإكمال المركب يجب أن يطابق النوع المسجل حرفيًا، لا أن يرفض قيمة `Unspecified` مسبقًا. لذلك يسمح التحقق الآن بالقيم من `Unspecified` إلى `Detach`، ثم يفرض مطابقة `Kind` و`Stage` مع السجل المقروء من المقبض نفسه.
- لا يسمح هذا بإكمال سجل غير مصنف على أنه Attach/Detach؛ يسمح فقط بإكماله إذا قدم المستدعي النوع والمرحلة نفسيهما الموجودين في السجل.
- سيُعاد تشغيل اختبارات ACL وJournal ضمن Actions قبل أي خطوة أخرى.


#### P-07 — تصحيح اختبار المرحلة بعد إعادة التشغيل (#946)

- كشف #946 أن اختبار الاستئناف احتفظ بنسخة `intent.stage` القديمة (`IntentPersisted`) بعد أن تقدم سجل Journal فعليًا إلى `BaselineKeyRestored`.
- عقد `Complete` المركب رفض الإكمال على نحو صحيح لأن الاختبار مرر مرحلة قديمة. تم تعديل الاختبار ليستخدم `kind` و`stage` من `pending.front()` التي أعاد تحميلها بعد إعادة التشغيل؛ وبذلك يختبر الهوية الدائمة الفعلية بدل نسخة الذاكرة القديمة.
- لم تُخفف شروط الإكمال، ولم يتغير سلوك الإنتاج. المطلوب من Actions تأكيد نجاح Journal tests على Windows وPortable.


#### P-07 — تحديث Journal بشرط المرحلة المتوقعة (UpdateStage CAS)

- تغير عقد `UpdateStage` إلى `(endpoint, operationId, expectedStage, nextStage)`. لا ينشر التنفيذ التحديث إذا لم تكن المرحلة المحفوظة حاليًا مطابقة تمامًا لـ`expectedStage`.
- أضيف قفل Windows مسمى لكل Endpoint لتسلسل تحديثات المرحلة والإكمال بين العمليات، ويغطي القفل قراءة السجل والتحقق والنشر الذري؛ تعطل حامل القفل يحرر القفل من النظام.
- ما زالت الانتقالات أحادية المرحلة فقط مسموحة، مع السماح بإعادة كتابة المرحلة نفسها idempotently. الانتقالات الراجعة أو القفزات ترفض.
- أضيفت اختبارات رفض expectedStage قديمة بعد تقدم المرحلة، ورفض regression، واستمرار التحقق من هوية OperationId.
- لم تُوصل هذه الواجهة بعد بمسارات Attach/Detach/Executor؛ ولا يعني هذا إغلاق P-07 أو P-05. يلزم نجاح Actions ومراجعة نتائجها قبل الانتقال.


- أضيف اختبار Windows متزامن يستخدم مثيلين من Journal وخيطين يحاولان الانتقال من المرحلة المتوقعة نفسها؛ يجب أن ينجح تحديث واحد فقط، ثم يعاد تحميل سجل وحيد بالمرحلة الجديدة قبل إكمال fixture بهويته المحفوظة.


### إغلاق P-07 وP-08 — Actions #949

- commit: `a1bf70ba3cd70f8eba80746515af37747f28f0cf`
- workflow run: #949 (`53151288493`)
- `windows-apo-release`: SUCCESS
- `portable-core`: SUCCESS
- عقد `Complete(endpoint, operationId, kind, stage)` يتحقق من الهوية المركبة من سجل مقروء من المقبض نفسه قبل retirement.
- عقد `UpdateStage(endpoint, operationId, expectedStage, nextStage)` يرفض stale expectedStage، regression، والقفزات؛ قفل endpoint المسمى يسلسل تحديثات المرحلة والإكمال typed بين العمليات.
- اختبار Windows متزامن بمثيلين وخيطين يثبت أن محاولة تحديثين من expectedStage نفسها تسمح بانتقال واحد فقط، ثم يعيد تحميل السجل ويتحقق من المرحلة الدائمة.
- اختبارات #949 اجتازت جميع Jobs. لذلك P-07 وP-08 مغلقان كعقد Journal واختباراتهما؛ هذا لا يعني أن stage transitions أصبحت موصولة بالإنتاج.

### استئناف P-05 — الخطوة التالية المحددة

**الخطوة P-05.6: جعل مرحلة IntentPersisted قابلة للاستئناف بعد إنشاء المؤقت وقبل تحديث Journal.**

الفجوة الحرجة: ترتيب `CreateBaselineTemporaryKey` ثم `UpdateStage(IntentPersisted, TemporaryKeyCreated)` قد ينقطع بعد إنشاء المفتاح/Marker وقبل حفظ المرحلة. بعد restart سيظل Journal في IntentPersisted بينما المؤقت موجود. لا يجوز أن يفشل retry لمجرد أن المؤقت موجود، ولا يجوز تبني مؤقت لا يطابق EndpointId/OperationId/Class.

المطلوب قبل التوصيل:
1. جرد سلوك `CreateBaselineTemporaryKey` و`OpenValidatedBaselineTemporaryKey` عند وجود temporary key وMarker مسبقين، بما في ذلك اختلاف/تلف الهوية.
2. إضافة primitive idempotent لاسترداد/فتح المؤقت الموجود فقط إذا طابقت هوية Marker وClass والـOperationId الأصلي؛ أي تعارض يظل Fail-Closed ويحافظ على المفتاح الخارجي.
3. تحديد ترتيب آمن: create-or-reopen validated temporary lease، ثم durable UpdateStage بانتقال متوقع، ثم Population/validation؛ يجب ألا تسمح إعادة المحاولة بكتابة فوق قيم خارجية أو بإنشاء Marker بديل.
4. اختبارات crash boundary بعد إنشاء المفتاح وقبل Stage update، ثم restart/retry بنفس OperationId؛ واختبارات foreign temp/marker mismatch تضمن عدم المساس بهما.
5. بعد نجاح هذه الخطوة، توصيل Population ثم تسجيل TemporaryKeyValidated كخطوة مستقلة، وبعدها النشر وتسجيل TemporaryKeyPublished، ثم استكمال BaselineKeyRestored وComplete/marker cleanup.

**لا يبدأ P-05.7 أو أي توصيل production قبل نجاح Actions الخاصة بـP-05.6.** لا تزال مراحل Executor الأربع المتقدمة غير موصولة؛ تبقى Fail-Closed.


### P-05.6 — إعادة فتح temporary key بعد انقطاع قبل Stage update

- جعلت `CreateBaselineTemporaryKey` idempotent عند crash boundary: إذا وجد temporary key وMarker معًا، لا ينشئهما من جديد؛ يفتح الزوج للتحقق من Class وEndpointId وOperationId وSchema/Owner marker، ثم يعيد النجاح فقط إذا كانت الهوية مطابقة.
- إذا وجد أحد الاسمين فقط، أو كان الزوج غير متطابق/تالفًا، يفشل دون حذف أو استبدال أو إنشاء Marker بديل.
- إذا كان الاسمان غائبين معًا، ينفذ الإنشاء المعتاد المرتبط بـOperationId الأصلي.
- اختبار Windows يحاكي restart بعد إنشاء الزوج وقبل Stage update باستدعاء adapter جديد، ويتحقق من نجاح إعادة الفتح دون استبدال. كما يزرع temporary key أجنبيًا بلا Marker ويتحقق من رفض تبنيه والمحافظة عليه.
- لا تزال هذه خطوة Registry primitive معزولة؛ لم يتم بعد توصيل Executor أو Population أو Journal Stage update إلى هذا المسار. يلزم نجاح Actions قبل الخطوة التالية.


### إغلاق P-05.6 — استئناف إنشاء temporary key بعد restart (Actions #950)

- commit: `cad3862eb57bbfc09ab7db8472d42b34cd9f3365`
- workflow run: #950 (`53152171367`) — `windows-apo-release` SUCCESS و`portable-core` SUCCESS.
- `WindowsEndpointRegistry::CreateBaselineTemporaryKey` أصبح يتعامل مع crash boundary بعد إنشاء temporary key وMarker وقبل تحديث Journal: يعيد فتح الزوج والتحقق من Class وEndpointId وOperationId وMarker schema بدل رفض وجود الاسم.
- وجود مفتاح دون Marker، أو Marker دون مفتاح، أو زوج بهوية/بيانات غير مطابقة يظل Fail-Closed؛ لا حذف ولا استبدال ولا إنشاء Marker جديد فوقه.
- أضيف اختبار restart باستخدام adapter جديد، واختبار orphan temporary key أجنبي بلا Marker مع إثبات بقائه.
- الحالة: **P-05.6 مكتملة كـRegistry primitive معزولة ومختبرة.** لم يتم بعد توصيلها بالـExecutor أو Journal stage transition أو Population.

### P-05.7 — توصيل IntentPersisted إلى إنشاء/استئناف المؤقت

قبل تنفيذها، يلزم حسم مصدر Baseline لكل نوع عملية، والتعامل مع `fx_key_existed=false` دون إنشاء مفتاح مصطنع، ثم تنفيذ التسلسل التالي في مسار Executor:
1. تحميل والتحقق من immutable Baseline قبل Registry mutation.
2. إذا كان FxProperties موجودًا في Baseline: create-or-reopen المؤقت المرتبط بالـOperationId الأصلي.
3. تحديث Journal بشرط `expectedStage=IntentPersisted` إلى `TemporaryKeyCreated`؛ إذا فشل CAS، لا تواصل Population أو النشر.
4. فتح lease موثوق والتحقق من Marker/Class/OperationId، ثم Population idempotent من Baseline.
5. لا تسجل `TemporaryKeyValidated` إلا بعد تحقق الشجرة الكاملة والقيم raw types/bytes وOwner/Group/DACL.
6. اختبار انقطاع بعد إنشاء المؤقت وقبل Stage update ثم Recovery retry بنفس OperationId؛ واختبار concurrent/stale Journal transition، ورفض أي temporary/marker أجنبي.

لا يجوز اعتبار مجرد إنشاء المؤقت أو نجاح Population إكمالًا للاستعادة؛ لا يزال النشر والتحقق النهائي وBaselineKeyRestored وJournal completion/marker cleanup خطوات لاحقة مستقلة.


### P-05.7 — توصيل إنشاء/استئناف المؤقت وPopulation إلى Recovery Executor (Actions #951)

- commit: `c9f73ee1d7a8010a50edbd45f50d4948ec8da37d`
- workflow run: #951 (`53153373494`) — `windows-apo-release` SUCCESS و`portable-core` SUCCESS.
- عند `IntentPersisted`، يحمّل Executor الـBaseline immutable. إذا كان `fx_key_existed=false)، أو كان المفتاح الأصلي ما زال حاضرًا، يبقى المسار الحالي عبر `EndpointBaselineRestorer`. لا يُنشأ FxProperties مصطنع.
- إذا كان المفتاح الأصلي موجودًا في Baseline لكنه مفقودًا حاليًا، ينشئ Executor المؤقت أو يعيد فتح الزوج المملوك بنفس OperationId، ثم ينفذ CAS من `IntentPersisted` إلى `TemporaryKeyCreated`.
- يفتح Lease موثوقًا ويستدعي Population/validation على الشجرة الكاملة؛ ولا يسجل `TemporaryKeyValidated` إلا بعد نجاح التحقق. فشل CAS/فتح Lease/Population يبقي Journal pending ولا يتابع.
- اختبار Recovery Engine يغطي انقطاعًا بعد إنشاء المؤقت وقبل تحديث المرحلة، ثم فشل فتح Lease، ثم retry بعد استقرار Journal، ثم إكمال Population والانتقال إلى `TemporaryKeyValidated` مع الحفاظ على OperationId/Kind.
- الحالة: **P-05.7 مكتملة في Executor مع اختبار retry/failure boundaries.** لم يتم بعد نشر FxProperties النهائي أو استكمال `TemporaryKeyPublished` وما بعده؛ تبقى هذه المراحل Fail-Closed.

### P-05.8 — نشر المفتاح المؤقت والتحقق من crash boundary

الخطوة التالية: توصيل `TemporaryKeyValidated` إلى `PublishToBaselineKey` ثم CAS إلى `TemporaryKeyPublished`. يجب دعم restart بعد rename وقبل تحديث Journal: إعادة الفتح والتحقق من المفتاح المنشور مع Marker/OperationId/Class والشجرة الكاملة يجب أن تكون read-only، وألا يُعامل مفتاح خارجي على أنه منشور. لا يُسمح بالانتقال إلى `BaselineKeyRestored` أو Complete/marker cleanup في هذه الخطوة.


### إغلاق P-05.8 — نشر Baseline key واستئناف crash بعد rename (Actions #953)

- commit المختبر: `e1bc1758a903cc0a08ffd50e2acc62880c93413b` ثم تشخيص إضافي في `e97a5fccf3d6a8ce9f544d3cf01f86d9df6094fc`.
- Actions #952 فشل أولًا: خطأ ترجمة `temporary_path` غير معرّف في سجل الفشل، مع تحذير حرف wide-character متعدد. تم تصحيح مسار التشخيص والحرف في commit التشخيص.
- Actions #953 على `e97a5fccf3d6a8ce9f544d3cf01f86d9df6094fc`: `windows-apo-release` SUCCESS و`portable-core` SUCCESS؛ CTest اجتاز 15/15، بما فيها `endpoint_operation_journal_tests` و`windows_endpoint_registry_tests`.
- Executor ينفذ الآن مرحلة `TemporaryKeyValidated`: يعيد فتح المفتاح المؤقت أو المنشور مع Marker/OperationId/Class، يتحقق من كامل الشجرة، ينشر بالـhandle عند بقاء الاسم المؤقت، ثم يسجل CAS إلى `TemporaryKeyPublished`.
- إذا انقطع التنفيذ بعد rename وقبل CAS، يسمح Windows adapter بإعادة فتح الاسم النهائي فقط عند `TemporaryKeyValidated`، ويتحقق من Marker وClass والشجرة المنشورة read-only؛ لا يعيد إنشاء القيم أو ACL ولا يقبل وجهة خارجية.
- اختبار Windows يحاكي إعادة التشغيل بعد النشر وقبل تحديث Journal، واختبار Executor يغطي نجاح النشر مع فشل CAS ثم retry وتقدم المرحلة.
- الحالة: **P-05.8 مكتملة كمسار نشر واستئناف واختبارات crash boundary.** لم يتم بعد تنفيذ `TemporaryKeyPublished -> BaselineKeyRestored`، ولا إكمال Journal ثم إزالة Marker.

### P-05.9 — إتمام BaselineKeyRestored ثم Journal/Marker cleanup

- استئناف المرحلة المنشورة يجب أن يتحقق من الحالة النهائية الحية، بما في ذلك تطابق كامل قيم وأنواع/bytes وClass وOwner/Group/DACL مع Baseline.
- يجب عدم تطبيق بيانات Baseline فوق FxProperties إذا تبدلت هويته أو أصبحت خارجية؛ التحقق على المقبض نفسه حيثما أمكن.
- بعد التحقق فقط، يسجل Executor انتقالًا مشروطًا من `TemporaryKeyPublished` إلى `BaselineKeyRestored`.
- بعد ذلك، يجب تنفيذ `Complete(endpoint, operationId, kind, BaselineKeyRestored)` أولًا، ثم إزالة Marker اليتيم بنفس OperationId؛ إذا فشل Complete لا يُحذف Marker، وإذا فشل cleanup بعد Complete فيجب أن يكون cleanup قابلًا لإعادة المحاولة ولا يعيد إنشاء Journal.
- يجب اختبار الانقطاع بين كل حدّين، بما فيه crash بعد Complete وقبل Marker cleanup، ورفض Marker/Target replacement، وإثبات عدم حذف/تعديل أي مفتاح خارجي.


### P-05.9 — توصيل التحقق النهائي والإكمال والتنظيف القابل لإعادة المحاولة

- يسمح Windows adapter بإعادة فتح FxProperties المنشور عند `TemporaryKeyPublished` و`BaselineKeyRestored` فقط مع التحقق من Class وMarker وEndpointId وOperationId.
- في `TemporaryKeyPublished` يعيد Executor التحقق read-only من الشجرة كاملة (أسماء المفاتيح والقيم، native types/raw bytes، Class، Owner/Group/DACL) ثم ينفذ CAS إلى `BaselineKeyRestored`.
- في `BaselineKeyRestored` يعيد Executor التحقق مرة أخرى، ثم يستدعي Complete بالهوية المركبة الأصلية، وبعد نجاحه فقط يزيل Marker.
- إذا نجح Complete وفشل تنظيف Marker أو حدث انقطاع بعده، فإن مسار عدم وجود Journal pending يقرأ Marker endpoint-specific، يعيد فتح FxProperties والـMarker بالهوية المسجلة، يتحقق من Baseline كاملًا read-only، ثم يعيد تنظيف Marker فقط. لا يعيد إنشاء Journal ولا يكتب في FxProperties.
- اختبارات Fake تغطي فشل Complete مع بقاء Journal/Marker، وفشل marker cleanup بعد Complete، ثم استئناف cleanup من حالة عدم وجود Journal. اختبارات Windows تغطي إعادة فتح والتحقق في المرحلتين المنشورة والنهائية.
- **الحالة الحالية: التوصيل والاختبارات أضيفت؛ لا يُغلق P-05.9 قبل نجاح Actions ومراجعة أي فشل.**


- Actions #955 على commit `6b9d66097d6c2b55e7b43475b1f71a9a36a260a9` فشل في 3 اختبارات CTest: `endpoint_binding_tests`, `windows_endpoint_registry_tests`, `endpoint_operation_journal_tests`.
- تحليل السجلات: مسار orphan-marker cleanup كان يُستدعى مع Baseline لا يحتوي على Registry tree (صيغة Baseline أقدم لا تدعم هذا المسار)، كما أن adapters الاختبارية التي لا تملك Marker لم تكن تعلن no-op ناجحًا. كذلك كان عدد عمليات التحقق في اختبار الاستئناف النهائي متوقعًا بقيمة أقل من الاستدعاءات الفعلية.
- الإصلاح: لا يبدأ orphan-marker cleanup إلا إذا كانت Baseline تحتوي `registry_tree.captured`، والـdefault adapter الذي لا يدعم marker cleanup يصرح بعدم وجود عمل؛ تصحيح assertion لعدد التحققات دون حذف أي assertion.


- Actions #958 على commit `348c4c245c2330649c5a07933131ffc09f035d3b`: `portable-core` SUCCESS (15/15 CTest) و`windows-apo-release` SUCCESS (16/16 CTest).
- معالجة إخفاقات #955–#957: استبعاد Baseline القديمة/غير المحتوية على Registry tree من مسار orphan marker cleanup؛ استخدام typed Begin في اختبارات ACL التي تستدعي typed Complete؛ وتصحيح عدد استدعاءات التحقق في Fake adapter. لم تُخفّف أي assertions.
- P-05.9: **التنفيذ والاختبارات الأساسية ناجحة في #958**. الترتيب الفعلي: تحقق كامل في TemporaryKeyPublished -> CAS إلى BaselineKeyRestored -> تحقق كامل مرة أخرى -> typed Complete -> marker cleanup. إذا فشل cleanup بعد Complete، يعيد المسار التالي بلا Journal التحقق من Baseline والهوية ثم يحذف Marker وحده.
- لم نعدّل APO/DLL أو مسار الصوت أو UI.


### إغلاق P-05 — Recovery Executor ومراحل Baseline المؤقت كاملة

- إغلاق P-05 مبني على نجاح Actions #958 للـcode commit `348c4c245c2330649c5a07933131ffc09f035d3b`: `portable-core` 15/15 و`windows-apo-release` 16/16.
- اكتملت السلسلة المدعومة في Executor:
  1. `IntentPersisted`: إنشاء/إعادة فتح المؤقت بنفس OperationId ثم CAS إلى `TemporaryKeyCreated`.
  2. `TemporaryKeyCreated`: Population idempotent والتحقق الكامل ثم CAS إلى `TemporaryKeyValidated`.
  3. `TemporaryKeyValidated`: تحقق ثم نشر ذري بالـhandle ثم CAS إلى `TemporaryKeyPublished`، مع استئناف read-only إذا وقع crash بعد rename.
  4. `TemporaryKeyPublished`: تحقق كامل من FxProperties المنشور وClass والقيم/types/raw bytes وOwner/Group/DACL ثم CAS إلى `BaselineKeyRestored`.
  5. `BaselineKeyRestored`: إعادة تحقق، ثم typed Journal Complete بالهوية الأصلية، ثم إزالة Marker.
- Crash بعد Complete وقبل Marker cleanup قابل للاستئناف من مسار no-pending؛ لا يعاد إنشاء Journal، ولا تُكتب بيانات على FxProperties، ويُزال فقط Marker الذي يثبت EndpointId/OperationId بعد التحقق من Baseline.
- اختبارات Registry وRecovery وJournal اجتازت جميعها في #958. لا توجد تغييرات على APO/DLL أو مسار الصوت أو UI.
- **P-05 مكتملة.** نقطة العودة التالية في خطة Recovery Separation هي P-06؛ لا تبدأها إلا وفق نطاقها المسجل وبخطوات صغيرة مع Actions checkpoints.

### P-06.1 — توحيد Recovery Gate الخاص ببدء التشغيل

- أزيلت الواجهة المنفصلة التي كانت تقرأ `LoadPending` كقائمة Endpoint IDs؛ أصبح `StartupRecoveryService` يستدعي `IEndpointBinding::RecoverPendingOperations` مرة واحدة.
- `WindowsBindingAdapter` يفوض إلى `EndpointBindingManager::RecoverPendingOperations`، والذي يستدعي `EndpointRecoveryEngine::RecoverAllPending`.
- `RecoverAllPending` يقرأ `LoadPendingRecords` مرة واحدة، ويتحقق من **كامل** الجرد قبل أول تنفيذ: EndpointId غير فارغ، OperationId بالشكل المتوقع، TemporaryKeyName مطابق، Kind/Stage مدعومان، لا توجد سجلات مكررة لنفس Endpoint، وكل Intent يقبله Recovery Planner.
- ينفذ كل سجل أصلي مباشرةً عبر `EndpointRecoveryExecutor` مع Kind/Stage/OperationId كما حُفظت؛ لا يحول السجل إلى Detach ولا ينشئ Intent جديدًا.
- تم تشديد التحقق per-endpoint كذلك: أي سجل تالف/مكرر في الجرد الكامل يمنع Recovery لذلك الـendpoint قبل Registry mutation، بدل تجاهل السجلات غير المطابقة للـendpoint المطلوب.
- الاختبارات الجديدة تثبت: معالجة سجلين أصليين بتحميل inventory واحد، رفض inventory يحتوي سجلًا تالفًا قبل أي Registry mutation، ورفض Load failure؛ اختبارات app تثبت أن StartupRecoveryService يستدعي aggregate gate مرة واحدة ولا يستدعي Detach.
- **الحالة: الكود والاختبارات أضيفت؛ لا يغلق P-06.1 قبل نجاح GitHub Actions ومراجعة كل Jobs/logs.** لا يزال شرط `journal_ != nullptr` في مسارات Attach/Detach خطوة P-06.2 مستقلة.

- تشخيص #961: سجل الاختبار أثبت أن اختبار RecoverAllPending الجديد ينتهي كاملًا، ثم تفشل اختبارات Attach القديمة لأن الـtest fixtures تنشئ EndpointBindingManager دون Journal. كان جعل null Journal فشلًا مطلقًا داخل Engine قد ألغى test seam القديم وأوقف هذه fixtures قبل سلوكها المقصود. لا يُسمح بهذا في الإنتاج، لكن fixtures غير الإنتاجية تحتاج seam صريحًا.
- الإصلاح: إعادة NoPending فقط في EndpointRecoveryEngine عندما يكون Journal null (لـlegacy test seam)، وإضافة خيار `require_journal` إلى EndpointBindingManager؛ WindowsBindingAdapter يمرر true، وبذلك يرفض Attach/Detach قبل أي mutation إذا غاب Journal. أضيف اختبار مباشر لهذا الشرط. أزيلت طباعات التشخيص المؤقتة.


### P-06.1/P-06.2 — توحيد Startup Gate وإلزام Journal في Production (Actions #964)

- code commit: `eece228a716b793fd61fb62a2f8024abb915db97`.
- workflow run #964 (`53161849838`): `portable-core` SUCCESS (15/15 CTest)، `windows-apo-release` SUCCESS (16/16 CTest).
- StartupRecoveryService أصبح ينفذ aggregate recovery مرة واحدة؛ لا يقرأ endpoint IDs ولا يستدعي Detach لإعادة المسح. كل Intent يُرسل مباشرة إلى Executor مع OperationId/Kind/Stage الأصلية.
- `RecoverAllPending` يتحقق من inventory كاملًا قبل أول mutation ويرفض السجل المكرر أو غير الصالح أو Stage/Kind غير المدعوم، كما يوقف التنفيذ عند فشل LoadPendingRecords.
- WindowsBindingAdapter يفرض `require_journal=true`. إذا غاب Journal في production، يرفض Attach وDetach قبل Registry mutation. أبقينا default test seam للـfixtures غير الإنتاجية، وأضفنا اختبارًا صريحًا يثبت رفض الإنتاج عند غياب Journal.
- حُدّث اختبار Journal قديم كان يستخدم Begin/Complete legacy مع سجل typed؛ أصبح ينشئ ويكمل Intent typed باستخدام الهوية المركبة الكاملة. لم تُحذف assertions.
- **P-06.1 وP-06.2 مكتملتان بالاختبارات.** لم يغلق P-06 كله بعد: يلزم تدقيق نتائج Attach بعد Recovered، تغطية Gate في Detach/Uninstall والتأكد من عدم تكرار تنفيذ عملية مطلوبة، ثم Actions نهائية وتسجيل الإغلاق.


### P-06.3 — منع إعادة مسح Journal بعد اجتياز Recovery Gate

- يحتفظ `EndpointBindingManager` بحالة startup-wide gate فقط بعد نجاح `RecoverAllPending` الذي يفحص inventory كاملًا. فحص Endpoint منفرد لا يرفع هذه الحالة ولا يسمح بتجاوز فحص Endpoint آخر.
- فشل Recovery يبقي Gate غير مجتاز. عند بدء Intent جديد تُمسح الحالة؛ لا تعود مجتازة إلا بعد Complete/Restore ناجح. لذلك إذا فشلت عملية بعد Begin، فالطلب التالي يعيد تحميل inventory ويسترد السجل قبل أي عملية جديدة.
- Startup `RecoverPendingOperations` يضبط الحالة فقط بعد نجاح RecoverAllPending للجرد كله. هذا يمنع startup scan ثم scan إضافي في أول Attach/Detach، ويمنع Uninstall من إعادة تحميل كامل journal لكل endpoint بعد نجاح startup gate. أما الاستخدام المباشر دون startup-wide gate فيظل يفحص endpoint قبل كل عملية، وهو الخيار الآمن.
- الاختبار المباشر لتخزين نتيجة Endpoint كحالة عامة غير مناسب وأزيل؛ لا يُستعاض عنه بتخفيف تغطية. التحقق من إعادة استخدام startup-wide gate يتم عبر مسار RecoverPendingOperations المخصص.
- **الحالة: تصحيح نطاق الحالة بعد فشل #965؛ بانتظار Actions جديدة.**


### P-06.4 — حفظ نتيجة الاسترداد لكل Endpoint عند Startup

- `RecoverAllPending` يعيد قائمة Endpoints التي استُعيدت بنجاح من intents الأصلية خلال inventory pass.
- `EndpointBindingManager` يحتفظ بهذه القائمة بعد نجاح startup-wide gate فقط. إذا وصل طلب Detach لاحقًا لنفس endpoint، يعيد Success لأن العملية الأصلية وصلت بالفعل إلى Baseline؛ لا ينشئ Detach ثانية ولا يقرأ Journal مرة أخرى.
- إذا وصل Attach لنفس endpoint بعد استعادة Attach معلقة، يسمح بإنشاء Attach جديدة بعد إغلاق السجل السابق، وبـOperationId جديد، مع الاحتفاظ بالـBaseline الأصلية وعدم إعادة مسح inventory.
- أضيف اختباران: منع تكرار Detach بعد startup recovery، والسماح بطلب Attach جديد بعد rollback لعملية Attach معلقة. يتحقق الاختباران من عدم وجود Load/Begin/Complete زائد.
- **الحالة: أضيف التنفيذ والاختبارات؛ بانتظار Actions.**


### P-06.5 — تنظيف Marker اليتيم بعد Startup Gate دون إعادة مسح Journal

- Startup inventory لا يستطيع اكتشاف Marker يتيم بعد Complete لأن السجل durable أزيل بالفعل. لذلك أضيف `CleanupOrphanedBaselineMarker(endpoint)` كعملية مستقلة: تحمل Baseline immutable، ولا تعمل إلا عند وجود Registry tree أصلية، ثم تطلب من Registry adapter التحقق من FxProperties وMarker/EndpointId/OperationId والشجرة كاملة وإزالة Marker وحده.
- بعد نجاح startup-wide gate، يستدعي Attach/Detach هذه العملية للـendpoint المطلوب قبل أي mutation عادي، دون إعادة قراءة Journal. إذا كان endpoint ضمن عمليات startup التي استُعيدت، يستهلك Detach نتيجتها مباشرة؛ وAttach يواصل بعملية جديدة بعد التأكد من عدم وجود Marker يتيم.
- أضيف اختبار يحاكي انقطاعًا بعد Complete وقبل marker cleanup، ثم Startup Gate فارغ، ثم Attach: يجب إزالة Marker بعد التحقق دون زيادة عدد قراءات Journal.
- **الحالة: أضيف التنفيذ والاختبار؛ بانتظار Actions.**


### P-06.6 — Detach يستهلك إثبات استعادة Baseline من Marker يتيم

- جعل `CleanupOrphanedBaselineMarker` يعيد هل أزيل Marker فعلًا بعد التحقق الكامل، وليس مجرد نجاح/no-op.
- إذا كان طلب Detach بعد Startup Gate يزيل Marker يتيمًا موثقًا، يعيد Success مباشرة؛ لأن وجود هذا الـMarker مع تطابق Baseline يثبت أن الاستعادة السابقة وصلت إلى Baseline وأن ما تبقى كان تنظيفًا بعد Complete. لا يبدأ Journal operation ثانية ولا يعيد كتابة Registry values.
- أضيف اختبار يثبت إزالة Marker والتحقق منه مع بقاء `Begin` صفرًا وقراءة Journal واحدة فقط (Startup Gate).
- **الحالة: أضيف التنفيذ والاختبار؛ بانتظار Actions.**


### إغلاق P-06 — توحيد Recovery Gate بين Startup وAttach وDetach وUninstall

- آخر code commit: `6b889b92048c81e1715617bf245648c1f0097a00`.
- Actions #971 (`53168222478`): `portable-core` SUCCESS (15/15 CTest)، `windows-apo-release` SUCCESS (16/16 CTest). Actions #970 شهد فشلًا أوليًا في portable-core ثم نجح job بعد إعادة تشغيله؛ #971 يعيد التحقق النهائي بعد إضافة دلالة Detach للـorphan marker.
- `StartupRecoveryService` يستدعي aggregate recovery مرة واحدة، ولا يحول Journal intents إلى endpoint IDs ولا يعيد تنفيذ Detach لكل سجل.
- الجرد الكامل يُقرأ ويُتحقق منه قبل أول Registry mutation؛ أي Load failure أو سجل مكرر/تالف/غير مدعوم يمنع startup gate.
- Production Windows adapter يفرض Journal صراحةً؛ غيابه يمنع Attach/Detach قبل أي mutation. الـtest seam القديم بقي محصورًا في fixtures غير الإنتاجية مع اختبار صريح لشرط الإنتاج.
- startup recovery ينفذ intents الأصلية حسب Kind/Stage مباشرةً عبر Executor ويحفظ endpoints المستردة: Detach المطلوب بعد استرداد Detach معلقة يعيد Success دون عملية ثانية؛ Attach بعد rollback لعملية Attach معلقة يبدأ عملية Attach جديدة بعد إغلاق القديمة وبـOperationId جديد.
- بعد startup-wide gate لا يعاد مسح Journal لكل endpoint في Uninstall/Attach/Detach. فحص Endpoint منفرد لا يرفع global gate.
- Marker orphan بعد Complete قابل للتنظيف عند أول طلب للـendpoint عبر Baseline immutable والتحقق الكامل من FxProperties/Marker/EndpointId/OperationId، دون إعادة إنشاء Journal أو الكتابة على FxProperties. إذا أزال Detach هذا الـMarker الموثق، يعتبر الطلب مستوفى ولا يبدأ Detach جديدة.
- اختبارات جديدة تغطي multi-record single scan، malformed/duplicate inventory fail-closed، missing Journal في production، recovered Attach/Detach semantics، orphan marker cleanup/retry، وعدم إعادة المسح. لم تُحذف أو تُخفف assertions.
- **P-06 مكتملة.** نقطة العمل التالية وفق السجل هي P-09 (اختبارات تكامل الإنتاج لكل Kind/Stage، load failure، invalid/multiple records، restart/retry وsame OperationId)، مع الحفاظ على P-10/P-11/P-12 للإغلاق النهائي.
- لم تُعدّل APO/DLL أو APOProcess أو مسار الصوت أو UI.


### P-09 — اختبارات تكامل Recovery للإنتاج عبر Kind/Stage وJournal دائم

- code commit: `9ca04a3605322eb4dee8eaa3a306dcbb36a91272`.
- Actions #975 (`53172890270`): `portable-core` SUCCESS (15/15 CTest)، `windows-apo-release` SUCCESS (16/16 CTest). شُغّل الاختبار الجديد `micbridge_endpoint_operation_journal_tests` في كلا المسارين ونجح.
- أضيف Integration fixture في `endpoint_operation_journal_tests.cpp` يشغّل `EndpointRecoveryEngine` و`EndpointRecoveryExecutor` و`FileEndpointOperationJournal` الفعلية مع Registry/Baseline adapters حتمية للاختبار؛ لا يستبدل Executor أو Journal بـFake.
- مصفوفة تغطي Attach وDetach لكل المراحل الخمس: `IntentPersisted`, `TemporaryKeyCreated`, `TemporaryKeyValidated`, `TemporaryKeyPublished`, `BaselineKeyRestored`. في كل حالة يتم إعداد الحالة الدائمة، إعادة إنشاء Journal/Recovery objects كما بعد process restart، ثم التحقق من الانتقالات حتى typed Complete.
- تغطي المصفوفة فشل Publish عابرًا بعد `TemporaryKeyValidated`: يبقى السجل pending بنفس OperationId/Kind/Stage، ثم تنجح إعادة المحاولة بعد إنشاء كائنات جديدة، من دون Begin أو OperationId بديل.
- أضيفت تغطية inventory متعددة السجلات باستخدام Attach وDetach مستقلين، والتحقق من إتمامهما عبر RecoverAllPending. كما أضيف سجل ثانٍ تالف إلى جانب سجل صحيح؛ يجب رفض الجرد كله قبل أي Registry value mutation مع الاحتفاظ بملف الدليل التالف.
- اختبار truncated record الموجود توسع ليشغّل Recovery Engine نفسه ويثبت رفض الجرد قبل Registry mutation. وتظل اختبارات Journal الحالية تغطي load failure وstale stage/CAS وsame OperationId والـrestart ورفض Complete بهوية مختلفة.
- تحقق الاستعادة النهائية يقارن أسماء القيم والأنواع الأصلية والـraw bytes، ويتحقق من نشر Baseline، إزالة Marker فقط، وعدم وجود pending Journal.
- لا تغييرات على production code أو APO/DLL أو APOProcess أو مسار الصوت أو UI في هذه المرحلة؛ التغيير في الاختبارات والتوثيق فقط.
- **P-09 مكتملة وفق نطاقها المسجل.** المرحلة التالية هي P-10؛ لا تبدأ P-10 إلا بخطوة مستقلة بعد مراجعة شروطها في هذا السجل.


### P-10 — تدقيق Regression وعدم إضعاف الاختبارات القديمة

- المقارنة المرجعية: نقطة بداية العمل `324b5e7d69fc5f918f45188c43443f292d721a04` مقابل code head بعد P-09 `fca386a8d7bbffd1d1511f593a41eae5d9a9f129`.
- **ملفات الاختبارات:** جميع ملفات C++ الـ17 الموجودة عند نقطة البداية ما زالت موجودة؛ لا يوجد ملف اختبار قديم محذوف. أضيف ملف واحد فقط `endpoint_recovery_plan_tests.cpp`.
- **CTest registration:** جميع أهداف CTest الـ15 الأصلية ما زالت مسجلة؛ لا هدف قديم محذوف. أضيف هدف `micbridge_endpoint_recovery_plan_tests` ليصبح الإجمالي 16 هدفًا.
- **مجموعات Registry الحساسة:** `registry_security_override_tests.cpp` بقي مطابقًا byte-for-byte (SHA `3df7c4ba16e0ed919b775c3d914ac176a41c0afc` عند الطرفين؛ 8 اختبارات و191 assertion). `windows_registry_ownership_transaction_tests.cpp` بقي مطابقًا byte-for-byte (SHA `6de929f5425b1155f91baa829293a55dd0222ab5` عند الطرفين؛ 23 اختبارًا و181 assertion). `endpoint_baseline_store_tests.cpp` بقي مطابقًا byte-for-byte (SHA `8880789e2d5940fea3dac32cfdde05f109aa5b41` عند الطرفين؛ 23 assertion). لم تُعدّل اختبارات ACL/ownership أو تُخفف.
- `endpoint_binding_tests.cpp`: 38 اختبارًا قديمًا محفوظة كلها، وأضيف 11؛ assertion count ارتفع من 271 إلى 367.
- `windows_endpoint_registry_tests.cpp`: 22 اختبارًا قديمًا محفوظة كلها، وأضيف 4؛ assertion count ارتفع من 165 إلى 239.
- `endpoint_operation_journal_tests.cpp`: 11 اختبارًا قديمًا محفوظة كلها، وأضيف 3؛ assertion count ارتفع من 116 إلى 161. الإضافات تشمل تكامل Kind/Stage وinventory corrupt/multiple والتزامن.
- `apo_command_service_tests.cpp`: عدد الاختبارات بقي 18. أربعة اختبارات Startup قديمة أُعيدت صياغتها لاختبار العقد الجديد بدلًا من التصميم الملغى الذي كان يقرأ endpoint list ثم ينفذ Detach لكل عنصر: `ProcessesEveryPendingEndpoint` و`SucceedsWhenJournalIsEmpty` و`FailsClosedWhenJournalCannotLoad` و`StopsAtFirstDetachFailure` استُبدلت باختبارات aggregate gate ورفض الفشل وعدم إعادة تنفيذ Detach. انخفض عدّ assertions النصي من 54 إلى 48 لأن تفاصيل loop/endpoint iteration لم تعد جزءًا من StartupRecoveryService؛ لكن assertions المقابلة للعقد الجديد موجودة: استدعاء aggregate مرة واحدة، نتيجة النجاح/الفشل، وعدم استدعاء Detach. هذا تغيير مقصود في مسؤولية الاختبار، وليس حذف regression صالح أو إسقاط شرط سلامة.
- `endpoint_baseline_store_tests`, `registry_security_override_tests`, و`windows_registry_ownership_transaction_tests` لم تتغير؛ بقية مجموعات الاختبارات القديمة لم تفقد test function. لا توجد إزالة أو تخفيف لـRegistry/ACL/vendor-chain assertions.
- تمت مراجعة سجل Actions #975 كتحقق سابق من CTest بعد P-09: `portable-core` 15/15 و`windows-apo-release` 16/16. هذا الدليل يسند P-09 ولا يحل محل P-11؛ P-11 سيعيد تشغيل workflow بعد إغلاق تدقيق P-10 ويراجع جميع Jobs/logs.
- **P-10 مكتملة.** لا تغييرات كود أو assertions مطلوبة بعد التدقيق؛ لم نضف اختبارات مكررة لمجرد رفع العدد. المرحلة التالية P-11: تشغيل GitHub Actions والتحقق النهائي وتسجيل run IDs ونتائج كل Job.


### P-11 — التحقق النهائي عبر GitHub Actions

- أضيف مسار `architecture/**` إلى path filters في `.github/workflows/clean-architecture-build.yml` حتى يؤدي تحديث سجل خطة Recovery إلى تشغيل التحقق النهائي؛ لم تتغير أوامر البناء أو الاختبارات أو شروطها.
- workflow commit: `2fc4d3ec0be845838a65e8672b7b5a76248171b6` على الفرع نفسه.
- تحديث سجل P-11 أدناه سيطلق `clean-architecture-build` عبر حدث push؛ لا يُعد P-11 مغلقًا حتى مراجعة جميع Jobs ونتائج CTest وسجلات الفشل إن وجدت.
- **الحالة: التحقق قيد التنفيذ.**


### P-09 — إعادة تحقق وإغلاق دليل الاختبارات (Actions #978)

- بعد فشل التشغيلين #976 و#977 في اختبار `micbridge_endpoint_operation_journal_tests`، أضيفت رسائل تشخيصية إلى حالات الفشل فقط في اختبار التكامل: scenario/Kind/Stage/failure، حالة pending record وOperationId، Marker وحالة نشر Baseline، وWin32 error عند فشل typed Complete. لم تتغير شروط النجاح أو assertions أو منطق الإنتاج.
- Commit التشخيص والاختبار: `3c480ffe623a5bdb1fd0c9705990e222ad4163dd`.
- Actions #978، Run ID `53174633743`، على commit أعلاه: **SUCCESS**.
  - `portable-core`, Job ID `164664319453`: البناء نجح؛ CTest **15/15** (100%)، و`micbridge_endpoint_operation_journal_tests` Passed.
  - `windows-apo-release`, Job ID `164664319167`: بناء Windows APO وجميع test executables نجح؛ CTest **16/16** (100%)، و`micbridge_endpoint_operation_journal_tests` Passed.
- فشل #976/#977 لم يتطلب تعديل production Recovery؛ أظهرت إعادة التشغيل بعد إضافة تشخيص الاختبار أن الاختبار يمر في كلا المسارين. لا ندعي تحديد عيب إنتاجي لم تثبته النتائج.
- **P-09 مؤكدة الإغلاق** مع نجاح اختبار التكامل في كلا المسارين بعد إعادة التحقق. لا تغيير في APO/DLL أو APOProcess أو مسار الصوت أو UI.


### P-11 — نتيجة التحقق النهائي عبر GitHub Actions

- workflow commit الذي أضاف `architecture/**` إلى path filters: `2fc4d3ec0be845838a65e8672b7b5a76248171b6`.
- commit الذي خضع للتحقق النهائي: `3c480ffe623a5bdb1fd0c9705990e222ad4163dd`.
- Actions #978، Run ID `53174633743`: **SUCCESS**؛ جميع Jobs المكتشفة انتهت بنجاح:
  - `windows-apo-release` (Job ID `164664319167`): **16/16 CTest passed**، بما فيها Windows APO COM smoke وRecovery Journal.
  - `portable-core` (Job ID `164664319453`): **15/15 CTest passed**، بما فيها Recovery Journal.
- تمت مراجعة job conclusions وخطوات CTest وسجلات التشغيل؛ لا توجد خطوات فاشلة. اكتمل بناء حزمة WebView2 ورفع artifact بنجاح ضمن Windows job.
- **P-11 مكتملة.** لا تُعلن أي مرحلة لاحقة مكتملة اعتمادًا على هذا التشغيل إلا إذا كانت ضمن الـcommit الذي اختبره.


### الحالة التالية — P-12 إغلاق السجل المؤقت

- P-12 هي الخطوة التالية الوحيدة المسماة في خطة الإغلاق: توحيد statuses والأدلة والقرارات وتوثيق commit النهائي. لم يبدأ تنفيذها بعد.
- لا يُحذف هذا السجل المؤقت دون موافقة صريحة؛ إغلاق P-12 يعني توثيق اكتمال الخطة ومراجعها، لا حذف السجل تلقائيًا.


### P-12 — إغلاق السجل المؤقت (مراجعة الاتساق)

- تم تحديث جدول **الخطة التنفيذية المقترحة** مباشرةً:
  - P-09: مكتملة، مع ربطها بنتائج Actions #978: `portable-core` 15/15 و`windows-apo-release` 16/16.
  - P-11: مكتملة، مع ربطها بالتشغيل نفسه ومراجعة جميع Jobs وlogs.
- تم تحديث الحالة العامة أعلى السجل لتطابق إغلاق P-03 إلى P-11، مع إبقاء P-12 قيد التنفيذ أثناء توثيق هذا الإغلاق.
- الأدلة النهائية:
  - كود/اختبارات P-09 وP-11: `3c480ffe623a5bdb1fd0c9705990e222ad4163dd`.
  - Actions #978 / Run ID `53174633743`: SUCCESS؛ `portable-core` 15/15، `windows-apo-release` 16/16.
  - تحديث توثيق نتائج P-09/P-11 السابق: `ca5c80f869fe3c9221c56762a24762d14e360f3d`.
- لم يُحذف السجل، ولم تُغيّر ملفات الإنتاج أو اختبارات التنفيذ ضمن P-12.
- تم تثبيت مراجعة الجدول وتوحيد الحالة في commit `374770fc0f2d82bc21a20475ba1cd2f70b459879`.
- لا توجد تغييرات إنتاجية مطلوبة لإغلاق هذا السجل؛ جميع مراحل الخطة P-03 إلى P-11 موثقة بحالاتها وأدلتها، وتمت مراجعة نتائج التحقق النهائي.
- **P-12 مكتملة.** السجل محفوظ عمدًا كمرجع تاريخي؛ لم يُحذف ولم يُنقل إلى فرع آخر.

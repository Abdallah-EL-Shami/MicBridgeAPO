# سجل عمل مؤقت — مراجعة وفصل Recovery

- الفرع: `diagnostics/apo-warning-forwarding-20261228`
- نقطة البداية: `324b5e7d69fc5f918f45188c43443f292d721a04`
- الحالة العامة: **قيد المراجعة — لم يبدأ تنفيذ الفصل**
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
| P-03 | اعتماد عقد النتائج والمسؤوليات | لم يبدأ | تعريف دقيق لـNoPending/Recovered/Failed، ودلالة Attach بعد Recovery |
| P-04 | اعتماد Recovery state machine حسب Kind + Stage | لم يبدأ | كل مرحلة لها preconditions/actions/postconditions وفشل آمن |
| P-05 | فصل التنسيق عن تنفيذ الاستعادة | لم يبدأ | Recovery تستقبل Intent الأصلي؛ لا تبدأ Journal operation جديدة ولا تبدل OperationId |
| P-06 | جعل Attach وDetach يستخدمان Recovery Gate | لم يبدأ | لا عملية جديدة ولا Registry mutation قبل معالجة pending بنجاح |
| P-07 | تحديث File Journal وواجهته عند الحاجة | لم يبدأ | الحفاظ على atomicity، التوافق المتماسك مع call sites، وعدم إسقاط pending record |
| P-08 | تحديث جميع Fake implementations | لم يبدأ | Load/Begin/BeginRecovery/UpdateStage/Complete تمثل السلوك الفعلي |
| P-09 | إضافة/تحديث اختبارات الإنتاج | لم يبدأ | Attach pending، Detach pending، كل stages، load failure، invalid/multiple records، restart/retry، same OperationId |
| P-10 | مراجعة الاختبارات القديمة وعدم إضعافها | لم يبدأ | كل regression tests القديمة محفوظة ومفهومة؛ لا حذف أو تخفيف assertions |
| P-11 | GitHub Actions والتحقق النهائي | لم يبدأ | جميع Jobs ناجحة، مراجعة logs، وتسجيل run IDs والنتائج |
| P-12 | إغلاق السجل المؤقت | لم يبدأ | تحديث الحالات والأدلة والقرارات، وتوثيق commit النهائي؛ لا حذف السجل دون موافقة |

## المسؤوليات المستهدفة مبدئيًا

- **Attach/Detach:** طلبات المستخدم/المستدعي فقط، مع Recovery Gate قبل أي mutation.
- **Recovery Gate:** يمنع بدء عملية جديدة عند وجود سجل غير معالج أو تعذر قراءة Journal.
- **EndpointRecoveryEngine:** تحميل السجل والتحقق من سلامته وتحديد المسار حسب Intent الأصلي وStage، دون تنفيذ منطق Attach/Detach كامل داخله.
- **Recovery executor / restore workflow:** تنفيذ الاستعادة أو الاستكمال idempotently باستخدام السجل الأصلي وOperationId الأصلي.
- **Registry operations:** primitives محايدة لتنفيذ التغييرات والتحقق من النتائج والملكية، دون الاعتماد على كون الاستدعاء Attach عاديًا أو Recovery.
- **Journal:** مصدر durable للحقيقة عن العملية ومرحلتها؛ لا يتم Complete إلا بعد تحقق postconditions.

هذه مسؤوليات مقترحة وليست API نهائية؛ يجب تعديلها إذا كشف الجرد عن عقود قائمة يجب الحفاظ عليها.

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

## سجل التحديثات

| التاريخ | التحديث | الحالة |
|---|---|---|
| 2026-12-31 | إنشاء سجل مؤقت قبل أي تعديل لفصل Recovery؛ نقطة البداية commit 324b5e7 | مفتوح |
| 2026-12-31 | إكمال جرد أولي عميق لـAttach/Detach/Recovery/Journal/Startup وFakes والاختبارات، وتوثيق فشل Actions #889 والفجوات المؤكدة | المراجعة مستمرة؛ لا تغييرات إنتاجية |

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
| I-01 | جرد Attach وDetach وكل نقاط دخول Recovery | قيد التنفيذ | توثيق كل call site، ترتيب الفحوصات، النتائج، وما يحدث قبل/بعد Recovery |
| I-02 | جرد EndpointRecoveryEngine | لم يبدأ | constructor، التحقق، اختيار السجل، تعدد السجلات، الأخطاء، نتائج Recovery |
| I-03 | جرد RestoreEndpointToBaseline | قيد التنفيذ | تقسيمها إلى preflight، journal coordination، mutations، ACL، verification، finalize |
| I-04 | جرد Journal interface وFile implementation | لم يبدأ | Begin/BeginRecovery/UpdateStage/LoadPendingRecords/LoadPending/Complete، atomicity وidentity |
| I-05 | جرد كل Fake/Test Journal implementations | لم يبدأ | حصر كل implementations وتحديد أيها لا يحاكي pending records أو stages |
| I-06 | جرد اختبارات Attach/Detach/Recovery/ACL/Journal | لم يبدأ | ربط كل اختبار بمسار إنتاج حقيقي أو نموذج منفصل وتحديد الفجوات |
| I-07 | مراجعة السلوك السابق للفصل | لم يبدأ | مقارنة commit السابق للفصل مع الحالي لتحديد السلوك الذي يجب الحفاظ عليه |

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

## سجل التحديثات

| التاريخ | التحديث | الحالة |
|---|---|---|
| 2026-12-31 | إنشاء سجل مؤقت قبل أي تعديل لفصل Recovery؛ نقطة البداية commit 324b5e7 | مفتوح |

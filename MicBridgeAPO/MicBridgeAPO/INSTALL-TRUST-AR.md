# التحقق اليدوي من موثوقية حزمة MicBridgeAPO

هذه التعليمات تخص **حزمة إصدار موقّعة**. لا تشغّل المثبّت من حزمة CI عادية أو من مجلد لا يحتوي على Manifest وتوقيعه.

## 1. التحقق المستقل من هوية الناشر

قبل تشغيل أي ملف من الحزمة:

1. احصل على بصمتي شهادة الناشر SHA-1 وSHA-256 من قناة مستقلة موثوقة سبق أن تحققت من هويتها، مثل صفحة المشروع الرسمية التي تصل إليها بنفسك عبر عنوان معروف لديك. لا تعتمد على نسخة هذه الوثيقة الموجودة داخل الحزمة وحدها باعتبارها مصدرًا مستقلًا.
2. استخرج الحزمة إلى مجلد محلي جديد.
3. افتح PowerShell داخل مجلد الحزمة ونفّذ:

```powershell
$s = Get-AuthenticodeSignature -FilePath .\install.ps1
$s | Format-List Status,StatusMessage,SignerCertificate
if ($null -eq $s.SignerCertificate) { throw 'No Authenticode signer certificate was found.' }
$sha256 = $s.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
$sha1 = $s.SignerCertificate.Thumbprint
"Signer SHA-256: $sha256"
"Signer SHA-1:   $sha1"
```

قارن **القيمتين كاملتين** مع القيم المنشورة عبر القناة المستقلة:

- SHA-256: `CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369`
- SHA-1: `29BAC42BFC53F2586559A9B95D1FEEB658E8891A`

قد تظهر حالة Authenticode على أنها `NotTrusted` لأن شهادة الناشر ذاتية التوقيع وغير مثبتة في مخازن الثقة. لا تقبل ذلك إلا إذا كانت هناك شهادة موقّع، وكانت البصمتان متطابقتين تمامًا، ولم تكن حالة التوقيع `HashMismatch` أو `NotSigned` أو أي حالة أخرى تدل على توقيع غير سليم. إذا اختلفت أي بصمة أو تعذر التحقق المستقل، **توقف ولا تشغّل الحزمة**.

## 2. تشغيل التثبيت الكامل

بعد إتمام المقارنة المستقلة بنجاح، شغّل `install.bat` من مجلد الحزمة بالطريقة المعتادة.

يقوم ملف `install.bat` الحالي باستدعاء المثبّت باستخدام:

```bat
powershell.exe -NoProfile -ExecutionPolicy AllSigned -File "%~dp0install.ps1"
```

سيعرض `install.ps1` بصمتي الناشر المثبتتين في داخله ويطلب منك كتابة `VERIFIED` بعد إتمام المقارنة المستقلة. هذه الكتابة **تأكيد بشري** بأنك أجريت المقارنة؛ ليست تحققًا تلقائيًا من Windows، ولا ينبغي إدخالها إذا لم تتحقق بنفسك من القيمتين.

لا تستخدم `ExecutionPolicy Bypass` لتشغيل مسار التثبيت، ولا تمرّر `-PublisherSignatureVerified` يدويًا. هذا المفتاح موجود للاستخدام الداخلي عند إعادة تشغيل المثبّت بعد التحقق البشري، وليس هو طريقة التشغيل التي يوفرها `install.bat`.

بعد التأكيد، ينفذ المثبّت بالترتيب:

- يتحقق من توقيع Authenticode لكل ملفات PowerShell ذات الامتداد `.ps1` و`.psm1` في الحزمة، ويطابق SHA-1 وSHA-256 لشهادة الناشر مع القيم المثبتة.
- يتحقق من وجود `install-manifest.json` وتوقيعه `install-manifest.p7s` وأداة التحقق.
- يتحقق من توقيع الـManifest وبصمات ملفات الحزمة، ويثبت ملفات الحزمة للاستخدام وفق آلية التحقق الموجودة.
- يمنع متابعة التثبيت إذا كانت أدلة التحقق المطلوبة غير مكتملة.
- بعد اجتياز هذه الفحوص، يطلب صلاحيات المسؤول عند الحاجة، ثم ينفذ مسار التثبيت المطلوب.

هذه الفحوص لا تجعل تأكيد `VERIFIED` آليًا؛ تبقى مسؤولية التحقق المستقل من هوية الناشر قبل تشغيل نقطة الدخول على المستخدم.

## 3. جرد نسخة قديمة دون تعديل النظام

لا تنفّذ هذا الفحص إلا من حزمة إصدار موقّعة بعد مطابقة بصمة ملف الدخول وأداة الجرد نفسيهما من قناة مستقلة موثوقة. لا تستخدم نسخة CI غير الموقّعة لهذا الغرض.

تحقق أولًا من توقيع أداة الجرد وبصمة شهادة الناشر:

```powershell
$s = Get-AuthenticodeSignature -FilePath .\tools\Inspect-MBLegacyInstallation.ps1
$s | Format-List Status,StatusMessage,SignerCertificate
if ($null -eq $s.SignerCertificate) { throw 'No inventory-script signer certificate was found.' }
$sha256 = $s.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
$sha1 = $s.SignerCertificate.Thumbprint
if ($sha256 -ne 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369' -or $sha1 -ne '29BAC42BFC53F2586559A9B95D1FEEB658E8891A') { throw 'Inventory-script publisher pin mismatch.' }
if ($s.Status -notin @([Management.Automation.SignatureStatus]::Valid,[Management.Automation.SignatureStatus]::NotTrusted)) { throw "Inventory-script signature is not intact: $($s.Status)" }

$s = Get-AuthenticodeSignature -FilePath .\install.ps1
if ($null -eq $s.SignerCertificate -or $s.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256) -ne 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369' -or $s.SignerCertificate.Thumbprint -ne '29BAC42BFC53F2586559A9B95D1FEEB658E8891A' -or $s.Status -notin @([Management.Automation.SignatureStatus]::Valid,[Management.Automation.SignatureStatus]::NotTrusted)) { throw 'Installer signature or publisher pin mismatch.' }

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Inspect-MBLegacyInstallation.ps1 | Tee-Object -FilePath .\legacy-inventory.json
```

ملاحظة: أداة الجرد تتحقق بنفسها من توقيع ملف الدخول الحالي ومن توقيع وحدة التدقيق قبل استيرادها. لا تمرّر لها مفتاح تجاوز ثقة. مع ذلك، يجب مطابقة بصمة ملف الدخول يدويًا من قناة مستقلة قبل تشغيله؛ فالفحص الذاتي لا يثبت موثوقية نسخة استُبدلت قبل بدء PowerShell.

أرسل ملف `legacy-inventory.json` للمراجعة قبل أي إزالة. الأداة لا تحذف ملفات أو مفاتيح Registry، ولا تستعيد `backup.json` أو أي نسخة احتياطية. إذا ظهر `ReviewRequired` أو أي عنصر `Ambiguous` أو `ForeignOrSharedServer` أو `ReparsePointPreserved`، فلا تحذف ذلك العنصر. التقرير جرد فقط ولا يمنح تصريح تنظيف.

## 4. حدود هذا المسار

- لا تثبّت هذه الخطوة الشهادة في Root أو Trusted Publishers تلقائيًا، ولا تغيّر إعدادات Windows.
- لا تعتبر `ExecutionPolicy` حدًا أمنيًا؛ الحماية هنا تعتمد على التحقق اليدوي المستقل، وتوقيعات الملفات، وبصمات الناشر، والتحقق من الـManifest.
- يوجد مشغّل Native fail-closed scaffold ومكوّن منفصل للتحقق من توقيع الناشر، لكن التحقق المنفصل **غير مربوط بالمشغّل حاليًا**. كما أن التحقق من الـManifest وتسليم التشغيل الموثوق عبر Native Bootstrap لم يكتمل. لذلك لا تصف Native Bootstrap بأنه مكتمل أو بأنه يوفر حاليًا حد الثقة المستقل المقصود.
- المسار الحالي يعتمد على تأكيد الناشر اليدوي خارج الحزمة ثم فحوص المثبّت المذكورة أعلاه. وهو لا يوفر ضمانًا مكافئًا لمشغّل Native مكتمل ضد مسؤول نظام محلي خبيث أو تغيير متزامن بعد الفحص؛ أبقِ الجهاز والحزمة تحت سيطرتك أثناء التحقق والتثبيت.
- نجاح CI لا يثبت أن APO يعمل على الميكروفون الحقيقي؛ يلزم اختبار عملي منفصل بعد تجهيز حزمة إصدار موقّعة.
- لا تنشئ شهادة جديدة لكل إصدار. أعد استخدام شهادة الناشر الحالية وفق سياسة المشروع.

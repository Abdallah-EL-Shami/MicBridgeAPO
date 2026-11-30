# التحقق اليدوي من موثوقية حزمة MicBridgeAPO

## حالة مشغّل التثبيت

ملف `install.bat` في هذه النسخة **لا يشغّل التثبيت**؛ فهو يشغّل `install.ps1` من دون الإقرار المطلوب `-PublisherSignatureVerified`، ولذلك يتوقف المثبّت عمدًا قبل أي رفع صلاحيات أو تعديل للنظام. لا تضغط عليه باعتباره مسار التثبيت العامل.

المسار المتاح حاليًا هو فحص يدوي لملف الدخول ثم تشغيل أمر PowerShell المباشر أدناه. هذا ليس بديلًا عن Bootstrap أصلي موثوق، ولا يغلق حد الثقة المستقل بالكامل.

## قبل تشغيل المثبّت

1. استخرج الحزمة إلى مجلد محلي جديد.
2. احصل على بصمتي شهادة الإصدار من **قناة مستقلة موثوقة** عن الحزمة نفسها. لا تعتمد على ملف التعليمات أو القيم الموجودة داخل الحزمة وحدها باعتبارها قناة مستقلة.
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

لشهادة الإصدار الحالية، القيم المنشورة في إعدادات المشروع هي:

- SHA-256: `CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369`
- SHA-1: `29BAC42BFC53F2586559A9B95D1FEEB658E8891A`

لا تتابع إلا بعد مطابقة القيمتين مع القيم التي حصلت عليها من القناة المستقلة. قد تكون حالة Authenticode هي `NotTrusted` لأن الشهادة ذاتية التوقيع وغير مثبتة في مخازن الثقة؛ لا تقبل `HashMismatch` أو `NotSigned` أو غياب شهادة الموقّع أو اختلاف أي بصمة.

## تشغيل التثبيت بعد التحقق اليدوي

بعد إتمام المقارنة المستقلة فقط، نفّذ الأمر التالي من مجلد الحزمة:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -PublisherSignatureVerified
```

المعامل `-PublisherSignatureVerified` إقرار يدوي بأنك أجريت المقارنة؛ لا يجري هذا الأمر تحققًا مستقلًا من مصدر القيم التي قارنتها. قبل طلب UAC أو إجراء تغييرات، يعيد المثبّت فحص توقيع ملفات PowerShell وبصمات شهادة الناشر، ثم يتحقق من توقيع Manifest وبصمات ملفات الحزمة. يعيد المثبّت تشغيل نفسه بصلاحيات مرتفعة وينتظر نتيجة العملية المرتفعة.

استخدام `ExecutionPolicy Bypass` ليس حدًا أمنيًا ولا يتجاوز فحوص التوقيع والبصمات الداخلية. لا تستخدمه إلا بعد إتمام التحقق اليدوي السابق، مع إبقاء الجهاز والحزمة تحت سيطرتك أثناء العملية.

## جرد النسخة القديمة دون تعديل النظام

لا تنفّذ هذا الفحص إلا من حزمة إصدار موقّعة بعد مطابقة بصمة ملف الدخول وأداة الجرد نفسيهما مع قناة مستقلة. لا تستخدم نسخة CI غير الموقّعة لهذا الغرض.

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

أداة الجرد تتحقق بنفسها من توقيع ملف الدخول الحالي ومن توقيع وحدة التدقيق قبل استيرادها. لا تمرّر لها مفتاح تجاوز ثقة. مع ذلك، يجب مطابقة بصمة ملف الدخول يدويًا من قناة مستقلة قبل تشغيله؛ فالفحص الذاتي لا يثبت موثوقية نسخة استُبدلت قبل بدء PowerShell.

أرسل ملف `legacy-inventory.json` للمراجعة قبل أي إزالة. الأداة لا تحذف ملفات أو مفاتيح Registry، ولا تستعيد `backup.json` أو أي نسخة احتياطية. إذا ظهر `ReviewRequired` أو أي عنصر `Ambiguous` أو `ForeignOrSharedServer` أو `ReparsePointPreserved`، لا تحذف ذلك العنصر. التقرير جرد فقط ولا يمنح تصريح تنظيف.

## حدود هذا المسار

- لا تثبّت الشهادة في Root أو Trusted Publishers تلقائيًا، ولا تغيّر إعدادات Windows.
- هذا المسار اليدوي ليس مكافئًا لمشغّل Native موثوق ضد مسؤول نظام محلي خبيث أو تغيير متزامن بعد الفحص.
- تصميم الـNative Bootstrap الحالي ما زال scaffold يفشل مغلقًا؛ التحقق من التوقيع، والتحقق من Manifest/CMS، وتثبيت ملفات الحزمة، وتسليم التنفيذ الآمن لم تكتمل بعد. لذلك لا تصف هذه النسخة بأنها تملك Bootstrap مستقلًا مكتملًا.
- نجاح CI لا يعني أن APO يعمل على الميكروفون الحقيقي؛ يلزم اختبار عملي منفصل بعد تجهيز حزمة موقعة.
- لا تنشئ شهادة جديدة لكل إصدار. أعد استخدام شهادة الناشر الحالية وفق سياسة المشروع.

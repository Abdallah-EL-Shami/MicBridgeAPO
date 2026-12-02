# التحقق من موثوقية حزمة MicBridgeAPO

يبدأ `install.bat` مرحلة تجهيز التطبيق عبر `setup.ps1`. لا يعتمد هذا الجزء على وجود ميكروفون، ولا يسجل APO أو يغيّر خصائص أجهزة الصوت.

قبل استيراد أي وحدة من الحزمة، يتحقق `setup.ps1` من توقيع كل ملفات PowerShell ومن تطابق بصمة الناشر SHA-1 وSHA-256 مع القيم المثبتة داخل مسار التحقق. بعد ذلك يتحقق من توقيع Manifest وبصمات ملفات الحزمة، ثم يعيد فحص النسخة المنسوخة قبل نشر مجلد الإصدار وإنشاء اختصاري سطح المكتب. لا يقبل السكربت ملفًا غير موقع أو محتوى تغيّر بعد التوقيع، ولا يستخدم مفتاح تجاوز يدويًا.

- SHA-256 للناشر: `CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369`
- SHA-1 للناشر: `29BAC42BFC53F2586559A9B95D1FEEB658E8891A`

قد يعرض Windows PowerShell مطالبة الناشر المعتادة عند تشغيل سكربت موقّع بشهادة غير مثبتة في مخزن الثقة. لا تستخدم `ExecutionPolicy Bypass` لتجاوز هذه المطالبة. كما أن نجاح تجهيز الواجهات لا يعني أن APO رُبط بجهاز أو أنه يعمل؛ تطبيق المعالجة عملية مستقلة تبدأ من نافذة اختيار الأجهزة بعد التحقق من Endpoint ID وتأكيد المستخدم.

## جرد النسخة القديمة دون تعديل النظام

لا تنفّذ هذا الفحص إلا من حزمة إصدار موقّعة بعد مطابقة بصمة ملف الدخول وأداة الجرد نفسيهما. لا تستخدم نسخة CI غير الموقّعة لهذا الغرض.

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

أرسل ملف `legacy-inventory.json` للمراجعة قبل أي إزالة. الأداة لا تحذف ملفات أو مفاتيح Registry، ولا تستعيد `backup.json` أو أي نسخة احتياطية. إذا ظهر `ReviewRequired` أو أي عنصر `Ambiguous` أو `ForeignOrSharedServer` أو `ReparsePointPreserved`، لا تحذف ذلك العنصر. التقرير جرد فقط ولا يمنح تصريح تنظيف.

## حدود هذا المسار

- لا تثبّت هذه الخطوة الشهادة في Root أو Trusted Publishers تلقائيًا، ولا تغيّر إعدادات Windows.
- لا تعتبر `ExecutionPolicy` حدًا أمنيًا؛ التحقق يعتمد على التوقيع والبصمات المثبتة.
- هذا المسار يقلل تعقيد Native Bootstrap، لكنه لا يوفر ضمانًا مكافئًا لمشغّل Native موثوق ضد مسؤول نظام محلي خبيث أو تغيير متزامن بعد الفحص. يجب إبقاء الجهاز والحزمة تحت سيطرتك أثناء التحقق والتثبيت.
- لا يعني نجاح CI أن APO يعمل على الميكروفون الحقيقي؛ يلزم اختبار عملي منفصل بعد تجهيز حزمة موقعة.
- لا تنشئ شهادة جديدة لكل إصدار. أعد استخدام شهادة الناشر الحالية وفق سياسة المشروع.

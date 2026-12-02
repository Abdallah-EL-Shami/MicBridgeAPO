# MicBridge modern status UI (Windows PowerShell 5.1 compatible)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$dir = Join-Path $env:ProgramData 'MicBridgeAPO'
$statusFile = Join-Path $dir 'status.txt'
$ctrlFile = Join-Path $dir 'control.ini'
$inv = [Globalization.CultureInfo]::InvariantCulture
$script:lastTx = $null
$script:lastTxAt = [DateTime]::UtcNow
$script:lastUnderruns = $null
$script:lastUnderrunAt = $null
$script:lastCpuAt = [DateTime]::UtcNow
$script:lastCpuSeconds = $null
$script:cpuPercent = $null

function Read-Status {
    $h = @{}
    try {
        $fs = New-Object IO.FileStream($statusFile, 'Open', 'Read', 'ReadWrite,Delete')
        try { $txt = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
        foreach ($l in ($txt -split "\`n")) { $p = $l.Trim() -split '=', 2; if ($p.Count -eq 2) { $h[$p[0]] = $p[1] } }
    } catch {}
    return $h
}
function Get-Enabled {
    try { return -not ((Get-Content $ctrlFile -Raw) -match 'Enabled\s*=\s*0') } catch { return $true }
}
function Set-Enabled([int]$v) { [IO.File]::WriteAllText($ctrlFile, "[Control]\`r\`nEnabled=$v\`r\`n") }
function Num($h, $k) { try { return [double]::Parse($h[$k], $inv) } catch { return 0 } }

function Update-AudioDgCpu {
    $now = [DateTime]::UtcNow
    try {
        $procs = @(Get-Process -Name audiodg -ErrorAction Stop)
        $cpuSeconds = 0.0
        foreach ($p in $procs) { $cpuSeconds += $p.TotalProcessorTime.TotalSeconds }
        if ($null -ne $script:lastCpuSeconds) {
            $elapsed = ($now - $script:lastCpuAt).TotalSeconds
            if ($elapsed -gt 0.1) {
                $script:cpuPercent = [Math]::Max(0,[Math]::Min(100, (($cpuSeconds - $script:lastCpuSeconds) / $elapsed / [Math]::Max(1,[Environment]::ProcessorCount)) * 100))
            }
        }
        $script:lastCpuSeconds = $cpuSeconds
        $script:lastCpuAt = $now
    } catch {
        $script:cpuPercent = $null
        $script:lastCpuSeconds = $null
        $script:lastCpuAt = $now
    }
}

$appVersion = '0.1.1-dev'
$script:uiFont = New-Object Drawing.Font('Segoe UI', 9)
$script:mutedFont = New-Object Drawing.Font('Segoe UI', 8)
$script:headingFont = New-Object Drawing.Font('Segoe UI Semibold', 10)
$script:valueFont = New-Object Drawing.Font('Segoe UI Semibold', 11)

$form = New-Object Windows.Forms.Form
$form.Text = "MicBridge v$appVersion"
$form.Size = New-Object Drawing.Size(620, 630)
$form.MinimumSize = New-Object Drawing.Size(620, 630)
$form.MaximumSize = New-Object Drawing.Size(620, 630)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'None'
$form.MaximizeBox = $false
$form.RightToLeft = 'Yes'
$form.RightToLeftLayout = $true
$form.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$form.Font = $script:uiFont
$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(105,55,135,245),2)
    $rect = New-Object Drawing.Rectangle(1,1,($form.ClientSize.Width-3),($form.ClientSize.Height-3))
    $d = [Math]::Min(56,[Math]::Min($rect.Width,$rect.Height))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc($rect.Left,$rect.Top,$d,$d,180,90)
    $path.AddArc(($rect.Right-$d),$rect.Top,$d,$d,270,90)
    $path.AddArc(($rect.Right-$d),($rect.Bottom-$d),$d,$d,0,90)
    $path.AddArc($rect.Left,($rect.Bottom-$d),$d,$d,90,90)
    $path.CloseFigure()
    $g.DrawPath($pen,$path)
    $path.Dispose(); $pen.Dispose()
})

# Custom rounded dark window chrome; compatible with Windows 10 / PowerShell 5.1.
$form.Region = $null
$script:chromeSource = @'
using System;
using System.Runtime.InteropServices;
public static class MicBridgeWindowDrag {
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    public static void BeginDrag(IntPtr handle) { ReleaseCapture(); SendMessage(handle, 0x00A1, new IntPtr(2), IntPtr.Zero); }
}
'@
if (-not ('MicBridgeWindowDrag' -as [type])) { Add-Type -TypeDefinition $script:chromeSource }
$script:windowRadius = 28
$form.Add_Resize({
    if ($form.Width -lt 2 -or $form.Height -lt 2) { return }
    $gp = New-Object Drawing.Drawing2D.GraphicsPath
    $d = [Math]::Min($script:windowRadius * 2, [Math]::Min($form.Width,$form.Height))
    $gp.AddArc(0,0,$d,$d,180,90)
    $gp.AddArc(($form.Width-$d),0,$d,$d,270,90)
    $gp.AddArc(($form.Width-$d),($form.Height-$d),$d,$d,0,90)
    $gp.AddArc(0,($form.Height-$d),$d,$d,90,90)
    $gp.CloseFigure()
    if ($form.Region) { $form.Region.Dispose() }
    $form.Region = New-Object Drawing.Region($gp)
    $gp.Dispose()
})
$titleBar = New-Object Windows.Forms.Panel
$titleBar.Location = New-Object Drawing.Point(0,0)
$titleBar.Size = New-Object Drawing.Size(620,48)
$titleBar.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$form.Controls.Add($titleBar)
$titleText = New-Object Windows.Forms.Label
$titleText.Text = '◉  MicBridge APO'
$titleText.Location = New-Object Drawing.Point(18,7)
$titleText.Size = New-Object Drawing.Size(470,34)
$titleText.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
$titleText.ForeColor = [Drawing.Color]::FromArgb(235,243,255)
$titleText.TextAlign = 'MiddleLeft'
$titleBar.Controls.Add($titleText)
$minButton = New-Object Windows.Forms.Button
$minButton.Text = '—'; $minButton.Size = New-Object Drawing.Size(42,32)
$minButton.Location = New-Object Drawing.Point(520,8)
$minButton.FlatStyle = 'Flat'; $minButton.FlatAppearance.BorderSize = 0
$minButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$minButton.ForeColor = [Drawing.Color]::FromArgb(170,190,220)
$minButton.Add_Click({ $form.WindowState = 'Minimized' })
$titleBar.Controls.Add($minButton)
$closeButton = New-Object Windows.Forms.Button
$closeButton.Text = '×'; $closeButton.Size = New-Object Drawing.Size(42,32)
$closeButton.Location = New-Object Drawing.Point(566,8)
$closeButton.FlatStyle = 'Flat'; $closeButton.FlatAppearance.BorderSize = 0
$closeButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$closeButton.ForeColor = [Drawing.Color]::FromArgb(190,205,230)
$closeButton.Add_Click({ $form.Close() })
$titleBar.Controls.Add($closeButton)
$titleBar.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeWindowDrag]::BeginDrag($form.Handle) } })
$titleText.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeWindowDrag]::BeginDrag($form.Handle) } })

function Set-RoundedCorners($control, [int]$radius = 16) {
    $handler = {
        param($sender, $eventArgs)
        if ($sender.Width -le 0 -or $sender.Height -le 0) { return }
        $path = New-Object Drawing.Drawing2D.GraphicsPath
        $d = [Math]::Min($radius * 2, [Math]::Min($sender.Width, $sender.Height))
        $rects = @(
            (New-Object Drawing.Rectangle($sender.Left, $sender.Top, $d, $d)),
            (New-Object Drawing.Rectangle(($sender.Right - $d), $sender.Top, $d, $d)),
            (New-Object Drawing.Rectangle(($sender.Right - $d), ($sender.Bottom - $d), $d, $d)),
            (New-Object Drawing.Rectangle($sender.Left, ($sender.Bottom - $d), $d, $d))
        )
        $path.AddArc($rects[0],180,90); $path.AddArc($rects[1],270,90)
        $path.AddArc($rects[2],0,90); $path.AddArc($rects[3],90,90)
        $path.CloseFigure()
        if ($sender.Region) { $sender.Region.Dispose() }
        $sender.Region = New-Object Drawing.Region($path)
        $path.Dispose()
    }.GetNewClosure()
    $control.Add_Resize($handler)
    & $handler $control $null
}
function New-Card([int]$x,[int]$y,[int]$w,[int]$h) {
    $p = New-Object Windows.Forms.Panel
    $p.Location = New-Object Drawing.Point($x,($y + 48))
    $p.Size = New-Object Drawing.Size($w,$h)
    $p.BackColor = [Drawing.Color]::FromArgb(22,32,51)
    $p.Padding = New-Object Windows.Forms.Padding(12)
    Set-RoundedCorners $p 15
    $form.Controls.Add($p)
    return $p
}
function New-CardLabel($parent,[int]$x,[int]$y,[int]$w,[int]$h,[string]$fontKind = 'normal') {
    $l = New-Object Windows.Forms.Label
    $l.Location = New-Object Drawing.Point($x,$y)
    $l.Size = New-Object Drawing.Size($w,$h)
    $l.TextAlign = [Drawing.ContentAlignment]::MiddleRight
    $l.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
    switch ($fontKind) {
        'heading' { $l.Font = $script:headingFont }
        'value' { $l.Font = $script:valueFont }
        'muted' { $l.Font = $script:mutedFont; $l.ForeColor = [Drawing.Color]::FromArgb(151,169,198) }
        default { $l.Font = $script:uiFont }
    }
    $parent.Controls.Add($l)
    return $l
}

$header = New-Card 18 16 538 74
$lblTitle = New-CardLabel $header 14 8 490 28 'heading'
$lblTitle.Text = 'حالة MicBridge'
$lblSubtitle = New-CardLabel $header 14 38 490 22 'muted'
$lblSubtitle.Text = 'مراقبة الاتصال والمعالجة الصوتية في الوقت الفعلي'

$stateCard = New-Card 18 102 538 76
$lblState = New-CardLabel $stateCard 14 8 490 30 'value'
$lblState.Text = 'الحالة: جارٍ قراءة حالة الصوت'
$lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$lblStateDetail = New-CardLabel $stateCard 14 39 490 22 'muted'
$lblStateDetail.Text = 'يتم تحديث البيانات تلقائياً'

$ioCard = New-Card 18 190 260 82
$lblIoTitle = New-CardLabel $ioCard 12 7 224 22 'heading'
$lblIoTitle.Text = 'نقل الصوت'
$lblIo = New-CardLabel $ioCard 12 34 224 30 'value'
$lblIo.Text = 'الإرسال: - | الاستقبال: -'

$qualityCard = New-Card 296 190 260 82
$lblQualityTitle = New-CardLabel $qualityCard 12 7 224 22 'heading'
$lblQualityTitle.Text = 'جودة الاتصال:'
$lblQuality = New-CardLabel $qualityCard 12 34 224 30 'value'
$lblQuality.Text = 'لا توجد جلسة نشطة'

$latCard = New-Card 18 284 260 76
$lblLatTitle = New-CardLabel $latCard 12 6 224 20 'heading'
$lblLatTitle.Text = 'التأخير الإضافي'
$lblLat = New-CardLabel $latCard 12 29 224 30 'value'
$lblLat.Text = '—'

$cpuCard = New-Card 296 284 260 76
$lblCpuTitle = New-CardLabel $cpuCard 12 6 224 20 'heading'
$lblCpuTitle.Text = 'AudioDG التقريبي'
$lblCpu = New-CardLabel $cpuCard 12 29 224 30 'value'
$lblCpu.Text = '—'

$formatCard = New-Card 18 372 538 58
$lblFmtTitle = New-CardLabel $formatCard 14 4 490 18 'muted'
$lblFmtTitle.Text = 'تنسيق الصوت'
$lblFmt = New-CardLabel $formatCard 14 22 490 27 'value'
$lblFmt.Text = '—'

$warningCard = New-Card 18 442 538 34
$warningCard.BackColor = [Drawing.Color]::FromArgb(48,34,29)
Set-RoundedCorners $warningCard 12
$lblWarn = New-CardLabel $warningCard 10 2 510 27
$lblWarn.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
$lblWarn.Text = ''

$endpointCard = New-Object Windows.Forms.Panel
$endpointCard.Location = New-Object Drawing.Point(18,486)
$endpointCard.Size = New-Object Drawing.Size(538,34)
$endpointCard.BackColor = [Drawing.Color]::FromArgb(22,32,51)
Set-RoundedCorners $endpointCard 12
$form.Controls.Add($endpointCard)
$lblEndpoint = New-Object Windows.Forms.Label
$lblEndpoint.Location = New-Object Drawing.Point(10,2)
$lblEndpoint.Size = New-Object Drawing.Size(510,28)
$lblEndpoint.Font = $script:mutedFont
$lblEndpoint.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$lblEndpoint.TextAlign = 'MiddleRight'
$lblEndpoint.AutoEllipsis = $true
$lblEndpoint.Text = 'الجهاز المرتبط فعلياً: غير متاح من المحرك'
$endpointCard.Controls.Add($lblEndpoint)

$btn = New-Object Windows.Forms.Button
$btn.Location = New-Object Drawing.Point(18, 532)
$btn.Size = New-Object Drawing.Size(538, 40)
$btn.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
$btn.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btn.FlatAppearance.BorderSize = 0
$btn.BackColor = [Drawing.Color]::FromArgb(20,112,238)
$btn.ForeColor = [Drawing.Color]::White
$btn.Cursor = [Windows.Forms.Cursors]::Hand
$form.Controls.Add($btn)
Set-RoundedCorners $btn 18
$btn.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(38,135,255)
$btn.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(12,91,205)
$btn.Add_MouseEnter({ $btn.BackColor = [Drawing.Color]::FromArgb(38,135,255) })
$btn.Add_MouseLeave({ $btn.BackColor = [Drawing.Color]::FromArgb(20,112,238) })

function Refresh-Ui {
    $enabled = Get-Enabled
    if ($enabled) { $btn.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي' } else { $btn.Text = 'تشغيل المعالجة' }
    $h = Read-Status
    $fresh = $false
    if ($h.ContainsKey('ts')) {
        try { $age = ([DateTime]::UtcNow - [DateTime]::FromFileTimeUtc([int64]$h['ts'])).TotalSeconds; $fresh = ($age -lt 3.5) } catch {}
    }
    $lblWarn.Text = ''
    if (-not $fresh -or $h['state'] -eq 'IDLE') {
        $lblState.Text = 'الحالة: انتظار استخدام الميكروفون'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(75,85,99)
        $lblStateDetail.Text = if ($enabled) { 'المعالجة مفعلة؛ بانتظار تدفق صوت من تطبيق يستخدم الميكروفون' } else { 'المعالجة متوقفة بأمرك؛ يمر الصوت الأصلي' }
        $lblIo.Text = 'الإرسال: — | الاستقبال: —'
        $lblQuality.Text = 'لا توجد جلسة نشطة'
        $lblLat.Text = '—'
        $lblCpu.Text = '—'
        $lblFmt.Text = '—'
        $lblEndpoint.Text = 'الجهاز المرتبط فعلياً: غير متاح — لا توجد بيانات محرك حديثة'
        return
    }
    $endpointId = [string]$h['endpointId']
    if ([string]::IsNullOrWhiteSpace($endpointId) -or $endpointId -eq 'UNAVAILABLE') {
        $lblEndpoint.Text = 'الجهاز المرتبط فعلياً: غير متاح من سياق APO الحالي'
    } else {
        $lblEndpoint.Text = 'الجهاز المرتبط فعلياً: ' + $endpointId
    }

    switch ($h['state']) {
        'PROCESSING' { $lblState.Text = 'الحالة: المعالجة تعمل'; $lblState.ForeColor = [Drawing.Color]::FromArgb(65,224,174); $lblStateDetail.Text = 'تم رصد جلسة معالجة نشطة' }
        'FALLBACK'   { $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112); $lblStateDetail.Text = 'لا تصل بيانات صوت معالجة من Cantabile' }
        'BYPASS'     { $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198); $lblStateDetail.Text = 'تم إيقاف المعالجة من واجهة MicBridge' }
        'DISABLED'   { $lblState.Text = 'الحالة: المعالجة معطلة'; $lblState.ForeColor = [Drawing.Color]::FromArgb(90,100,115); $lblStateDetail.Text = 'راجع إعدادات التشغيل' }
        default      { $lblState.Text = 'الحالة: ' + $h['state']; $lblState.ForeColor = [Drawing.Color]::FromArgb(75,85,99); $lblStateDetail.Text = 'حالة المحرك الصوتي' }
    }

    $tx = [long](Num $h 'tx')
    $rx = [long](Num $h 'rx')
    $now = [DateTime]::UtcNow
    if ($null -eq $script:lastTx -or $tx -ne $script:lastTx) { $script:lastTxAt = $now }
    $script:lastTx = $tx
    $sendOk = (($now - $script:lastTxAt).TotalSeconds -lt 3.0) -and ($tx -gt 0)
    $receiveOk = ($h['state'] -eq 'PROCESSING') -and ($rx -gt 0)
    $sendText = if ($sendOk) { 'يعمل' } else { 'لا توجد بيانات' }
    $receiveText = if ($receiveOk) { 'يعمل' } else { 'لا تصل بيانات' }
    $lblIo.Text = "الإرسال: $sendText | الاستقبال: $receiveText"

    $underruns = [long](Num $h 'underruns')
    if ($null -eq $script:lastUnderruns -or $underruns -lt $script:lastUnderruns) {
        $script:lastUnderruns = $underruns
    } else {
        if ($underruns -gt $script:lastUnderruns) { $script:lastUnderrunAt = $now }
        $script:lastUnderruns = $underruns
    }
    $recentUnderrun = ($null -ne $script:lastUnderrunAt) -and (($now - $script:lastUnderrunAt).TotalSeconds -lt 5.0)
    if ($h['state'] -eq 'PROCESSING' -and -not $recentUnderrun) {
        $lblQuality.Text = 'جيدة'; $lblQuality.ForeColor = [Drawing.Color]::FromArgb(22,120,75)
    } elseif ($h['state'] -eq 'PROCESSING') {
        $lblQuality.Text = 'متقطعة'; $lblQuality.ForeColor = [Drawing.Color]::FromArgb(190,105,20)
    } else {
        $lblQuality.Text = 'غير مستقرة'; $lblQuality.ForeColor = [Drawing.Color]::FromArgb(190,105,20)
    }

    $lat = (Num $h 'bufMs') + (Num $h 'blockMs')
    $lblLat.Text = ('{0:N0} ms' -f $lat)
    Update-AudioDgCpu
    if ($null -ne $script:cpuPercent) { $lblCpu.Text = ('{0:N1}%' -f $script:cpuPercent) }
    else { $lblCpu.Text = 'غير متاح' }
    $lblFmt.Text = ('{0:N0} Hz  ·  {1:N0} قناة' -f (Num $h 'rate'), (Num $h 'ch'))
    if ($h['bind'] -eq '0') { $lblWarn.Text = 'تعذر فتح منفذ الاستقبال؛ راجع سجل الصوت.' }
}
$btn.Add_Click({
    try { if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }; Refresh-Ui }
    catch { [Windows.Forms.MessageBox]::Show("تعذر تغيير الحالة: $($_.Exception.Message)", 'MicBridge') | Out-Null }
})
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Refresh-Ui })
$timer.Start()
Refresh-Ui
[void]$form.ShowDialog()

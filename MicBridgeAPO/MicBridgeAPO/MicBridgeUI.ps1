# MicBridge Capture Device Manager - read-only discovery prototype
# Windows PowerShell 5.1; discovery and selection do not modify the system.
$ErrorActionPreference = 'Stop'

# UI/discovery diagnostics are deliberately outside the audio real-time callback.
# Select a writable durable log before showing the UI. ProgramData is preferred;
# TEMP is an explicit fallback, never a silent loss of diagnostic events.
$script:uiLogPrimaryPath = Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'MicBridge-UI.log'
$script:uiLogFallbackPath = Join-Path $env:TEMP 'MicBridgeAPO-MicBridge-UI.log'
$script:uiLogPath = $null
function Test-UiLogPath {
    param([Parameter(Mandatory=$true)][string]$Path)
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop)
    }
    $stream = New-Object IO.FileStream($Path,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
    $stream.Dispose()
}
try {
    Test-UiLogPath -Path $script:uiLogPrimaryPath
    $script:uiLogPath = $script:uiLogPrimaryPath
} catch {
    $primaryLogError = $_.Exception.ToString()
    try {
        Test-UiLogPath -Path $script:uiLogFallbackPath
        $script:uiLogPath = $script:uiLogFallbackPath
    } catch {
        throw "MicBridge Device Manager cannot start because neither diagnostic log is writable. Primary='$script:uiLogPrimaryPath'; PrimaryError='$primaryLogError'; Fallback='$script:uiLogFallbackPath'; FallbackError='$($_.Exception.ToString())'"
    }
}
$script:uiLogSequence = [long]0
function Write-UiLog {
    param([Parameter(Mandatory=$true)][string]$Stage,[Parameter(Mandatory=$true)][string]$Outcome,[string]$Detail='')
    $sequence = [System.Threading.Interlocked]::Increment([ref]$script:uiLogSequence)
    $safeStage = ($Stage -replace '[\r\n\t]+',' ').Trim()
    $safeOutcome = ($Outcome -replace '[\r\n\t]+',' ').Trim()
    $safeDetail = ($Detail -replace '[\r\n\t]+',' ').Trim()
    $line = '{0} seq={1} [PID={2}] [TID={3}] stage="{4}" outcome="{5}" detail="{6}"' -f [DateTimeOffset]::Now.ToString('o'),$sequence,$PID,[Threading.Thread]::CurrentThread.ManagedThreadId,($safeStage -replace '"','\"'),($safeOutcome -replace '"','\"'),($safeDetail -replace '"','\"')
    try {
        Add-Content -LiteralPath $script:uiLogPath -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        $writeError = $_.Exception.ToString()
        if ([string]::Equals($script:uiLogPath,$script:uiLogPrimaryPath,[StringComparison]::OrdinalIgnoreCase)) {
            try {
                Test-UiLogPath -Path $script:uiLogFallbackPath
                $script:uiLogPath = $script:uiLogFallbackPath
                Add-Content -LiteralPath $script:uiLogPath -Value ('{0} seq={1} [PID={2}] stage="Logging.Failover" outcome="FALLBACK" detail="Primary log write failed: {3}"' -f [DateTimeOffset]::Now.ToString('o'),$sequence,$PID,($writeError -replace '[\r\n\t]+',' ' -replace '"','\"')) -Encoding UTF8 -ErrorAction Stop
                Add-Content -LiteralPath $script:uiLogPath -Value $line -Encoding UTF8 -ErrorAction Stop
            } catch {
                throw "MicBridge diagnostic logging failed on both destinations. Primary='$script:uiLogPrimaryPath'; Fallback='$script:uiLogFallbackPath'; PrimaryError='$writeError'; FallbackError='$($_.Exception.ToString())'"
            }
        } else {
            throw "MicBridge diagnostic log write failed. Path='$script:uiLogPath'; Error='$writeError'"
        }
    }
}
Write-UiLog -Stage 'UI.Startup' -Outcome 'ENTER' -Detail ('script={0}; logPath={1}' -f $PSCommandPath,$script:uiLogPath)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

if (-not ('MicBridge.DeviceDiscovery' -as [type])) {
    $source = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace MicBridge {
    public sealed class CaptureEndpoint {
        public string Id { get; set; }
        public string Name { get; set; }
        public uint State { get; set; }
        public string NameReadError { get; set; }
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PropertyKey { public Guid fmtid; public uint pid; }

    [StructLayout(LayoutKind.Explicit)]
    internal struct PropVariant {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr pointer;
    }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, uint stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, uint role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr client);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr client);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, out IntPtr instance);
        [PreserveSig] int OpenPropertyStore(uint access, out IPropertyStore properties);
        [PreserveSig] int GetId(out IntPtr id);
        [PreserveSig] int GetState(out uint state);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    public static class DeviceDiscovery {
        private static readonly Guid EnumeratorClsid = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        private static readonly Guid FriendlyNameFormat = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0");
        private const int VT_LPWSTR = 31;
        private const int VT_BSTR = 8;
        private const uint DEVICE_STATE_ACTIVE = 0x1;
        private const uint DEVICE_STATE_ALL = 0xF;

        // The visible device list mirrors active Recording endpoints. Verification
        // deliberately uses the all-states overload so a disabled endpoint is
        // distinguished from an endpoint that disappeared.
        public static CaptureEndpoint[] GetCaptureEndpoints() {
            return GetCaptureEndpoints(DEVICE_STATE_ALL);
        }

        public static CaptureEndpoint[] GetCaptureEndpoints(uint stateMask) {
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(EnumeratorClsid));
            IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)instance;
            IMMDeviceCollection collection = null;
            var results = new List<CaptureEndpoint>();
            try {
                if (stateMask == DEVICE_STATE_ALL) {
                    Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(1, 0xF, out collection));
                } else {
                    Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(1, stateMask, out collection));
                }
                uint count;
                Marshal.ThrowExceptionForHR(collection.GetCount(out count));
                for (uint i = 0; i < count; i++) {
                    IMMDevice device = null;
                    IPropertyStore store = null;
                    IntPtr idPtr = IntPtr.Zero;
                    try {
                        Marshal.ThrowExceptionForHR(collection.Item(i, out device));
                        uint state;
                        Marshal.ThrowExceptionForHR(device.GetState(out state));
                        Marshal.ThrowExceptionForHR(device.GetId(out idPtr));
                        string id = Marshal.PtrToStringUni(idPtr);
                        string name = id;
                        string nameReadError = String.Empty;
                        try {
                            Marshal.ThrowExceptionForHR(device.OpenPropertyStore(0, out store));
                            var key = new PropertyKey { fmtid = FriendlyNameFormat, pid = 14 };
                            PropVariant value;
                            Marshal.ThrowExceptionForHR(store.GetValue(ref key, out value));
                            try {
                                if (value.vt == VT_LPWSTR && value.pointer != IntPtr.Zero)
                                    name = Marshal.PtrToStringUni(value.pointer);
                                else if (value.vt == VT_BSTR && value.pointer != IntPtr.Zero)
                                    name = Marshal.PtrToStringBSTR(value.pointer);
                            } finally { PropVariantClear(ref value); }
                        } catch (Exception nameEx) {
                            nameReadError = nameEx.GetType().FullName + ": " + nameEx.Message + " (HRESULT=0x" + nameEx.HResult.ToString("X8") + ")";
                        }
                        results.Add(new CaptureEndpoint { Id = id, Name = name, State = state, NameReadError = nameReadError });
                    } finally {
                        if (idPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(idPtr);
                        if (store != null) Marshal.ReleaseComObject(store);
                        if (device != null) Marshal.ReleaseComObject(device);
                    }
                }
                return results.ToArray();
            } finally {
                if (collection != null) Marshal.ReleaseComObject(collection);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
        }

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PropVariant value);
    }

    public sealed class EndpointVerificationResult {
        public string Status { get; set; }
        public string EndpointId { get; set; }
        public string Name { get; set; }
        public string Detail { get; set; }
        public int HResult { get; set; }
        public string FailureStage { get; set; }
    }

    // The worker stays entirely in managed C#; no PowerShell scriptblock is run
    // on a thread-pool thread. The WinForms UI polls the result on its UI thread.
    public static class EndpointVerification {
        private static readonly System.Collections.Concurrent.ConcurrentQueue<EndpointVerificationResult> Results =
            new System.Collections.Concurrent.ConcurrentQueue<EndpointVerificationResult>();

        public static void Begin(string endpointId) {
            System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                var result = new EndpointVerificationResult {
                    Status = "EnumerationFailed",
                    FailureStage = "EndpointVerification.Begin",
                    EndpointId = endpointId ?? String.Empty,
                    Name = String.Empty,
                    Detail = String.Empty
                };
                try {
                    var devices = DeviceDiscovery.GetCaptureEndpoints(0xF);
                    if (String.IsNullOrWhiteSpace(endpointId)) {
                        result.Status = "NoSelection";
                        result.FailureStage = "EndpointVerification.Selection";
                        result.Detail = "تم تأكيد عدم اختيار أي جهاز. فصل جميع endpoints واستعادة Baseline غير مفعّل في هذه النسخة؛ لم تُجرَ أي تغييرات على Windows.";
                    } else {
                        var matches = Array.FindAll(devices, d =>
                            String.Equals(d.Id, endpointId, StringComparison.OrdinalIgnoreCase));
                        if (matches.Length != 1) {
                            result.Status = "MissingOrAmbiguous";
                            result.FailureStage = "EndpointVerification.EndpointMatch";
                            result.Detail = "تعذر العثور على Endpoint ID المحدد بصورة فريدة عند إعادة الفحص.";
                        } else {
                            result.Name = matches[0].Name ?? String.Empty;
                            if (matches[0].State != 1) {
                                result.Status = "NotActive";
                                result.FailureStage = "EndpointVerification.EndpointState";
                                result.Detail = "الجهاز موجود لكنه غير نشط. حالة MMDevice: " + matches[0].State;
                            } else {
                                result.Status = "Verified";
                                result.FailureStage = "EndpointVerification.Complete";
                                result.Detail = "تمت إعادة قراءة Endpoint ID وتأكيد أن الجهاز نشط. لم يبدأ تطبيق APO أو تعديل Registry.";
                            }
                        }
                    }
                } catch (Exception ex) {
                    result.Status = "EnumerationFailed";
                    result.FailureStage = "DeviceDiscovery.GetCaptureEndpoints";
                    result.HResult = ex.HResult;
                    result.Detail = ex.GetType().FullName + ": " + ex.Message + " (HRESULT=0x" + ex.HResult.ToString("X8") + ")";
                }
                Results.Enqueue(result);
            });
        }

        public static bool TryTakeResult(out EndpointVerificationResult result) {
            return Results.TryDequeue(out result);
        }
    }
}
'@
    Add-Type -TypeDefinition $source -Language CSharp
}

$script:selectedIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$script:availableIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$script:activeIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$script:deviceCards = @()
$script:cachedDevices = @()
$script:lastVerificationResult = $null
$script:lastApplyResult = $null
$script:statusForm = $null
$script:statusSummaryLabel = $null
$script:statusDeviceList = $null
$script:normalFont = New-Object Drawing.Font('Segoe UI', 9)
$script:smallFont = New-Object Drawing.Font('Segoe UI', 8)
$script:headFont = New-Object Drawing.Font('Segoe UI Semibold', 10)

$script:statusFile=Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'status.txt';$script:ctrlFile=Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'control.ini'
$script:lastTx=$null;$script:lastTxAt=[DateTime]::UtcNow;$script:lastUnderruns=$null;$script:lastUnderrunAt=$null;$script:lastCpuAt=[DateTime]::UtcNow;$script:lastCpuSeconds=$null;$script:cpuPercent=$null
function Read-Status{$h=@{};try{$fs=New-Object IO.FileStream($script:statusFile,'Open','Read','ReadWrite,Delete');try{$txt=(New-Object IO.StreamReader($fs)).ReadToEnd()}finally{$fs.Dispose()};foreach($l in ($txt -split "\`n")){$p=$l.Trim() -split '=',2;if($p.Count -eq 2){$h[$p[0]]=$p[1]}}}catch{};return $h}
function Get-Enabled{try{return -not ((Get-Content $script:ctrlFile -Raw) -match 'Enabled\s*=\s*0')}catch{return $true}}
function Set-Enabled([int]$v){[IO.File]::WriteAllText($script:ctrlFile,"[Control]\`r\`nEnabled=$v\`r\`n")}
function Num($h,$k){try{return [double]::Parse($h[$k],[Globalization.CultureInfo]::InvariantCulture)}catch{return 0}}
function Update-AudioDgCpu{$now=[DateTime]::UtcNow;try{$ps=@(Get-Process -Name audiodg -ErrorAction Stop);$secs=0.0;foreach($p in $ps){$secs+=$p.TotalProcessorTime.TotalSeconds};if($null -ne $script:lastCpuSeconds){$elapsed=($now-$script:lastCpuAt).TotalSeconds;if($elapsed -gt 0.1){$script:cpuPercent=[Math]::Max(0,[Math]::Min(100,(($secs-$script:lastCpuSeconds)/$elapsed/[Math]::Max(1,[Environment]::ProcessorCount))*100))}};$script:lastCpuSeconds=$secs;$script:lastCpuAt=$now}catch{$script:cpuPercent=$null;$script:lastCpuSeconds=$null;$script:lastCpuAt=$now}}

$form = New-Object Windows.Forms.Form
$form.Text = 'MicBridge · مدير الأجهزة'
$form.Size = New-Object Drawing.Size(690, 770)
$form.MinimumSize = New-Object Drawing.Size(690, 700)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$form.Font = $script:normalFont
$form.RightToLeft = 'Yes'
$form.RightToLeftLayout = $true
$form.FormBorderStyle = 'None'
$form.MaximizeBox = $false

# Shared custom rounded window chrome for Windows 10 and Windows PowerShell 5.1.
$script:chromeSource = @'
using System;
using System.Runtime.InteropServices;
public static class MicBridgeDeviceWindowDrag {
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    public static void BeginDrag(IntPtr handle) { ReleaseCapture(); SendMessage(handle, 0x00A1, new IntPtr(2), IntPtr.Zero); }
}
'@
if (-not ('MicBridgeDeviceWindowDrag' -as [type])) { Add-Type -TypeDefinition $script:chromeSource }
$script:windowRadius = 28
$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(90,65,145,255),2)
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
$form.Add_Resize({
    if ($form.Width -lt 2 -or $form.Height -lt 2) { return }
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = [Math]::Min($script:windowRadius * 2,[Math]::Min($form.Width,$form.Height))
    $path.AddArc(0,0,$d,$d,180,90)
    $path.AddArc(($form.Width-$d),0,$d,$d,270,90)
    $path.AddArc(($form.Width-$d),($form.Height-$d),$d,$d,0,90)
    $path.AddArc(0,($form.Height-$d),$d,$d,90,90)
    $path.CloseFigure()
    if ($form.Region) { $form.Region.Dispose() }
    $form.Region = New-Object Drawing.Region($path)
    $path.Dispose()
})
$titleBar = New-Object Windows.Forms.Panel
$titleBar.Location = New-Object Drawing.Point(0,0)
$titleBar.Size = New-Object Drawing.Size(690,48)
$titleBar.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$form.Controls.Add($titleBar)
$titleText = New-Object Windows.Forms.Label
$titleText.Text = '◉  MicBridge APO'
$titleText.Location = New-Object Drawing.Point(18,7)
$titleText.Size = New-Object Drawing.Size(520,34)
$titleText.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
$titleText.ForeColor = [Drawing.Color]::FromArgb(235,243,255)
$titleText.TextAlign = 'MiddleLeft'
$titleBar.Controls.Add($titleText)
$minButton = New-Object Windows.Forms.Button
$minButton.Text = '—'; $minButton.Size = New-Object Drawing.Size(42,32)
$minButton.Location = New-Object Drawing.Point(590,8)
$minButton.FlatStyle = 'Flat'; $minButton.FlatAppearance.BorderSize = 0
$minButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$minButton.ForeColor = [Drawing.Color]::FromArgb(170,190,220)
$minButton.Add_Click({ $form.WindowState = 'Minimized' })
$titleBar.Controls.Add($minButton)
$closeButton = New-Object Windows.Forms.Button
$closeButton.Text = '×'; $closeButton.Size = New-Object Drawing.Size(42,32)
$closeButton.Location = New-Object Drawing.Point(636,8)
$closeButton.FlatStyle = 'Flat'; $closeButton.FlatAppearance.BorderSize = 0
$closeButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$closeButton.ForeColor = [Drawing.Color]::FromArgb(190,205,230)
$closeButton.Add_Click({ $form.Close() })
$titleBar.Controls.Add($closeButton)
$titleBar.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })
$titleText.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })

function New-RoundedRegion($control, [int]$radius) {
    $handler = {
        param($sender, $args)
        if ($sender.Width -lt 2 -or $sender.Height -lt 2) { return }
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $d = [Math]::Min($radius * 2, [Math]::Min($sender.Width,$sender.Height))
        $r = @(
            (New-Object Drawing.Rectangle(0,0,$d,$d)),
            (New-Object Drawing.Rectangle(($sender.Width-$d),0,$d,$d)),
            (New-Object Drawing.Rectangle(($sender.Width-$d),($sender.Height-$d),$d,$d)),
            (New-Object Drawing.Rectangle(0,($sender.Height-$d),$d,$d))
        )
        $p.AddArc($r[0],180,90); $p.AddArc($r[1],270,90)
        $p.AddArc($r[2],0,90); $p.AddArc($r[3],90,90); $p.CloseFigure()
        if ($sender.Region) { $sender.Region.Dispose() }
        $sender.Region = New-Object Drawing.Region($p); $p.Dispose()
    }.GetNewClosure()
    $control.Add_Resize($handler)
    & $handler $control $null
}

function Update-StatusTab {
    if ($null -eq $script:statusForm -or $script:statusForm.IsDisposed -or $null -eq $script:statusSummaryLabel) { return }
    $result = $script:lastVerificationResult
    if ($null -eq $result) {
        $script:statusSummaryLabel.Text = 'التحقق: لم يبدأ بعد  |  حالة APO: لم يتم تطبيقه أو تأكيد تشغيله'
    } elseif ([string]$result.Status -eq 'Verifying') {
        $script:statusSummaryLabel.Text = 'التحقق: جارٍ فحص Endpoint ID  |  حالة APO: لم يتم تطبيقه'
    } elseif ($null -ne $script:lastApplyResult -and [string]$script:lastApplyResult.Status -eq 'Applied') {
        $script:statusSummaryLabel.Text = 'التحقق: ناجح  |  ربط APO: تم تأكيده في Registry للجهاز المحدد'
    } elseif ([string]$result.Status -eq 'Verified') {
        $script:statusSummaryLabel.Text = 'التحقق: هوية الجهاز ونشاطه مؤكّدان فقط  |  ربط APO: لم يتم تأكيده بعد'
    } else {
        $script:statusSummaryLabel.Text = ('التحقق: {0}  |  حالة APO: غير مؤكدة' -f [string]$result.Status)
    }

    foreach ($oldControl in @($script:statusDeviceList.Controls)) { $oldControl.Dispose() }
    $script:statusDeviceList.Controls.Clear()
    foreach ($device in @($script:cachedDevices)) {
        $card = New-Object Windows.Forms.Panel
        $card.Size = New-Object Drawing.Size(510,66)
        $card.Margin = New-Object Windows.Forms.Padding(4,4,4,3)
        $card.BackColor = [Drawing.Color]::FromArgb(22,32,51)
        New-RoundedRegion $card 12

        $name = New-Object Windows.Forms.Label
        $name.Location = New-Object Drawing.Point(12,5)
        $name.Size = New-Object Drawing.Size(480,25)
        $name.Text = [string]$device.Name
        $name.Font = $script:headFont
        $name.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
        $name.TextAlign = 'MiddleRight'
        $card.Controls.Add($name)

        $id = New-Object Windows.Forms.Label
        $id.Location = New-Object Drawing.Point(12,32)
        $id.Size = New-Object Drawing.Size(390,22)
        $id.Text = [string]$device.Id
        $id.Font = $script:smallFont
        $id.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        $id.TextAlign = 'MiddleRight'
        $id.AutoEllipsis = $true
        $card.Controls.Add($id)

        $state = New-Object Windows.Forms.Label
        $state.Location = New-Object Drawing.Point(405,32)
        $state.Size = New-Object Drawing.Size(85,22)
        $state.TextAlign = 'MiddleRight'
        switch ([uint32]$device.State) {
            1 { $state.Text = 'نشط'; $state.ForeColor = [Drawing.Color]::FromArgb(65,224,174) }
            2 { $state.Text = 'معطل'; $state.ForeColor = [Drawing.Color]::FromArgb(255,184,112) }
            4 { $state.Text = 'غير موجود'; $state.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
            8 { $state.Text = 'غير متصل'; $state.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
            default { $state.Text = 'حالة أخرى'; $state.ForeColor = [Drawing.Color]::FromArgb(151,169,198) }
        }
        $card.Controls.Add($state)
        $script:statusDeviceList.Controls.Add($card)
    }
    if ($script:cachedDevices.Count -eq 0) {
        $empty = New-Object Windows.Forms.Label
        $empty.Size = New-Object Drawing.Size(510,42)
        $empty.Text = 'لا توجد أجهزة في لقطة الاكتشاف الحالية.'
        $empty.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        $empty.TextAlign = 'MiddleCenter'
        $script:statusDeviceList.Controls.Add($empty)
    }
}

function Show-StatusWindow {
    if ($null -eq $script:statusForm -or $script:statusForm.IsDisposed) {
        $script:statusForm = New-Object Windows.Forms.Form
        $script:statusForm.Text = 'MicBridge · حالة الأجهزة'
        $script:statusForm.Size = New-Object Drawing.Size(600,500)
        $script:statusForm.MinimumSize = New-Object Drawing.Size(540,420)
        $script:statusForm.StartPosition = 'CenterParent'
        $script:statusForm.BackColor = [Drawing.Color]::FromArgb(8,14,27)
        $script:statusForm.Font = $script:normalFont
        $script:statusForm.RightToLeft = 'Yes'
        $script:statusForm.RightToLeftLayout = $true

        $statusHeader = New-Object Windows.Forms.Panel
        $statusHeader.Location = New-Object Drawing.Point(16,14)
        $statusHeader.Size = New-Object Drawing.Size(550,76)
        $statusHeader.Anchor = 'Top,Left,Right'
        $statusHeader.BackColor = [Drawing.Color]::FromArgb(22,32,51)
        New-RoundedRegion $statusHeader 16
        $statusTitle = New-Object Windows.Forms.Label
        $statusTitle.Location = New-Object Drawing.Point(14,8)
        $statusTitle.Size = New-Object Drawing.Size(520,28)
        $statusTitle.Text = 'لوحة حالة أجهزة الالتقاط'
        $statusTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
        $statusTitle.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
        $statusTitle.TextAlign = 'MiddleRight'
        $statusHeader.Controls.Add($statusTitle)
        $statusSubtitle = New-Object Windows.Forms.Label
        $statusSubtitle.Location = New-Object Drawing.Point(14,39)
        $statusSubtitle.Size = New-Object Drawing.Size(520,24)
        $statusSubtitle.Text = 'عرض منفصل لحالة الاكتشاف والتحقق، دون تغيير إعدادات Windows.'
        $statusSubtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        $statusSubtitle.TextAlign = 'MiddleRight'
        $statusHeader.Controls.Add($statusSubtitle)
        $script:statusForm.Controls.Add($statusHeader)

        $script:statusSummaryLabel = New-Object Windows.Forms.Label
        $script:statusSummaryLabel.Location = New-Object Drawing.Point(16,104)
        $script:statusSummaryLabel.Size = New-Object Drawing.Size(550,62)
        $script:statusSummaryLabel.Anchor = 'Top,Left,Right'
        $script:statusSummaryLabel.BackColor = [Drawing.Color]::FromArgb(22,32,51)
        $script:statusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
        $script:statusSummaryLabel.Font = $script:headFont
        $script:statusSummaryLabel.TextAlign = 'MiddleRight'
        New-RoundedRegion $script:statusSummaryLabel 12
        $script:statusForm.Controls.Add($script:statusSummaryLabel)

        $script:statusDeviceList = New-Object Windows.Forms.FlowLayoutPanel
        $script:statusDeviceList.Location = New-Object Drawing.Point(16,180)
        $script:statusDeviceList.Size = New-Object Drawing.Size(550,235)
        $script:statusDeviceList.Anchor = 'Top,Bottom,Left,Right'
        $script:statusDeviceList.AutoScroll = $true
        $script:statusDeviceList.WrapContents = $false
        $script:statusDeviceList.FlowDirection = 'TopDown'
        $script:statusDeviceList.BackColor = [Drawing.Color]::FromArgb(8,14,27)
        $script:statusForm.Controls.Add($script:statusDeviceList)

        $statusFooter = New-Object Windows.Forms.Label
        $statusFooter.Location = New-Object Drawing.Point(16,426)
        $statusFooter.Size = New-Object Drawing.Size(550,34)
        $statusFooter.Anchor = 'Bottom,Left,Right'
        $statusFooter.Text = 'هذه اللوحة لا تثبت تحميل APO أو بدء المعالجة الصوتية الفعلية.'
        $statusFooter.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        $statusFooter.TextAlign = 'MiddleRight'
        $script:statusForm.Controls.Add($statusFooter)
        $script:statusForm.Add_FormClosed({ $script:statusForm = $null })
    }
    Update-StatusWindow
    if (-not $script:statusForm.Visible) { $script:statusForm.Show() }
    else { $script:statusForm.Activate() }
}

$tabControl=New-Object Windows.Forms.TabControl;$tabControl.Location=New-Object Drawing.Point(18,48);$tabControl.Size=New-Object Drawing.Size(654,710);$tabControl.Anchor='Top,Bottom,Left,Right';$tabControl.Font=$script:normalFont;$tabControl.RightToLeft='Yes';$tabControl.RightToLeftLayout=$true
$statusTab=New-Object Windows.Forms.TabPage;$statusTab.Text='الحالة';$statusTab.BackColor=[Drawing.Color]::FromArgb(8,14,27)
$deviceTab=New-Object Windows.Forms.TabPage;$deviceTab.Text='اختيار الأجهزة';$deviceTab.BackColor=[Drawing.Color]::FromArgb(8,14,27)
[void]$tabControl.TabPages.Add($statusTab);[void]$tabControl.TabPages.Add($deviceTab);$form.Controls.Add($tabControl)

$header = New-Object Windows.Forms.Panel
$header.Location = New-Object Drawing.Point(18,10)
$header.Size = New-Object Drawing.Size(638,88)
$header.BackColor = [Drawing.Color]::FromArgb(22,32,51)
New-RoundedRegion $header 18
$deviceTab.Controls.Add($header)

$title = New-Object Windows.Forms.Label
$title.Location = New-Object Drawing.Point(18,12)
$title.Size = New-Object Drawing.Size(590,30)
$title.Text = 'اختر أجهزة الميكروفون'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold',13)
$title.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
$title.TextAlign = 'MiddleRight'
$header.Controls.Add($title)

$subtitle = New-Object Windows.Forms.Label
$subtitle.Location = New-Object Drawing.Point(18,45)
$subtitle.Size = New-Object Drawing.Size(590,24)
$subtitle.Text = 'حدد الجهاز يدوياً؛ لا يتم اختيار أي جهاز تلقائياً.'
$subtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$subtitle.TextAlign = 'MiddleRight'
$header.Controls.Add($subtitle)

$refresh = New-Object Windows.Forms.Button
$refresh.Text = 'تحديث القائمة'
$refresh.Location = New-Object Drawing.Point(18,118)
$refresh.Size = New-Object Drawing.Size(125,36)
$refresh.FlatStyle = 'Flat'
$refresh.FlatAppearance.BorderSize = 0
$refresh.BackColor = [Drawing.Color]::FromArgb(28,48,78)
$refresh.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
$refresh.Cursor = 'Hand'
$refresh.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(38,64,104)
New-RoundedRegion $refresh 10
$deviceTab.Controls.Add($refresh)

$countLabel = New-Object Windows.Forms.Label
$countLabel.Location = New-Object Drawing.Point(290,120)
$countLabel.Size = New-Object Drawing.Size(365,32)
$countLabel.TextAlign = 'MiddleRight'
$countLabel.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$deviceTab.Controls.Add($countLabel)

$list = New-Object Windows.Forms.FlowLayoutPanel
$list.Location = New-Object Drawing.Point(18,164)
$list.Size = New-Object Drawing.Size(638,360)
$list.Anchor = 'Top,Bottom,Left,Right'
$list.AutoScroll = $true
$list.WrapContents = $false
$list.FlowDirection = 'TopDown'
$list.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$deviceTab.Controls.Add($list)

$notice = New-Object Windows.Forms.Label
$notice.Location = New-Object Drawing.Point(18,532)
$notice.Size = New-Object Drawing.Size(638,34)
$notice.Anchor = 'Bottom,Left,Right'
$notice.Text = 'الاكتشاف والاختيار للعرض فقط؛ لم تُنفذ أي تغييرات على إعدادات الصوت.'
$notice.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$notice.TextAlign = 'MiddleRight'
$deviceTab.Controls.Add($notice)

$noticeTimer = New-Object Windows.Forms.Timer
$noticeTimer.Interval = 4500
$noticeTimer.Add_Tick({ $noticeTimer.Stop(); $notice.Text = 'الاكتشاف والاختيار للعرض فقط؛ لم تُنفذ أي تغييرات على إعدادات الصوت.' })
function Show-TransientNotice([string]$message) {
    $notice.Text = $message
    $noticeTimer.Stop()
    $noticeTimer.Start()
}

$apply = New-Object Windows.Forms.Button
$apply.Text = 'تطبيق الاختيار'
$apply.Location = New-Object Drawing.Point(18,596)
$apply.Size = New-Object Drawing.Size(638,54)
$apply.Anchor = 'Bottom,Left,Right'
$apply.Enabled = $false
$apply.FlatStyle = 'Flat'
$apply.FlatAppearance.BorderSize = 0
$apply.BackColor = [Drawing.Color]::FromArgb(20,112,238)
$apply.ForeColor = [Drawing.Color]::White
$apply.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(38,135,255)
$apply.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(12,91,205)
$apply.Font = New-Object Drawing.Font('Segoe UI Semibold',10)
New-RoundedRegion $apply 12
$deviceTab.Controls.Add($apply)


$statusHeader=New-Object Windows.Forms.Panel;$statusHeader.Location=New-Object Drawing.Point(16,12);$statusHeader.Size=New-Object Drawing.Size(600,66);$statusHeader.BackColor=[Drawing.Color]::FromArgb(22,32,51);New-RoundedRegion $statusHeader 14
$statusTitle=New-Object Windows.Forms.Label;$statusTitle.Location=New-Object Drawing.Point(14,7);$statusTitle.Size=New-Object Drawing.Size(570,25);$statusTitle.Text='حالة MicBridge';$statusTitle.Font=New-Object Drawing.Font('Segoe UI Semibold',12);$statusTitle.ForeColor=[Drawing.Color]::FromArgb(235,242,255);$statusTitle.TextAlign='MiddleRight';$statusHeader.Controls.Add($statusTitle)
$statusSubtitle=New-Object Windows.Forms.Label;$statusSubtitle.Location=New-Object Drawing.Point(14,34);$statusSubtitle.Size=New-Object Drawing.Size(570,22);$statusSubtitle.Text='مراقبة الاتصال والمعالجة الصوتية في الوقت الفعلي';$statusSubtitle.ForeColor=[Drawing.Color]::FromArgb(151,169,198);$statusSubtitle.TextAlign='MiddleRight';$statusHeader.Controls.Add($statusSubtitle);$statusTab.Controls.Add($statusHeader)
function New-StatusLabel([int]$x,[int]$y,[int]$w,[int]$h,[string]$caption,[bool]$strong=$false){$l=New-Object Windows.Forms.Label;$l.Location=New-Object Drawing.Point($x,$y);$l.Size=New-Object Drawing.Size($w,$h);$l.Text=$caption;$l.TextAlign='MiddleRight';$l.ForeColor=[Drawing.Color]::FromArgb(220,232,250);if($strong){$l.Font=New-Object Drawing.Font('Segoe UI Semibold',10)}else{$l.Font=$script:normalFont};$l.BackColor=[Drawing.Color]::FromArgb(22,32,51);New-RoundedRegion $l 9;$statusTab.Controls.Add($l);return $l}
$script:statusSummaryLabel=New-StatusLabel 16 88 600 42 'التحقق من الجهاز: لم يبدأ بعد' $true
$script:statusStateLabel=New-StatusLabel 16 140 600 34 'الحالة: انتظار استخدام الميكروفون' $true
$script:statusIoLabel=New-StatusLabel 16 182 292 32 'الإرسال: —  |  الاستقبال: —';$script:statusQualityLabel=New-StatusLabel 324 182 292 32 'جودة الاتصال: لا توجد جلسة'
$script:statusLatencyLabel=New-StatusLabel 16 222 292 32 'التأخير الإضافي: —';$script:statusCpuLabel=New-StatusLabel 324 222 292 32 'AudioDG التقريبي: —'
$script:statusFormatLabel=New-StatusLabel 16 262 600 32 'تنسيق الصوت: —';$script:statusEndpointLabel=New-StatusLabel 16 302 600 42 'الجهاز المرتبط فعلياً: غير متاح من المحرك'
$script:statusWarningLabel=New-StatusLabel 16 354 600 30 ''; $script:statusWarningLabel.ForeColor=[Drawing.Color]::FromArgb(255,184,112)
$script:statusToggleButton=New-Object Windows.Forms.Button;$script:statusToggleButton.Location=New-Object Drawing.Point(16,400);$script:statusToggleButton.Size=New-Object Drawing.Size(600,44);$script:statusToggleButton.FlatStyle='Flat';$script:statusToggleButton.FlatAppearance.BorderSize=0;$script:statusToggleButton.BackColor=[Drawing.Color]::FromArgb(20,112,238);$script:statusToggleButton.ForeColor=[Drawing.Color]::White;$script:statusToggleButton.Font=New-Object Drawing.Font('Segoe UI Semibold',10);New-RoundedRegion $script:statusToggleButton 12;$statusTab.Controls.Add($script:statusToggleButton)
$statusFooter=New-Object Windows.Forms.Label;$statusFooter.Location=New-Object Drawing.Point(16,458);$statusFooter.Size=New-Object Drawing.Size(600,40);$statusFooter.Text='تطبيق اختيار جهاز جديد يتم من تبويب «اختيار الأجهزة» بعد التحقق والموافقة.';$statusFooter.ForeColor=[Drawing.Color]::FromArgb(151,169,198);$statusFooter.TextAlign='MiddleRight';$statusTab.Controls.Add($statusFooter)
function Update-StatusTab{$r=$script:lastVerificationResult;if($null -eq $r){$script:statusSummaryLabel.Text='التحقق من الجهاز: لم يبدأ بعد'}elseif([string]$r.Status -eq 'Verifying'){$script:statusSummaryLabel.Text='التحقق من الجهاز: جارٍ فحص Endpoint ID'}elseif($null -ne $script:lastApplyResult -and [string]$script:lastApplyResult.Status -eq 'Applied'){$script:statusSummaryLabel.Text='التحقق ناجح · تم تأكيد ربط APO بالجهاز المحدد'}elseif([string]$r.Status -eq 'Verified'){$script:statusSummaryLabel.Text='هوية الجهاز ونشاطه مؤكّدان · لم يتم تطبيق APO بعد'}else{$script:statusSummaryLabel.Text=('نتيجة التحقق: {0}' -f [string]$r.Status)}}
function Refresh-LiveStatus{
 if(Get-Enabled){$script:statusToggleButton.Text='إيقاف المعالجة وتمرير الصوت الأصلي'}else{$script:statusToggleButton.Text='تشغيل المعالجة'}
 $h=Read-Status;$fresh=$false;if($h.ContainsKey('ts')){try{$age=([DateTime]::UtcNow-[DateTime]::FromFileTimeUtc([int64]$h['ts'])).TotalSeconds;$fresh=$age -lt 3.5}catch{}}
 $script:statusWarningLabel.Text=''
 if(-not $fresh -or $h['state'] -eq 'IDLE'){$script:statusStateLabel.Text='الحالة: انتظار استخدام الميكروفون';$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(151,169,198);$script:statusIoLabel.Text='الإرسال: —  |  الاستقبال: —';$script:statusQualityLabel.Text='جودة الاتصال: لا توجد جلسة نشطة';$script:statusLatencyLabel.Text='التأخير الإضافي: —';$script:statusCpuLabel.Text='AudioDG التقريبي: —';$script:statusFormatLabel.Text='تنسيق الصوت: —';$script:statusEndpointLabel.Text='الجهاز المرتبط فعلياً: لا توجد بيانات محرك حديثة';return}
 $id=[string]$h['endpointId'];$script:statusEndpointLabel.Text=if([string]::IsNullOrWhiteSpace($id)-or $id -eq 'UNAVAILABLE'){'الجهاز المرتبط فعلياً: غير متاح من سياق APO الحالي'}else{'الجهاز المرتبط فعلياً: '+$id}
 switch($h['state']){'PROCESSING'{$script:statusStateLabel.Text='الحالة: المعالجة تعمل';$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(65,224,174)}'FALLBACK'{$script:statusStateLabel.Text='الحالة: تمرير الميكروفون الأصلي';$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(255,184,112)}'BYPASS'{$script:statusStateLabel.Text='الحالة: تمرير الميكروفون الأصلي';$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(151,169,198)}'DISABLED'{$script:statusStateLabel.Text='الحالة: المعالجة معطلة';$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(90,100,115)}default{$script:statusStateLabel.Text='الحالة: '+$h['state'];$script:statusStateLabel.ForeColor=[Drawing.Color]::FromArgb(151,169,198)}}
 $tx=[long](Num $h 'tx');$rx=[long](Num $h 'rx');$now=[DateTime]::UtcNow;if($null -eq $script:lastTx -or $tx -ne $script:lastTx){$script:lastTxAt=$now};$script:lastTx=$tx
 $send=if((($now-$script:lastTxAt).TotalSeconds -lt 3)-and $tx -gt 0){'يعمل'}else{'لا توجد بيانات'};$receive=if($h['state'] -eq 'PROCESSING' -and $rx -gt 0){'يعمل'}else{'لا تصل بيانات'};$script:statusIoLabel.Text="الإرسال: $send  |  الاستقبال: $receive"
 $u=[long](Num $h 'underruns');if($null -eq $script:lastUnderruns -or $u -lt $script:lastUnderruns){$script:lastUnderruns=$u}else{if($u -gt $script:lastUnderruns){$script:lastUnderrunAt=$now};$script:lastUnderruns=$u};$recent=($null -ne $script:lastUnderrunAt)-and (($now-$script:lastUnderrunAt).TotalSeconds -lt 5)
 if($h['state'] -eq 'PROCESSING' -and -not $recent){$script:statusQualityLabel.Text='جودة الاتصال: جيدة';$script:statusQualityLabel.ForeColor=[Drawing.Color]::FromArgb(65,224,174)}elseif($h['state'] -eq 'PROCESSING'){$script:statusQualityLabel.Text='جودة الاتصال: متقطعة';$script:statusQualityLabel.ForeColor=[Drawing.Color]::FromArgb(255,184,112)}else{$script:statusQualityLabel.Text='جودة الاتصال: غير مستقرة';$script:statusQualityLabel.ForeColor=[Drawing.Color]::FromArgb(255,184,112)}
 $script:statusLatencyLabel.Text=('التأخير الإضافي: {0:N0} ms' -f ((Num $h 'bufMs')+(Num $h 'blockMs')));Update-AudioDgCpu;$script:statusCpuLabel.Text=if($null -ne $script:cpuPercent){'AudioDG التقريبي: {0:N1}%' -f $script:cpuPercent}else{'AudioDG التقريبي: غير متاح'}
 $script:statusFormatLabel.Text=('تنسيق الصوت: {0:N0} Hz · {1:N0} قناة' -f (Num $h 'rate'),(Num $h 'ch'));if($h['bind'] -eq '0'){$script:statusWarningLabel.Text='تعذر فتح منفذ الاستقبال؛ راجع سجل الصوت.'}
}
$script:statusToggleButton.Add_Click({try{if(Get-Enabled){Set-Enabled 0}else{Set-Enabled 1};Refresh-LiveStatus}catch{[Windows.Forms.MessageBox]::Show("تعذر تغيير الحالة: $($_.Exception.Message)",'MicBridge')|Out-Null}})
$liveStatusTimer=New-Object Windows.Forms.Timer;$liveStatusTimer.Interval=1000;$liveStatusTimer.Add_Tick({Refresh-LiveStatus});$liveStatusTimer.Start();Refresh-LiveStatus

function Refresh-Devices {
    Write-UiLog -Stage 'DeviceDiscovery.Refresh' -Outcome 'ENTER' -Detail 'Enumerating capture endpoints; no system settings are modified.'
    $script:lastVerificationResult = $null
    $script:cachedDevices = @()
    $refresh.Enabled = $false
    $apply.Enabled = $false
    $apply.Visible = $false
    $list.Controls.Clear()
    $script:deviceCards = @()
    $notice.Text = 'جارٍ تعداد أجهزة الالتقاط…'
    $form.Refresh()
    $enumerationSucceeded = $false
    try {
        $devices = @([MicBridge.DeviceDiscovery]::GetCaptureEndpoints())
        Write-UiLog -Stage 'DeviceDiscovery.GetCaptureEndpoints' -Outcome 'SUCCESS' -Detail ('count={0}' -f $devices.Count)
        foreach ($device in $devices) {
            Write-UiLog -Stage 'DeviceDiscovery.Endpoint' -Outcome 'DATA' -Detail ('endpointId="{0}" name="{1}" state={2} nameReadError="{3}"' -f ([string]$device.Id -replace '"','\"'),([string]$device.Name -replace '"','\"'),[uint32]$device.State,([string]$device.NameReadError -replace '"','\"'))
        }
        $script:cachedDevices = @($devices)
        $enumerationSucceeded = $true
        $newAvailable = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($device in $devices) { [void]$newAvailable.Add([string]$device.Id) }
        foreach ($oldId in @($script:selectedIds)) { if (-not $newAvailable.Contains($oldId)) { [void]$script:selectedIds.Remove($oldId) } }
        $script:availableIds = $newAvailable
        $script:activeIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($activeDevice in @($devices | Where-Object { [uint32]$_.State -eq 1 })) { [void]$script:activeIds.Add([string]$activeDevice.Id) }
        foreach ($device in @($devices | Where-Object { [uint32]$_.State -eq 1 })) {
            $card = New-Object Windows.Forms.Panel
            $card.Size = New-Object Drawing.Size(600,76)
            $card.Margin = New-Object Windows.Forms.Padding(5,5,5,3)
            $card.BackColor = [Drawing.Color]::FromArgb(22,32,51)
            New-RoundedRegion $card 14

            $check = New-Object Windows.Forms.CheckBox
            $check.Location = New-Object Drawing.Point(555,18)
            $check.Size = New-Object Drawing.Size(30,34)
            $check.Checked = $script:selectedIds.Contains([string]$device.Id)
            $check.Tag = $device.Id
            $check.Add_CheckedChanged({
                param($sender,$args)
                if ($sender.Checked) { [void]$script:selectedIds.Add([string]$sender.Tag) }
                else { [void]$script:selectedIds.Remove([string]$sender.Tag) }
                # Any selection change invalidates the previous verification. The
                # Apply action stays hidden until this exact endpoint is re-verified.
                $script:lastVerificationResult = $null
                $script:lastApplyResult = $null
                $apply.Enabled = $false
                $apply.Visible = $false
                $countLabel.Text = ('تم تحديد {0} جهاز' -f $script:selectedIds.Count)
                Write-UiLog -Stage 'DeviceSelection.Change' -Outcome $(if ($sender.Checked) {'SELECTED'} else {'DESELECTED'}) -Detail ('endpointId="{0}" selectedCount={1}' -f ([string]$sender.Tag -replace '"','\"'),$script:selectedIds.Count)
                if ($script:selectedIds.Count -gt 1) {
                    $notice.Text = 'اختر جهازاً واحداً فقط في هذه النسخة.'
                } elseif ($script:selectedIds.Count -eq 0) {
                    $notice.Text = 'لم يتم تحديد جهاز؛ يمكنك ترك الحالة دون اختيار.'
                } else {
                    $notice.Text = 'جارٍ التحميل والتحقق من الجهاز المحدد…'
                    Start-EndpointVerification
                }
                Update-StatusWindow
            })
            $card.Controls.Add($check)

            $name = New-Object Windows.Forms.Label
            $name.Location = New-Object Drawing.Point(18,10)
            $name.Size = New-Object Drawing.Size(520,27)
            $name.Text = [string]$device.Name
            $name.Font = $script:headFont
            $name.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
            $name.TextAlign = 'MiddleRight'
            $card.Controls.Add($name)

            $identity = New-Object Windows.Forms.Label
            $identity.Location = New-Object Drawing.Point(18,39)
            $identity.Size = New-Object Drawing.Size(440,25)
            $identity.Text = [string]$device.Id
            $identity.Font = $script:smallFont
            $identity.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
            $identity.TextAlign = 'MiddleRight'
            $identity.AutoEllipsis = $true
            $deviceState = New-Object Windows.Forms.Label
            $deviceState.Location = New-Object Drawing.Point(465,39)
            $deviceState.Size = New-Object Drawing.Size(75,25)
            $deviceState.TextAlign = 'MiddleRight'
            switch ([uint32]$device.State) {
                1 { $deviceState.Text = 'نشط'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(65,224,174) }
                2 { $deviceState.Text = 'معطل'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(255,184,112) }
                4 { $deviceState.Text = 'غير موجود'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
                8 { $deviceState.Text = 'غير متصل'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
                default { $deviceState.Text = 'حالة أخرى'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(151,169,198) }
            }
            $card.Controls.Add($deviceState)

            $tip = New-Object Windows.Forms.ToolTip
            $tip.SetToolTip($identity,[string]$device.Id)
            $card.Controls.Add($identity)

            $list.Controls.Add($card)
            $script:deviceCards += [pscustomobject]@{ Id=$device.Id; CheckBox=$check }
        }
        $countLabel.Text = ('تم العثور على {0} جهاز التقاط · المحدد: {1}' -f $devices.Count,$script:selectedIds.Count)
        if ($devices.Count -eq 0) { $notice.Text = 'لم يتم العثور على أجهزة التقاط.' }
        else { $notice.Text = 'اختر الجهاز يدوياً. لا توجد اختيارات افتراضية.' }
    } catch {
        $script:cachedDevices = @()
        $hr = $_.Exception.HResult
        Write-UiLog -Stage 'DeviceDiscovery.GetCaptureEndpoints' -Outcome 'FAIL' -Detail ('type={0} HRESULT=0x{1:X8} message="{2}"' -f $_.Exception.GetType().FullName,$hr,$_.Exception.Message)
        $notice.Text = 'تعذر تعداد الأجهزة: ' + $_.Exception.Message
        $countLabel.Text = 'فشل اكتشاف الأجهزة'
    } finally {
        $refresh.Enabled = $true
        # Discovery is not verification. Keep Apply unavailable until the
        # asynchronous Endpoint ID re-check returns Verified.
        $apply.Enabled = $false
        $apply.Visible = $false
        Update-StatusWindow
    }
}
$progress = New-Object Windows.Forms.ProgressBar
$progress.Location = New-Object Drawing.Point(18,572)
$progress.Size = New-Object Drawing.Size(638,12)
$progress.Anchor = 'Bottom,Left,Right'
$progress.Style = 'Marquee'
$progress.MarqueeAnimationSpeed = 28
$progress.Visible = $false
$deviceTab.Controls.Add($progress)

$verificationTimer = New-Object Windows.Forms.Timer
$verificationTimer.Interval = 100
$verificationTimer.Add_Tick({
    $result = $null
    if (-not [MicBridge.EndpointVerification]::TryTakeResult([ref]$result)) { return }
    $verificationTimer.Stop()
    $progress.Visible = $false
    $refresh.Enabled = $true
    foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
    $script:lastVerificationResult = $result
    $apply.Visible = ([string]$result.Status -eq 'Verified')
    $apply.Enabled = ([string]$result.Status -eq 'Verified' -and $script:selectedIds.Count -eq 1 -and
        [string]::Equals([string]@($script:selectedIds)[0],[string]$result.EndpointId,[StringComparison]::OrdinalIgnoreCase))
    Write-UiLog -Stage ([string]$result.FailureStage) -Outcome ([string]$result.Status) -Detail ('endpointId="{0}" name="{1}" HRESULT=0x{2:X8} detail="{3}"' -f ([string]$result.EndpointId -replace '"','\"'),([string]$result.Name -replace '"','\"'),[int]$result.HResult,([string]$result.Detail -replace '"','\"'))
    Update-StatusWindow
    switch ([string]$result.Status) {
        'Verified' {
            $notice.Text = 'تم التحقق من الجهاز: ' + [string]$result.Name + ' · لم يتم تطبيق الربط بعد.'
            Show-TransientNotice ('تم التحقق بنجاح: ' + [string]$result.Name + ' · لم يتم تطبيق المعالجة بعد.')
        }
        'NoSelection' {
            $notice.Text = [string]$result.Detail
            Show-TransientNotice ([string]$result.Detail)
        }
        default {
            $notice.Text = 'تعذر التحقق: ' + [string]$result.Detail
            Show-TransientNotice ('تعذر التحقق: ' + [string]$result.Detail)
        }
    }
})
function Start-EndpointVerification {
    if ($script:selectedIds.Count -ne 1 -or $verificationTimer.Enabled) { return }
    $requestedId = [string]@($script:selectedIds)[0]
    Write-UiLog -Stage 'DeviceVerification.Request' -Outcome 'ENTER' -Detail ('endpointId="{0}" selectedCount=1' -f ($requestedId -replace '"','\"'))
    $refresh.Enabled = $false
    $apply.Enabled = $false
    $apply.Visible = $false
    foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $false }
    $progress.Visible = $true
    $notice.Text = 'جارٍ التحميل والتحقق من هوية الميكروفون وحالته…'
    $script:lastVerificationResult = [pscustomobject]@{ Status='Verifying'; EndpointId=$requestedId; Name=''; Detail='جارٍ التحقق من هوية الجهاز ونشاطه.' }
    Update-StatusWindow
    $form.Refresh()
    [MicBridge.EndpointVerification]::Begin($requestedId)
    $verificationTimer.Start()
    # Progress and result are shown in the Device Manager itself; no modal dialog blocks verification.
}
$refresh.Add_Click({ Refresh-Devices })

function Test-AppliedEndpointBinding([string]$EndpointId) {
    $separator = $EndpointId.LastIndexOf('#')
    if ($separator -lt 0 -or $separator -ge ($EndpointId.Length - 1)) {
        return [pscustomobject]@{ Success=$false; Detail='Endpoint ID format is not recognized.'; RegistryDeviceId='' }
    }

    $registryDeviceId = $EndpointId.Substring($separator + 1)
    $captureKey = Join-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture' $registryDeviceId
    $fxKey = Join-Path $captureKey 'FxProperties'
    $comClsid = '{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}'
    $comServerKey = 'HKLM:\SOFTWARE\Classes\CLSID\' + $comClsid + '\InprocServer32'
    $apoRegistrationKey = 'HKLM:\SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\' + $comClsid
    $compositeValueName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'

    try {
        $device = Get-ItemProperty -LiteralPath $captureKey -Name DeviceState -ErrorAction Stop
        if ([uint32]$device.DeviceState -ne 1) {
            return [pscustomobject]@{ Success=$false; Detail=('Selected endpoint is no longer active (DeviceState={0}).' -f $device.DeviceState); RegistryDeviceId=$registryDeviceId }
        }

        $fx = Get-ItemProperty -LiteralPath $fxKey -Name $compositeValueName -ErrorAction Stop
        $fxProperty = $fx.PSObject.Properties[$compositeValueName]
        $efxChain = @()
        if ($null -ne $fxProperty) { $efxChain = @($fxProperty.Value | ForEach-Object { [string]$_ }) }
        if (-not (@($efxChain | Where-Object { [string]::Equals($_,$comClsid,[StringComparison]::OrdinalIgnoreCase) }).Count -eq 1)) {
            return [pscustomobject]@{ Success=$false; Detail='MicBridge CLSID was not found exactly once in the selected endpoint CompositeFX chain.'; RegistryDeviceId=$registryDeviceId }
        }

        if (-not (Test-Path -LiteralPath $comServerKey -PathType Container) -or
            -not (Test-Path -LiteralPath $apoRegistrationKey -PathType Container)) {
            return [pscustomobject]@{ Success=$false; Detail='Machine-wide MicBridge COM/APO registration is incomplete.'; RegistryDeviceId=$registryDeviceId }
        }
        $comServer = Get-Item -LiteralPath $comServerKey -ErrorAction Stop
        $registeredDll = [string]$comServer.GetValue('')
        $expectedDll = Join-Path $env:ProgramFiles 'MicBridgeAPO\MicBridgeAPO.dll'
        if (-not [string]::Equals([IO.Path]::GetFullPath($registeredDll),[IO.Path]::GetFullPath($expectedDll),[StringComparison]::OrdinalIgnoreCase) -or
            -not (Test-Path -LiteralPath $expectedDll -PathType Leaf)) {
            return [pscustomobject]@{ Success=$false; Detail=('COM server path does not resolve to the installed MicBridge DLL. Registered={0}' -f $registeredDll); RegistryDeviceId=$registryDeviceId }
        }

        return [pscustomobject]@{ Success=$true; Detail='Exact endpoint EFX chain, active device state, and COM/APO registration were independently read back.'; RegistryDeviceId=$registryDeviceId }
    } catch {
        return [pscustomobject]@{ Success=$false; Detail=('Post-install Registry verification failed: ' + $_.Exception.Message); RegistryDeviceId=$registryDeviceId }
    }
}

$apply.Add_Click({
    if ($null -eq $script:lastVerificationResult -or [string]$script:lastVerificationResult.Status -ne 'Verified' -or $script:selectedIds.Count -ne 1) {
        [Windows.Forms.MessageBox]::Show('يجب إكمال التحقق بنجاح قبل تطبيق المعالجة.','MicBridge') | Out-Null
        return
    }
    $requestedId = [string]@($script:selectedIds)[0]
    # Re-enumerate immediately before consent/elevation; the cached list may be stale.
    try {
        $applyDevices = @([MicBridge.DeviceDiscovery]::GetCaptureEndpoints(0xF))
    } catch {
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $false
        Show-TransientNotice ('تعذر إعادة فحص الجهاز قبل التطبيق؛ لم يتم تشغيل المثبّت: ' + $_.Exception.Message)
        return
    }
    $applyMatches = @($applyDevices | Where-Object {
        [string]::Equals([string]$_.Id,$requestedId,[StringComparison]::OrdinalIgnoreCase)
    })
    if ($applyMatches.Count -ne 1) {
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $false
        Show-TransientNotice 'لم يعد الجهاز المحدد موجوداً بصورة فريدة؛ لم يتم تشغيل المثبّت.'
        return
    }
    if ([uint32]$applyMatches[0].State -ne 1) {
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $false
        Show-TransientNotice 'الجهاز لم يعد نشطاً؛ لم يتم تشغيل المثبّت.'
        return
    }
    if (-not [string]::Equals($requestedId,[string]$script:lastVerificationResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)) {
        [Windows.Forms.MessageBox]::Show('تغير الجهاز المحدد بعد التحقق. أعد اختيار الجهاز.','MicBridge') | Out-Null
        return
    }
    $installer = Join-Path $PSScriptRoot 'install.ps1'
    $expectedThumbprint = '29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
    $expectedCertSha256 = 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369'
    try {
        Write-UiLog -Stage 'Apply.Preflight' -Outcome 'ENTER' -Detail ('endpointId="{0}" installer="{1}"' -f $requestedId,$installer)
        if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) { throw "ملف المثبّت غير موجود: $installer" }
        $signature = Get-AuthenticodeSignature -FilePath $installer
        if ($signature.Status -notin @([Management.Automation.SignatureStatus]::Valid,[Management.Automation.SignatureStatus]::NotTrusted) -or
            $null -eq $signature.SignerCertificate -or
            $signature.SignerCertificate.Thumbprint -ne $expectedThumbprint -or
            $signature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256) -ne $expectedCertSha256) {
            throw "توقيع المثبّت أو بصمة الناشر غير صحيحة؛ تم منع التطبيق. Status=$($signature.Status)"
        }
        $confirmation = [Windows.Forms.MessageBox]::Show(
            ("سيتم ربط MicBridge APO فعلياً بالجهاز التالي:" + [Environment]::NewLine + [string]$script:lastVerificationResult.Name +
             [Environment]::NewLine + [Environment]::NewLine + "Endpoint ID:" + [Environment]::NewLine + $requestedId +
             [Environment]::NewLine + [Environment]::NewLine + "قد تتوقف خدمة Windows Audio مؤقتاً ويعاد تشغيلها لإتمام الربط. هل توافق على المتابعة؟"),
            'تأكيد تطبيق المعالجة',
            [Windows.Forms.MessageBoxButtons]::YesNo,
            [Windows.Forms.MessageBoxIcon]::Warning)
        if ($confirmation -ne [Windows.Forms.DialogResult]::Yes) {
            Write-UiLog -Stage 'Apply.UserConsent' -Outcome 'DECLINED' -Detail ('endpointId="{0}"' -f $requestedId)
            return
        }
        $publisherConfirmation = [Windows.Forms.MessageBox]::Show(
            ("تم التحقق من توقيع المثبّت وبصمة الناشر:" + [Environment]::NewLine + $expectedThumbprint +
             [Environment]::NewLine + [Environment]::NewLine + "هل تؤكد أنك راجعت الناشر وتوافق على تشغيل المثبّت بصلاحيات المسؤول؟"),
            'تأكيد الناشر والصلاحيات',
            [Windows.Forms.MessageBoxButtons]::YesNo,
            [Windows.Forms.MessageBoxIcon]::Warning)
        if ($publisherConfirmation -ne [Windows.Forms.DialogResult]::Yes) {
            Write-UiLog -Stage 'Apply.PublisherConsent' -Outcome 'DECLINED' -Detail ('endpointId="{0}"' -f $requestedId)
            return
        }
        $apply.Enabled = $false
        $refresh.Enabled = $false
        $notice.Text = 'جارٍ تطبيق ربط EFX وتفعيل APO…'
        $progress.Visible = $true
        Write-UiLog -Stage 'Apply.LaunchInstaller' -Outcome 'ENTER' -Detail ('endpointId="{0}"' -f $requestedId)
        $arguments = '-NoProfile -ExecutionPolicy AllSigned -File "{0}" -EndpointId "{1}" -PublisherSignatureVerified' -f $installer,$requestedId
        $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -ArgumentList $arguments -Wait -PassThru -ErrorAction Stop
        if ($process.ExitCode -ne 0) {
            Write-UiLog -Stage 'Apply.Installer' -Outcome 'FAIL' -Detail ('endpointId="{0}" exitCode={1}' -f $requestedId,$process.ExitCode)
            throw "انتهى المثبّت برمز خطأ $($process.ExitCode). راجع Install.log وRecovery.log."
        }
        Write-UiLog -Stage 'Apply.Installer' -Outcome 'SUCCESS' -Detail ('endpointId="{0}" exitCode=0' -f $requestedId)
        $bindingCheck = Test-AppliedEndpointBinding -EndpointId $requestedId
        if (-not $bindingCheck.Success) {
            Write-UiLog -Stage 'Apply.PostInstallVerification' -Outcome 'FAIL' -Detail ('endpointId="{0}" registryDeviceId="{1}" detail="{2}"' -f $requestedId,$bindingCheck.RegistryDeviceId,($bindingCheck.Detail -replace '"','\\"'))
            throw ('انتهى المثبّت بنجاح، لكن تعذر إثبات ربط APO بالجهاز المحدد: ' + $bindingCheck.Detail)
        }
        $script:lastApplyResult = [pscustomobject]@{ Status='Applied'; EndpointId=$requestedId; RegistryDeviceId=$bindingCheck.RegistryDeviceId; Detail=$bindingCheck.Detail }
        Write-UiLog -Stage 'Apply.PostInstallVerification' -Outcome 'VERIFIED' -Detail ('endpointId="{0}" registryDeviceId="{1}" detail="{2}"' -f $requestedId,$bindingCheck.RegistryDeviceId,($bindingCheck.Detail -replace '"','\\"'))
        Update-StatusWindow
        Show-TransientNotice 'تم التثبيت والتحقق من تسجيل APO على الجهاز المحدد. حالة المعالجة الحية تظهر عند استخدام الميكروفون.'
    } catch {
        Write-UiLog -Stage 'Apply.Exception' -Outcome 'FAIL' -Detail ('endpointId="{0}" HRESULT=0x{1:X8} message="{2}"' -f $requestedId,$_.Exception.HResult,($_.Exception.Message -replace '"','\"'))
        Show-TransientNotice ('فشل تطبيق المعالجة: ' + $_.Exception.Message)
    } finally {
        $progress.Visible = $false
        $refresh.Enabled = $true
        foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
        $apply.Visible = ($null -ne $script:lastVerificationResult -and [string]$script:lastVerificationResult.Status -eq 'Verified')
        $apply.Enabled = ($apply.Visible -and $script:selectedIds.Count -eq 1 -and
            [string]::Equals([string]@($script:selectedIds)[0],[string]$script:lastVerificationResult.EndpointId,[StringComparison]::OrdinalIgnoreCase))
    }
})
$form.Add_Shown({ Refresh-Devices })
$form.Add_FormClosed({ $verificationTimer.Stop(); $noticeTimer.Stop(); $liveStatusTimer.Stop() })
[void]$form.ShowDialog()

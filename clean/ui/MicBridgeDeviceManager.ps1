# MicBridge Capture Device Manager - read-only discovery prototype
# Windows PowerShell 5.1; discovery and selection do not modify the system.
$ErrorActionPreference = 'Stop'

# UI/discovery diagnostics stay outside the audio real-time callback.
# Standard Users receive Modify access only on ProgramData\MicBridgeAPO\Logs.
$script:uiLogPrimaryPath = Join-Path (Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'Logs') 'MicBridge-UI.log'
$script:uiLogPath = $script:uiLogPrimaryPath
function Test-UiLogPath {
    param([Parameter(Mandatory=$true)][string]$Path)
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "MicBridge Logs directory is missing: $directory. Run the installer or updater to initialize it." }
    $directoryItem = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
    if (($directoryItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "MicBridge Logs directory must not be a reparse point: $directory" }
    $stream = New-Object IO.FileStream($Path,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
    $stream.Dispose()
}
try { Test-UiLogPath -Path $script:uiLogPrimaryPath }
catch { throw "MicBridge Device Manager cannot start because ProgramData\MicBridgeAPO\Logs is not writable. Path='$script:uiLogPrimaryPath'; Error='$($_.Exception.ToString())'" }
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
        throw "MicBridge diagnostic log write failed. Path='$script:uiLogPath'; Error='$writeError'"
    }

}

# Keep the legacy Install.log for explicit endpoint Apply/Detach operations.
# This supplements MicBridge-UI.log and the backend's own diagnostic log.
$script:installLogPrimaryPath = Join-Path (Join-Path (Join-Path $env:ProgramData 'MicBridgeAPO') 'Logs') 'Install.log'
function Write-MBInstallLog([string]$Level,[string]$Message) {
    $safeMessage = (($Message -replace '[\r\n\t]+',' ').Trim())
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),$Level,$safeMessage
    Add-Content -LiteralPath $script:installLogPrimaryPath -Value $line -Encoding UTF8 -ErrorAction Stop
}
Write-UiLog -Stage 'UI.Startup' -Outcome 'ENTER' -Detail ('script={0}; logPath={1}' -f $PSCommandPath,$script:uiLogPath)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if (-not ('MicBridge.ThemedCheckBox' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace MicBridge {
    public sealed class ThemedCheckBox : CheckBox {
        private bool hover;
        private bool pressed;

        public ThemedCheckBox() {
            SetStyle(ControlStyles.UserPaint |
                     ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.ResizeRedraw, true);
            AutoSize = false;
            Text = String.Empty;
            Appearance = Appearance.Normal;
            FlatStyle = FlatStyle.Flat;
            UseVisualStyleBackColor = false;
            BackColor = Color.Transparent;
            TabStop = true;
        }

        protected override void OnMouseEnter(EventArgs e) {
            hover = true;
            Invalidate();
            base.OnMouseEnter(e);
        }

        protected override void OnMouseLeave(EventArgs e) {
            hover = false;
            pressed = false;
            Invalidate();
            base.OnMouseLeave(e);
        }

        protected override void OnMouseDown(MouseEventArgs e) {
            if (e.Button == MouseButtons.Left) pressed = true;
            Invalidate();
            base.OnMouseDown(e);
        }

        protected override void OnMouseUp(MouseEventArgs e) {
            pressed = false;
            Invalidate();
            base.OnMouseUp(e);
        }

        protected override void OnEnabledChanged(EventArgs e) {
            Invalidate();
            base.OnEnabledChanged(e);
        }

        protected override void OnPaint(PaintEventArgs e) {
            Color surface = Parent != null ? Parent.BackColor : Color.FromArgb(22, 32, 51);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            e.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            // Scale the checkbox geometry from the actual client area. The same
            // proportions govern the rounded box and tick at every control size.
            float side = Math.Max(1.0f, Math.Min(Width, Height) * 0.60f);
            float x = (Width - side) / 2.0f;
            float y = (Height - side) / 2.0f;
            RectangleF box = new RectangleF(x, y, side, side);
            using (GraphicsPath path = new GraphicsPath()) {
                float d = side * 0.28f;
                path.AddArc(box.Left, box.Top, d, d, 180, 90);
                path.AddArc(box.Right - d, box.Top, d, d, 270, 90);
                path.AddArc(box.Right - d, box.Bottom - d, d, d, 0, 90);
                path.AddArc(box.Left, box.Bottom - d, d, d, 90, 90);
                path.CloseFigure();
                Color fill = Checked
                    ? (pressed ? Color.FromArgb(18, 91, 72) : Color.FromArgb(24, 116, 86))
                    : (pressed ? Color.FromArgb(35, 55, 72) : (hover ? Color.FromArgb(31, 54, 72) : Color.FromArgb(15, 26, 43)));
                Color border = Checked
                    ? Color.FromArgb(105, 235, 184)
                    : (hover ? Color.FromArgb(125, 157, 193) : Color.FromArgb(91, 119, 153));
                if (!Enabled) {
                    fill = Color.FromArgb(35, 42, 54);
                    border = Color.FromArgb(75, 86, 103);
                }
                using (SolidBrush brush = new SolidBrush(fill)) e.Graphics.FillPath(brush, path);
                using (Pen pen = new Pen(border, 1.25f)) e.Graphics.DrawPath(pen, path);
            }
            if (Checked) {
                using (Pen tick = new Pen(Enabled ? Color.FromArgb(235, 255, 247) : Color.FromArgb(145, 160, 155), Math.Max(1.0f, side * 0.12f))) {
                    tick.StartCap = LineCap.Round;
                    tick.EndCap = LineCap.Round;
                    e.Graphics.DrawLines(tick, new PointF[] {
                        new PointF(x + side * 0.22f, y + side * 0.50f),
                        new PointF(x + side * 0.41f, y + side * 0.68f),
                        new PointF(x + side * 0.78f, y + side * 0.28f)
                    });
                }
            }
            // No WinForms focus rectangle: it creates an unwanted square halo
            // around the themed checkbox on the rounded device card.
        }
    }
}
'@
}

if (-not ('MicBridge.NativeScrollBar' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace MicBridge {
    public static class NativeScrollBar {
        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool ShowScrollBar(IntPtr hWnd, int wBar, [MarshalAs(UnmanagedType.Bool)] bool bShow);
    }
    public static class NativeTheme {
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
        public static extern int SetWindowTheme(IntPtr hWnd, string appName, string classList);
    }
}
'@
}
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

        [DllImport("ole32.dll")]
        private static extern int CoInitializeEx(IntPtr reserved, uint coInit);
        [DllImport("ole32.dll")]
        private static extern void CoUninitialize();

        public static CaptureEndpoint[] GetCaptureEndpoints(uint stateMask) {
            int initHr = CoInitializeEx(IntPtr.Zero, 0x2);
            bool uninitialize = initHr == 0 || initHr == 1;
            if (initHr < 0 && initHr != unchecked((int)0x80010106))
                Marshal.ThrowExceptionForHR(initHr);
            try {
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
            } finally {
                if (uninitialize) CoUninitialize();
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
        public string RequestId { get; set; }
    }

    // The worker stays entirely in managed C#; no PowerShell scriptblock is run
    // on a thread-pool thread. The WinForms UI polls the result on its UI thread.
    public static class EndpointVerification {
        private static readonly System.Collections.Concurrent.ConcurrentQueue<EndpointVerificationResult> Results =
            new System.Collections.Concurrent.ConcurrentQueue<EndpointVerificationResult>();

        public static void Begin(string endpointId, string requestId) {
            System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                var result = new EndpointVerificationResult {
                    RequestId = requestId ?? String.Empty,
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
$script:suppressSelectionEvents = $false
$script:cachedDevices = @()
$script:lastDeviceSnapshotSignature = $null
$script:lastDeviceWatchActiveIds = $null
$script:deviceInventoryEstablished = $false
$script:lastDeviceWatchError = $null
$script:lastVerificationResult = $null
$script:lastApplyResult = $null
$script:verificationRequestedEndpointId = $null
$script:verificationStartedAt = $null
$script:verificationTimeoutSeconds = 30
$script:verificationSummaryLabel = $null
$script:normalFont = New-Object Drawing.Font('Segoe UI', 9)
$script:smallFont = New-Object Drawing.Font('Segoe UI', 8)
$script:headFont = New-Object Drawing.Font('Segoe UI Semibold', 10)

function Set-DeviceCardSelectionVisual($Card,[bool]$Selected) {
    if ($null -eq $Card -or $Card.IsDisposed) { return }
    $Card.Tag = $Selected
    if ($Selected) { $Card.BackColor = [Drawing.Color]::FromArgb(18,54,48) }
    else { $Card.BackColor = [Drawing.Color]::FromArgb(22,32,51) }
    $badge = $Card.Controls['selectedBadge']
    if ($null -ne $badge) {
        $badge.Visible = $Selected
        $badge.Text = if ($Selected) { '✓  محدد' } else { '' }
    }
    $Card.Invalidate()
}

# Keep the legacy title-bar version marker without a package/manifest dependency.
$appVersion = '0.1.1-dev'

$form = New-Object Windows.Forms.Form
$form.Text = ('MicBridge APO · ' + $appVersion)
$workingArea = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$initialHeight = [Math]::Min(970,[Math]::Max(600,$workingArea.Height - 40))
$form.Size = New-Object Drawing.Size(728, $initialHeight)
$form.MinimumSize = New-Object Drawing.Size(728, 600)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$form.Font = $script:normalFont
$form.RightToLeft = 'No'
$form.RightToLeftLayout = $false
$form.FormBorderStyle = 'None'
$form.MaximizeBox = $false
$doubleBufferedProperty = [Windows.Forms.Control].GetProperty('DoubleBuffered',([Reflection.BindingFlags]::Instance -bor [Reflection.BindingFlags]::NonPublic))
if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($form,$true,$null) }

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
    $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality

    # Thin full-window blue gradient frame with a restrained inner glow.
    # Keep every pass inside the rounded form region so the native window
    # chrome and the custom title bar remain unchanged.
    $rect = [Drawing.Rectangle]::new(3,3,($form.ClientSize.Width-7),($form.ClientSize.Height-7))
    $d = [Math]::Min(56,[Math]::Min($rect.Width,$rect.Height))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc($rect.Left,$rect.Top,$d,$d,180,90)
    $path.AddArc(($rect.Right-$d),$rect.Top,$d,$d,270,90)
    $path.AddArc(($rect.Right-$d),($rect.Bottom-$d),$d,$d,0,90)
    $path.AddArc($rect.Left,($rect.Bottom-$d),$d,$d,90,90)
    $path.CloseFigure()

    $gradientRect = [Drawing.Rectangle]::new(0,0,[Math]::Max(1,$form.ClientSize.Width),[Math]::Max(1,$form.ClientSize.Height))
    $glowBrush = New-Object Drawing.Drawing2D.LinearGradientBrush($gradientRect,[Drawing.Color]::FromArgb(22,67,145,255),[Drawing.Color]::FromArgb(18,32,210,255),[Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal)
    $glowPen = New-Object Drawing.Pen($glowBrush,5.0)
    $glowPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
    $g.DrawPath($glowPen,$path)
    $glowPen.Dispose()
    $glowBrush.Dispose()

    $edgeBrush = New-Object Drawing.Drawing2D.LinearGradientBrush($gradientRect,[Drawing.Color]::FromArgb(235,74,151,255),[Drawing.Color]::FromArgb(220,35,205,255),[Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal)
    $edgePen = New-Object Drawing.Pen($edgeBrush,1.25)
    $edgePen.Alignment = [Drawing.Drawing2D.PenAlignment]::Center
    $edgePen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
    $g.DrawPath($edgePen,$path)
    $edgePen.Dispose()
    $edgeBrush.Dispose()
    $path.Dispose()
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
$titleBar.Location = [Drawing.Point]::new(4,4)
$titleBar.Size = New-Object Drawing.Size(720,44)
$titleBar.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$form.Controls.Add($titleBar)
$titleText = New-Object Windows.Forms.Label
$titleText.Text = ('MicBridge APO · ' + $appVersion)
$titleText.Location = [Drawing.Point]::new(66,7)
$titleText.Size = New-Object Drawing.Size(500,34)
$titleText.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
$titleText.ForeColor = [Drawing.Color]::FromArgb(235,243,255)
$titleText.TextAlign = 'MiddleLeft'
$titleBar.Controls.Add($titleText)
$brandIcon = New-Object Windows.Forms.Panel
$brandIcon.Location = [Drawing.Point]::new(18,6)
$brandIcon.Size = New-Object Drawing.Size(36,36)
$brandIcon.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$brandIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $logoRect = [Drawing.Rectangle]::new(0,0,36,36)
    $logoFill = New-Object Drawing.Drawing2D.LinearGradientBrush(
        $logoRect,
        [Drawing.Color]::FromArgb(35,143,255),
        [Drawing.Color]::FromArgb(5,72,181),
        [Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal
    )
    $g.FillEllipse($logoFill,0,0,36,36); $logoFill.Dispose()
    $logoRim = New-Object Drawing.Pen([Drawing.Color]::FromArgb(115,112,190,255),0.9)
    $g.DrawEllipse($logoRim,0.5,0.5,35,35); $logoRim.Dispose()
    $logoGlow = New-Object Drawing.Pen([Drawing.Color]::FromArgb(72,83,190,255),4.0)
    $logoGlow.StartCap = [Drawing.Drawing2D.LineCap]::Round; $logoGlow.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $logoPts = [Drawing.Point[]]@(
        ([Drawing.Point]::new(4,18)),([Drawing.Point]::new(9,18)),
        ([Drawing.Point]::new(12,12)),([Drawing.Point]::new(15,24)),
        ([Drawing.Point]::new(19,8)),([Drawing.Point]::new(22,18)),
        ([Drawing.Point]::new(27,18)),([Drawing.Point]::new(32,18))
    )
    $g.DrawLines($logoGlow,$logoPts); $logoGlow.Dispose()
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(236,250,255),2.0)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $g.DrawLines($pen,$logoPts); $pen.Dispose()
})
$titleBar.Controls.Add($brandIcon)
$minButton = New-Object Windows.Forms.Label
$minButton.Text = ''; $minButton.Size = New-Object Drawing.Size(42,32)
$minButton.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen($sender.ForeColor,1.8)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($pen,13,16,29,16)
    $pen.Dispose()
})
$minButton.Location = [Drawing.Point]::new(628,8)
$minButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$minButton.ForeColor = [Drawing.Color]::FromArgb(170,190,220)
$minButton.Font = New-Object Drawing.Font('Segoe UI',15)
$minButton.TextAlign = 'MiddleCenter'; $minButton.Cursor = [Windows.Forms.Cursors]::Hand
$minButton.Add_MouseEnter({ $minButton.BackColor = [Drawing.Color]::FromArgb(35,55,82) })
$minButton.Add_MouseLeave({ $minButton.BackColor = [Drawing.Color]::FromArgb(10,18,34) })
$minButton.Add_Click({ $form.WindowState = 'Minimized' })
$titleBar.Controls.Add($minButton)
$closeButton = New-Object Windows.Forms.Label
$closeButton.Text = ''; $closeButton.Size = New-Object Drawing.Size(42,32)
$closeButton.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen($sender.ForeColor,1.9)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($pen,15,10,27,22)
    $g.DrawLine($pen,27,10,15,22)
    $pen.Dispose()
})
$closeButton.Location = [Drawing.Point]::new(674,8)
$closeButton.BackColor = [Drawing.Color]::FromArgb(10,18,34)
$closeButton.ForeColor = [Drawing.Color]::FromArgb(190,205,230)
$closeButton.Font = New-Object Drawing.Font('Segoe UI',18)
$closeButton.TextAlign = 'MiddleCenter'; $closeButton.Cursor = [Windows.Forms.Cursors]::Hand
$closeButton.Add_MouseEnter({ $closeButton.BackColor = [Drawing.Color]::FromArgb(150,48,62); $closeButton.ForeColor = [Drawing.Color]::White })
$closeButton.Add_MouseLeave({ $closeButton.BackColor = [Drawing.Color]::FromArgb(10,18,34); $closeButton.ForeColor = [Drawing.Color]::FromArgb(190,205,230) })
$closeButton.Add_Click({ $form.Close() })
$titleBar.Controls.Add($closeButton)
$titleBar.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })
$titleText.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })
$brandIcon.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })


# Unified two-tab shell. Replace the native TabControl completely:
# one custom capsule header plus two ordinary panels for the existing page contents.
$tabs = New-Object Windows.Forms.Panel
$tabs.Location = [Drawing.Point]::new(8,70)
$tabs.Size = New-Object Drawing.Size(712,($form.ClientSize.Height - 78))
$tabs.Anchor = 'Top,Bottom,Left,Right'
$tabs.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$tabs.BorderStyle = [Windows.Forms.BorderStyle]::None

$deviceTab = New-Object Windows.Forms.Panel
$deviceTab.Location = [Drawing.Point]::new(0,82)
$deviceTab.Size = New-Object Drawing.Size($tabs.ClientSize.Width,($tabs.ClientSize.Height - 82))
$deviceTab.Anchor = 'Top,Bottom,Left,Right'
$deviceTab.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$deviceTab.Visible = $true

$statusTab = New-Object Windows.Forms.Panel
$statusTab.Location = [Drawing.Point]::new(0,82)
$statusTab.Size = New-Object Drawing.Size($tabs.ClientSize.Width,($tabs.ClientSize.Height - 82))
$statusTab.Anchor = 'Top,Bottom,Left,Right'
$statusTab.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$statusTab.Visible = $false

[void]$tabs.Controls.Add($deviceTab)
[void]$tabs.Controls.Add($statusTab)

# The header is a single painted surface: no native tab HWND, border, or themed strip.
$tabHeader = New-Object Windows.Forms.Panel
$tabHeader.Height = 67
$tabHeader.Width = 561
$tabHeader.BackColor = [Drawing.Color]::Transparent
$tabHeader.Cursor = [Windows.Forms.Cursors]::Hand
$tabHeader.Location = [Drawing.Point]::new([int](($tabs.ClientSize.Width - $tabHeader.Width) / 2),0)
[void]$tabs.Controls.Add($tabHeader)
$tabHeader.BringToFront()

$script:activeUiTabIndex = 1
$script:tabHeaderWidth = 561
$tabHeader.Add_Paint({
    param($sender,$e)
    $g = $e.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $headerWidth = [Math]::Max(2,$sender.ClientSize.Width)
    $headerHeight = [Math]::Max(2,$sender.ClientSize.Height)

    $trackRect = [Drawing.Rectangle]::new(0,0,($headerWidth-1),($headerHeight-1))
    $trackPath = New-Object Drawing.Drawing2D.GraphicsPath
    $trackD = [Math]::Min($headerHeight,[Math]::Min($trackRect.Width,$trackRect.Height))
    $trackPath.AddArc($trackRect.Left,$trackRect.Top,$trackD,$trackD,180,90)
    $trackPath.AddArc(($trackRect.Right-$trackD),$trackRect.Top,$trackD,$trackD,270,90)
    $trackPath.AddArc(($trackRect.Right-$trackD),($trackRect.Bottom-$trackD),$trackD,$trackD,0,90)
    $trackPath.AddArc($trackRect.Left,($trackRect.Bottom-$trackD),$trackD,$trackD,90,90)
    $trackPath.CloseFigure()
    $trackBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(8,14,27))
    $g.FillPath($trackBrush,$trackPath)
    $trackBrush.Dispose()
    $trackPath.Dispose()

    $halfWidth = [int][Math]::Floor($headerWidth / 2)
    for ($index = 0; $index -lt 2; $index++) {
        $bounds = if ($index -eq 0) {
            [Drawing.Rectangle]::new(0,0,$halfWidth,$headerHeight)
        } else {
            [Drawing.Rectangle]::new($halfWidth,0,($headerWidth-$halfWidth),$headerHeight)
        }
        $selected = ($script:activeUiTabIndex -eq $index)
        $pillRect = [Drawing.Rectangle]::new(($bounds.Left+1),($bounds.Top+1),($bounds.Width-2),($bounds.Height-2))
        $pillPath = New-Object Drawing.Drawing2D.GraphicsPath
        $pillD = [Math]::Min([int]$pillRect.Height,[int]$pillRect.Width)
        $pillPath.AddArc($pillRect.Left,$pillRect.Top,$pillD,$pillD,90,180)
        $pillPath.AddArc(($pillRect.Right-$pillD),$pillRect.Top,$pillD,$pillD,270,180)
        $pillPath.CloseFigure()

        if ($selected) {
            $gradient = New-Object Drawing.Drawing2D.LinearGradientBrush($pillRect,[Drawing.Color]::FromArgb(47,132,244),[Drawing.Color]::FromArgb(19,72,157),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
            $g.FillPath($gradient,$pillPath)
            $gradient.Dispose()
            foreach ($glow in @(@{A=24;W=7.0},@{A=42;W=4.0},@{A=86;W=1.35})) {
                $glowPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb($glow.A,63,153,255),[single]$glow.W)
                $glowPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
                $g.DrawPath($glowPen,$pillPath)
                $glowPen.Dispose()
            }
        } else {
            $inactiveBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(13,25,43))
            $g.FillPath($inactiveBrush,$pillPath)
            $inactiveBrush.Dispose()
        }
        $pillPath.Dispose()

        $iconX = $bounds.Left + 86
        $iconY = $bounds.Top + [int]($bounds.Height / 2)
        $iconColor = if ($selected) { [Drawing.Color]::White } else { [Drawing.Color]::FromArgb(151,165,185) }
        if ($index -eq 0) {
            $wavePen = New-Object Drawing.Pen($iconColor,3.0)
            $wavePen.StartCap = [Drawing.Drawing2D.LineCap]::Round
            $wavePen.EndCap = [Drawing.Drawing2D.LineCap]::Round
            $wavePoints = [Drawing.Point[]]@(
                ([Drawing.Point]::new(($iconX-17),$iconY)),
                ([Drawing.Point]::new(($iconX-11),$iconY)),
                ([Drawing.Point]::new(($iconX-7),($iconY-7))),
                ([Drawing.Point]::new(($iconX-3),($iconY+10))),
                ([Drawing.Point]::new(($iconX+2),($iconY-12))),
                ([Drawing.Point]::new(($iconX+6),$iconY)),
                ([Drawing.Point]::new(($iconX+17),$iconY))
            )
            $g.DrawLines($wavePen,$wavePoints)
            $wavePen.Dispose()
        } else {
            $gearPath = New-Object Drawing.Drawing2D.GraphicsPath([Drawing.Drawing2D.FillMode]::Alternate)
            $gearPoints = New-Object 'System.Collections.Generic.List[Drawing.PointF]'
            $gearRadii = [single[]]@(10.2,10.2,13.5,13.5)
            for ($i = 0; $i -lt 32; $i++) {
                $angle = ((-90.0 + ($i * 11.25)) * [Math]::PI / 180.0)
                $radius = $gearRadii[$i % 4]
                $gearPoints.Add(([Drawing.PointF]::new(
                    [single]($iconX + ([Math]::Cos($angle) * $radius)),
                    [single]($iconY + ([Math]::Sin($angle) * $radius))
                )))
            }
            $gearPath.AddPolygon($gearPoints.ToArray())
            $gearPath.AddEllipse([single]($iconX-3.6),[single]($iconY-3.6),[single]7.2,[single]7.2)
            $gearBrush = New-Object Drawing.SolidBrush($iconColor)
            $g.FillPath($gearBrush,$gearPath)
            $gearBrush.Dispose()
            $gearPath.Dispose()
        }

        $tabText = if ($index -eq 0) { 'الحالة' } else { 'اختيار الأجهزة' }
        $textRect = [Drawing.RectangleF]::new(($bounds.Left+110),$bounds.Top,112,$bounds.Height)
        $format = New-Object Drawing.StringFormat
        $format.Alignment = [Drawing.StringAlignment]::Center
        $format.LineAlignment = [Drawing.StringAlignment]::Center
        $format.FormatFlags = [Drawing.StringFormatFlags]::DirectionRightToLeft
        $textColor = if ($selected) { [Drawing.Color]::White } else { [Drawing.Color]::FromArgb(151,165,185) }
        $textBrush = New-Object Drawing.SolidBrush($textColor)
        $g.DrawString($tabText,$sender.Font,$textBrush,$textRect,$format)
        $textBrush.Dispose()
        $format.Dispose()
    }
})

$tabHeader.Add_MouseClick({
    param($sender,$e)
    if ($e.X -lt [int]($sender.ClientSize.Width / 2)) {
        $script:activeUiTabIndex = 0
        $deviceTab.Visible = $false
        $statusTab.Visible = $true
        $statusTab.BringToFront()
    } else {
        $script:activeUiTabIndex = 1
        $deviceTab.Visible = $true
        $statusTab.Visible = $false
        $deviceTab.BringToFront()
    }
    $tabHeader.BringToFront()
    $tabHeader.Invalidate()
}.GetNewClosure())

$layoutTabShell = {
    if ($tabs.IsDisposed -or $tabHeader.IsDisposed) { return }
    $headerWidth = [Math]::Min($script:tabHeaderWidth,[Math]::Max(2,$tabs.ClientSize.Width))
    $tabHeader.Width = $headerWidth
    $tabHeader.Location = [Drawing.Point]::new([int](($tabs.ClientSize.Width-$headerWidth)/2),0)
    $pageHeight = [Math]::Max(0,($tabs.ClientSize.Height-82))
    foreach ($page in @($deviceTab,$statusTab)) {
        $page.Location = [Drawing.Point]::new(0,82)
        $page.Size = [Drawing.Size]::new($tabs.ClientSize.Width,$pageHeight)
    }
    $tabHeader.Invalidate()
}.GetNewClosure()
$tabs.Add_Resize({ if ($null -ne $script:layoutTabShell) { & $script:layoutTabShell } })
$script:layoutTabShell = $layoutTabShell
$form.Controls.Add($tabs)
if ($null -ne $doubleBufferedProperty) {
    [void]$doubleBufferedProperty.SetValue($tabs,$true,$null)
    [void]$doubleBufferedProperty.SetValue($tabHeader,$true,$null)
    [void]$doubleBufferedProperty.SetValue($deviceTab,$true,$null)
    [void]$doubleBufferedProperty.SetValue($statusTab,$true,$null)
}
$tabHeader.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
Write-UiLog -Stage 'UI.Tabs.NativeTheme' -Outcome 'REPLACED' -Detail 'Native TabControl renderer removed; custom single-capsule header is active.'
Write-UiLog -Stage 'UI.Tabs.CapsuleHeader' -Outcome 'READY' -Detail 'Two tab views share one custom capsule header.'
& $script:layoutTabShell

function New-RoundedRegion($control, [int]$radius) {
    $handler = {
        param($sender, $args)
        if ($sender.Width -lt 2 -or $sender.Height -lt 2) { return }
        $p = New-Object Drawing.Drawing2D.GraphicsPath
        $d = [Math]::Min($radius * 2, [Math]::Min($sender.Width,$sender.Height))
        $r = @(
            ([Drawing.Rectangle]::new(0,0,$d,$d)),
            ([Drawing.Rectangle]::new(($sender.Width-$d),0,$d,$d)),
            ([Drawing.Rectangle]::new(($sender.Width-$d),($sender.Height-$d),$d,$d)),
            ([Drawing.Rectangle]::new(0,($sender.Height-$d),$d,$d))
        )
        $p.AddArc($r[0],180,90); $p.AddArc($r[1],270,90)
        $p.AddArc($r[2],0,90); $p.AddArc($r[3],90,90); $p.CloseFigure()
        if ($sender.Region) { $sender.Region.Dispose() }
        $sender.Region = New-Object Drawing.Region($p); $p.Dispose()
    }.GetNewClosure()
    $control.Add_Resize($handler)
    & $handler $control $null
}

function Update-StatusWindow {
    if ($null -eq $script:verificationSummaryLabel -or $script:verificationSummaryLabel.IsDisposed) { return }
    $result = $script:lastVerificationResult
    if ($null -ne $result -and [string]$result.Status -eq 'Disconnected') {
        $script:verificationSummaryLabel.Text = 'التحقق من الجهاز: الميكروفون غير متصل'
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(245,125,135)
    } elseif ($null -eq $result) {
        $script:verificationSummaryLabel.Text = 'التحقق من الجهاز: لم يبدأ بعد'
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
    } elseif ([string]$result.Status -eq 'Verifying') {
        $script:verificationSummaryLabel.Text = 'التحقق من الجهاز: جارٍ فحص الهوية وحالة التشغيل'
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
    } elseif ([string]$result.Status -eq 'Verified') {
        $script:verificationSummaryLabel.Text = ('التحقق من الجهاز: ناجح · {0}' -f [string]$result.Name)
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
    } else {
        $detail = [string]$result.Detail
        if ([string]::IsNullOrWhiteSpace($detail)) { $detail = [string]$result.Status }
        $script:verificationSummaryLabel.Text = ('التحقق من الجهاز: {0} · {1}' -f [string]$result.Status,$detail)
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(245,125,135)
    }
    $sameEndpointApplied = $false
    if ($null -ne $result -and [string]$result.Status -eq 'Verified' -and
        $script:selectedIds.Count -eq 1 -and $null -ne $script:lastApplyResult -and
        [string]$script:lastApplyResult.Status -eq 'Applied') {
        $selectedEndpointId = [string]@($script:selectedIds)[0]
        $sameEndpointApplied = [string]::Equals($selectedEndpointId,[string]$result.EndpointId,[StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals($selectedEndpointId,[string]$script:lastApplyResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)
    }

    if ($null -ne $result -and [string]$result.Status -eq 'Disconnected') {
        $hasPriorBinding = $null -ne $script:lastApplyResult -and
            [string]$script:lastApplyResult.Status -eq 'Applied' -and
            [string]::Equals([string]$result.EndpointId,[string]$script:lastApplyResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)
        if ($hasPriorBinding) {
            $script:apoStatusSummaryLabel.Text = 'حالة APO: آخر تأكيد كان قبل انقطاع الميكروفون؛ يلزم فحص جديد عند عودته'
        } else {
            $script:apoStatusSummaryLabel.Text = 'حالة APO: لا يمكن فحص الجهاز أثناء عدم اتصاله'
        }
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(245,125,135)
    } elseif ($null -ne $result -and [string]$result.Status -eq 'Verifying') {
        $script:apoStatusSummaryLabel.Text = 'حالة APO: جارٍ إعادة قراءة ربط الجهاز؛ لم يصدر تأكيد جديد بعد'
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
    } elseif ($sameEndpointApplied) {
        $script:verificationSummaryLabel.Text = 'التحقق من الجهاز وربط APO: تم التأكيد بنجاح'
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
        $script:apoStatusSummaryLabel.Text = 'حالة APO: تم تطبيقه وتأكيد ربطه بالجهاز المحدد'
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
    } else {
        $script:apoStatusSummaryLabel.Text = 'حالة APO: غير مؤكد حالياً؛ لا يوجد تأكيد حديث لهذا الميكروفون'
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    }
}
$header = New-Object Windows.Forms.Panel
$header.Location = [Drawing.Point]::new(18,58)
$header.Size = New-Object Drawing.Size(638,88)
$header.BackColor = [Drawing.Color]::FromArgb(22,32,51)
New-RoundedRegion $header 18
$deviceTab.Controls.Add($header)

$title = New-Object Windows.Forms.Label
$title.Location = [Drawing.Point]::new(86,12)
$title.Size = New-Object Drawing.Size(520,30)
$title.Text = 'اختر الميكروفون'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold',13)
$title.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
$title.TextAlign = 'MiddleRight'
$header.Controls.Add($title)

$subtitle = New-Object Windows.Forms.Label
$subtitle.Location = [Drawing.Point]::new(86,45)
$subtitle.Size = New-Object Drawing.Size(520,24)
$subtitle.Text = 'حدد جهاز الالتقاط الذي تريد استخدامه، ثم تحقق من صلاحيته قبل تطبيق المعالجة.'
$subtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$subtitle.TextAlign = 'MiddleRight'
$header.Controls.Add($subtitle)

$iconCircle = New-Object Windows.Forms.Panel
$iconCircle.Location = [Drawing.Point]::new(20,16)
$iconCircle.Size = New-Object Drawing.Size(54,54)
$iconCircle.BackColor = [Drawing.Color]::FromArgb(22,64,112)
New-RoundedRegion $iconCircle 27
$header.Controls.Add($iconCircle)
$headsetIcon = New-Object Windows.Forms.Panel
$headsetIcon.Location = [Drawing.Point]::new(2,1)
$headsetIcon.Size = New-Object Drawing.Size(50,50)
$headsetIcon.BackColor = [Drawing.Color]::Transparent
$headsetIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(125,190,255),3.2)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $g.DrawArc($pen,12,7,26,27,180,180)
    $g.DrawLine($pen,12,20,12,31)
    $g.DrawLine($pen,38,20,38,31)
    $g.DrawArc($pen,8,23,9,12,270,180)
    $g.DrawArc($pen,33,23,9,12,90,180)
    $pen.Dispose()
})
$iconCircle.Controls.Add($headsetIcon)

$script:refreshHover = $false
$refresh = New-Object Windows.Forms.Panel
$refresh.Location = [Drawing.Point]::new(18,817)
$refresh.Size = New-Object Drawing.Size(158,34)
$refresh.Anchor = 'Bottom,Left'
$refresh.BackColor = [Drawing.Color]::FromArgb(18,43,69)
$refresh.Cursor = [Windows.Forms.Cursors]::Hand
New-RoundedRegion $refresh 10
$refresh.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = [Drawing.Rectangle]::new(1,1,($sender.Width - 3),($sender.Height - 3))
    $c1 = if (-not $sender.Enabled) { [Drawing.Color]::FromArgb(35,45,60) } elseif ($script:refreshHover) { [Drawing.Color]::FromArgb(25,91,145) } else { [Drawing.Color]::FromArgb(18,65,108) }
    $c2 = if (-not $sender.Enabled) { [Drawing.Color]::FromArgb(27,36,50) } elseif ($script:refreshHover) { [Drawing.Color]::FromArgb(17,65,111) } else { [Drawing.Color]::FromArgb(13,43,75) }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$c1,$c2,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 20
    $path.AddArc($rect.Left,$rect.Top,$d,$d,180,90)
    $path.AddArc($rect.Right-$d,$rect.Top,$d,$d,270,90)
    $path.AddArc($rect.Right-$d,$rect.Bottom-$d,$d,$d,0,90)
    $path.AddArc($rect.Left,$rect.Bottom-$d,$d,$d,90,90)
    $path.CloseFigure()
    $g.FillPath($brush,$path)
    $edge = if ($sender.Enabled) { [Drawing.Color]::FromArgb(75,142,205) } else { [Drawing.Color]::FromArgb(65,77,94) }
    $pen = New-Object Drawing.Pen($edge,1)
    $g.DrawPath($pen,$path)
    $iconPen = New-Object Drawing.Pen($(if ($sender.Enabled) { [Drawing.Color]::FromArgb(151,205,255) } else { [Drawing.Color]::FromArgb(105,119,137) }),1.8)
    $iconPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $iconPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $g.DrawArc($iconPen,11,9,15,15,35,285)
    $g.DrawLine($iconPen,22,8,27,9)
    $g.DrawLine($iconPen,27,9,25,14)
    $textBrush = New-Object Drawing.SolidBrush($(if ($sender.Enabled) { [Drawing.Color]::FromArgb(190,220,255) } else { [Drawing.Color]::FromArgb(110,125,145) }))
    $font = New-Object Drawing.Font('Segoe UI',9,[Drawing.FontStyle]::Regular)
    $g.DrawString('تحديث القائمة',$font,$textBrush,34,8)
    $font.Dispose(); $textBrush.Dispose(); $iconPen.Dispose(); $pen.Dispose(); $path.Dispose(); $brush.Dispose()
})
$refresh.Add_MouseEnter({ $script:refreshHover = $true; $refresh.Invalidate() })
$refresh.Add_MouseLeave({ $script:refreshHover = $false; $refresh.Invalidate() })
$refresh.Add_EnabledChanged({ $refresh.Invalidate() })
$deviceTab.Controls.Add($refresh)

$deviceCountBar = New-Object Windows.Forms.Panel
$deviceCountBar.Location = [Drawing.Point]::new(18,158)
$deviceCountBar.Size = New-Object Drawing.Size(638,42)
$deviceCountBar.BackColor = [Drawing.Color]::FromArgb(16,27,45)
New-RoundedRegion $deviceCountBar 12
$deviceCountBar.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = [Drawing.Rectangle]::new(1,1,($sender.Width - 3),($sender.Height - 3))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $radius = 12
    $diameter = $radius * 2
    $path.AddArc($rect.Left,$rect.Top,$diameter,$diameter,180,90)
    $path.AddArc(($rect.Right - $diameter),$rect.Top,$diameter,$diameter,270,90)
    $path.AddArc(($rect.Right - $diameter),($rect.Bottom - $diameter),$diameter,$diameter,0,90)
    $path.AddArc($rect.Left,($rect.Bottom - $diameter),$diameter,$diameter,90,90)
    $path.CloseFigure()
    $fill = New-Object Drawing.Drawing2D.LinearGradientBrush(
        $rect,
        [Drawing.Color]::FromArgb(24,40,66),
        [Drawing.Color]::FromArgb(13,23,41),
        [Drawing.Drawing2D.LinearGradientMode]::Vertical
    )
    $border = New-Object Drawing.Pen([Drawing.Color]::FromArgb(65,91,132),1.0)
    $g.FillPath($fill,$path)
    $g.DrawPath($border,$path)
    $border.Dispose()
    $fill.Dispose()
    $path.Dispose()
})
$deviceTab.Controls.Add($deviceCountBar)
$deviceSectionTitle = New-Object Windows.Forms.Label
$deviceSectionTitle.Location = [Drawing.Point]::new(18,6)
$deviceSectionTitle.Size = New-Object Drawing.Size(240,29)
$deviceSectionTitle.Text = 'أجهزة الالتقاط المكتشفة'
$deviceSectionTitle.Font = $script:headFont
$deviceSectionTitle.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
$deviceSectionTitle.TextAlign = 'MiddleRight'
$deviceCountBar.Controls.Add($deviceSectionTitle)
$countLabel = New-Object Windows.Forms.Label
$countLabel.Location = [Drawing.Point]::new(265,6)
$countLabel.Size = New-Object Drawing.Size(235,29)
$countLabel.TextAlign = 'MiddleRight'
$countLabel.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
$countLabel.Font = $script:smallFont
$deviceCountBar.Controls.Add($countLabel)

$list = New-Object Windows.Forms.FlowLayoutPanel
$list.Location = [Drawing.Point]::new(18,210)
$list.Size = New-Object Drawing.Size(638,250)
$list.Anchor = 'Top,Bottom,Left,Right'
$list.AutoScroll = $true
$list.WrapContents = $false
$list.FlowDirection = 'TopDown'
$list.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$list.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = [Drawing.Rectangle]::new(1,1,($sender.ClientSize.Width - 3),($sender.ClientSize.Height - 3))
    if ($rect.Width -le 0 -or $rect.Height -le 0) { return }
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $radius = 10
    $diameter = $radius * 2
    $path.AddArc($rect.Left,$rect.Top,$diameter,$diameter,180,90)
    $path.AddArc(($rect.Right - $diameter),$rect.Top,$diameter,$diameter,270,90)
    $path.AddArc(($rect.Right - $diameter),($rect.Bottom - $diameter),$diameter,$diameter,0,90)
    $path.AddArc($rect.Left,($rect.Bottom - $diameter),$diameter,$diameter,90,90)
    $path.CloseFigure()
    $fill = New-Object Drawing.Drawing2D.LinearGradientBrush(
        $rect,
        [Drawing.Color]::FromArgb(13,25,43),
        [Drawing.Color]::FromArgb(7,13,25),
        [Drawing.Drawing2D.LinearGradientMode]::Vertical
    )
    $border = New-Object Drawing.Pen([Drawing.Color]::FromArgb(43,65,96),1.0)
    $g.FillPath($fill,$path)
    $g.DrawPath($border,$path)
    $border.Dispose()
    $fill.Dispose()
    $path.Dispose()
})
$deviceTab.Controls.Add($list)
if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($list,$true,$null) }

# Keep the native vertical scrollbar hidden until the pointer is over the
# device-list viewport. A lightweight UI timer avoids MouseLeave flicker when
# the pointer moves between the list and its child device cards.
$script:deviceListScrollBarVisible = $false
$deviceListScrollBarTimer = New-Object Windows.Forms.Timer
$deviceListScrollBarTimer.Interval = 120
$deviceListScrollBarTimer.Add_Tick({
    if (-not $list.IsHandleCreated -or $list.IsDisposed) { return }
    $screenOrigin = $list.Parent.PointToScreen($list.Location)
    $listScreenBounds = [Drawing.Rectangle]::new($screenOrigin.X,$screenOrigin.Y,$list.Width,$list.Height)
    $pointerInsideList = $listScreenBounds.Contains([Windows.Forms.Cursor]::Position)
    if ($pointerInsideList -ne $script:deviceListScrollBarVisible) {
        $script:deviceListScrollBarVisible = $pointerInsideList
        [void][MicBridge.NativeScrollBar]::ShowScrollBar($list.Handle,1,$pointerInsideList)
    }
})
$deviceListScrollBarTimer.Start()

$verificationCard = New-Object Windows.Forms.Panel
$verificationCard.Location = [Drawing.Point]::new(18,492)
$verificationCard.Size = New-Object Drawing.Size(638,80)
$verificationCard.Anchor = 'Bottom,Left,Right'
$verificationCard.BackColor = [Drawing.Color]::FromArgb(23,39,57)
New-RoundedRegion $verificationCard 16
$verificationCard.Add_Paint({
    param($sender,$paintArgs)
    $state = if ($null -eq $script:lastVerificationResult) { 'Initial' } else { [string]$script:lastVerificationResult.Status }
    switch ($state) {
        'Verified' {
            $gradientStart = [Drawing.Color]::FromArgb(20,75,59)
            $gradientEnd = [Drawing.Color]::FromArgb(13,43,39)
            $borderColor = [Drawing.Color]::FromArgb(39,190,139)
        }
        'Verifying' {
            $gradientStart = [Drawing.Color]::FromArgb(24,61,91)
            $gradientEnd = [Drawing.Color]::FromArgb(15,35,61)
            $borderColor = [Drawing.Color]::FromArgb(65,145,230)
        }
        'Initial' {
            $gradientStart = [Drawing.Color]::FromArgb(27,43,63)
            $gradientEnd = [Drawing.Color]::FromArgb(17,29,47)
            $borderColor = [Drawing.Color]::FromArgb(55,75,105)
        }
        default {
            $gradientStart = [Drawing.Color]::FromArgb(82,39,52)
            $gradientEnd = [Drawing.Color]::FromArgb(45,25,38)
            $borderColor = [Drawing.Color]::FromArgb(190,75,91)
        }
    }
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = [Drawing.Rectangle]::new(2,2,($sender.Width - 5),($sender.Height - 5))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $diameter = 28
    $path.AddArc($rect.Left,$rect.Top,$diameter,$diameter,180,90)
    $path.AddArc(($rect.Right - $diameter),$rect.Top,$diameter,$diameter,270,90)
    $path.AddArc(($rect.Right - $diameter),($rect.Bottom - $diameter),$diameter,$diameter,0,90)
    $path.AddArc($rect.Left,($rect.Bottom - $diameter),$diameter,$diameter,90,90)
    $path.CloseFigure()
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$gradientStart,$gradientEnd,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($brush,$path)
    $brush.Dispose()
    $pen = New-Object Drawing.Pen($borderColor,1.5)
    $g.DrawPath($pen,$path)
    $pen.Dispose()
    $path.Dispose()
})
$deviceTab.Controls.Add($verificationCard)
$verificationIconCircle = New-Object Windows.Forms.Panel
$verificationIconCircle.Location = [Drawing.Point]::new(16,14)
$verificationIconCircle.Size = New-Object Drawing.Size(52,52)
$verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(37,61,78)
New-RoundedRegion $verificationIconCircle 26
$verificationCard.Controls.Add($verificationIconCircle)
$verificationCardIcon = New-Object Windows.Forms.Label
$verificationCardIcon.Location = [Drawing.Point]::new(0,0)
$verificationCardIcon.Size = New-Object Drawing.Size(52,52)
$verificationCardIcon.Tag = 'Initial'
            $verificationCardIcon.Invalidate()
$verificationCardIcon.Font = New-Object Drawing.Font('Segoe UI Symbol',25)
$verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$verificationCardIcon.TextAlign = 'MiddleCenter'
$verificationCardIcon.Text = ''
$verificationCardIcon.BackColor = [Drawing.Color]::Transparent
$verificationCardIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $state = [string]$sender.Tag
    switch ($state) {
        'Verified' {
            $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(245,255,250),4.2)
            $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
            $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
            $g.DrawLines($pen,@(([Drawing.Point]::new(13,27)),([Drawing.Point]::new(22,36)),([Drawing.Point]::new(40,16))))
            $pen.Dispose()
        }
        'Verifying' {
            $brush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(150,205,255))
            $g.FillEllipse($brush,22,22,8,8)
            $brush.Dispose()
        }
        'Error' {
            $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255,220,225),4)
            $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
            $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
            $g.DrawLine($pen,18,18,34,34)
            $g.DrawLine($pen,34,18,18,34)
            $pen.Dispose()
        }
        default {
            $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(151,169,198),2)
            $g.DrawEllipse($pen,17,17,18,18)
            $pen.Dispose()
        }
    }
})
$verificationIconCircle.Controls.Add($verificationCardIcon)
$verificationCardTitle = New-Object Windows.Forms.Label
$verificationCardTitle.Location = [Drawing.Point]::new(82,12)
$verificationCardTitle.Size = New-Object Drawing.Size(536,30)
$verificationCardTitle.Text = 'لم يتم التحقق بعد'
$verificationCardTitle.Font = $script:headFont
$verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
$verificationCardTitle.TextAlign = 'MiddleRight'
$verificationCard.Controls.Add($verificationCardTitle)
$verificationCardSubtitle = New-Object Windows.Forms.Label
$verificationCardSubtitle.Location = [Drawing.Point]::new(82,43)
$verificationCardSubtitle.Size = New-Object Drawing.Size(536,25)
$verificationCardSubtitle.Text = 'حدد ميكروفونًا لبدء فحص هويته وحالته'
$verificationCardSubtitle.Font = $script:smallFont
$verificationCardSubtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$verificationCardSubtitle.TextAlign = 'MiddleRight'
$verificationCardSubtitle.AutoEllipsis = $true
$verificationCard.Controls.Add($verificationCardSubtitle)
$script:verificationToolTip = New-Object Windows.Forms.ToolTip
$script:verificationToolTip.AutoPopDelay = 15000
$script:verificationToolTip.InitialDelay = 450
$script:verificationToolTip.ReshowDelay = 150

function Update-VerificationCard {
    $result = $script:lastVerificationResult
    $state = if ($null -eq $result) { 'Initial' } else { [string]$result.Status }
    switch ($state) {
        'Verifying' {
            $verificationCard.BackColor = [Drawing.Color]::FromArgb(20,43,70)
            $verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(35,75,116)
            $verificationCardIcon.Tag = 'Verifying'
            $verificationCardIcon.Invalidate()
            $verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
            $verificationCardTitle.Text = 'جارٍ التحقق من الجهاز'
            $verificationCardSubtitle.Text = 'يتم فحص هوية الميكروفون وحالة تشغيله'
            $verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(220,236,255)
        }
        'Disconnected' {
            $verificationCard.BackColor = [Drawing.Color]::FromArgb(67,35,43)
            $verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(115,48,58)
            $verificationCardIcon.Tag = 'Failed'
            $verificationCardIcon.Invalidate()
            $verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(255,145,155)
            $verificationCardTitle.Text = 'الميكروفون المحدد غير متصل'
            $verificationCardSubtitle.Text = 'تم الاحتفاظ بالاختيار؛ ستُعاد قراءة حالة APO تلقائياً عند عودته'
            $verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(255,220,224)
        }
        'Verified' {
            $verifiedEndpointMatches = $script:selectedIds.Count -eq 1 -and
                [string]::Equals([string]@($script:selectedIds)[0],[string]$result.EndpointId,[StringComparison]::OrdinalIgnoreCase)
            $appliedEndpointMatches = $verifiedEndpointMatches -and $null -ne $script:lastApplyResult -and
                [string]$script:lastApplyResult.Status -eq 'Applied' -and
                [string]::Equals([string]$result.EndpointId,[string]$script:lastApplyResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)
            if ($appliedEndpointMatches) {
                $verificationCardTitle.Text = 'تم التحقق وتأكيد ربط APO'
                $verificationCardSubtitle.Text = 'تمت إعادة قراءة ربط المعالجة للميكروفون المحدد'
            } else {
                $verificationCardTitle.Text = 'تم التحقق بنجاح'
                $verificationCardSubtitle.Text = 'الجهاز جاهز للتطبيق'
            }
            $verificationCard.BackColor = [Drawing.Color]::FromArgb(18,54,48)
            $verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(24,116,86)
            $verificationCardIcon.Tag = 'Verified'
            $verificationCardIcon.Invalidate()
            $verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(235,255,246)
            $verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
            $verificationCardSubtitle.ForeColor = [Drawing.Color]::FromArgb(245,248,255)
        }
        'Initial' {
            $verificationCard.BackColor = [Drawing.Color]::FromArgb(23,39,57)
            $verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(37,61,78)
            $verificationCardIcon.Tag = 'Initial'
            $verificationCardIcon.Text = ''
            $verificationCardIcon.Invalidate()
            $verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
            $verificationCardTitle.Text = 'لم يتم التحقق بعد'
            $verificationCardSubtitle.Text = 'حدد ميكروفونًا لبدء فحص هويته وحالته'
            $verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
            $verificationCardSubtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        }
        default {
            $verificationCard.BackColor = [Drawing.Color]::FromArgb(62,31,42)
            $verificationIconCircle.BackColor = [Drawing.Color]::FromArgb(119,45,58)
            $verificationCardIcon.Tag = 'Error'
            $verificationCardIcon.Invalidate()
            $verificationCardIcon.ForeColor = [Drawing.Color]::FromArgb(255,139,150)
            $verificationCardTitle.Text = 'تعذّر التحقق من الجهاز'
            $detail = [string]$result.Detail
            if ([string]::IsNullOrWhiteSpace($detail)) { $detail = [string]$result.Status }
            $verificationCardSubtitle.Text = $detail
            $verificationCardTitle.ForeColor = [Drawing.Color]::FromArgb(255,220,225)
            $verificationCardSubtitle.ForeColor = [Drawing.Color]::FromArgb(255,190,198)
        }
    }
    if ($null -ne $script:verificationToolTip) {
        $script:verificationToolTip.SetToolTip($verificationCardSubtitle,[string]$verificationCardSubtitle.Text)
    }
}

$notice = New-Object Windows.Forms.Label
$notice.Location = [Drawing.Point]::new(18,465)
$notice.Size = New-Object Drawing.Size(638,24)
$notice.Anchor = 'Top,Left,Right'
$notice.Text = 'اختر جهازاً للتحقق منه؛ لن تُطبّق المعالجة إلا بعد نجاح التحقق.'
$notice.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$notice.TextAlign = 'MiddleRight'
$deviceTab.Controls.Add($notice)

$noticeTimer = New-Object Windows.Forms.Timer
$noticeTimer.Interval = 4500
$noticeTimer.Add_Tick({ $noticeTimer.Stop(); $notice.Text = 'اختر جهازاً للتحقق منه؛ لن تُطبّق المعالجة إلا بعد نجاح التحقق.' })
function Show-TransientNotice([string]$message) {
    $notice.Text = $message
    $noticeTimer.Stop()
    $noticeTimer.Start()
}

$apply = New-Object Windows.Forms.Button
$apply.Text = 'تطبيق المعالجة على الجهاز'
$apply.Location = [Drawing.Point]::new(18,604)
$apply.Size = New-Object Drawing.Size(638,54)
$apply.Anchor = 'Bottom,Left,Right'
$apply.Enabled = $false
$apply.FlatStyle = 'Flat'
$apply.FlatAppearance.BorderSize = 0
$apply.UseVisualStyleBackColor = $false
$apply.BackColor = [Drawing.Color]::FromArgb(20,139,101)
$apply.ForeColor = [Drawing.Color]::White
$apply.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(29,164,119)
$apply.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(14,111,80)
$apply.Font = New-Object Drawing.Font('Segoe UI Semibold',10)
New-RoundedRegion $apply 12
$apply.Tag = 'Normal'
$apply.Add_MouseEnter({ $apply.Tag = 'Hover'; $apply.Invalidate() })
$apply.Add_MouseLeave({ $apply.Tag = 'Normal'; $apply.Invalidate() })
$apply.Add_MouseDown({ param($sender,$args) if ($args.Button -eq [Windows.Forms.MouseButtons]::Left) { $apply.Tag = 'Pressed'; $apply.Invalidate() } })
$apply.Add_MouseUp({ $apply.Tag = 'Hover'; $apply.Invalidate() })
$apply.Add_EnabledChanged({ $apply.Invalidate() })
$apply.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = [Drawing.Rectangle]::new(1,1,($sender.Width - 3),($sender.Height - 3))
    if ($rect.Width -le 0 -or $rect.Height -le 0) { return }
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $radius = 12
    $diameter = $radius * 2
    $path.AddArc($rect.Left,$rect.Top,$diameter,$diameter,180,90)
    $path.AddArc(($rect.Right - $diameter),$rect.Top,$diameter,$diameter,270,90)
    $path.AddArc(($rect.Right - $diameter),($rect.Bottom - $diameter),$diameter,$diameter,0,90)
    $path.AddArc($rect.Left,($rect.Bottom - $diameter),$diameter,$diameter,90,90)
    $path.CloseFigure()
    $state = [string]$sender.Tag
    if (-not $sender.Enabled) {
        $top = [Drawing.Color]::FromArgb(42,57,70)
        $bottom = [Drawing.Color]::FromArgb(29,40,52)
        $edge = [Drawing.Color]::FromArgb(62,82,96)
        $textColor = [Drawing.Color]::FromArgb(137,157,171)
    } elseif ($state -eq 'Pressed') {
        $top = [Drawing.Color]::FromArgb(12,105,77)
        $bottom = [Drawing.Color]::FromArgb(9,78,61)
        $edge = [Drawing.Color]::FromArgb(67,202,151)
        $textColor = [Drawing.Color]::FromArgb(7,35,29)
    } elseif ($state -eq 'Hover') {
        $top = [Drawing.Color]::FromArgb(38,177,128)
        $bottom = [Drawing.Color]::FromArgb(17,132,96)
        $edge = [Drawing.Color]::FromArgb(112,247,193)
        $textColor = [Drawing.Color]::FromArgb(7,35,29)
    } else {
        $top = [Drawing.Color]::FromArgb(28,158,113)
        $bottom = [Drawing.Color]::FromArgb(14,112,83)
        $edge = [Drawing.Color]::FromArgb(73,210,158)
        $textColor = [Drawing.Color]::FromArgb(7,35,29)
    }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$top,$bottom,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $pen = New-Object Drawing.Pen($edge,1.2)
    $g.FillPath($brush,$path)
    $g.DrawPath($pen,$path)
    $brush.Dispose()
    $pen.Dispose()
    $path.Dispose()
    $flags = [Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::RightToLeft -bor [Windows.Forms.TextFormatFlags]::NoPadding
    $buttonLabel = [string]$sender.Text
    if ($buttonLabel -eq 'تطبيق المعالجة على الجهاز' -or $buttonLabel -eq 'إزالة APO من هذا الميكروفون') {
        # Draw Apply/Detach symbols as vector paths; avoid font-dependent glyphs.
        $labelRect = [Drawing.Rectangle]::new($rect.X,$rect.Y,($rect.Width-52),$rect.Height)
        [Windows.Forms.TextRenderer]::DrawText($g,$buttonLabel,$sender.Font,$labelRect,$textColor,$flags)
        $symbolPen = New-Object Drawing.Pen($textColor,3.0)
        $symbolPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $symbolPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $symbolX = $sender.Width - 36
        $symbolY = [int]($sender.Height / 2)
        if ($buttonLabel -eq 'تطبيق المعالجة على الجهاز') {
            $g.DrawLine($symbolPen,($symbolX-7),$symbolY,($symbolX-2),($symbolY+5))
            $g.DrawLine($symbolPen,($symbolX-2),($symbolY+5),($symbolX+8),($symbolY-7))
        } else {
            $g.DrawArc($symbolPen,($symbolX-9),($symbolY-9),18,18,35,285)
            $g.DrawLine($symbolPen,($symbolX+6),($symbolY-9),($symbolX+10),($symbolY-3))
            $g.DrawLine($symbolPen,($symbolX+6),($symbolY-9),($symbolX+1),($symbolY-7))
        }
        $symbolPen.Dispose()
    } else {
        [Windows.Forms.TextRenderer]::DrawText($g,$buttonLabel,$sender.Font,$rect,$textColor,$flags)
    }
})
$deviceTab.Controls.Add($apply)

function Get-MBDeviceSnapshotSignature {
    param([Parameter(Mandatory=$true)][object[]]$Devices)
    return (@($Devices | ForEach-Object {
        '{0}|{1}' -f [string]$_.Id,[uint32]$_.State
    } | Sort-Object) -join "`n")
}

function Refresh-Devices {
    Write-UiLog -Stage 'DeviceDiscovery.Refresh' -Outcome 'ENTER' -Detail 'Enumerating capture endpoints; preserving endpoint selection and matching verification state.'
    $previousVerification = $script:lastVerificationResult
    $previousApplyResult = $script:lastApplyResult
    $previousActiveIds = $script:activeIds
    # A new enumeration invalidates the visible freshness of the previous
    # verification until this pass finishes and the selected endpoint is checked
    # again. Keep the last apply result internally, but never display it as a
    # current confirmation while discovery is in progress.
    if ($script:selectedIds.Count -eq 1) {
        $pendingEndpointId = [string]@($script:selectedIds)[0]
        $pendingName = if ($null -ne $previousVerification -and
            [string]::Equals([string]$previousVerification.EndpointId,$pendingEndpointId,[StringComparison]::OrdinalIgnoreCase)) {
            [string]$previousVerification.Name
        } else { '' }
        $script:lastVerificationResult = [pscustomobject]@{
            Status='Verifying'
            EndpointId=$pendingEndpointId
            Name=$pendingName
            Detail='جارٍ تحديث قائمة الأجهزة وإعادة التحقق؛ التأكيد السابق غير معتمد أثناء الفحص.'
            FailureStage='DeviceDiscovery.Refresh'
            HResult=0
        }
    } else {
        $script:lastVerificationResult = $null
    }
    Update-VerificationCard
    Update-StatusWindow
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
        $script:lastDeviceSnapshotSignature = Get-MBDeviceSnapshotSignature -Devices $devices
        $script:enumerationSucceededAt = [DateTimeOffset]::Now
        $enumerationSucceeded = $true
        $newAvailable = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($device in $devices) { [void]$newAvailable.Add([string]$device.Id) }
        $newActiveIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($activeDevice in @($devices | Where-Object { [uint32]$_.State -eq 1 })) { [void]$newActiveIds.Add([string]$activeDevice.Id) }
        if ($script:deviceInventoryEstablished) {
            foreach ($previousId in @($previousActiveIds)) {
                if (-not $newActiveIds.Contains([string]$previousId) -and $script:selectedIds.Contains([string]$previousId)) {
                    Write-UiLog -Stage 'DeviceDisconnected' -Outcome 'DETECTED' -Detail ('endpointId="{0}" source="device-inventory-refresh" registryChanged=false' -f ([string]$previousId -replace '"','\"'))
                }
            }
            foreach ($currentId in @($newActiveIds)) {
                if (-not $previousActiveIds.Contains([string]$currentId) -and $script:selectedIds.Contains([string]$currentId)) {
                    Write-UiLog -Stage 'DeviceReconnected' -Outcome 'DETECTED' -Detail ('endpointId="{0}" source="device-inventory-refresh" registryChanged=false' -f ([string]$currentId -replace '"','\"'))
                }
            }
        }
        $script:activeIds = $newActiveIds
        $script:deviceInventoryEstablished = $true
        # Keep the watcher baseline synchronized even after a manual refresh;
        # otherwise a later hot-plug can be missed or reported twice.
        $script:lastDeviceWatchActiveIds = $newActiveIds
        # Refresh is observational: never erase the user's selection merely
        # because an endpoint is temporarily absent or inactive. The same ID is
        # restored to its checkbox when Windows enumerates it again.
        $script:availableIds = $newAvailable
        if ($script:selectedIds.Count -eq 1) {
            $selectedEndpointId = [string]@($script:selectedIds)[0]
            if (-not $script:activeIds.Contains($selectedEndpointId)) {
                $previousName = if ($null -ne $previousVerification -and
                    [string]::Equals([string]$previousVerification.EndpointId,$selectedEndpointId,[StringComparison]::OrdinalIgnoreCase)) { [string]$previousVerification.Name } else { '' }
                $script:lastVerificationResult = [pscustomobject]@{
                    Status='Disconnected'
                    EndpointId=$selectedEndpointId
                    Name=$previousName
                    Detail='الميكروفون المحدد غير ظاهر كجهاز التقاط نشط. تم الاحتفاظ بالاختيار وارتباط APO دون إجراء تغييرات على Registry.'
                    FailureStage='DeviceDiscovery.EndpointUnavailable'
                    HResult=0
                }
                $script:lastApplyResult = $previousApplyResult
                Write-UiLog -Stage 'DeviceDiscovery.Selection' -Outcome 'DISCONNECTED_PRESERVED' -Detail ('Selected endpoint remains remembered but is not active: endpointId="{0}"' -f $selectedEndpointId)
            } else {
                $script:lastVerificationResult = [pscustomobject]@{
                    Status='Verifying'
                    EndpointId=$selectedEndpointId
                    Name=$(if ($null -ne $previousVerification -and
                        [string]::Equals([string]$previousVerification.EndpointId,$selectedEndpointId,[StringComparison]::OrdinalIgnoreCase)) { [string]$previousVerification.Name } else { '' })
                    Detail='تم العثور على الميكروفون المحدد؛ جارٍ إجراء تحقق جديد قبل عرض أي تأكيد.'
                    FailureStage='DeviceDiscovery.Reverification'
                    HResult=0
                }
                $script:lastApplyResult = $previousApplyResult
                Write-UiLog -Stage 'DeviceDiscovery.Verification' -Outcome 'REVERIFY_REQUIRED' -Detail ('Previous verification is not reused after a fresh inventory scan: endpointId="{0}"' -f $selectedEndpointId)
            }
        } else {
            $script:lastVerificationResult = $null
            $script:lastApplyResult = $null
        }
        foreach ($device in @($devices | Where-Object { [uint32]$_.State -eq 1 })) {
            $card = New-Object Windows.Forms.Panel
            $card.Size = New-Object Drawing.Size(638,76)
            $card.Margin = New-Object Windows.Forms.Padding(5,5,5,3)
            $card.BackColor = [Drawing.Color]::FromArgb(22,32,51)
            New-RoundedRegion $card 14
            $card.Add_Paint({
                param($sender,$paintArgs)
                $selected = ($sender.Tag -eq $true)
                $g = $paintArgs.Graphics
                $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $rect = [Drawing.Rectangle]::new(2,2,($sender.Width - 5),($sender.Height - 5))
                $radius = 14
                $diameter = $radius * 2
                $outline = New-Object Drawing.Drawing2D.GraphicsPath
                $outline.AddArc($rect.Left,$rect.Top,$diameter,$diameter,180,90)
                $outline.AddArc(($rect.Right-$diameter),$rect.Top,$diameter,$diameter,270,90)
                $outline.AddArc(($rect.Right-$diameter),($rect.Bottom-$diameter),$diameter,$diameter,0,90)
                $outline.AddArc($rect.Left,($rect.Bottom-$diameter),$diameter,$diameter,90,90)
                $outline.CloseFigure()
                $fillStart = if ($selected) { [Drawing.Color]::FromArgb(25,72,59) } else { [Drawing.Color]::FromArgb(27,42,65) }
                $fillEnd = if ($selected) { [Drawing.Color]::FromArgb(15,43,43) } else { [Drawing.Color]::FromArgb(17,27,46) }
                $cardBrush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$fillStart,$fillEnd,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
                $g.FillPath($cardBrush,$outline)
                $cardBrush.Dispose()
                if ($selected) {
                    $glowPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(34,65,224,174),5.0)
                    $g.DrawPath($glowPen,$outline)
                    $glowPen.Dispose()
                }
                $borderColor = if ($selected) { [Drawing.Color]::FromArgb(65,224,174) } else { [Drawing.Color]::FromArgb(55,75,105) }
                $borderWidth = if ($selected) { 1.8 } else { 1.0 }
                $borderPen = New-Object Drawing.Pen($borderColor,$borderWidth)
                $g.DrawPath($borderPen,$outline)
                $borderPen.Dispose()
                $outline.Dispose()
            })

            # Custom device icon matching the dark blue / active green card theme.
            $deviceIcon = New-Object Windows.Forms.Panel
            $deviceIcon.Name = 'deviceIcon'
            $deviceIcon.Location = [Drawing.Point]::new(18,20)
            $deviceIcon.Size = New-Object Drawing.Size(34,34)
            $deviceIcon.BackColor = [Drawing.Color]::Transparent
            # Match the reference's distinct headset and microphone silhouettes.
            # The icon classification is visual only; endpoint identity and behavior
            # continue to come from the MMDevice endpoint ID.
            $deviceIcon.Tag = if ([string]$device.Name -match '(?i)headset|bluetooth|hands[- ]free|earphone') { 'headset' } else { 'microphone' }
            $deviceIcon.Add_Paint({
                param($sender,$paintArgs)
                $isSelected = ($sender.Parent.Tag -eq $true)
                $accent = if ($isSelected) { [Drawing.Color]::FromArgb(65,224,174) } else { [Drawing.Color]::FromArgb(91,151,210) }
                $circleBrush = New-Object Drawing.SolidBrush($(if ($isSelected) { [Drawing.Color]::FromArgb(35,91,75) } else { [Drawing.Color]::FromArgb(29,55,86) }))
                $accentPen = New-Object Drawing.Pen($accent,2.0)
                $accentPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
                $accentPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
                $paintArgs.Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $paintArgs.Graphics.FillEllipse($circleBrush,1,1,31,31)
                if ([string]$sender.Tag -eq 'headset') {
                    $paintArgs.Graphics.DrawArc($accentPen,7,5,20,21,180,180)
                    $paintArgs.Graphics.DrawLine($accentPen,7,15,7,23)
                    $paintArgs.Graphics.DrawLine($accentPen,27,15,27,23)
                    $paintArgs.Graphics.DrawArc($accentPen,5,17,6,9,270,180)
                    $paintArgs.Graphics.DrawArc($accentPen,23,17,6,9,90,180)
                } else {
                    $paintArgs.Graphics.DrawArc($accentPen,13,5,8,8,180,180)
                    $paintArgs.Graphics.DrawLine($accentPen,13,9,13,19)
                    $paintArgs.Graphics.DrawLine($accentPen,21,9,21,19)
                    $paintArgs.Graphics.DrawArc($accentPen,13,15,8,8,0,180)
                    $paintArgs.Graphics.DrawArc($accentPen,9,12,16,17,0,180)
                    $paintArgs.Graphics.DrawLine($accentPen,17,29,17,32)
                    $paintArgs.Graphics.DrawLine($accentPen,11,32,23,32)
                }
                $accentPen.Dispose(); $circleBrush.Dispose()
            })
            $card.Controls.Add($deviceIcon)

            $check = New-Object MicBridge.ThemedCheckBox
            $check.Location = [Drawing.Point]::new(593,18)
            $check.Size = New-Object Drawing.Size(30,34)
            $check.Text = ''
            $check.Appearance = [Windows.Forms.Appearance]::Normal
            $check.FlatStyle = [Windows.Forms.FlatStyle]::Flat
            $check.UseVisualStyleBackColor = $false
            $check.BackColor = [Drawing.Color]::Transparent
            $check.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
            $check.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(91,119,153)
            $check.FlatAppearance.BorderSize = 1
            $check.FlatAppearance.CheckedBackColor = [Drawing.Color]::FromArgb(24,116,86)
            $check.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(35,92,79)
            $check.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(31,54,72)
            $check.Checked = $script:selectedIds.Contains([string]$device.Id)
            $check.Tag = $device.Id
            $check.Add_CheckedChanged({
                param($sender,$args)
                if ($script:suppressSelectionEvents) { return }
                $changedEndpointId = [string]$sender.Tag
                if (-not $sender.Checked) {
                    # Unchecking is selection-only. It never detaches APO.
                    Write-UiLog -Stage 'DeviceSelection.Uncheck' -Outcome 'SELECTION_ONLY' -Detail ('endpointId="{0}" detach=false' -f ($changedEndpointId -replace '"','\\"'))
                }
                if ($sender.Checked) {
                    # Keep the UI checkbox model single-select without forcing a
                    # default device: checking another endpoint clears the prior one.
                    foreach ($existingCard in $script:deviceCards) {
                        if ($existingCard.CheckBox.Checked -and
                            -not [string]::Equals([string]$existingCard.Id,[string]$sender.Tag,[StringComparison]::OrdinalIgnoreCase)) {
                            $previousEndpointId = [string]$existingCard.Id
                            Write-UiLog -Stage 'DeviceSelection.AutoDeselect' -Outcome 'SELECTION_ONLY' -Detail ('previousEndpointId="{0}" newEndpointId="{1}" reason="single-selection transition; detach must not run"' -f ($previousEndpointId -replace '"','\"'),($changedEndpointId -replace '"','\"'))
                            $script:suppressSelectionEvents = $true
                            try { $existingCard.CheckBox.Checked = $false } finally { $script:suppressSelectionEvents = $false }
                            Set-DeviceCardSelectionVisual -Card $existingCard.CheckBox.Parent -Selected $false
                        }
                    }
                    [void]$script:selectedIds.Clear()
                    [void]$script:selectedIds.Add([string]$sender.Tag)
                } else {
                    [void]$script:selectedIds.Remove([string]$sender.Tag)
                }
                Set-DeviceCardSelectionVisual -Card $sender.Parent -Selected ([bool]$sender.Checked)
                # Any selection change invalidates the previous verification. The
                # Apply action stays hidden until this exact endpoint is re-verified.
                $script:lastVerificationResult = $null
                Update-VerificationCard
                # Keep the last known applied endpoint independently from the new selection.
                $apply.Enabled = $false
                $apply.Visible = $false
                $countLabel.Text = ('تم تحديد {0} جهاز' -f $script:selectedIds.Count)
                Write-UiLog -Stage 'DeviceSelection.Change' -Outcome $(if ($sender.Checked) {'SELECTED'} else {'DESELECTED'}) -Detail ('endpointId="{0}" selectedCount={1}' -f ([string]$sender.Tag -replace '"','\"'),$script:selectedIds.Count)
                if ($script:selectedIds.Count -eq 0) {
                    $notice.Text = 'لم يتم تحديد جهاز؛ يمكنك ترك الحالة دون اختيار.'
                } else {
                    $notice.Text = 'جارٍ التحميل والتحقق من الجهاز المحدد…'
                    Start-EndpointVerification
                }
                Update-StatusWindow
            })
            $card.Controls.Add($check)

            $name = New-Object Windows.Forms.Label
            $name.Name = 'deviceName'
            $name.Location = [Drawing.Point]::new(62,10)
            $name.Size = New-Object Drawing.Size(388,27)
            $name.Text = [string]$device.Name
            $name.Font = $script:headFont
            $name.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
            $name.TextAlign = 'MiddleRight'
            $card.Controls.Add($name)

            $identity = New-Object Windows.Forms.Label
            $identity.Name = 'deviceIdentity'
            $identity.Location = [Drawing.Point]::new(62,39)
            $identity.Size = New-Object Drawing.Size(388,25)
            $identity.Text = [string]$device.Id
            $identity.Font = $script:smallFont
            $identity.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
            $identity.TextAlign = 'MiddleRight'
            $identity.AutoEllipsis = $true
            $deviceState = New-Object Windows.Forms.Label
            $deviceState.Name = 'deviceState'
            $deviceState.Location = [Drawing.Point]::new(503,39)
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

            $selectedBadge = New-Object Windows.Forms.Label
            $selectedBadge.Name = 'selectedBadge'
            $selectedBadge.Location = [Drawing.Point]::new(476,8)
            $selectedBadge.Size = New-Object Drawing.Size(104,25)
            $selectedBadge.Font = $script:smallFont
            $selectedBadge.ForeColor = [Drawing.Color]::FromArgb(225,255,245)
            $selectedBadge.BackColor = [Drawing.Color]::FromArgb(24,116,86)
            $selectedBadge.TextAlign = 'MiddleCenter'
            $selectedBadge.Visible = $false
            $selectedBadge.Add_Paint({
                param($sender,$paintArgs)
                $g = $paintArgs.Graphics
                $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $r = [Drawing.Rectangle]::new(1,1,($sender.Width-3),($sender.Height-3))
                $d = $r.Height
                $p = New-Object Drawing.Drawing2D.GraphicsPath
                $p.AddArc($r.Left,$r.Top,$d,$d,90,180)
                $p.AddArc(($r.Right-$d),$r.Top,$d,$d,270,180)
                $p.CloseFigure()
                $b = New-Object Drawing.Drawing2D.LinearGradientBrush($r,[Drawing.Color]::FromArgb(43,224,169),[Drawing.Color]::FromArgb(12,158,111),[Drawing.Drawing2D.LinearGradientMode]::Horizontal)
                $g.FillPath($b,$p)
                $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(120,120,255,205),1.0)
                $g.DrawPath($pen,$p)
                $checkX = $r.Left + 13
                $checkY = $r.Top + [int]($r.Height/2)
                $checkBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(225,255,245))
                $g.FillEllipse($checkBrush,($checkX-9),($checkY-9),18,18)
                $tick = New-Object Drawing.Pen([Drawing.Color]::FromArgb(12,145,100),2.0)
                $tick.StartCap = [Drawing.Drawing2D.LineCap]::Round
                $tick.EndCap = [Drawing.Drawing2D.LineCap]::Round
                $g.DrawLines($tick,[Drawing.Point[]]@(([Drawing.Point]::new($checkX-4,$checkY)),([Drawing.Point]::new($checkX-1,$checkY+3)),([Drawing.Point]::new($checkX+5,$checkY-4))))
                $textRect = [Drawing.Rectangle]::new(($r.Left+27),$r.Top,($r.Width-31),$r.Height)
                $flags = [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::RightToLeft -bor [System.Windows.Forms.TextFormatFlags]::NoPadding
                [Windows.Forms.TextRenderer]::DrawText($g,'محدد',$sender.Font,$textRect,[Drawing.Color]::White,$flags)
                $tick.Dispose(); $checkBrush.Dispose(); $pen.Dispose(); $b.Dispose(); $p.Dispose()
            })
            $selectedBadge.Visible = $false
            $card.Controls.Add($selectedBadge)
            Set-DeviceCardSelectionVisual -Card $card -Selected ([bool]$check.Checked)

            $list.Controls.Add($card)
            $script:deviceCards += [pscustomobject]@{ Id=$device.Id; CheckBox=$check }
        }
        $activeDeviceCount = @($devices | Where-Object { [uint32]$_.State -eq 1 }).Count
        $countLabel.Text = ('تم العثور على {0} جهاز نشط · المحدد: {1}' -f $activeDeviceCount,$script:selectedIds.Count)
        if ($script:selectedIds.Count -eq 1 -and -not $script:activeIds.Contains([string]@($script:selectedIds)[0])) {
            $notice.Text = 'الميكروفون المحدد غير متصل. تم الاحتفاظ بالاختيار؛ أعد توصيله لإكمال التحقق.'
        } elseif ($activeDeviceCount -eq 0) {
            if ($devices.Count -eq 0) { $notice.Text = 'لم يتم العثور على أجهزة التقاط.' }
            else { $notice.Text = 'لا توجد أجهزة التقاط نشطة حالياً؛ تم الاحتفاظ بأي اختيار سابق.' }
        } else {
            $notice.Text = 'اختر الجهاز يدوياً. لا توجد اختيارات افتراضية.'
        }
    } catch {
        $script:cachedDevices = @()
        $hr = $_.Exception.HResult
        if ($script:selectedIds.Count -eq 1) {
            $failedEndpointId = [string]@($script:selectedIds)[0]
            $script:lastVerificationResult = [pscustomobject]@{
                Status='EnumerationFailed'
                EndpointId=$failedEndpointId
                Name=''
                Detail=$_.Exception.Message
                FailureStage='DeviceDiscovery.GetCaptureEndpoints'
                HResult=$hr
            }
        } else {
            $script:lastVerificationResult = $null
        }
        Write-UiLog -Stage 'DeviceDiscovery.GetCaptureEndpoints' -Outcome 'FAIL' -Detail ('type={0} HRESULT=0x{1:X8} message="{2}"' -f $_.Exception.GetType().FullName,$hr,$_.Exception.Message)
        $notice.Text = 'تعذر تعداد الأجهزة: ' + $_.Exception.Message
        $countLabel.Text = 'فشل اكتشاف الأجهزة'
    } finally {
        $refresh.Enabled = $true
            Update-ApplyButtonState
        Update-VerificationCard
        Update-StatusWindow
    }
    if ($enumerationSucceeded -and $script:selectedIds.Count -eq 1) {
        $selectedEndpointId = [string]@($script:selectedIds)[0]
        if ($script:activeIds.Contains($selectedEndpointId) -and
            ($null -eq $script:lastVerificationResult -or [string]$script:lastVerificationResult.Status -ne 'Verified' -or
             -not [string]::Equals([string]$script:lastVerificationResult.EndpointId,$selectedEndpointId,[StringComparison]::OrdinalIgnoreCase))) {
            $notice.Text = 'تم العثور على الميكروفون المحدد مجدداً؛ جارٍ تجديد التحقق…'
            Start-EndpointVerification
        }
    }
}
$progress = New-Object Windows.Forms.ProgressBar
$progress.Location = [Drawing.Point]::new(18,584)
$progress.Size = New-Object Drawing.Size(638,12)
$progress.Anchor = 'Bottom,Left,Right'
$progress.Style = 'Marquee'
$progress.MarqueeAnimationSpeed = 28
$progress.Visible = $false
$deviceTab.Controls.Add($progress)

# Keep the device page usable at different Windows work-area heights. The list
# expands/contracts above the fixed verification/apply footer instead of
# allowing the footer actions to drift below the visible page.
$script:layoutDevicePage = {
    $pageHeight = [int]$deviceTab.ClientSize.Height
    $pageWidth = [int]$deviceTab.ClientSize.Width
    if ($pageHeight -lt 1 -or $pageWidth -lt 37) { return }

    # Derive the shared content width from the actual TabPage client area.
    # The old fixed 638px width assumed the TabControl's outer width was also
    # the inner page width; WinForms page insets made the verification card and
    # Apply button extend beyond the usable right edge on some layouts.
    $contentWidth = [Math]::Max(1,$pageWidth - 36)
    foreach ($control in @($header,$deviceCountBar,$list,$notice,$progress)) {
        if ($null -ne $control) { $control.Width = $contentWidth }
    }
    $verificationCard.Width = $contentWidth
    $apply.Width = $contentWidth

    # Fit each device row to the available list viewport rather than retaining
    # the prototype's fixed 638px width. The list reserves space for its
    # vertical scrollbar, so keep a small inner allowance.
    $deviceCardWidth = [Math]::Max(1,$contentWidth - 12)
    $deviceStateX = [Math]::Max(1,$deviceCardWidth - 135)
    $selectedBadgeX = [Math]::Max(1,$deviceCardWidth - 162)
    foreach ($deviceCard in @($script:deviceCards)) {
        $card = $deviceCard.CheckBox.Parent
        if ($null -eq $card -or $card.IsDisposed) { continue }
        $card.Width = $deviceCardWidth
        $deviceCheck = $deviceCard.CheckBox
        $deviceCheck.Left = [Math]::Max(1,$deviceCardWidth - 45)
        $deviceName = $card.Controls['deviceName']
        if ($null -ne $deviceName) { $deviceName.Width = [Math]::Max(1,$deviceCardWidth - 250) }
        $deviceIdentity = $card.Controls['deviceIdentity']
        if ($null -ne $deviceIdentity) { $deviceIdentity.Width = [Math]::Max(1,$deviceCardWidth - 250) }
        $deviceState = $card.Controls['deviceState']
        if ($null -ne $deviceState) { $deviceState.Left = $deviceStateX }
        $selectedBadge = $card.Controls['selectedBadge']
        if ($null -ne $selectedBadge) { $selectedBadge.Left = $selectedBadgeX }
    }
    $title.Width = [Math]::Max(1,$contentWidth - 118)
    $subtitle.Width = [Math]::Max(1,$contentWidth - 118)
    $verificationCardTitle.Width = [Math]::Max(1,$contentWidth - 102)
    $verificationCardSubtitle.Width = [Math]::Max(1,$contentWidth - 102)

    $refreshY = [Math]::Max(0,$pageHeight - 54)
    $applyY = [Math]::Max(210,$refreshY - 54 - 10)
    $verificationY = [Math]::Max(210,$applyY - 80 - 12)
    $refresh.Location = [Drawing.Point]::new(18,$refreshY)
    $apply.Location = [Drawing.Point]::new(18,$applyY)
    $verificationCard.Location = [Drawing.Point]::new(18,$verificationY)
    $listHeight = [Math]::Max(120,$verificationY - 226)
    $list.Height = $listHeight
}
$deviceTab.Add_Resize({ if ($null -ne $script:layoutDevicePage) { & $script:layoutDevicePage } })
$deviceTab.Controls.Add($progress)

$verificationTimer = New-Object Windows.Forms.Timer
$verificationTimer.Interval = 100
$verificationTimer.Add_Tick({
    if ($null -ne $script:verificationStartedAt -and
        ([DateTime]::UtcNow - $script:verificationStartedAt).TotalSeconds -ge $script:verificationTimeoutSeconds) {
        $verificationTimer.Stop()
        $script:verificationRequestedEndpointId = $null
        $script:verificationRequestId = $null
        $script:verificationStartedAt = $null
        $progress.Visible = $false
        $refresh.Enabled = $true
        foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
        $script:lastVerificationResult = [pscustomobject]@{
            Status='TimedOut'
            EndpointId=[string]@($script:selectedIds)[0]
            Name=''
            Detail=('انتهت مهلة التحقق بعد {0} ثانية دون استلام نتيجة من خدمة الفحص.' -f $script:verificationTimeoutSeconds)
            FailureStage='EndpointVerification.Timeout'
            HResult=0
        }
        Update-VerificationCard
        $apply.Enabled = $false
        $apply.Visible = $true
        $notice.Text = [string]$script:lastVerificationResult.Detail
        Write-UiLog -Stage 'EndpointVerification.Timeout' -Outcome 'TIMED_OUT' -Detail ('endpointId="{0}" timeoutSeconds={1}' -f ([string]$script:lastVerificationResult.EndpointId -replace '"','\\"'),$script:verificationTimeoutSeconds)
        Update-StatusWindow
        return
    }

    $result = $null
    if (-not [MicBridge.EndpointVerification]::TryTakeResult([ref]$result)) { return }

    $expectedEndpointId = [string]$script:verificationRequestedEndpointId
    $expectedRequestId = [string]$script:verificationRequestId
    if ([string]::IsNullOrWhiteSpace($expectedEndpointId) -or
        -not [string]::Equals($expectedEndpointId,[string]$result.EndpointId,[StringComparison]::OrdinalIgnoreCase) -or
        [string]::IsNullOrWhiteSpace($expectedRequestId) -or
        -not [string]::Equals($expectedRequestId,[string]$result.RequestId,[StringComparison]::OrdinalIgnoreCase)) {
        Write-UiLog -Stage 'DeviceVerification.Result' -Outcome 'STALE_DISCARDED' -Detail ('Discarded stale verification result. resultEndpointId="{0}" expectedEndpointId="{1}" resultRequestId="{2}" expectedRequestId="{3}".' -f ([string]$result.EndpointId -replace '"','\\"'),($expectedEndpointId -replace '"','\\"'),([string]$result.RequestId -replace '"','\\"'),($expectedRequestId -replace '"','\\"'))
        return
    }
    $verificationTimer.Stop()
    $script:verificationRequestedEndpointId = $null
    $script:verificationRequestId = $null
    $script:verificationStartedAt = $null
    $progress.Visible = $false
    $refresh.Enabled = $true
    foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
    $script:lastVerificationResult = $result
    Update-VerificationCard
    Update-ApplyButtonState
    Write-UiLog -Stage ([string]$result.FailureStage) -Outcome ([string]$result.Status) -Detail ('endpointId="{0}" name="{1}" HRESULT=0x{2:X8} detail="{3}"' -f ([string]$result.EndpointId -replace '"','\\"'),([string]$result.Name -replace '"','\\"'),[int]$result.HResult,([string]$result.Detail -replace '"','\\"'))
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
    $script:verificationRequestedEndpointId = $requestedId
    $script:verificationRequestId = [Guid]::NewGuid().ToString('N')
    $script:verificationStartedAt = [DateTime]::UtcNow
    $script:lastVerificationResult = [pscustomobject]@{ Status='Verifying'; EndpointId=$requestedId; Name=''; Detail='جارٍ التحقق من هوية الجهاز ونشاطه.' }
    Update-VerificationCard
    Update-StatusWindow
    $form.Refresh()
    [MicBridge.EndpointVerification]::Begin($requestedId,$script:verificationRequestId)
    $verificationTimer.Start()
    # Progress and result are shown in the Device Manager itself; no modal dialog blocks verification.
}
$refresh.Add_Click({ Refresh-Devices })
function ConvertTo-MBMMDeviceCaptureRegistryId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EndpointId)
    # Canonical Windows MMDevice capture endpoint: {0.0.1.XXXXXXXX}.{GUID}
    $pattern = '^\{0\.0\.1\.[0-9A-Fa-f]{8}\}\.\{(?<guid>[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\}$'
    $match = [regex]::Match($EndpointId,$pattern,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) { throw "EndpointId is not a canonical Windows MMDevice capture endpoint identifier: '$EndpointId'." }
    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($match.Groups['guid'].Value,[ref]$parsedGuid)) { throw "EndpointId contains an invalid capture endpoint GUID: '$EndpointId'." }
    return $parsedGuid.ToString('B')
}

function Test-AppliedEndpointBinding([string]$EndpointId) {
    $process = $null
    $backend = Join-Path $PSScriptRoot 'MicBridgeClean.exe'
    if (-not (Test-Path -LiteralPath $backend -PathType Leaf)) {
        return [pscustomobject]@{ Success=$false; Status='Inconsistent'; Detail=('Verification backend is missing: ' + $backend); RegistryDeviceId='' }
    }
    try {
        $startInfo = New-Object Diagnostics.ProcessStartInfo
        $startInfo.FileName = $backend
        $startInfo.Arguments = 'verify --endpoint-id "' + $EndpointId + '"'
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = New-Object Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'Could not start MicBridgeClean verification process.' }
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $result = $stdout | ConvertFrom-Json -ErrorAction Stop
        $status = [string]$result.status
        $success = ($process.ExitCode -eq 0 -and $status -eq 'Verified')
        $detail = [string]$result.detail
        if (-not [string]::IsNullOrWhiteSpace($stderr)) { $detail += ' ' + $stderr.Trim() }
        return [pscustomobject]@{
            Success=[bool]$success
            Status=$status
            Detail=$detail
            RegistryDeviceId=''
        }
    } catch {
        return [pscustomobject]@{ Success=$false; Status='Inconsistent'; Detail=('Backend verification failed: ' + $_.Exception.Message); RegistryDeviceId='' }
    } finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Get-MBEndpointMicBridgePresence([string]$EndpointId) {
    try {
        $registryDeviceId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
        $fxKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\' + $registryDeviceId + '\FxProperties'
        if (-not (Test-Path -LiteralPath $fxKey -PathType Container -ErrorAction Stop)) {
            return [pscustomobject]@{ State='Absent'; Detail='Selected endpoint has no FxProperties key.' }
        }
        $valueName = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
        $fxRegistryKey = Get-Item -LiteralPath $fxKey -ErrorAction Stop
        $valueNames = @($fxRegistryKey.GetValueNames())
        if (-not @($valueNames | Where-Object { [string]::Equals([string]$_,$valueName,[StringComparison]::OrdinalIgnoreCase) }).Count) {
            return [pscustomobject]@{ State='Absent'; Detail='Selected endpoint has no CompositeFX value.' }
        }
        $valueKind = $fxRegistryKey.GetValueKind($valueName)
        if ($valueKind -ne [Microsoft.Win32.RegistryValueKind]::MultiString) {
            return [pscustomobject]@{ State='Unknown'; Detail=('CompositeFX registry type is unexpected: {0}.' -f $valueKind) }
        }
        $valueData = @($fxRegistryKey.GetValue($valueName,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames))
        $matches = @($valueData | Where-Object { [string]::Equals([string]$_,'{A3F6C1D2-7B84-4E19-9C55-2D8E1F0B6A47}',[StringComparison]::OrdinalIgnoreCase) })
        $fxRegistryKey.Close()
        if ($matches.Count -gt 0) {
            return [pscustomobject]@{ State='Present'; Detail=('MicBridge CLSID is present in CompositeFX ({0} occurrence(s)).' -f $matches.Count) }
        }
        return [pscustomobject]@{ State='Absent'; Detail='CompositeFX was read successfully and does not contain the MicBridge CLSID.' }
    } catch {
        return [pscustomobject]@{ State='Unknown'; Detail=('Could not safely determine MicBridge ownership state: ' + $_.Exception.ToString()) }
    }
}

# Derive the Apply button from a fresh read-back of the selected endpoint.
# A remembered result is never sufficient to claim that APO is still installed.
function Update-ApplyButtonState {
    $apply.Text = 'تطبيق المعالجة على الجهاز'
    $apply.BackColor = [Drawing.Color]::FromArgb(20,139,101)
    $apply.ForeColor = [Drawing.Color]::White
    $apply.Visible = $false
    $apply.Enabled = $false

    if ($script:selectedIds.Count -ne 1 -or $null -eq $script:lastVerificationResult -or
        [string]$script:lastVerificationResult.Status -ne 'Verified') { return }

    $endpointId = [string]@($script:selectedIds)[0]
    if (-not [string]::Equals($endpointId,[string]$script:lastVerificationResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)) { return }

    $binding = Test-AppliedEndpointBinding -EndpointId $endpointId
    if ($binding.Success) {
        $script:lastApplyResult = [pscustomobject]@{
            Status='Applied'
            EndpointId=$endpointId
            RegistryDeviceId=$binding.RegistryDeviceId
            Detail=$binding.Detail
        }
        $apply.Text = 'إزالة APO من هذا الميكروفون'
        $apply.BackColor = [Drawing.Color]::FromArgb(139,67,61)
        $apply.ForeColor = [Drawing.Color]::FromArgb(255,239,235)
        $apply.Visible = $true
        $apply.Enabled = $true
        Write-UiLog -Stage 'ApplyButton.State' -Outcome 'READY_TO_DETACH' -Detail ('endpointId="{0}" registryDeviceId="{1}"' -f ($endpointId -replace '"','\\"'),$binding.RegistryDeviceId)
        return
    }

    if ($binding.Status -eq 'NotApplied') {
        if ($null -ne $script:lastApplyResult -and
            [string]::Equals([string]$script:lastApplyResult.EndpointId,$endpointId,[StringComparison]::OrdinalIgnoreCase)) {
            $script:lastApplyResult = $null
        }
        $apply.Visible = $true
        $apply.Enabled = $true
        Write-UiLog -Stage 'ApplyButton.State' -Outcome 'READY_TO_APPLY' -Detail ('endpointId="{0}" reason="read-only backend confirmed no endpoint APO binding"' -f ($endpointId -replace '"','\\"'))
        return
    }

    # Inconsistent/unreadable state is never overridden by a direct Registry fallback.
    if ($null -ne $script:lastApplyResult -and
        [string]::Equals([string]$script:lastApplyResult.EndpointId,$endpointId,[StringComparison]::OrdinalIgnoreCase)) {
        $script:lastApplyResult = $null
    }
    $apply.Text = 'حالة APO غير مؤكدة — تم إيقاف التطبيق'
    $apply.BackColor = [Drawing.Color]::FromArgb(91,65,34)
    $apply.ForeColor = [Drawing.Color]::FromArgb(255,220,170)
    $apply.Visible = $true
    $apply.Enabled = $false
    Write-UiLog -Stage 'ApplyButton.State' -Outcome 'BLOCKED_UNCERTAIN' -Detail ('endpointId="{0}" status={1} bindingDetail="{2}"' -f ($endpointId -replace '"','\\"'),$binding.Status,($binding.Detail -replace '"','\\"'))
}

$apply.Add_Click({
    $requestedId = if ($script:selectedIds.Count -eq 1) { [string]@($script:selectedIds)[0] } else { 'UNAVAILABLE' }
    $applyOperationId = [guid]::NewGuid().ToString('N')
    $operation = 'attach'
    $operationTitle = 'تطبيق المعالجة'
    if ($null -eq $script:lastVerificationResult -or [string]$script:lastVerificationResult.Status -ne 'Verified' -or $script:selectedIds.Count -ne 1) {
        Write-UiLog -Stage 'Apply.Preflight' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="exactly one freshly verified endpoint is required"' -f $applyOperationId,$requestedId)
        [Windows.Forms.MessageBox]::Show('يجب إكمال التحقق بنجاح قبل تطبيق المعالجة.','MicBridge') | Out-Null
        return
    }

    try {
        # Re-enumerate immediately before the operation; cached inventory is not trusted.
        $applyDevices = @([MicBridge.DeviceDiscovery]::GetCaptureEndpoints(0xF))
    } catch {
        Write-UiLog -Stage 'Apply.Preflight.Refresh' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}"' -f $applyOperationId,$requestedId,($_.Exception.Message -replace '[\r\n\t]+',' '))
        $script:lastVerificationResult = $null
        Update-ApplyButtonState
        Show-TransientNotice ('تعذر إعادة فحص الجهاز قبل التطبيق: ' + $_.Exception.Message)
        return
    }

    $applyMatches = @($applyDevices | Where-Object {
        [string]::Equals([string]$_.Id,$requestedId,[StringComparison]::OrdinalIgnoreCase)
    })
    if ($applyMatches.Count -ne 1 -or [uint32]$applyMatches[0].State -ne 1) {
        $reason = if ($applyMatches.Count -ne 1) { 'endpoint missing or ambiguous' } else { 'endpoint is no longer active' }
        Write-UiLog -Stage 'Apply.Preflight.EndpointResolution' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" matches={2}' -f $applyOperationId,$requestedId,$applyMatches.Count)
        Write-UiLog -Stage 'Apply.Preflight.EndpointState' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}"' -f $applyOperationId,$requestedId,$reason)
        Write-UiLog -Stage 'Apply.Preflight.Endpoint' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}" matches={3}' -f $applyOperationId,$requestedId,$reason,$applyMatches.Count)
        $script:lastVerificationResult = $null
        Update-ApplyButtonState
        Show-TransientNotice 'لم يعد الميكروفون المحدد موجوداً ونشطاً بصورة مؤكدة؛ أعد تحديث القائمة.'
        return
    }
    if (-not [string]::Equals($requestedId,[string]$script:lastVerificationResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)) {
        Write-UiLog -Stage 'Apply.Preflight.VerificationBinding' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" verifiedEndpointId="{2}"' -f $applyOperationId,$requestedId,[string]$script:lastVerificationResult.EndpointId)
        Show-TransientNotice 'نتيجة التحقق لا تخص الميكروفون المحدد حالياً. أعد اختياره.'
        return
    }

    $cleanBackend = Join-Path $PSScriptRoot 'MicBridgeClean.exe'
    try {
        if (-not (Test-Path -LiteralPath $cleanBackend -PathType Leaf)) {
            throw "ملف عمليات MicBridgeClean.exe غير موجود: $cleanBackend"
        }

        $existingBinding = Test-AppliedEndpointBinding -EndpointId $requestedId
        $operation = 'attach'
        $operationTitle = 'تطبيق المعالجة'
        if ($existingBinding.Success) {
            $operation = 'detach'
            $operationTitle = 'إزالة المعالجة'
        } elseif ($existingBinding.Status -eq 'NotApplied') {
            $operation = 'attach'
            $operationTitle = 'تطبيق المعالجة'
        } else {
            Write-UiLog -Stage 'Apply.Preflight.Verification' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" status={2} detail="{3}"' -f $applyOperationId,$requestedId,$existingBinding.Status,($existingBinding.Detail -replace '[\r\n\t]+',' ' -replace '"','\\"'))
            Write-UiLog -Stage 'Detach.Refusal' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" status={2} detail="{3}"' -f $applyOperationId,$requestedId,$existingBinding.Status,($existingBinding.Detail -replace '[\r\n\t]+',' ' -replace '"','\\"'))
            Show-TransientNotice ('حالة APO غير مؤكدة؛ لم يتم إجراء أي تغيير. ' + $existingBinding.Detail)
            Update-ApplyButtonState
            return
        }

        # Detach removes only this endpoint binding; shared COM registration remains registered.
        if ($operation -eq 'detach') {
            Write-UiLog -Stage 'Detach.Request' -Outcome 'RECEIVED' -Detail ('operationId="{0}" endpointId="{1}" phase="presence-preflight"' -f $applyOperationId,$requestedId)
            Write-UiLog -Stage 'Detach.Request' -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}" presence={2} detail="{3}"' -f $applyOperationId,$requestedId,$existingBinding.Status,($existingBinding.Detail -replace '"','\\"'))
        }
        Write-UiLog -Stage 'Apply.Preflight' -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}" command="{2}"' -f $applyOperationId,$requestedId,$operation)
        $operationStage = if ($operation -eq 'detach') { 'Detach.Operation' } else { 'Apply.Operation' }
        Write-UiLog -Stage $operationStage -Outcome 'START' -Detail ('operationId="{0}" endpointId="{1}" command="{2}"' -f $applyOperationId,$requestedId,$operation)
        Write-MBInstallLog 'INFO' ("{0}.START operationId='{1}' endpointId='{2}'." -f $operation.ToUpperInvariant(),$applyOperationId,$requestedId)
        $confirmationMessage = if ($operation -eq 'detach') {
            ("سيتم إزالة MicBridge APO من الميكروفون المحدد واستعادة قيم FX المحفوظة لهذا الجهاز:" + [Environment]::NewLine +
             [string]$script:lastVerificationResult.Name + [Environment]::NewLine + [Environment]::NewLine +
             "Endpoint ID:" + [Environment]::NewLine + $requestedId +
             [Environment]::NewLine + [Environment]::NewLine +
             "سيظل تسجيل APO العام موجوداً للأجهزة الأخرى. هل تريد المتابعة؟")
        } else {
            ("سيتم تطبيق MicBridge APO على الميكروفون المحدد:" + [Environment]::NewLine +
             [string]$script:lastVerificationResult.Name + [Environment]::NewLine + [Environment]::NewLine +
             "Endpoint ID:" + [Environment]::NewLine + $requestedId +
             [Environment]::NewLine + [Environment]::NewLine +
             "هل تريد المتابعة؟")
        }
        $confirmation = [Windows.Forms.MessageBox]::Show(
            $confirmationMessage,
            $operationTitle,
            [Windows.Forms.MessageBoxButtons]::YesNo,
            [Windows.Forms.MessageBoxIcon]::Question)
        if ($confirmation -ne [Windows.Forms.DialogResult]::Yes) {
            Write-UiLog -Stage 'Apply.UserConsent' -Outcome 'DECLINED' -Detail ('operationId="{0}" endpointId="{1}"' -f $applyOperationId,$requestedId)
            Write-MBInstallLog 'INFO' ("{0}.DECLINED operationId='{1}' endpointId='{2}'." -f $operation.ToUpperInvariant(),$applyOperationId,$requestedId)
            return
        }

        $script:lastApplyResult = $null
        Update-VerificationCard
        $apply.Enabled = $false
        $refresh.Enabled = $false
        foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $false }
        $notice.Text = if ($operation -eq 'detach') { 'جارٍ إزالة APO واستعادة قيم FX الأصلية…' } else { 'جارٍ تطبيق المعالجة على الميكروفون المحدد…' }
        $progress.Visible = $true

        Write-UiLog -Stage $(if ($operation -eq 'detach') { 'Detach.CleanBackend' } else { 'Apply.CleanBackend' }) -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}" backend="{2}" command="{3}"' -f $applyOperationId,$requestedId,$cleanBackend,$operation)
        $argumentList = '{0} --endpoint-id "{1}"' -f $operation,$requestedId
        $process = Start-Process -FilePath $cleanBackend -Verb RunAs -ArgumentList $argumentList -Wait -PassThru -ErrorAction Stop
        if ($process.ExitCode -ne 0) {
            Write-UiLog -Stage $(if ($operation -eq 'detach') { 'Detach.CleanBackend' } else { 'Apply.CleanBackend' }) -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" command="{2}" exitCode={3}' -f $applyOperationId,$requestedId,$operation,$process.ExitCode)
            Write-MBInstallLog 'ERROR' ("{0}.BACKEND_FAILED operationId='{1}' endpointId='{2}' exitCode={3}." -f $operation.ToUpperInvariant(),$applyOperationId,$requestedId,$process.ExitCode)
            throw ("Backend operation failed with exit code {0}." -f $process.ExitCode)
        }

        Write-UiLog -Stage $operationStage -Outcome 'BACKEND_SUCCESS' -Detail ('operationId="{0}" endpointId="{1}" command="{2}" exitCode=0' -f $applyOperationId,$requestedId,$operation)
        Write-MBInstallLog 'INFO' ("{0}.BACKEND_SUCCESS operationId='{1}' endpointId='{2}'." -f $operation.ToUpperInvariant(),$applyOperationId,$requestedId)
        if ($operation -eq 'attach') {
            $bindingCheck = Test-AppliedEndpointBinding -EndpointId $requestedId
            if (-not $bindingCheck.Success) {
                Write-UiLog -Stage 'Apply.PostAttachVerification' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" detail="{2}"' -f $applyOperationId,$requestedId,($bindingCheck.Detail -replace '"','\\"'))
                throw ('انتهت عملية الربط، لكن قراءة حالة الربط لم تؤكد نجاحها: ' + $bindingCheck.Detail)
            }
            $script:lastApplyResult = [pscustomobject]@{
                Status='Applied'
                EndpointId=$requestedId
                RegistryDeviceId=$bindingCheck.RegistryDeviceId
                Detail=$bindingCheck.Detail
            }
            Write-MBInstallLog 'INFO' ("ATTACH.VERIFIED operationId='{0}' endpointId='{1}' registryDeviceId='{2}'." -f $applyOperationId,$requestedId,$bindingCheck.RegistryDeviceId)
            Write-UiLog -Stage 'Apply.PostAttachVerification' -Outcome 'VERIFIED' -Detail ('operationId="{0}" endpointId="{1}" registryDeviceId="{2}" detail="{3}"' -f $applyOperationId,$requestedId,$bindingCheck.RegistryDeviceId,($bindingCheck.Detail -replace '"','\\"'))
            Show-TransientNotice 'تم التحقق من ربط APO بالميكروفون المحدد. راقب تبويب الحالة للتأكد من عمل مسار الصوت.'
        } else {
            $detachPresence = Get-MBEndpointMicBridgePresence -EndpointId $requestedId
            if ($detachPresence.State -ne 'Absent') {
                Write-UiLog -Stage 'Detach.PostVerification' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" presence={2} detail="{3}"' -f $applyOperationId,$requestedId,$detachPresence.State,($detachPresence.Detail -replace '"','\\"'))
                throw ('انتهى أمر الإزالة، لكن لم يمكن تأكيد اختفاء ربط MicBridge: ' + $detachPresence.Detail)
            }
            $script:lastApplyResult = $null
            Write-MBInstallLog 'INFO' ("DETACH.VERIFIED operationId='{0}' endpointId='{1}'." -f $applyOperationId,$requestedId)
            Write-UiLog -Stage 'Detach.PostVerification' -Outcome 'VERIFIED' -Detail ('operationId="{0}" endpointId="{1}" detail="{2}"' -f $applyOperationId,$requestedId,($detachPresence.Detail -replace '"','\\"'))
            Show-TransientNotice 'تمت إزالة APO من هذا الميكروفون واستعادة قيم FX الأصلية. يظل تسجيل COM العام محفوظاً.'
        }
        Update-ApplyButtonState
        Update-VerificationCard
        Update-StatusWindow
    } catch {
        Write-MBInstallLog 'ERROR' ("{0}.FAILED operationId='{1}' endpointId='{2}' error='{3}'." -f $operation.ToUpperInvariant(),$applyOperationId,$requestedId,($_.Exception.Message -replace '[\r\n\t]+',' '))
        Write-UiLog -Stage 'Apply.Exception' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" HRESULT=0x{2:X8} message="{3}"' -f $applyOperationId,$requestedId,$_.Exception.HResult,($_.Exception.Message -replace '"','\"'))
        Show-TransientNotice ('تعذر تطبيق المعالجة: ' + $_.Exception.Message)
    } finally {
        $progress.Visible = $false
        $refresh.Enabled = $true
        foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
        Update-ApplyButtonState
    }
})

# Live engine status view (ported from the legacy status window).
$dir = Join-Path $env:ProgramData 'MicBridgeAPO'
$ctrlFile = Join-Path $dir 'control.ini'
function Get-EndpointStatusFile([string]$EndpointId) {
    if ([string]::IsNullOrWhiteSpace($EndpointId)) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($EndpointId)
        $digest = $sha.ComputeHash($bytes)
        $hash = ([BitConverter]::ToString($digest)).Replace('-','').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
    return Join-Path (Join-Path $dir 'status') ($hash + '.status')
}
function Get-EndpointControlFile([string]$EndpointId) {
    if ([string]::IsNullOrWhiteSpace($EndpointId)) { throw 'A verified endpoint ID is required.' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($EndpointId)
        $digest = $sha.ComputeHash($bytes)
        $hash = ([BitConverter]::ToString($digest)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
    return Join-Path (Join-Path (Join-Path $dir 'State') 'EndpointControl') ($hash + '.ini')
}
function Set-EndpointProcessingEnabled([string]$EndpointId,[bool]$Enabled) {
    $stateDirectory = Join-Path $dir 'State'
    $controlDirectory = Join-Path $stateDirectory 'EndpointControl'
    foreach ($directory in @($dir,$stateDirectory,$controlDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw ('Endpoint control directory is missing: ' + $directory) }
        $item = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw ('Refusing a redirected endpoint control directory: ' + $directory) }
    }
    $path = Get-EndpointControlFile -EndpointId $EndpointId
    if (Test-Path -LiteralPath $path) {
        $existing = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($existing.PSIsContainer -or (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw 'Endpoint preference path is not a regular file.' }
    }
    $value = if ($Enabled) { 1 } else { 0 }
    $temporary = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $content = '[Endpoint]' + [char]13 + [char]10 + "Enabled=$value" + [char]13 + [char]10
        [IO.File]::WriteAllText($temporary,$content,[Text.Encoding]::ASCII)
        if (Test-Path -LiteralPath $path -PathType Leaf) { [IO.File]::Replace($temporary,$path,$null) }
        else { [IO.File]::Move($temporary,$path) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}
$inv = [Globalization.CultureInfo]::InvariantCulture
$script:lastTx = $null
$script:lastTxAt = [DateTime]::UtcNow
$script:lastUnderruns = $null
$script:lastUnderrunAt = $null
$script:lastSendErrors = $null
$script:lastSendDrops = $null
$script:lastReceiveDrops = $null
$script:lastTransportIssueAt = $null
$script:lastCpuAt = [DateTime]::UtcNow
$script:lastCpuSeconds = $null
$script:cpuPercent = $null
$script:runtimeControlReady = $false
$script:runtimeControlEndpointId = ''
$script:runtimeEndpointEnabled = $false
$script:runtimeGlobalEnabled = $true

# Read only the status file belonging to the selected endpoint. The UI never
# creates the APO-owned status directory or any status file.
function Read-Status([string]$EndpointId) {
    if ([string]::IsNullOrWhiteSpace($EndpointId)) { return @{} }
    $endpointStatusFile = Get-EndpointStatusFile -EndpointId $EndpointId
    if ([string]::IsNullOrWhiteSpace($endpointStatusFile)) { return @{} }
    $h = @{}
    try {
        $fs = New-Object IO.FileStream($endpointStatusFile, 'Open', 'Read', 'ReadWrite,Delete')
        try { $txt = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
        foreach ($l in ($txt -split "\n")) { $p = $l.Trim() -split '=', 2; if ($p.Count -eq 2) { $h[$p[0]] = $p[1] } }
    } catch { return @{} }
    if (-not $h.ContainsKey('endpointId') -or
        -not [string]::Equals([string]$h['endpointId'],$EndpointId,[StringComparison]::Ordinal)) {
        return @{}
    }
    return $h
}
function Get-Enabled {
    try { return -not ((Get-Content $ctrlFile -Raw) -match 'Enabled\s*=\s*0') } catch { return $true }
}
function Set-Enabled([int]$v) {
    if ($v -notin @(0,1)) { throw 'Enabled must be either 0 or 1.' }
    $content = '[Control]' + [char]13 + [char]10 + "Enabled=$v" + [char]13 + [char]10
    [IO.File]::WriteAllText($ctrlFile,$content,[Text.Encoding]::ASCII)
}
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


$script:uiFont = New-Object Drawing.Font('Segoe UI', 9)
$script:mutedFont = New-Object Drawing.Font('Segoe UI', 8)
$script:headingFont = New-Object Drawing.Font('Segoe UI Semibold', 10)
$script:valueFont = New-Object Drawing.Font('Segoe UI Semibold', 11)

function Set-RoundedCorners($control, [int]$radius = 16) {
    $handler = {
        param($sender, $eventArgs)
        if ($sender.Width -le 0 -or $sender.Height -le 0) { return }
        $path = New-Object Drawing.Drawing2D.GraphicsPath
        $d = [Math]::Min($radius * 2, [Math]::Min($sender.Width, $sender.Height))
        # Region coordinates are local to the control; Left/Top/Right/Bottom
        # are parent-relative and would offset the clipping region for child controls.
        $rects = @(
            [Drawing.Rectangle]::new(0, 0, $d, $d),
            [Drawing.Rectangle]::new(($sender.Width - $d), 0, $d, $d),
            [Drawing.Rectangle]::new(($sender.Width - $d), ($sender.Height - $d), $d, $d),
            [Drawing.Rectangle]::new(0, ($sender.Height - $d), $d, $d)
        )
        try {
            $path.AddArc($rects[0],180,90); $path.AddArc($rects[1],270,90)
            $path.AddArc($rects[2],0,90); $path.AddArc($rects[3],90,90)
            $path.CloseFigure()
            $newRegion = New-Object Drawing.Region($path)
            try {
                $oldRegion = $sender.Region
                $sender.Region = $newRegion
                $newRegion = $null
                if ($oldRegion) { $oldRegion.Dispose() }
            } finally {
                if ($newRegion) { $newRegion.Dispose() }
            }
        } finally {
            $path.Dispose()
        }
    }.GetNewClosure()
    $control.Add_Resize($handler)
    & $handler $control $null
}
function New-Card([int]$x,[int]$y,[int]$w,[int]$h) {
    $p = New-Object Windows.Forms.Panel
    $p.Location = [Drawing.Point]::new($x,$y)
    $p.Size = New-Object Drawing.Size($w,$h)
    $p.BackColor = [Drawing.Color]::FromArgb(22,32,51)
    $p.Padding = New-Object Windows.Forms.Padding(12)
    Set-RoundedCorners $p 15
    $statusTab.Controls.Add($p)
    return $p
}
function New-CardLabel($parent,[int]$x,[int]$y,[int]$w,[int]$h,[string]$fontKind = 'normal') {
    $l = New-Object Windows.Forms.Label
    $l.Location = [Drawing.Point]::new($x,$y)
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

function Draw-RoundedRect($Graphics,[Drawing.Pen]$Pen,[int]$X,[int]$Y,[int]$Width,[int]$Height,[int]$Radius) {
    $diameter = [Math]::Max(1,[Math]::Min($Radius * 2,[Math]::Min($Width,$Height)))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    try {
        $path.AddArc($X,$Y,$diameter,$diameter,180,90)
        $path.AddArc(($X + $Width - $diameter),$Y,$diameter,$diameter,270,90)
        $path.AddArc(($X + $Width - $diameter),($Y + $Height - $diameter),$diameter,$diameter,0,90)
        $path.AddArc($X,($Y + $Height - $diameter),$diameter,$diameter,90,90)
        $path.CloseFigure()
        $Graphics.DrawPath($Pen,$path)
    } finally {
        $path.Dispose()
    }
}

function Add-StatusIcon($parent,[int]$x,[int]$y,[int]$size,[string]$kind,[Drawing.Color]$accent) {
    $icon = New-Object Windows.Forms.Panel
    $icon.Location = [Drawing.Point]::new($x,$y)
    $icon.Size = New-Object Drawing.Size($size,$size)
    $icon.BackColor = [Drawing.Color]::Transparent
    $icon.Tag = @{ Kind=$kind; Accent=$accent }
    $icon.Add_Paint({
        param($sender,$paintArgs)
        $g = $paintArgs.Graphics
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $meta = $sender.Tag
        $c = $meta.Accent
        $scale = [Math]::Min($sender.Width,$sender.Height) / 26.0
        $offsetX = ($sender.Width - (26.0 * $scale)) / 2.0
        $offsetY = ($sender.Height - (26.0 * $scale)) / 2.0
        $g.TranslateTransform($offsetX,$offsetY)
        $g.ScaleTransform($scale,$scale)
        $path = New-Object Drawing.Drawing2D.GraphicsPath
        $detailPath = New-Object Drawing.Drawing2D.GraphicsPath
        $pen = New-Object Drawing.Pen($c,2.4)
        $glow = New-Object Drawing.Pen([Drawing.Color]::FromArgb(38,$c),6.0)
        $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $glow.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $glow.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $fill = New-Object Drawing.SolidBrush($c)
        try {
            switch ($meta.Kind) {
                'transfer' {
                    $path.AddLines([Drawing.Point[]]@(
                        [Drawing.Point]::new(7,19),[Drawing.Point]::new(7,6),
                        [Drawing.Point]::new(3,10),[Drawing.Point]::new(7,6),
                        [Drawing.Point]::new(11,10)
                    ))
                    $path.StartFigure()
                    $path.AddLines([Drawing.Point[]]@(
                        [Drawing.Point]::new(19,6),[Drawing.Point]::new(19,20),
                        [Drawing.Point]::new(15,16),[Drawing.Point]::new(19,20),
                        [Drawing.Point]::new(23,16)
                    ))
                }
                'upload' {
                    $path.AddLine(13,22,13,4)
                    $path.StartFigure()
                    $path.AddLines([Drawing.Point[]]@(
                        [Drawing.Point]::new(6,11),[Drawing.Point]::new(13,4),
                        [Drawing.Point]::new(20,11)
                    ))
                }
                'download' {
                    $path.AddLine(13,4,13,22)
                    $path.StartFigure()
                    $path.AddLines([Drawing.Point[]]@(
                        [Drawing.Point]::new(6,15),[Drawing.Point]::new(13,22),
                        [Drawing.Point]::new(20,15)
                    ))
                }
                'signal' {
                    $path.AddLine(4,18,4,21)
                    $path.StartFigure(); $path.AddLine(10,13,10,21)
                    $path.StartFigure(); $path.AddLine(16,9,16,21)
                    $path.StartFigure(); $path.AddLine(22,4,22,21)
                }
                'clock' {
                    $path.AddEllipse(3,3,20,20)
                    $detailPath.AddLine(13,7,13,13)
                    $detailPath.StartFigure(); $detailPath.AddLine(13,13,18,16)
                }
                'cpu' {
                    $path.AddRectangle([Drawing.Rectangle]::new(6,6,14,14))
                    $path.StartFigure(); $path.AddLine(10,2,10,6)
                    $path.StartFigure(); $path.AddLine(16,2,16,6)
                    $path.StartFigure(); $path.AddLine(10,20,10,24)
                    $path.StartFigure(); $path.AddLine(16,20,16,24)
                    $path.StartFigure(); $path.AddLine(2,10,6,10)
                    $path.StartFigure(); $path.AddLine(2,16,6,16)
                    $path.StartFigure(); $path.AddLine(20,10,24,10)
                    $path.StartFigure(); $path.AddLine(20,16,24,16)
                }
                'wave' {
                    # Match the four rounded, unequal-height APO activity bars in the reference.
                    $path.AddLine(5,15,5,21)
                    $path.StartFigure(); $path.AddLine(10,8,10,21)
                    $path.StartFigure(); $path.AddLine(16,12,16,21)
                    $path.StartFigure(); $path.AddLine(21,4,21,21)
                }
                'info' {
                    $path.AddEllipse(3,3,20,20)
                    # The reference uses a solid dot above a rounded lowercase-i stem.
                    $detailPath.AddLine(13,11,13,18)
                }
                'headset' {
                    $path.AddArc(4,2,18,19,180,180)
                    $path.StartFigure(); $path.AddLine(4,11,4,18)
                    $path.StartFigure(); $path.AddLine(22,11,22,18)
                    # Rounded ear cups mirror the padded U-shaped headset in the reference.
                    $path.StartFigure()
                    $path.AddArc(3,13,3,3,180,90)
                    $path.AddArc(6,13,3,3,270,90)
                    $path.AddArc(6,19,3,3,0,90)
                    $path.AddArc(3,19,3,3,90,90)
                    $path.CloseFigure()
                    $path.StartFigure()
                    $path.AddArc(20,13,3,3,180,90)
                    $path.AddArc(17,13,3,3,270,90)
                    $path.AddArc(17,19,3,3,0,90)
                    $path.AddArc(20,19,3,3,90,90)
                    $path.CloseFigure()
                }
                'check' {
                    $path.AddEllipse(2,2,22,22)
                    $detailPath.AddLines([Drawing.Point[]]@(
                        [Drawing.Point]::new(7,13),[Drawing.Point]::new(11,17),
                        [Drawing.Point]::new(19,8)
                    ))
                }
                default {
                    $path.AddEllipse(3,3,20,20)
                }
            }
            if ($meta.Kind -eq 'check' -or $meta.Kind -eq 'info') {
                $haloFill = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(24,$c))
                try { $g.FillPath($haloFill,$path) } finally { $haloFill.Dispose() }
                $g.DrawPath($glow,$path)
                if ($meta.Kind -eq 'check') {
                    # The reference badge has a luminous mint center fading into its green rim.
                    $checkFill = New-Object Drawing.Drawing2D.LinearGradientBrush(
                        [Drawing.Rectangle]::new(2,2,22,22),
                        [Drawing.Color]::FromArgb(255,150,255,211),
                        $c,
                        90.0
                    )
                    try { $g.FillPath($checkFill,$path) } finally { $checkFill.Dispose() }
                } else {
                    $g.FillPath($fill,$path)
                }
                $detailColor = if ($meta.Kind -eq 'check') {
                    [Drawing.Color]::FromArgb(5,52,43)
                } else {
                    [Drawing.Color]::FromArgb(240,250,255)
                }
                $detailPen = New-Object Drawing.Pen($detailColor,2.5)
                $detailPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
                $detailPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
                try {
                    $g.DrawPath($detailPen,$detailPath)
                    if ($meta.Kind -eq 'info') {
                        $infoDot = New-Object Drawing.SolidBrush($detailColor)
                        try { $g.FillEllipse($infoDot,12.0,7.0,2.0,2.0) } finally { $infoDot.Dispose() }
                    }
                } finally { $detailPen.Dispose() }
            } else {
                $g.DrawPath($glow,$path)
                $g.DrawPath($pen,$path)
            }
        } finally {
            $fill.Dispose()
            $glow.Dispose()
            $pen.Dispose()
            $detailPath.Dispose()
            $path.Dispose()
            $g.ResetTransform()
        }
    })
    $parent.Controls.Add($icon)
    return $icon
}
$script:waveActive = $false
# Pilot the GraphicsPath surface on this card only. Keep the panel rectangular;
# paint its rounded face, gradient, outline and glow independently (no Region clipping).
$stateCard = New-Object Windows.Forms.Panel
$stateCard.Location = [Drawing.Point]::new(18,4)
$stateCard.Size = New-Object Drawing.Size(638,215)
$stateCard.BackColor = $statusTab.BackColor
$stateCard.Padding = New-Object Windows.Forms.Padding(12)
$statusTab.Controls.Add($stateCard)
if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($stateCard,$true,$null) }
$stateCard.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear($statusTab.BackColor)
    $accent = switch ([string]$stateIcon.Tag) {
        'PROCESSING' { [Drawing.Color]::FromArgb(95,65,239,190) }
        'FALLBACK' { [Drawing.Color]::FromArgb(90,255,184,112) }
        'BYPASS' { [Drawing.Color]::FromArgb(85,125,183,245) }
        'DISABLED' { [Drawing.Color]::FromArgb(65,160,170,185) }
        default { [Drawing.Color]::FromArgb(70,125,190,255) }
    }
    $surface = [Drawing.RectangleF]::new(4,4,($sender.Width-9),($sender.Height-9))
    $radius = 15.0
    $diameter = [Math]::Min(($radius * 2),[Math]::Min($surface.Width,$surface.Height))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc($surface.Left,$surface.Top,$diameter,$diameter,180,90)
    $path.AddArc(($surface.Right-$diameter),$surface.Top,$diameter,$diameter,270,90)
    $path.AddArc(($surface.Right-$diameter),($surface.Bottom-$diameter),$diameter,$diameter,0,90)
    $path.AddArc($surface.Left,($surface.Bottom-$diameter),$diameter,$diameter,90,90)
    $path.CloseFigure()
    $fillRect = [Drawing.RectangleF]::new($surface.X,$surface.Y,$surface.Width,$surface.Height)
    $topColor = [Drawing.Color]::FromArgb(20,39,49)
    $bottomColor = [Drawing.Color]::FromArgb(12,27,39)
    $fill = New-Object Drawing.Drawing2D.LinearGradientBrush($fillRect,$topColor,$bottomColor,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($fill,$path)
    $fill.Dispose()
    if ($stateIcon.Tag -eq 'PROCESSING') {
        $glowPen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(34,65,239,190),6.0)
        $glowPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
        $g.DrawPath($glowPen,$path)
        $glowPen.Dispose()
    }
    $border = New-Object Drawing.Pen($accent,1.35)
    $border.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
    $g.DrawPath($border,$path)
    $border.Dispose()
    $path.Dispose()
    if ($script:waveActive) {
        $wavePen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(90,78,190,255),1.4)
        $wavePen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $wavePen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $wave = [Drawing.Point[]]@(
            ([Drawing.Point]::new(92,197)),([Drawing.Point]::new(112,197)),
            ([Drawing.Point]::new(124,191)),([Drawing.Point]::new(136,200)),
            ([Drawing.Point]::new(150,188)),([Drawing.Point]::new(164,197)),
            ([Drawing.Point]::new(180,197)),([Drawing.Point]::new(196,192)),
            ([Drawing.Point]::new(210,199)),([Drawing.Point]::new(224,190)),
            ([Drawing.Point]::new(238,197)),([Drawing.Point]::new(270,197)),
            ([Drawing.Point]::new(286,193)),([Drawing.Point]::new(300,199)),
            ([Drawing.Point]::new(314,188)),([Drawing.Point]::new(328,197)),
            ([Drawing.Point]::new(360,197)),([Drawing.Point]::new(376,192)),
            ([Drawing.Point]::new(390,199)),([Drawing.Point]::new(404,190)),
            ([Drawing.Point]::new(418,197)),([Drawing.Point]::new(452,197)),
            ([Drawing.Point]::new(468,193)),([Drawing.Point]::new(482,199)),
            ([Drawing.Point]::new(496,190)),([Drawing.Point]::new(510,197)),
            ([Drawing.Point]::new(544,197)),([Drawing.Point]::new(560,193)),
            ([Drawing.Point]::new(574,197)),([Drawing.Point]::new(610,197))
        )
        $g.DrawLines($wavePen,$wave)
        $wavePen.Dispose()
    
    }
})
$stateIcon = New-Object Windows.Forms.Panel
$stateIcon.Location = [Drawing.Point]::new(24,8)
$stateIcon.Size = New-Object Drawing.Size(180,180)
$stateIcon.BackColor = [Drawing.Color]::Transparent
$stateIcon.Tag = 'PROCESSING'
$stateIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.ScaleTransform(3.1,3.1)
    # The rings glow green while active; the microphone remains cyan.
    # When the full audio path is inactive, both become neutral gray.
    if ($script:waveActive) {
        $ringAccent = [Drawing.Color]::FromArgb(65,239,190)
        $micAccent = [Drawing.Color]::FromArgb(78,190,255)
        $glow = [Drawing.Color]::FromArgb(48,65,239,190)
    } else {
        $ringAccent = [Drawing.Color]::FromArgb(145,155,168)
        $micAccent = [Drawing.Color]::FromArgb(145,155,168)
        $glow = [Drawing.Color]::FromArgb(0,145,155,168)
    }
    $glowPen = New-Object Drawing.Pen($glow,4.0)
    $ringPen = New-Object Drawing.Pen($ringAccent,1.6)
    $ringPen2 = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150,$ringAccent.R,$ringAccent.G,$ringAccent.B),0.8)
    $g.DrawEllipse($glowPen,2,2,52,52)
    $g.DrawEllipse($ringPen,6,6,44,44)
    $g.DrawEllipse($ringPen2,1,1,54,54)
    $micPen = New-Object Drawing.Pen($micAccent,3.2)
    $micPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $micPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    # Filled capsule uses the same narrow rounded microphone silhouette as device cards,
    # centered on the status rings; only the outer cradle and stand remain stroked.
    $micBrush = New-Object Drawing.SolidBrush($micAccent)
    $g.FillEllipse($micBrush,24,14,8,18)
    $g.DrawArc($micPen,20,21,16,18,0,180)
    $g.DrawLine($micPen,28,39,28,43)
    $g.DrawLine($micPen,22,43,34,43)
    $glowPen.Dispose(); $ringPen.Dispose(); $ringPen2.Dispose(); $micPen.Dispose(); $micBrush.Dispose()
}) 
$stateCard.Controls.Add($stateIcon)
$lblState = New-CardLabel $stateCard 202 42 360 42 'value'
$lblState.Font = New-Object Drawing.Font('Segoe UI Semibold',20)
$lblState.Text = 'الحالة: جارٍ قراءة حالة الصوت'
$lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$lblStateDetail = New-CardLabel $stateCard 202 88 390 28 'muted'
$lblStateDetail.Text = 'يتم تحديث البيانات تلقائياً'
$connectedBadge = New-Object Windows.Forms.Panel
$connectedBadge.Location = [Drawing.Point]::new(500,12)
$connectedBadge.Size = New-Object Drawing.Size(112,34)
$connectedBadge.BackColor = [Drawing.Color]::FromArgb(24,43,67)
Set-RoundedCorners $connectedBadge 12
$connectedBadge.Visible = $false
# This badge reports engine connectivity only; it is deliberately not a green
# success check. APO runtime success is represented by endpointAppliedMark.
$connectedIcon = Add-StatusIcon $connectedBadge 6 6 22 'info' ([Drawing.Color]::FromArgb(125,183,245))
$connectedLabel = New-Object Windows.Forms.Label
$connectedLabel.Location = [Drawing.Point]::new(31,4)
$connectedLabel.Size = New-Object Drawing.Size(73,26)
$connectedLabel.Font = $script:headingFont
$connectedLabel.ForeColor = [Drawing.Color]::FromArgb(151,183,220)
$connectedLabel.TextAlign = 'MiddleCenter'
$connectedLabel.Text = 'متصل'
$connectedBadge.Controls.Add($connectedLabel)
$stateCard.Controls.Add($connectedBadge)

# Fixed status content: the target design has no status-page scrollbar.
# All telemetry cards fit in this viewport; scrolling remains limited to the device list.
$telemetryPanel = New-Object Windows.Forms.Panel
$telemetryPanel.Location = [Drawing.Point]::new(18,235)
$telemetryPanel.Size = New-Object Drawing.Size(638,345)
$telemetryPanel.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$telemetryPanel.AutoScroll = $false
$statusTab.Controls.Add($telemetryPanel)

$ioCard = New-Card 1 116 310 122
$ioIcon = Add-StatusIcon $ioCard 18 38 38 'upload' ([Drawing.Color]::FromArgb(78,190,255))
$lblIoTitle = New-CardLabel $ioCard 48 7 250 22 'heading'
$lblIoTitle.Text = 'الإرسال: الميكروفون (TX)'
$lblIo = New-CardLabel $ioCard 48 34 250 30 'value'
$lblIo.Text = 'بانتظار بيانات الإرسال'

$qualityCard = New-Card 1 116 310 122
$qualityIcon = Add-StatusIcon $qualityCard 18 38 38 'download' ([Drawing.Color]::FromArgb(78,190,255))
$lblQualityTitle = New-CardLabel $qualityCard 48 7 250 22 'heading'
$lblQualityTitle.Text = 'الاستقبال: ReaStream (RX)'
$lblQuality = New-CardLabel $qualityCard 48 34 250 30 'value'
$lblQuality.Text = 'بانتظار بيانات الاستقبال'

$latCard = New-Card 1 246 310 99
$latIcon = Add-StatusIcon $latCard 18 30 38 'wave' ([Drawing.Color]::FromArgb(100,180,245))
$lblLatTitle = New-CardLabel $latCard 48 7 250 22 'heading'
$lblLatTitle.Text = 'جاهزية APO وتدفق الصوت'
$lblLat = New-CardLabel $latCard 48 34 250 30 'value'
$lblLat.Text = 'بانتظار حالة المحرك'

$cpuCard = New-Card 1 246 310 99
$cpuIcon = Add-StatusIcon $cpuCard 18 30 38 'signal' ([Drawing.Color]::FromArgb(105,190,255))
$lblCpuTitle = New-CardLabel $cpuCard 48 7 250 22 'heading'
$lblCpuTitle.Text = 'جودة الاتصال:'
$lblCpu = New-CardLabel $cpuCard 48 34 250 30 'value'
$lblCpu.Text = 'لا توجد جلسة نشطة'
$script:cpuToolTip = New-Object Windows.Forms.ToolTip
$script:cpuToolTip.AutoPopDelay = 12000
$script:cpuToolTip.InitialDelay = 500
$script:cpuToolTip.ReshowDelay = 150

$lblFmt = New-Object Windows.Forms.Label
$lblFmt.Visible = $false
$statusTab.Controls.Add($lblFmt)

$lblWarn = New-CardLabel $stateCard 202 130 400 24 'muted'
$lblWarn.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
$lblWarn.Text = ''
$lblWarn.BackColor = [Drawing.Color]::Transparent
$lblWarn.Visible = $false
$lblWarn.Add_TextChanged({ $lblWarn.Visible = -not [string]::IsNullOrWhiteSpace($lblWarn.Text) }.GetNewClosure())

$endpointCard = New-Object Windows.Forms.Panel
$endpointCard.Location = [Drawing.Point]::new(18,0)
$endpointCard.Size = New-Object Drawing.Size(638,100)
$endpointCard.BackColor = [Drawing.Color]::FromArgb(22,32,51)
Set-RoundedCorners $endpointCard 12
$telemetryPanel.Controls.Add($endpointCard)
$endpointIcon = Add-StatusIcon $endpointCard 36 27 44 'headset' ([Drawing.Color]::FromArgb(125,190,255))
$endpointTitle = New-Object Windows.Forms.Label
$endpointTitle.Location = [Drawing.Point]::new(96,13)
$endpointTitle.Size = New-Object Drawing.Size(500,27)
$endpointTitle.Font = $script:headingFont
$endpointTitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$endpointTitle.TextAlign = 'MiddleRight'
$endpointTitle.Text = 'الجهاز المرتبط فعلياً بـ APO'
$endpointCard.Controls.Add($endpointTitle)
$lblEndpoint = New-Object Windows.Forms.Label
$lblEndpoint.Location = [Drawing.Point]::new(96,43)
$lblEndpoint.Size = New-Object Drawing.Size(500,38)
$lblEndpoint.Font = $script:valueFont
$lblEndpoint.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
$lblEndpoint.TextAlign = 'MiddleRight'
$lblEndpoint.AutoEllipsis = $true
$lblEndpoint.Text = 'بانتظار بيانات الجهاز من المحرك'
$endpointCard.Controls.Add($lblEndpoint)
$endpointAppliedMark = Add-StatusIcon $endpointCard 590 36 30 'check' ([Drawing.Color]::FromArgb(75,220,160))
$endpointAppliedMark.Visible = $false

# Reparent endpoint and metric cards into the dedicated scroll viewport.
foreach ($card in @($ioCard,$qualityCard,$latCard,$cpuCard)) {
    [void]$statusTab.Controls.Remove($card)
    $telemetryPanel.Controls.Add($card)
}
[void]$statusTab.Controls.Remove($endpointCard)
$telemetryPanel.Controls.Add($endpointCard)

$controlCard = New-Object Windows.Forms.Panel
# The target places the selected-microphone processing control beneath all telemetry cards.
$controlCard.Location = [Drawing.Point]::new(18,597)
$controlCard.Size = New-Object Drawing.Size(638,160)
$controlCard.BackColor = [Drawing.Color]::FromArgb(22,32,51)
$controlCard.Anchor = 'Bottom,Left,Right'
Set-RoundedCorners $controlCard 14
$statusTab.Controls.Add($controlCard)

$script:statusToggleButton = $null
$script:statusControlHeading = $null
$script:statusControlHelper = $null
$script:layoutStatusPage = {
    $pageHeight = [int]$statusTab.ClientSize.Height
    $pageWidth = [int]$statusTab.ClientSize.Width
    if ($pageHeight -lt 1 -or $pageWidth -lt 37) { return }
    $contentWidth = [Math]::Max(1,$pageWidth - 36)
    $stateCard.Top = 4
    $stateCard.Width = $contentWidth
    $telemetryPanel.Top = 235
    $telemetryPanel.Width = $contentWidth
    $controlCard.Top = [Math]::Max(0,$pageHeight - 225)
    $telemetryPanel.Height = [Math]::Max(120,$controlCard.Top - 252)
    $controlCard.Width = $contentWidth
    $endpointCard.Width = $contentWidth
    $footerCard.Width = $contentWidth
    $ioCard.Width = [Math]::Max(1,[int](($contentWidth - 17) / 2))
    $qualityCard.Width = $ioCard.Width
    $qualityCard.Left = 1 + $ioCard.Width + 15
    $latCard.Left = 1
    $latCard.Width = $ioCard.Width
    $cpuCard.Width = $ioCard.Width
    $cpuCard.Left = $qualityCard.Left
    $lblWarn.Width = [Math]::Max(1,$contentWidth - 230)
    if ($null -ne $script:statusToggleButton) {
        $innerWidth = [Math]::Max(1,$contentWidth - 36)
        $script:statusToggleButton.Width = $innerWidth
        $script:statusControlHeading.Width = $innerWidth
        $script:statusControlHelper.Width = [Math]::Max(1,$innerWidth - 26)
    }
}.GetNewClosure()
$statusTab.Add_Resize({ if ($null -ne $script:layoutStatusPage) { & $script:layoutStatusPage } })


function Update-EndpointCard([string]$EndpointId,[bool]$IsFresh) {
    $displayName = ''
    if ($IsFresh -and -not [string]::IsNullOrWhiteSpace($EndpointId) -and $EndpointId -ne 'UNAVAILABLE') {
        $match = @($script:cachedDevices | Where-Object {
            [string]::Equals([string]$_.Id,$EndpointId,[StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1)
        if ($match.Count -gt 0) { $displayName = [string]$match[0].Name }
    }
    if ([string]::IsNullOrWhiteSpace($displayName)) {
        if ([string]::IsNullOrWhiteSpace($EndpointId) -or $EndpointId -eq 'UNAVAILABLE') {
            $displayName = if ($IsFresh) { 'الجهاز غير متاح من سياق APO الحالي' } else { 'لا توجد بيانات جهاز حديثة' }
        } elseif ($IsFresh) {
            $displayName = $EndpointId
        } else {
            $displayName = 'آخر معرّف جهاز أبلغ عنه APO: ' + $EndpointId
        }
    }
    $lblEndpoint.Text = $displayName
    # A cached successful Apply command is not proof that the APO is still
    # active. Show the green mark only when this fresh status snapshot confirms
    # LockForProcess readiness and a recent valid APOProcess input for this ID.
    $applied = $IsFresh -and $script:runtimeApoFresh -and
        $null -ne $script:runtimeApoEndpointId -and
        [string]::Equals([string]$script:runtimeApoEndpointId,$EndpointId,[StringComparison]::OrdinalIgnoreCase) -and
        [bool]$script:runtimeApoLocked -and [bool]$script:runtimeApoProcessObserved -and
        [bool]$script:runtimeApoNotDisabled
    $endpointAppliedMark.Visible = [bool]$applied
    if ($null -ne $script:statusToggleButton -and (Get-Command Update-EndpointProcessingButton -ErrorAction SilentlyContinue)) { Update-EndpointProcessingButton }
}

$script:verificationSummaryLabel = $null
$script:apoStatusSummaryLabel = $null


$footerCard = New-Object Windows.Forms.Panel
$footerCard.Location = [Drawing.Point]::new(18,841)
$footerCard.Size = New-Object Drawing.Size(638,24)
$footerCard.BackColor = [Drawing.Color]::FromArgb(18,27,44)
$footerCard.Anchor = 'Bottom,Left,Right'
Set-RoundedCorners $footerCard 8
$statusTab.Controls.Add($footerCard)
$lblLastUpdate = New-Object Windows.Forms.Label
$footerIcon = Add-StatusIcon $footerCard 10 0 22 'clock' ([Drawing.Color]::FromArgb(125,190,255))
$lblLastUpdate.Location = [Drawing.Point]::new(40,1)
$lblLastUpdate.Size = New-Object Drawing.Size(580,22)
$lblLastUpdate.Font = $script:mutedFont
$lblLastUpdate.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$lblLastUpdate.TextAlign = 'MiddleRight'
$lblLastUpdate.Text = 'آخر تحديث: بانتظار بيانات المحرك'
$footerCard.Controls.Add($lblLastUpdate)
if ($null -ne $script:layoutStatusPage) { & $script:layoutStatusPage }

$btn = New-Object Windows.Forms.Button
$btn.Location = [Drawing.Point]::new(18,42)
$btn.Size = New-Object Drawing.Size(602,60)
$btn.Font = $script:headingFont
$btn.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btn.FlatAppearance.BorderSize = 0
$btn.BackColor = $controlCard.BackColor
$btn.ForeColor = [Drawing.Color]::White
$btn.UseVisualStyleBackColor = $false
$btn.Cursor = [Windows.Forms.Cursors]::Hand
$btn.Text = 'إيقاف المعالجة لهذا المايك وتمرير الصوت الأصلي'
$controlCard.Controls.Add($btn)
$btn.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear($sender.Parent.BackColor)
    $rect = [Drawing.Rectangle]::new(4,4,($sender.Width-8),($sender.Height-8))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $rect.Height
    $path.AddArc($rect.X,$rect.Y,$d,$d,90,180)
    $path.AddArc(($rect.Right-$d),$rect.Y,$d,$d,270,180)
    $path.CloseFigure()

    # This state is per-endpoint and does not read the shared global BYPASS switch.
    $processingEnabled = [bool]$script:runtimeEndpointEnabled
    if ($processingEnabled) {
        if ([bool]$sender.Tag) {
            $glowOuterColor = [Drawing.Color]::FromArgb(38,42,210,255)
            $glowInnerColor = [Drawing.Color]::FromArgb(72,72,220,255)
            $colorA = [Drawing.Color]::FromArgb(20,132,205)
            $colorB = [Drawing.Color]::FromArgb(55,194,239)
        } else {
            $glowOuterColor = [Drawing.Color]::FromArgb(28,35,165,245)
            $glowInnerColor = [Drawing.Color]::FromArgb(55,55,185,255)
            $colorA = [Drawing.Color]::FromArgb(15,104,190)
            $colorB = [Drawing.Color]::FromArgb(38,157,224)
        }
        $outlineColor = [Drawing.Color]::FromArgb(175,111,220,255)
    } else {
        if ([bool]$sender.Tag) {
            $glowOuterColor = [Drawing.Color]::FromArgb(34,105,165,205)
            $glowInnerColor = [Drawing.Color]::FromArgb(66,125,185,220)
            $colorA = [Drawing.Color]::FromArgb(49,76,116)
            $colorB = [Drawing.Color]::FromArgb(73,112,151)
        } else {
            $glowOuterColor = [Drawing.Color]::FromArgb(22,75,130,175)
            $glowInnerColor = [Drawing.Color]::FromArgb(42,91,151,190)
            $colorA = [Drawing.Color]::FromArgb(35,56,88)
            $colorB = [Drawing.Color]::FromArgb(53,83,119)
        }
        $outlineColor = [Drawing.Color]::FromArgb(150,115,165,205)
    }
    $glowOuter = New-Object Drawing.Pen($glowOuterColor,7.0)
    $glowInner = New-Object Drawing.Pen($glowInnerColor,3.0)
    $g.DrawPath($glowOuter,$path)
    $g.DrawPath($glowInner,$path)
    $glowOuter.Dispose()
    $glowInner.Dispose()

    $gradient = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$colorA,$colorB,0.0)
    $g.FillPath($gradient,$path)
    $gradient.Dispose()
    $outline = New-Object Drawing.Pen($outlineColor,1.15)
    $g.DrawPath($outline,$path)
    $outline.Dispose()

    $iconPen = New-Object Drawing.Pen([Drawing.Color]::White,3.4)
    $iconPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $iconPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $centerY = [int]($sender.Height/2)
    if ($processingEnabled) {
        $g.DrawLine($iconPen,25,($centerY-8),25,($centerY+8))
        $g.DrawLine($iconPen,34,($centerY-8),34,($centerY+8))
    } else {
        $g.FillPolygon([Drawing.Brushes]::White,[Drawing.Point[]]@(
            ([Drawing.Point]::new(24,($centerY-10))),
            ([Drawing.Point]::new(24,($centerY+10))),
            ([Drawing.Point]::new(40,$centerY))
        ))
    }
    $iconPen.Dispose()

    $textRect = [Drawing.RectangleF]::new(52,0,($sender.Width-66),$sender.Height)
    $format = New-Object Drawing.StringFormat
    $format.Alignment = [Drawing.StringAlignment]::Center
    $format.LineAlignment = [Drawing.StringAlignment]::Center
    $format.FormatFlags = [Drawing.StringFormatFlags]::DirectionRightToLeft
    $textBrush = New-Object Drawing.SolidBrush([Drawing.Color]::White)
    $g.DrawString($sender.Text,$sender.Font,$textBrush,$textRect,$format)
    $textBrush.Dispose()
    $format.Dispose()
    $path.Dispose()
})
$btn.Add_MouseEnter({ $btn.Tag = $true; $btn.Invalidate() })
$btn.Add_MouseLeave({ $btn.Tag = $false; $btn.Invalidate() })

function Update-EndpointProcessingButton {
    $button = $script:statusToggleButton
    if ($null -eq $button -or $button.IsDisposed) { return }
    $endpointId = [string]$script:runtimeControlEndpointId
    $canControl = $script:runtimeControlReady -and $script:runtimeApoFresh -and
        $script:runtimeApoLocked -and $script:runtimeApoProcessObserved -and
        $script:runtimeApoNotDisabled -and
        -not [string]::IsNullOrWhiteSpace($endpointId) -and
        [string]::Equals($endpointId,[string]$script:runtimeApoEndpointId,[StringComparison]::OrdinalIgnoreCase)
    $button.Enabled = [bool]$canControl
    if (-not $canControl) {
        $button.Text = 'بانتظار التحقق من ارتباط الميكروفون بمحرك APO'
    } elseif ($script:runtimeEndpointEnabled) {
        $button.Text = 'إيقاف المعالجة لهذا المايك وتمرير الصوت الأصلي'
    } else {
        $button.Text = 'تشغيل المعالجة لهذا المايك'
    }
    $button.Invalidate()
}
$btn.Add_Click({
    try {
        Update-EndpointProcessingButton
        if (-not $btn.Enabled) { throw 'لا يمكن تغيير حالة الميكروفون قبل تأكيد ارتباطه الحالي بمحرك APO.' }
        $endpointId = [string]$script:runtimeControlEndpointId
        $targetEnabled = -not [bool]$script:runtimeEndpointEnabled
        Set-EndpointProcessingEnabled -EndpointId $endpointId -Enabled $targetEnabled
        Write-UiLog -Stage 'EndpointProcessing.Toggle' -Outcome $(if ($targetEnabled) { 'ENABLED' } else { 'BYPASSED' }) -Detail ('endpointId="{0}" endpoint preference saved; APO status confirmation is pending.' -f ($endpointId -replace '"','\"'))
        Refresh-Ui
    } catch {
        Write-UiLog -Stage 'EndpointProcessing.Toggle' -Outcome 'FAIL' -Detail $_.Exception.ToString()
        [Windows.Forms.MessageBox]::Show("تعذر تغيير معالجة هذا الميكروفون: $($_.Exception.Message)", 'MicBridge') | Out-Null
    }
})

$globalBypassButton = New-Object Windows.Forms.Button
$globalBypassButton.Location = [Drawing.Point]::new(190,($form.ClientSize.Height - 70))
$globalBypassButton.Size = New-Object Drawing.Size(($form.ClientSize.Width - 210),60)
$globalBypassButton.Anchor = 'Bottom,Left,Right'
$globalBypassButton.Font = $script:headingFont
$globalBypassButton.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$globalBypassButton.FlatAppearance.BorderSize = 0
$globalBypassButton.BackColor = $controlCard.BackColor
$globalBypassButton.ForeColor = [Drawing.Color]::White
$globalBypassButton.UseVisualStyleBackColor = $false
$globalBypassButton.Cursor = [Windows.Forms.Cursors]::Hand
$globalBypassButton.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي'
$form.Controls.Add($globalBypassButton)
$globalBypassButton.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear($sender.Parent.BackColor)
    $rect = [Drawing.Rectangle]::new(4,4,($sender.Width-8),($sender.Height-8))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $rect.Height
    $path.AddArc($rect.X,$rect.Y,$d,$d,90,180)
    $path.AddArc(($rect.Right-$d),$rect.Y,$d,$d,270,180)
    $path.CloseFigure()

    # The button communicates the GLOBAL engine state with two distinct palettes:
    # cyan/blue while processing is enabled; muted indigo/teal while bypassed.
    # Hover brightens the current state without changing its meaning.
    $processingEnabled = [bool](Get-Enabled)
    if ($processingEnabled) {
        if ([bool]$sender.Tag) {
            $glowOuterColor = [Drawing.Color]::FromArgb(38,42,210,255)
            $glowInnerColor = [Drawing.Color]::FromArgb(72,72,220,255)
            $colorA = [Drawing.Color]::FromArgb(20,132,205)
            $colorB = [Drawing.Color]::FromArgb(55,194,239)
        } else {
            $glowOuterColor = [Drawing.Color]::FromArgb(28,35,165,245)
            $glowInnerColor = [Drawing.Color]::FromArgb(55,55,185,255)
            $colorA = [Drawing.Color]::FromArgb(15,104,190)
            $colorB = [Drawing.Color]::FromArgb(38,157,224)
        }
        $outlineColor = [Drawing.Color]::FromArgb(175,111,220,255)
    } else {
        if ([bool]$sender.Tag) {
            $glowOuterColor = [Drawing.Color]::FromArgb(34,105,165,205)
            $glowInnerColor = [Drawing.Color]::FromArgb(66,125,185,220)
            $colorA = [Drawing.Color]::FromArgb(49,76,116)
            $colorB = [Drawing.Color]::FromArgb(73,112,151)
        } else {
            $glowOuterColor = [Drawing.Color]::FromArgb(22,75,130,175)
            $glowInnerColor = [Drawing.Color]::FromArgb(42,91,151,190)
            $colorA = [Drawing.Color]::FromArgb(35,56,88)
            $colorB = [Drawing.Color]::FromArgb(53,83,119)
        }
        $outlineColor = [Drawing.Color]::FromArgb(150,115,165,205)
    }
    $glowOuter = New-Object Drawing.Pen($glowOuterColor,7.0)
    $glowInner = New-Object Drawing.Pen($glowInnerColor,3.0)
    $g.DrawPath($glowOuter,$path)
    $g.DrawPath($glowInner,$path)
    $glowOuter.Dispose()
    $glowInner.Dispose()

    $gradient = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$colorA,$colorB,0.0)
    $g.FillPath($gradient,$path)
    $gradient.Dispose()
    $outline = New-Object Drawing.Pen($outlineColor,1.15)
    $g.DrawPath($outline,$path)
    $outline.Dispose()

    $iconPen = New-Object Drawing.Pen([Drawing.Color]::White,3.4)
    $iconPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $iconPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $centerY = [int]($sender.Height/2)
    if (Get-Enabled) {
        $g.DrawLine($iconPen,25,($centerY-8),25,($centerY+8))
        $g.DrawLine($iconPen,34,($centerY-8),34,($centerY+8))
    } else {
        $g.FillPolygon([Drawing.Brushes]::White,[Drawing.Point[]]@(
            ([Drawing.Point]::new(24,($centerY-10))),
            ([Drawing.Point]::new(24,($centerY+10))),
            ([Drawing.Point]::new(40,$centerY))
        ))
    }
    $iconPen.Dispose()

    $textRect = [Drawing.RectangleF]::new(52,0,($sender.Width-66),$sender.Height)
    $format = New-Object Drawing.StringFormat
    $format.Alignment = [Drawing.StringAlignment]::Center
    $format.LineAlignment = [Drawing.StringAlignment]::Center
    $format.FormatFlags = [Drawing.StringFormatFlags]::DirectionRightToLeft
    $textBrush = New-Object Drawing.SolidBrush([Drawing.Color]::White)
    $g.DrawString($sender.Text,$sender.Font,$textBrush,$textRect,$format)
    $textBrush.Dispose()
    $format.Dispose()
    $path.Dispose()
})
$globalBypassButton.Add_MouseEnter({ $globalBypassButton.Tag = $true; $globalBypassButton.Invalidate() })
$globalBypassButton.Add_MouseLeave({ $globalBypassButton.Tag = $false; $globalBypassButton.Invalidate() })
$globalBypassButton.Add_Click({
    try {
        if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }
        Refresh-Ui
        Write-UiLog -Stage 'GlobalBypass.Toggle' -Outcome $(if (Get-Enabled) { 'ENABLED' } else { 'BYPASSED' }) -Detail 'control.ini [Control] Enabled updated from shared global BYPASS button.'
    } catch {
        Write-UiLog -Stage 'GlobalBypass.Toggle' -Outcome 'FAIL' -Detail $_.Exception.ToString()
        [Windows.Forms.MessageBox]::Show("تعذر تغيير حالة BYPASS العام: $($_.Exception.Message)", 'MicBridge') | Out-Null
    }
})
$script:layoutGlobalBypassButton = {
    if ($null -eq $globalBypassButton -or $globalBypassButton.IsDisposed) { return }
    $globalBypassButton.Left = 190
    $globalBypassButton.Width = [Math]::Max(1,$form.ClientSize.Width - 210)
    $globalBypassButton.Top = [Math]::Max(0,$form.ClientSize.Height - 70)
}.GetNewClosure()
$form.Add_Resize({ if ($null -ne $script:layoutGlobalBypassButton) { & $script:layoutGlobalBypassButton } })


$controlHeading = New-Object Windows.Forms.Label
$controlHeading.Location = [Drawing.Point]::new(18,7)
$controlHeading.Size = New-Object Drawing.Size(602,27)
$controlHeading.Font = $script:headingFont
$controlHeading.ForeColor = [Drawing.Color]::FromArgb(225,236,252)
$controlHeading.TextAlign = 'MiddleCenter'
$controlHeading.Text = 'التحكم بالمعالجة'
$controlCard.Controls.Add($controlHeading)
$controlInfoIcon = Add-StatusIcon $controlCard 18 119 20 'info' ([Drawing.Color]::FromArgb(95,175,255))
$controlHelper = New-Object Windows.Forms.Label
$controlHelper.Location = [Drawing.Point]::new(44,112)
$controlHelper.Size = New-Object Drawing.Size(576,32)
$controlHelper.Font = $script:mutedFont
$controlHelper.ForeColor = [Drawing.Color]::FromArgb(173,190,216)
$controlHelper.TextAlign = 'MiddleRight'
$controlHelper.Text = 'عند الإيقاف يستمر صوت الميكروفون الخام دون مؤثرات'
$controlCard.Controls.Add($controlHelper)
$script:statusToggleButton = $btn
if ($null -ne $script:layoutGlobalBypassButton) { & $script:layoutGlobalBypassButton }
$script:statusControlHeading = $controlHeading
$script:statusControlHelper = $controlHelper
if ($null -ne $script:layoutStatusPage) { & $script:layoutStatusPage }
$footerCard.Visible = $false
function Refresh-Ui {
    Update-AudioDgCpu
    $cpuEstimateText = if ($null -ne $script:cpuPercent) { ('AudioDG التقريبي: {0:N1}%' -f $script:cpuPercent) } else { 'AudioDG التقريبي: غير متاح حالياً' }
    $script:cpuToolTip.SetToolTip($cpuCard,$cpuEstimateText)
    $controlEnabled = Get-Enabled
    if ($controlEnabled) { $globalBypassButton.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي' } else { $globalBypassButton.Text = 'تشغيل المعالجة' }
    $globalBypassButton.Invalidate()
    $selectedEndpointId = if ($script:selectedIds.Count -eq 1) { [string]@($script:selectedIds)[0] } else { '' }
    if ([string]::IsNullOrWhiteSpace($selectedEndpointId)) {
        # No selection is a neutral UI state, not a stale-runtime warning.
        # Do not read a previous endpoint's status file when no endpoint is selected.
        $connectedBadge.Visible = $false
        $script:waveActive = $false
        $script:runtimeApoFresh = $false
        $script:runtimeApoEndpointId = ''
        $script:runtimeApoLocked = $false
        $script:runtimeApoProcessObserved = $false
        $script:runtimeApoNotDisabled = $false
        $script:runtimeControlReady = $false
        $script:runtimeControlEndpointId = ''
        $script:runtimeEndpointEnabled = $false
        $script:runtimeGlobalEnabled = $true
        $stateIcon.Tag = 'BYPASS'
        $stateIcon.Invalidate()
        $lblState.Text = 'الحالة: لم يتم اختيار ميكروفون'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        $lblStateDetail.Text = 'اختر ميكروفوناً من تبويب اختيار الأجهزة لعرض حالة APO وتدفق الصوت'
        Update-EndpointCard '' $false
        $lblLastUpdate.Text = 'آخر تحديث: لا يوجد جهاز محدد'
        $lblWarn.Text = ''
        $lblIo.Text = 'لا توجد بيانات TX'
        $lblQuality.Text = 'لا توجد بيانات RX'
        $lblLat.Text = 'بانتظار اختيار ميكروفون'
        $lblCpu.Text = 'لا توجد جلسة نشطة'
        $lblFmt.Text = '—'
        return
    }
    $h = if (-not [string]::IsNullOrWhiteSpace($selectedEndpointId)) {
        Read-Status -EndpointId $selectedEndpointId
    } else {
        @{}
    }
    $fresh = $false
    $statusAge = $null
    if ($h.ContainsKey('ts')) {
        try {
            $statusAge = ([DateTime]::UtcNow - [DateTime]::FromFileTimeUtc([int64]$h['ts'])).TotalSeconds
            $fresh = ($statusAge -ge 0 -and $statusAge -lt 3.5)
        } catch {}
    }
    # Runtime confirmation is derived only from the current APO-owned status
    # heartbeat. apoReady is set after LockForProcess succeeds; inputReady is
    # set only after a valid APOProcess callback updates the input tick.
    $script:runtimeApoFresh = $false
    $script:runtimeApoEndpointId = ''
    $script:runtimeApoLocked = $false
    $script:runtimeApoProcessObserved = $false
    $script:runtimeApoNotDisabled = $false
    $script:runtimeControlReady = $false
    $script:runtimeControlEndpointId = ''
    $script:runtimeEndpointEnabled = $false
    $script:runtimeGlobalEnabled = $true
    # Status is published every 500 ms. Use a tighter age bound for the
    # endpoint's green runtime mark so a stopped APO cannot look active merely
    # because the general status panel still accepts a 3.5-second snapshot.
    $runtimeFresh = $fresh -and $null -ne $statusAge -and $statusAge -lt 1.5
    if ($runtimeFresh -and $h.ContainsKey('endpointId') -and
        $h.ContainsKey('apoReady') -and $h.ContainsKey('inputReady') -and
        $h.ContainsKey('processCalls')) {
        $runtimeEndpointId = [string]$h['endpointId']
        $runtimeProcessCalls = [uint64](Num $h 'processCalls')
        if (-not [string]::IsNullOrWhiteSpace($runtimeEndpointId) -and
            $runtimeEndpointId -ne 'UNAVAILABLE') {
            $script:runtimeApoFresh = $true
            $script:runtimeApoEndpointId = $runtimeEndpointId
            $script:runtimeApoLocked = ([string]$h['apoReady'] -eq '1')
            $script:runtimeApoNotDisabled = -not [string]::Equals(
                [string]$h['state'],'DISABLED',[StringComparison]::OrdinalIgnoreCase)
            $script:runtimeApoProcessObserved = (
                [string]$h['inputReady'] -eq '1' -and $runtimeProcessCalls -gt 0)
            if ($h.ContainsKey('globalEnabled') -and $h.ContainsKey('endpointEnabled') -and
                [string]$h['globalEnabled'] -match '^[01]$' -and
                [string]$h['endpointEnabled'] -match '^[01]$') {
                $script:runtimeControlReady = $true
                $script:runtimeControlEndpointId = $runtimeEndpointId
                $script:runtimeGlobalEnabled = ([string]$h['globalEnabled'] -eq '1')
                $script:runtimeEndpointEnabled = ([string]$h['endpointEnabled'] -eq '1')
            }
        }
    }
    if ($null -eq $statusAge) {
        $lblLastUpdate.Text = 'آخر تحديث: لا تتوفر بيانات زمنية'
    } elseif ($fresh) {
        $lblLastUpdate.Text = 'آخر تحديث: الآن'
    } else {
        $lblLastUpdate.Text = 'آخر تحديث: منذ ' + [Math]::Max(0,[Math]::Floor($statusAge)).ToString($inv) + ' ثانية'
    }
    $lblWarn.Text = ''
    if ($h['state'] -eq 'WAITING_FOR_APO' -or $h['state'] -eq 'IDLE') {
        $connectedBadge.Visible = $false
        $script:waveActive = $false
        $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
        $lblState.Text = 'الحالة: انتظار اتصال محرك APO'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        if ($h['state'] -eq 'WAITING_FOR_APO') {
            $lblStateDetail.Text = 'لم ينشر محرك APO بيانات الجاهزية بعد؛ بانتظار تحميله على جهاز الالتقاط'
            Update-EndpointCard ([string]$h['endpointId']) $false
        } else {
            $lblStateDetail.Text = 'محرك APO جاهز؛ بانتظار تدفق صوت من تطبيق يستخدم الميكروفون'
            Update-EndpointCard ([string]$h['endpointId']) $false
        }
        $lblIo.Text = 'بانتظار بيانات الإرسال'
        $lblQuality.Text = 'بانتظار بيانات الاستقبال'
        $lblLat.Text = 'بانتظار حالة المحرك'
        $lblCpu.Text = 'لا توجد جلسة نشطة'
        $lblFmt.Text = '—'
        return
    }
    if (-not $fresh) {
        $connectedBadge.Visible = $false
        $script:waveActive = $false
        $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
        $lblState.Text = 'الحالة: انقطع تحديث محرك APO'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
        $lblStateDetail.Text = 'ملف الحالة يحتوي بيانات سابقة، لكن نبض المحرك لم يتجدد؛ تحقق من خدمة الصوت وسجل MicBridge'
        $endpointId = [string]$h['endpointId']
        if ([string]::IsNullOrWhiteSpace($endpointId) -or $endpointId -eq 'UNAVAILABLE') {
            Update-EndpointCard $endpointId $false
        } else {
            Update-EndpointCard $endpointId $false
        }
        $lblIo.Text = 'بيانات TX قديمة'
        $lblQuality.Text = 'بيانات RX قديمة'
        $lblLat.Text = 'بيانات APO قديمة'
        $lblCpu.Text = 'بيانات الجودة قديمة'
        $lblFmt.Text = '—'
        return
    }
    $endpointId = [string]$h['endpointId']
    if ([string]::IsNullOrWhiteSpace($endpointId) -or $endpointId -eq 'UNAVAILABLE') {
        Update-EndpointCard $endpointId $true
    } else {
        Update-EndpointCard $endpointId $true
    }

    switch ($h['state']) {
        'PROCESSING' {
            $stateIcon.Tag = 'PROCESSING'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: المعالجة تعمل'; $lblState.ForeColor = [Drawing.Color]::FromArgb(65,224,174); $lblStateDetail.Text = 'تم رصد جلسة معالجة نشطة'
        }
        'RECOVERING' {
            $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: المعالجة قيد الاستقرار'
            $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
            $lblStateDetail.Text = 'توجد بيانات معالجة انتقالية، لكن اتصال الجسر أو استقبال الصوت أو مستوى المعالجة لم يستوفِ شروط الحالة المستقرة بعد'
        }
        'FALLBACK' {
            $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112); $lblStateDetail.Text = 'الجسر غير نشط أو لا تصل بيانات ReaStream حديثة أو لم تُرصد معالجة صوتية فعلية'
        }
        'BYPASS' {
            $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198); $lblStateDetail.Text = 'تم إيقاف المعالجة من واجهة MicBridge'
        }
        'DISABLED' {
            $stateIcon.Tag = 'DISABLED'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: المعالجة معطلة'; $lblState.ForeColor = [Drawing.Color]::FromArgb(90,100,115); $lblStateDetail.Text = 'راجع إعدادات التشغيل'
        }
        default {
            $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: ' + $h['state']; $lblState.ForeColor = [Drawing.Color]::FromArgb(75,85,99); $lblStateDetail.Text = 'حالة المحرك الصوتي'
        }
    }

    $tx = [long](Num $h 'tx')
    $rx = [long](Num $h 'rx')
    $now = [DateTime]::UtcNow
    if ($null -eq $script:lastTx -or $tx -ne $script:lastTx) { $script:lastTxAt = $now }
    $script:lastTx = $tx
    $sendOk = (($now - $script:lastTxAt).TotalSeconds -lt 3.0) -and ($tx -gt 0)
    $rxAgeMs = if ($h.ContainsKey('rxAgeMs')) { [double](Num $h 'rxAgeMs') } else { [double]::PositiveInfinity }
    $receiveOk = ($rx -gt 0) -and ($rxAgeMs -ge 0) -and ($rxAgeMs -lt 1500)
    # The connection badge represents APO/input/send readiness only.
    # It must not wait for RX or wet processing to become available.
    if ($h.ContainsKey('connected')) {
        $engineConnected = ([string]$h['connected'] -eq '1')
    } else {
        # Compatibility for status files published before explicit telemetry.
        $engineConnected = ($h['state'] -eq 'PROCESSING')
    }
    $connectedBadge.Visible = [bool]$engineConnected

    # The waveform and completed-path description represent the full audio
    # route: the engine is PROCESSING and both TX and RX activity are recent.
    $script:waveActive = (($h['state'] -eq 'PROCESSING') -and $sendOk -and $receiveOk)
    $stateIcon.Invalidate()
    if ($script:waveActive) {
        $lblStateDetail.Text = 'الصوت يمر عبر مسار المعالجة الحالي'
    } elseif ($h['state'] -eq 'PROCESSING') {
        $lblStateDetail.Text = 'المعالجة تعمل؛ بانتظار اكتمال تدفق TX وRX'
    }
    $stateCard.Invalidate()
    $lblIo.Text = if ($sendOk) { ('{0:N0} حزمة مرسلة' -f $tx) } else { 'لا توجد حزم TX حديثة' }
    $lblQuality.Text = if ($receiveOk) { ('{0:N0} حزمة مستقبلة' -f $rx) } else { 'لا توجد حزم RX حديثة' }
    # Prefer the APO's explicit readiness telemetry over inferring input
    # availability from the high-level PROCESSING/BYPASS state. Older status
    # files remain supported through the legacy state-based fallback.
    if ($h.ContainsKey('apoReady') -and $h.ContainsKey('inputReady')) {
        $apoReady = ([string]$h['apoReady'] -eq '1')
        $inputReady = ([string]$h['inputReady'] -eq '1')
        if (-not $apoReady) {
            $lblLat.Text = 'APO غير جاهز'
            $lblLat.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
        } elseif ($inputReady) {
            $lblLat.Text = 'يستقبل إطارات صوتية'
            $lblLat.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
        } else {
            $lblLat.Text = 'جاهز؛ بانتظار تدفق الصوت'
            $lblLat.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
        }
    } elseif ($h['state'] -eq 'PROCESSING') {
        $lblLat.Text = 'نشط'
        $lblLat.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
    } else {
        $lblLat.Text = 'غير نشط'
        $lblLat.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    }

    $underruns = [long](Num $h 'underruns')
    if ($null -eq $script:lastUnderruns -or $underruns -lt $script:lastUnderruns) {
        $script:lastUnderruns = $underruns
    } else {
        if ($underruns -gt $script:lastUnderruns) { $script:lastUnderrunAt = $now }
        $script:lastUnderruns = $underruns
    }
    $sendErrors = [long](Num $h 'sendErrors')
    $sendDrops = [long](Num $h 'sendDrops')
    $receiveDrops = [long](Num $h 'receiveDrops')
    if ($null -eq $script:lastSendErrors -or $sendErrors -lt $script:lastSendErrors -or
        $null -eq $script:lastSendDrops -or $sendDrops -lt $script:lastSendDrops -or
        $null -eq $script:lastReceiveDrops -or $receiveDrops -lt $script:lastReceiveDrops) {
        $script:lastSendErrors = $sendErrors
        $script:lastSendDrops = $sendDrops
        $script:lastReceiveDrops = $receiveDrops
    } else {
        if ($sendErrors -gt $script:lastSendErrors -or $sendDrops -gt $script:lastSendDrops -or
            $receiveDrops -gt $script:lastReceiveDrops) {
            $script:lastTransportIssueAt = $now
        }
        $script:lastSendErrors = $sendErrors
        $script:lastSendDrops = $sendDrops
        $script:lastReceiveDrops = $receiveDrops
    }
    $recentUnderrun = ($null -ne $script:lastUnderrunAt) -and (($now - $script:lastUnderrunAt).TotalSeconds -lt 5.0)
    $recentTransportIssue = ($null -ne $script:lastTransportIssueAt) -and (($now - $script:lastTransportIssueAt).TotalSeconds -lt 5.0)
    if ($h['state'] -eq 'PROCESSING' -and $sendOk -and $receiveOk -and -not $recentUnderrun -and -not $recentTransportIssue) {
        $lblCpu.Text = 'جيدة'; $lblCpu.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
    } elseif ($h['state'] -eq 'PROCESSING' -and (-not $sendOk -or -not $receiveOk)) {
        $lblCpu.Text = 'الاتصال غير مكتمل'; $lblCpu.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    } elseif ($h['state'] -eq 'PROCESSING') {
        $lblCpu.Text = 'متقطعة'; $lblCpu.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    } else {
        $lblCpu.Text = 'غير مستقرة'; $lblCpu.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    }

    
    $rate = Num $h 'rate'
    $channels = Num $h 'ch'
    if ($rate -gt 0 -and $channels -gt 0) { $lblFmt.Text = ('{0:N0} Hz  ·  {1:N0} قناة' -f $rate, $channels) }
    else { $lblFmt.Text = '—' }
    if ($h['bind'] -eq '0') { $lblWarn.Text = 'تعذر فتح منفذ الاستقبال؛ راجع سجل الصوت.' }
}
# The in-card button is intentionally left without a click handler; it is reserved for per-endpoint control.
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Refresh-Ui })
$timer.Start()
Refresh-Ui

# Poll the endpoint inventory without changing selection or Registry state.
# A changed inventory triggers the existing observational refresh path, which
# preserves the selected endpoint ID and re-verifies it when it becomes active.
$deviceWatchTimer = New-Object Windows.Forms.Timer
$deviceWatchTimer.Interval = 2500
$deviceWatchTimer.Add_Tick({
    if (-not $refresh.Enabled -or $verificationTimer.Enabled) { return }
    try {
        $snapshot = @([MicBridge.DeviceDiscovery]::GetCaptureEndpoints(0xF))
        $signature = Get-MBDeviceSnapshotSignature -Devices $snapshot
        $currentActiveIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($endpoint in @($snapshot | Where-Object { [uint32]$_.State -eq 1 })) {
            [void]$currentActiveIds.Add([string]$endpoint.Id)
        }
        $script:lastDeviceWatchError = $null
        if ($null -eq $script:lastDeviceWatchActiveIds) {
            # Establish both baselines on the first poll; startup enumeration is not a hot-plug event.
            $script:lastDeviceWatchActiveIds = $currentActiveIds
            $script:lastDeviceSnapshotSignature = $signature
            Write-UiLog -Stage 'DeviceWatch.Baseline' -Outcome 'ESTABLISHED' -Detail ('endpointCount={0}; activeCount={1}; registryChanged=false' -f $snapshot.Count,$currentActiveIds.Count)
        } elseif (-not [string]::Equals([string]$script:lastDeviceSnapshotSignature,$signature,[StringComparison]::Ordinal)) {
            Write-UiLog -Stage 'DeviceWatch.InventoryChanged' -Outcome 'REFRESH' -Detail ('previousSignatureKnown={0} endpointCount={1}' -f ($null -ne $script:lastDeviceSnapshotSignature),$snapshot.Count)
            Refresh-Devices
        }
    } catch {
        $watchError = $_.Exception.ToString()
        if (-not [string]::Equals([string]$script:lastDeviceWatchError,$watchError,[StringComparison]::Ordinal)) {
            Write-UiLog -Stage 'DeviceWatch.Enumeration' -Outcome 'FAIL' -Detail $watchError
            $script:lastDeviceWatchError = $watchError
        }
    }
})

$form.Add_Shown({ Refresh-Devices })
$form.Add_Shown({ if ($null -ne $script:layoutDevicePage) { & $script:layoutDevicePage } })
$form.Add_Shown({ $deviceWatchTimer.Start() })
$form.Add_FormClosed({ $deviceWatchTimer.Stop(); $verificationTimer.Stop(); $noticeTimer.Stop(); $deviceListScrollBarTimer.Stop(); $timer.Stop() })
[void]$form.ShowDialog()

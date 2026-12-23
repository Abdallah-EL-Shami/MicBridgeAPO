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
            int side = Math.Max(12, Math.Min(Width, Height) - 2);
            int x = (Width - side) / 2;
            int y = (Height - side) / 2;
            Rectangle box = new Rectangle(x, y, side, side);
            using (GraphicsPath path = new GraphicsPath()) {
                int d = Math.Max(5, side / 3);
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
                using (Pen pen = new Pen(border, 1.6f)) e.Graphics.DrawPath(pen, path);
            }
            if (Checked) {
                using (Pen tick = new Pen(Enabled ? Color.FromArgb(235, 255, 247) : Color.FromArgb(145, 160, 155), 2.2f)) {
                    tick.StartCap = LineCap.Round;
                    tick.EndCap = LineCap.Round;
                    e.Graphics.DrawLines(tick, new Point[] {
                        new Point(x + side * 22 / 100, y + side * 50 / 100), new Point(x + side * 40 / 100, y + side * 68 / 100), new Point(x + side * 78 / 100, y + side * 28 / 100)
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
    $badge = $Card.Controls['selectedBadge']
    if ($null -ne $badge) {
        $badge.Visible = $Selected
        $badge.Text = ''
    }
    # While selected, the pill replaces the checkbox (same placement as the target design).
    $box = $Card.Controls['deviceCheck']
    if ($null -ne $box) { $box.Visible = (-not $Selected) }
    $Card.Invalidate($true)
}

$manifestPath = Join-Path $PSScriptRoot 'install-manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "MicBridge signed package version manifest is missing: $manifestPath"
}
$releaseManifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
$appVersion = [string]$releaseManifest.ProductVersion
if ([string]::IsNullOrWhiteSpace($appVersion)) {
    throw 'MicBridge signed package manifest does not declare ProductVersion.'
}

$form = New-Object Windows.Forms.Form
$form.Text = ('MicBridge · ' + $appVersion)
$workingArea = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$initialHeight = [Math]::Min(970,[Math]::Max(600,$workingArea.Height - 40))
$form.Size = New-Object Drawing.Size(690, $initialHeight)
$form.MinimumSize = New-Object Drawing.Size(690, 600)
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
# ---------------------------------------------------------------------------
# Shared visual helpers (UI only - no audio/registry/APO behaviour lives here).
# ---------------------------------------------------------------------------
function MBC([int]$r,[int]$g,[int]$b,[int]$a = 255) { return [Drawing.Color]::FromArgb($a,$r,$g,$b) }
$script:uiBg = MBC 8 14 27
$script:cardTop = MBC 25 36 60
$script:cardBottom = MBC 17 27 46
$script:cardBorder = MBC 46 66 102
$script:okGreen = MBC 62 232 165
$script:warnOrange = MBC 255 184 112
$script:mutedText = MBC 150 168 196
$script:softWhite = MBC 238 244 255
$script:accentBlue = MBC 78 160 255

function New-MBRoundPath([double]$x,[double]$y,[double]$w,[double]$h,[double]$r) {
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $w = [Math]::Max(1.0,$w); $h = [Math]::Max(1.0,$h)
    $d = [Math]::Min([Math]::Min($r * 2.0,$w),$h)
    if ($d -lt 1.0) {
        $path.AddRectangle([Drawing.RectangleF]::new([single]$x,[single]$y,[single]$w,[single]$h))
        return $path
    }
    $path.AddArc([single]$x,[single]$y,[single]$d,[single]$d,180,90)
    $path.AddArc([single]($x + $w - $d),[single]$y,[single]$d,[single]$d,270,90)
    $path.AddArc([single]($x + $w - $d),[single]($y + $h - $d),[single]$d,[single]$d,0,90)
    $path.AddArc([single]$x,[single]($y + $h - $d),[single]$d,[single]$d,90,90)
    $path.CloseFigure()
    return $path
}

function New-MBPoints([double[]]$Values) {
    $list = New-Object 'System.Collections.Generic.List[Drawing.PointF]'
    for ($i = 0; $i -lt ($Values.Count - 1); $i += 2) {
        $list.Add([Drawing.PointF]::new([single]$Values[$i],[single]$Values[$i + 1]))
    }
    return ,($list.ToArray())
}

# Anti-aliased rounded surface used by every card. Cards are NOT clipped with a
# Region (that produced jagged corners and cut-off borders); the panel keeps the
# page background colour and the rounded shape is painted on top of it.
function Paint-MBSurface($Graphics,[int]$Width,[int]$Height,[double]$Radius,$Top,$Bottom,$Border,[double]$BorderWidth,$Glow) {
    $Graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $Graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $inset = if ($null -ne $Glow -and $Glow.A -gt 0) { 3.5 } else { 1.5 }
    $w = $Width - (2 * $inset) - 1
    $h = $Height - (2 * $inset) - 1
    if ($w -lt 4 -or $h -lt 4) { return }
    $path = New-MBRoundPath $inset $inset $w $h $Radius
    $rect = [Drawing.RectangleF]::new([single]$inset,[single]$inset,[single]$w,[single]$h)
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$Top,$Bottom,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $Graphics.FillPath($brush,$path)
    $brush.Dispose()
    if ($null -ne $Glow -and $Glow.A -gt 0) {
        $glowPen = New-Object Drawing.Pen($Glow,6.0)
        $glowPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
        $Graphics.DrawPath($glowPen,$path)
        $glowPen.Dispose()
    }
    if ($null -ne $Border -and $Border.A -gt 0 -and $BorderWidth -gt 0) {
        $borderPen = New-Object Drawing.Pen($Border,[single]$BorderWidth)
        $borderPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
        $Graphics.DrawPath($borderPen,$path)
        $borderPen.Dispose()
    }
    $path.Dispose()
}

$script:surfaceStyles = @{}
function Set-MBSurface($Control,[double]$Radius,$Top,$Bottom,$Border,[double]$BorderWidth,$Glow) {
    $script:surfaceStyles[$Control] = @{ Radius=$Radius; Top=$Top; Bottom=$Bottom; Border=$Border; BorderWidth=$BorderWidth; Glow=$Glow }
    if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($Control,$true,$null) }
    $Control.Add_Paint({
        param($sender,$paintArgs)
        $s = $script:surfaceStyles[$sender]
        if ($null -eq $s) { return }
        Paint-MBSurface $paintArgs.Graphics $sender.Width $sender.Height $s.Radius $s.Top $s.Bottom $s.Border $s.BorderWidth $s.Glow
    })
    $Control.Add_Resize({ param($sender,$resizeArgs) $sender.Invalidate() })
}

# One icon set for the whole UI, drawn on a 24x24 grid and scaled to $Size.
function Draw-MBIcon($Graphics,[string]$Kind,[double]$X,[double]$Y,[double]$Size,$Color,$Inner) {
    $g = $Graphics
    $saved = $g.Save()
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.TranslateTransform([single]$X,[single]$Y)
    $k = [single]($Size / 24.0)
    $g.ScaleTransform($k,$k)
    $pen = New-Object Drawing.Pen($Color,2.2)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $pen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
    $brush = New-Object Drawing.SolidBrush($Color)
    try {
        switch ($Kind) {
            'mic' {
                $cap = New-MBRoundPath 8.5 1.5 7 12.5 3.5
                $g.DrawPath($pen,$cap); $cap.Dispose()
                $g.DrawArc($pen,[single]4.5,[single]6,[single]15,[single]13,0,180)
                $g.DrawLine($pen,[single]12,[single]19,[single]12,[single]22.5)
                $g.DrawLine($pen,[single]8,[single]22.5,[single]16,[single]22.5)
            }
            'headset' {
                $g.DrawArc($pen,[single]4,[single]3,[single]16,[single]16,180,180)
                $cupL = New-MBRoundPath 2.5 11 5 8.5 2.2
                $cupR = New-MBRoundPath 16.5 11 5 8.5 2.2
                $g.DrawPath($pen,$cupL); $g.DrawPath($pen,$cupR)
                $cupL.Dispose(); $cupR.Dispose()
            }
            'tick' {
                $pen.Width = 2.8
                $g.DrawLines($pen,(New-MBPoints 4.5,12.5,9.5,17.5,19.5,6.5))
            }
            'checkCircle' {
                $pen.Width = 2.0
                $g.DrawEllipse($pen,[single]2,[single]2,[single]20,[single]20)
                $g.DrawLines($pen,(New-MBPoints 7,12.5,10.5,16,17,8.5))
            }
            'checkFill' {
                $g.FillEllipse($brush,[single]1,[single]1,[single]22,[single]22)
                $innerColor = if ($null -ne $Inner -and $Inner.A -gt 0) { $Inner } else { [Drawing.Color]::FromArgb(8,40,30) }
                $inkPen = New-Object Drawing.Pen($innerColor,2.6)
                $inkPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
                $inkPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
                $inkPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
                $g.DrawLines($inkPen,(New-MBPoints 6.5,12.5,10.5,16.5,17.5,8))
                $inkPen.Dispose()
            }
            'arrowUp' {
                $pen.Width = 2.8
                $g.DrawLine($pen,[single]12,[single]20,[single]12,[single]5)
                $g.DrawLines($pen,(New-MBPoints 5.5,11.5,12,5,18.5,11.5))
            }
            'arrowDown' {
                $pen.Width = 2.8
                $g.DrawLine($pen,[single]12,[single]4,[single]12,[single]19)
                $g.DrawLines($pen,(New-MBPoints 5.5,12.5,12,19,18.5,12.5))
            }
            'bars' {
                $pen.Width = 2.6
                $g.DrawLine($pen,[single]3.5,[single]10,[single]3.5,[single]14)
                $g.DrawLine($pen,[single]8,[single]6,[single]8,[single]18)
                $g.DrawLine($pen,[single]12.5,[single]3,[single]12.5,[single]21)
                $g.DrawLine($pen,[single]17,[single]7,[single]17,[single]17)
                $g.DrawLine($pen,[single]21.5,[single]10,[single]21.5,[single]14)
            }
            'signal' {
                foreach ($bar in @(@(2.5,15,3.6,6.5),@(8,11,3.6,10.5),@(13.5,7,3.6,14.5),@(19,2.5,3.6,19))) {
                    $barPath = New-MBRoundPath $bar[0] $bar[1] $bar[2] $bar[3] 1.2
                    $g.FillPath($brush,$barPath); $barPath.Dispose()
                }
            }
            'clock' {
                $pen.Width = 2.0
                $g.DrawEllipse($pen,[single]2.5,[single]2.5,[single]19,[single]19)
                $g.DrawLines($pen,(New-MBPoints 12,7,12,12,15.5,14.2))
            }
            'refresh' {
                $pen.Width = 2.2
                $g.DrawArc($pen,[single]4,[single]4,[single]16,[single]16,40,270)
                $head = New-MBPoints 20.6,8.8,14.9,8.6,19.4,3.2
                $g.FillPolygon($brush,$head)
            }
            'info' {
                $pen.Width = 2.0
                $g.DrawEllipse($pen,[single]2,[single]2,[single]20,[single]20)
                $g.FillEllipse($brush,[single]10.8,[single]6,[single]2.4,[single]2.4)
                $g.DrawLine($pen,[single]12,[single]10.5,[single]12,[single]17)
            }
            'warn' {
                $pen.Width = 2.0
                $g.DrawLines($pen,(New-MBPoints 12,3,22,20.5,2,20.5,12,3))
                $g.DrawLine($pen,[single]12,[single]9.5,[single]12,[single]14.5)
                $g.FillEllipse($brush,[single]10.9,[single]16.4,[single]2.2,[single]2.2)
            }
            'pause' {
                $barA = New-MBRoundPath 5.5 4 4.2 16 1.4
                $barB = New-MBRoundPath 14.3 4 4.2 16 1.4
                $g.FillPath($brush,$barA); $g.FillPath($brush,$barB)
                $barA.Dispose(); $barB.Dispose()
            }
            'play' {
                $g.FillPolygon($brush,(New-MBPoints 7,4,19,12,7,20))
            }
            'wave' {
                $pen.Width = 2.4
                $g.DrawLines($pen,(New-MBPoints 1.5,12,6,12,9,4.5,13,19.5,16.5,8,19,12,22.5,12))
            }
            'gear' {
                $gearPath = New-Object Drawing.Drawing2D.GraphicsPath([Drawing.Drawing2D.FillMode]::Alternate)
                $pts = New-Object 'System.Collections.Generic.List[Drawing.PointF]'
                $radii = @(7.6,7.6,10.2,10.2)
                for ($i = 0; $i -lt 32; $i++) {
                    $angle = ((-90.0 + ($i * 11.25)) * [Math]::PI / 180.0)
                    $radius = $radii[$i % 4]
                    $pts.Add([Drawing.PointF]::new([single](12 + [Math]::Cos($angle) * $radius),[single](12 + [Math]::Sin($angle) * $radius)))
                }
                $gearPath.AddPolygon($pts.ToArray())
                $gearPath.AddEllipse([single]8.6,[single]8.6,[single]6.8,[single]6.8)
                $g.FillPath($brush,$gearPath)
                $gearPath.Dispose()
            }
        }
    } finally {
        $pen.Dispose(); $brush.Dispose()
        $g.Restore($saved)
    }
}

$titleBar = New-Object Windows.Forms.Panel
$titleBar.Location = [Drawing.Point]::new(8,8)
$titleBar.Size = New-Object Drawing.Size(674,52)
$titleBar.BackColor = $script:uiBg
$form.Controls.Add($titleBar)
$titleText = New-Object Windows.Forms.Label
$titleText.Text = ('MicBridge APO · ' + $appVersion)
$titleText.Location = [Drawing.Point]::new(70,9)
$titleText.Size = New-Object Drawing.Size(420,34)
$titleText.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
$titleText.ForeColor = $script:softWhite
$titleText.BackColor = $script:uiBg
$titleText.TextAlign = 'MiddleLeft'
$titleBar.Controls.Add($titleText)
$brandIcon = New-Object Windows.Forms.Panel
$brandIcon.Location = [Drawing.Point]::new(22,8)
$brandIcon.Size = New-Object Drawing.Size(38,38)
$brandIcon.BackColor = $script:uiBg
$brandIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $blue = New-Object Drawing.Drawing2D.LinearGradientBrush([Drawing.Rectangle]::new(0,0,37,37),(MBC 40 128 255),(MBC 12 84 205),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillEllipse($blue,0,0,36,36); $blue.Dispose()
    Draw-MBIcon $g 'wave' 7 7 22 ([Drawing.Color]::White) $null
})
$titleBar.Controls.Add($brandIcon)

$minButton = New-Object Windows.Forms.Label
$minButton.Text = ''; $minButton.Size = New-Object Drawing.Size(44,34)
$minButton.Location = [Drawing.Point]::new(566,9)
$minButton.BackColor = $script:uiBg
$minButton.ForeColor = MBC 190 205 228
$minButton.Cursor = [Windows.Forms.Cursors]::Hand
$minButton.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen($sender.ForeColor,1.7)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $cx = [int]($sender.Width / 2); $cy = [int]($sender.Height / 2)
    $g.DrawLine($pen,($cx - 7),$cy,($cx + 7),$cy)
    $pen.Dispose()
})
$minButton.Add_MouseEnter({ $minButton.BackColor = MBC 28 42 66; $minButton.ForeColor = [Drawing.Color]::White })
$minButton.Add_MouseLeave({ $minButton.BackColor = $script:uiBg; $minButton.ForeColor = MBC 190 205 228 })
$minButton.Add_Click({ $form.WindowState = 'Minimized' })
$titleBar.Controls.Add($minButton)
$closeButton = New-Object Windows.Forms.Label
$closeButton.Text = ''; $closeButton.Size = New-Object Drawing.Size(44,34)
$closeButton.Location = [Drawing.Point]::new(616,9)
$closeButton.BackColor = $script:uiBg
$closeButton.ForeColor = MBC 190 205 228
$closeButton.Cursor = [Windows.Forms.Cursors]::Hand
$closeButton.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $pen = New-Object Drawing.Pen($sender.ForeColor,1.7)
    $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $cx = [int]($sender.Width / 2); $cy = [int]($sender.Height / 2)
    $g.DrawLine($pen,($cx - 6),($cy - 6),($cx + 6),($cy + 6))
    $g.DrawLine($pen,($cx + 6),($cy - 6),($cx - 6),($cy + 6))
    $pen.Dispose()
})
$closeButton.Add_MouseEnter({ $closeButton.BackColor = MBC 150 48 62; $closeButton.ForeColor = [Drawing.Color]::White })
$closeButton.Add_MouseLeave({ $closeButton.BackColor = $script:uiBg; $closeButton.ForeColor = MBC 190 205 228 })
$closeButton.Add_Click({ $form.Close() })
$titleBar.Controls.Add($closeButton)
$titleBar.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })
$titleText.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })
$brandIcon.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { [MicBridgeDeviceWindowDrag]::BeginDrag($form.Handle) } })

# Two-page shell. The native TabControl header was replaced by one custom pill
# bar so the track, pills, icons and labels are drawn identically on every
# Windows version (the native header kept leaking pale frames and fixed tab
# sizes). $statusTab / $deviceTab keep their names; only the container changed.
$script:activeTab = 0
$script:pageTop = 134
$tabBar = New-Object Windows.Forms.Panel
$tabBar.Location = [Drawing.Point]::new(77,64)
$tabBar.Size = New-Object Drawing.Size(536,64)
$tabBar.BackColor = $script:uiBg
$tabBar.Cursor = [Windows.Forms.Cursors]::Hand
$form.Controls.Add($tabBar)
$script:tabLabels = @('الحالة','اختيار الأجهزة')
$script:tabFont = New-Object Drawing.Font('Segoe UI Semibold',12)

$tabBar.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $w = $sender.Width; $h = $sender.Height

    # One dark rounded track holds both pills.
    $track = New-MBRoundPath 0.5 0.5 ($w - 2) ($h - 2) (($h - 2) / 2)
    $trackBrush = New-Object Drawing.SolidBrush((MBC 13 22 39))
    $g.FillPath($trackBrush,$track); $trackBrush.Dispose()
    $trackPen = New-Object Drawing.Pen((MBC 34 50 80),1.0)
    $g.DrawPath($trackPen,$track); $trackPen.Dispose(); $track.Dispose()

    $pillW = ($w - 16 - 4) / 2.0
    $pillH = $h - 16
    for ($i = 0; $i -lt 2; $i++) {
        $selected = ($script:activeTab -eq $i)
        $px = 8 + ($i * ($pillW + 4))
        $pillPath = New-MBRoundPath $px 8 $pillW $pillH ($pillH / 2)
        $pillRect = [Drawing.RectangleF]::new([single]$px,[single]8,[single]$pillW,[single]$pillH)
        if ($selected) {
            $fill = New-Object Drawing.Drawing2D.LinearGradientBrush($pillRect,(MBC 52 142 255),(MBC 20 78 190),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
            $g.FillPath($fill,$pillPath); $fill.Dispose()
            foreach ($glow in @(@{A=26;W=6.0},@{A=60;W=3.0},@{A=130;W=1.3})) {
                $glowPen = New-Object Drawing.Pen((MBC 90 168 255 $glow.A),[single]$glow.W)
                $glowPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
                $g.DrawPath($glowPen,$pillPath); $glowPen.Dispose()
            }
        } else {
            $fill = New-Object Drawing.SolidBrush((MBC 18 29 49))
            $g.FillPath($fill,$pillPath); $fill.Dispose()
        }
        $pillPath.Dispose()

        $textColor = if ($selected) { [Drawing.Color]::White } else { MBC 151 165 185 }
        $label = [string]$script:tabLabels[$i]
        $textW = [Windows.Forms.TextRenderer]::MeasureText($g,$label,$script:tabFont,[Drawing.Size]::new(400,40),([Windows.Forms.TextFormatFlags]::NoPadding)).Width
        $iconSize = 26; $gap = 12
        $groupW = $iconSize + $gap + $textW
        $left = $px + (($pillW - $groupW) / 2.0)
        $centerY = 8 + ($pillH / 2.0)
        $kind = if ($i -eq 0) { 'wave' } else { 'gear' }
        Draw-MBIcon $g $kind $left ($centerY - ($iconSize / 2.0)) $iconSize $textColor $null
        $textRect = [Drawing.Rectangle]::new([int]($left + $iconSize + $gap),8,($textW + 6),[int]$pillH)
        $flags = [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::NoPadding -bor [Windows.Forms.TextFormatFlags]::RightToLeft
        [Windows.Forms.TextRenderer]::DrawText($g,$label,$script:tabFont,$textRect,$textColor,$flags)
    }
})

$statusTab = New-Object Windows.Forms.Panel
$statusTab.Location = [Drawing.Point]::new(8,$script:pageTop)
$statusTab.Size = New-Object Drawing.Size(674,($form.ClientSize.Height - $script:pageTop - 8))
$statusTab.Anchor = 'Top,Bottom,Left,Right'
$statusTab.AutoScroll = $true
$statusTab.AutoScrollMinSize = New-Object Drawing.Size(0,744)
$statusTab.BackColor = $script:uiBg
$deviceTab = New-Object Windows.Forms.Panel
$deviceTab.Location = [Drawing.Point]::new(8,$script:pageTop)
$deviceTab.Size = New-Object Drawing.Size(674,($form.ClientSize.Height - $script:pageTop - 8))
$deviceTab.Anchor = 'Top,Bottom,Left,Right'
$deviceTab.AutoScroll = $false
$deviceTab.BackColor = $script:uiBg
$deviceTab.Visible = $false
$form.Controls.Add($statusTab)
$form.Controls.Add($deviceTab)
if ($null -ne $doubleBufferedProperty) { foreach ($surface in @($tabBar,$deviceTab,$statusTab,$titleBar)) { [void]$doubleBufferedProperty.SetValue($surface,$true,$null) } }

function Set-ActiveTab([int]$Index) {
    $script:activeTab = $Index
    if ($Index -eq 0) {
        $deviceTab.Visible = $false
        $statusTab.Visible = $true
    } else {
        $statusTab.Visible = $false
        $deviceTab.Visible = $true
        if ($null -ne $script:layoutDevicePage) { & $script:layoutDevicePage }
    }
    $tabBar.Invalidate()
}
$tabBar.Add_MouseClick({
    param($sender,$mouseArgs)
    if ($mouseArgs.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    $target = if ($mouseArgs.X -lt ($sender.Width / 2)) { 0 } else { 1 }
    if ($target -ne $script:activeTab) { Set-ActiveTab $target }
})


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
# ----- Device page: header card -------------------------------------------
$header = New-Object Windows.Forms.Panel
$header.Location = [Drawing.Point]::new(18,6)
$header.Size = New-Object Drawing.Size(638,140)
$header.BackColor = $script:uiBg
Set-MBSurface $header 22 $script:cardTop $script:cardBottom $script:cardBorder 1.0 ([Drawing.Color]::Transparent)
$deviceTab.Controls.Add($header)

$iconCircle = New-Object Windows.Forms.Panel
$iconCircle.Location = [Drawing.Point]::new(22,14)
$iconCircle.Size = New-Object Drawing.Size(112,112)
$iconCircle.BackColor = [Drawing.Color]::Transparent
$iconCircle.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    foreach ($ring in @(@{I=1;A=18;W=3.0},@{I=5;A=34;W=2.4})) {
        $p = New-Object Drawing.Pen((MBC 47 120 255 $ring.A),[single]$ring.W)
        $g.DrawEllipse($p,$ring.I,$ring.I,(110 - (2 * $ring.I)),(110 - (2 * $ring.I)))
        $p.Dispose()
    }
    $fill = New-Object Drawing.Drawing2D.LinearGradientBrush([Drawing.Rectangle]::new(10,10,92,92),(MBC 20 44 104),(MBC 12 28 70),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillEllipse($fill,10,10,92,92); $fill.Dispose()
    $ringPen = New-Object Drawing.Pen((MBC 52 128 255),2.4)
    $g.DrawEllipse($ringPen,10,10,92,92); $ringPen.Dispose()
    Draw-MBIcon $g 'headset' 29 29 54 (MBC 62 146 255) $null
})
$header.Controls.Add($iconCircle)

$title = New-Object Windows.Forms.Label
$title.Location = [Drawing.Point]::new(152,26)
$title.Size = New-Object Drawing.Size(470,44)
$title.Text = 'اختر الميكروفون'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold',20)
$title.ForeColor = $script:softWhite
$title.BackColor = [Drawing.Color]::Transparent
$title.TextAlign = 'MiddleLeft'
$header.Controls.Add($title)

$subtitle = New-Object Windows.Forms.Label
$subtitle.Location = [Drawing.Point]::new(152,74)
$subtitle.Size = New-Object Drawing.Size(460,50)
$subtitle.Text = 'حدد جهاز الالتقاط الذي تريد استخدامه، ثم تحقق من صلاحيته قبل تطبيق المعالجة.'
$subtitle.Font = New-Object Drawing.Font('Segoe UI',10.5)
$subtitle.ForeColor = $script:mutedText
$subtitle.BackColor = [Drawing.Color]::Transparent
$subtitle.TextAlign = 'TopLeft'
$header.Controls.Add($subtitle)

# ----- Device page: footer (refresh action on the left, last update on the right)
$refresh = New-Object Windows.Forms.Label
$refresh.Text = 'تحديث القائمة'
$refresh.Location = [Drawing.Point]::new(18,780)
$refresh.Size = New-Object Drawing.Size(190,30)
$refresh.Anchor = 'Bottom,Left'
$refresh.Font = New-Object Drawing.Font('Segoe UI Semibold',10)
$refresh.Padding = New-Object Windows.Forms.Padding(34,0,0,0)
$refresh.BackColor = $script:uiBg
$refresh.ForeColor = MBC 110 177 255
$refresh.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
$refresh.Cursor = [Windows.Forms.Cursors]::Hand
$refresh.Add_Paint({
    param($sender,$paintArgs)
    Draw-MBIcon $paintArgs.Graphics 'refresh' 4 3 24 $sender.ForeColor $null
})
$refresh.Add_MouseEnter({ if ($refresh.Enabled) { $refresh.ForeColor = MBC 160 205 255 } })
$refresh.Add_MouseLeave({ if ($refresh.Enabled) { $refresh.ForeColor = MBC 110 177 255 } })
$refresh.Add_EnabledChanged({ $refresh.ForeColor = if ($refresh.Enabled) { MBC 110 177 255 } else { MBC 80 95 115 } })
$deviceTab.Controls.Add($refresh)

$lblDevLastUpdate = New-Object Windows.Forms.Label
$lblDevLastUpdate.Text = 'آخر تحديث: بانتظار بيانات المحرك'
$lblDevLastUpdate.Location = [Drawing.Point]::new(396,780)
$lblDevLastUpdate.Size = New-Object Drawing.Size(260,30)
$lblDevLastUpdate.Anchor = 'Bottom,Right'
$lblDevLastUpdate.Font = New-Object Drawing.Font('Segoe UI',9.5)
$lblDevLastUpdate.Padding = New-Object Windows.Forms.Padding(0,0,34,0)
$lblDevLastUpdate.BackColor = $script:uiBg
$lblDevLastUpdate.ForeColor = $script:mutedText
$lblDevLastUpdate.TextAlign = [Drawing.ContentAlignment]::MiddleRight
$lblDevLastUpdate.Add_Paint({
    param($sender,$paintArgs)
    Draw-MBIcon $paintArgs.Graphics 'clock' ($sender.Width - 28) 4 22 (MBC 125 190 255) $null
})
$deviceTab.Controls.Add($lblDevLastUpdate)

# ----- Device page: discovered-devices bar ----------------------------------
$deviceCountBar = New-Object Windows.Forms.Panel
$deviceCountBar.Location = [Drawing.Point]::new(18,154)
$deviceCountBar.Size = New-Object Drawing.Size(638,48)
$deviceCountBar.BackColor = $script:uiBg
Set-MBSurface $deviceCountBar 16 $script:cardTop $script:cardBottom $script:cardBorder 1.0 ([Drawing.Color]::Transparent)
$deviceTab.Controls.Add($deviceCountBar)
$deviceSectionTitle = New-Object Windows.Forms.Label
$deviceSectionTitle.Location = [Drawing.Point]::new(22,4)
$deviceSectionTitle.Size = New-Object Drawing.Size(300,40)
$deviceSectionTitle.Text = 'أجهزة الالتقاط المكتشفة'
$deviceSectionTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',11.5)
$deviceSectionTitle.ForeColor = $script:softWhite
$deviceSectionTitle.BackColor = [Drawing.Color]::Transparent
$deviceSectionTitle.TextAlign = 'MiddleLeft'
$deviceCountBar.Controls.Add($deviceSectionTitle)
$countPill = New-Object Windows.Forms.Panel
$countPill.Size = New-Object Drawing.Size(120,32)
$countPill.Location = [Drawing.Point]::new(502,8)
$countPill.BackColor = $script:uiBg
Set-MBSurface $countPill 16 (MBC 28 52 96) (MBC 22 42 80) (MBC 44 78 138) 1.0 ([Drawing.Color]::Transparent)
$deviceCountBar.Controls.Add($countPill)
$countLabel = New-Object Windows.Forms.Label
$countLabel.Dock = 'Fill'
$countLabel.TextAlign = 'MiddleCenter'
$countLabel.ForeColor = MBC 140 190 255
$countLabel.BackColor = [Drawing.Color]::Transparent
$countLabel.Font = New-Object Drawing.Font('Segoe UI Semibold',9.5)
$countLabel.Add_TextChanged({
    $measured = [Windows.Forms.TextRenderer]::MeasureText([string]$countLabel.Text,$countLabel.Font).Width
    $pillWidth = [Math]::Min(440,[Math]::Max(80,($measured + 36)))
    $countPill.Width = $pillWidth
    $countPill.Left = 638 - 14 - $pillWidth
    $countPill.Invalidate()
})
$countPill.Controls.Add($countLabel)

# ----- Device page: list of capture devices ---------------------------------
# The list is 17px wider than the cards so the (hover-only) native scrollbar
# lives in the right margin instead of squeezing the cards.
$list = New-Object Windows.Forms.FlowLayoutPanel
$list.Location = [Drawing.Point]::new(18,210)
$list.Size = New-Object Drawing.Size(655,400)
$list.Anchor = 'Top,Bottom,Left,Right'
$list.AutoScroll = $true
$list.WrapContents = $false
$list.FlowDirection = 'TopDown'
$list.BackColor = $script:uiBg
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

# ----- Device page: verification card ---------------------------------------
$verificationCard = New-Object Windows.Forms.Panel
$verificationCard.Location = [Drawing.Point]::new(18,640)
$verificationCard.Size = New-Object Drawing.Size(638,84)
$verificationCard.Anchor = 'Bottom,Left,Right'
$verificationCard.BackColor = $script:uiBg
Set-MBSurface $verificationCard 20 (MBC 27 43 63) (MBC 17 29 47) (MBC 55 75 105) 1.5 ([Drawing.Color]::Transparent)
$deviceTab.Controls.Add($verificationCard)

$verificationCardIcon = New-Object Windows.Forms.Panel
$verificationCardIcon.Size = New-Object Drawing.Size(56,56)
$verificationCardIcon.Location = [Drawing.Point]::new(190,14)
$verificationCardIcon.Tag = 'Initial'
$verificationCardIcon.BackColor = [Drawing.Color]::Transparent
$verificationCardIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $state = [string]$sender.Tag
    switch ($state) {
        'Verified' {
            $fill = New-Object Drawing.SolidBrush((MBC 214 240 229))
            $g.FillEllipse($fill,2,2,52,52); $fill.Dispose()
            $pen = New-Object Drawing.Pen((MBC 18 84 62),4.2)
            $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round; $pen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
            $g.DrawLines($pen,(New-MBPoints 16,29,25,38,41,18))
            $pen.Dispose()
        }
        'Verifying' {
            $fill = New-Object Drawing.SolidBrush((MBC 35 75 116))
            $g.FillEllipse($fill,2,2,52,52); $fill.Dispose()
            $pen = New-Object Drawing.Pen((MBC 150 205 255),3.6)
            $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
            $g.DrawArc($pen,14,14,28,28,-90,270)
            $pen.Dispose()
        }
        { $_ -eq 'Error' -or $_ -eq 'Failed' } {
            $fill = New-Object Drawing.SolidBrush((MBC 119 45 58))
            $g.FillEllipse($fill,2,2,52,52); $fill.Dispose()
            $pen = New-Object Drawing.Pen((MBC 255 220 225),4.0)
            $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
            $g.DrawLine($pen,19,19,37,37); $g.DrawLine($pen,37,19,19,37)
            $pen.Dispose()
        }
        default {
            $fill = New-Object Drawing.SolidBrush((MBC 37 61 78))
            $g.FillEllipse($fill,2,2,52,52); $fill.Dispose()
            $pen = New-Object Drawing.Pen((MBC 151 169 198),2.4)
            $g.DrawEllipse($pen,17,17,22,22)
            $pen.Dispose()
        }
    }
})
$verificationCard.Controls.Add($verificationCardIcon)
$verificationIconCircle = $verificationCardIcon

$verificationCardTitle = New-Object Windows.Forms.Label
$verificationCardTitle.Location = [Drawing.Point]::new(268,14)
$verificationCardTitle.Size = New-Object Drawing.Size(300,30)
$verificationCardTitle.Text = 'لم يتم التحقق بعد'
$verificationCardTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',13.5)
$verificationCardTitle.ForeColor = MBC 220 232 250
$verificationCardTitle.BackColor = [Drawing.Color]::Transparent
$verificationCardTitle.TextAlign = 'MiddleLeft'
$verificationCardTitle.AutoEllipsis = $true
$verificationCard.Controls.Add($verificationCardTitle)
$verificationCardSubtitle = New-Object Windows.Forms.Label
$verificationCardSubtitle.Location = [Drawing.Point]::new(268,46)
$verificationCardSubtitle.Size = New-Object Drawing.Size(300,24)
$verificationCardSubtitle.Text = 'حدد ميكروفونًا لبدء فحص هويته وحالته'
$verificationCardSubtitle.Font = New-Object Drawing.Font('Segoe UI',10)
$verificationCardSubtitle.ForeColor = $script:mutedText
$verificationCardSubtitle.BackColor = [Drawing.Color]::Transparent
$verificationCardSubtitle.TextAlign = 'MiddleLeft'
$verificationCardSubtitle.AutoEllipsis = $true
$verificationCard.Controls.Add($verificationCardSubtitle)
$script:verificationToolTip = New-Object Windows.Forms.ToolTip
$script:verificationToolTip.AutoPopDelay = 15000
$script:verificationToolTip.InitialDelay = 450
$script:verificationToolTip.ReshowDelay = 150

# Icon + two text lines are centred as one group inside the card.
function Update-VerificationLayout {
    $titleWidth = [Windows.Forms.TextRenderer]::MeasureText([string]$verificationCardTitle.Text,$verificationCardTitle.Font).Width
    $subtitleWidth = [Windows.Forms.TextRenderer]::MeasureText([string]$verificationCardSubtitle.Text,$verificationCardSubtitle.Font).Width
    $textWidth = [Math]::Min(380,([Math]::Max($titleWidth,$subtitleWidth) + 8))
    $groupWidth = 56 + 22 + $textWidth
    $left = [int][Math]::Max(16,(($verificationCard.Width - $groupWidth) / 2))
    $verificationCardIcon.Location = [Drawing.Point]::new($left,[int](($verificationCard.Height - 56) / 2))
    $verificationCardTitle.SetBounds(($left + 78),14,$textWidth,30)
    $verificationCardSubtitle.SetBounds(($left + 78),46,$textWidth,24)
}

function Set-VerificationSurface($Top,$Bottom,$Border) {
    $style = $script:surfaceStyles[$verificationCard]
    if ($null -ne $style) { $style.Top = $Top; $style.Bottom = $Bottom; $style.Border = $Border }
    $verificationCard.Invalidate()
}

function Update-VerificationCard {
    $result = $script:lastVerificationResult
    $state = if ($null -eq $result) { 'Initial' } else { [string]$result.Status }
    switch ($state) {
        'Verifying' {
            Set-VerificationSurface (MBC 24 61 91) (MBC 15 35 61) (MBC 65 145 230)
            $verificationCardIcon.Tag = 'Verifying'
            $verificationCardTitle.Text = 'جارٍ التحقق من الجهاز'
            $verificationCardSubtitle.Text = 'يتم فحص هوية الميكروفون وحالة تشغيله'
            $verificationCardTitle.ForeColor = MBC 220 236 255
            $verificationCardSubtitle.ForeColor = MBC 190 214 245
        }
        'Disconnected' {
            Set-VerificationSurface (MBC 82 39 52) (MBC 45 25 38) (MBC 190 75 91)
            $verificationCardIcon.Tag = 'Failed'
            $verificationCardTitle.Text = 'الميكروفون المحدد غير متصل'
            $verificationCardSubtitle.Text = 'تم الاحتفاظ بالاختيار؛ ستُعاد قراءة حالة APO تلقائياً عند عودته'
            $verificationCardTitle.ForeColor = MBC 255 220 224
            $verificationCardSubtitle.ForeColor = MBC 255 190 198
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
            Set-VerificationSurface (MBC 20 78 62) (MBC 13 52 44) (MBC 39 200 140)
            $verificationCardIcon.Tag = 'Verified'
            $verificationCardTitle.ForeColor = $script:okGreen
            $verificationCardSubtitle.ForeColor = MBC 245 248 255
        }
        'Initial' {
            Set-VerificationSurface (MBC 27 43 63) (MBC 17 29 47) (MBC 55 75 105)
            $verificationCardIcon.Tag = 'Initial'
            $verificationCardTitle.Text = 'لم يتم التحقق بعد'
            $verificationCardSubtitle.Text = 'حدد ميكروفونًا لبدء فحص هويته وحالته'
            $verificationCardTitle.ForeColor = MBC 220 232 250
            $verificationCardSubtitle.ForeColor = $script:mutedText
        }
        default {
            Set-VerificationSurface (MBC 82 39 52) (MBC 45 25 38) (MBC 190 75 91)
            $verificationCardIcon.Tag = 'Error'
            $verificationCardTitle.Text = 'تعذّر التحقق من الجهاز'
            $detail = [string]$result.Detail
            if ([string]::IsNullOrWhiteSpace($detail)) { $detail = [string]$result.Status }
            $verificationCardSubtitle.Text = $detail
            $verificationCardTitle.ForeColor = MBC 255 220 225
            $verificationCardSubtitle.ForeColor = MBC 255 190 198
        }
    }
    $verificationCardIcon.Invalidate()
    Update-VerificationLayout
    if ($null -ne $script:verificationToolTip) {
        $script:verificationToolTip.SetToolTip($verificationCardSubtitle,[string]$verificationCardSubtitle.Text)
    }
}

# ----- Device page: transient notice line + apply button --------------------
$notice = New-Object Windows.Forms.Label
$notice.Location = [Drawing.Point]::new(18,614)
$notice.Size = New-Object Drawing.Size(638,22)
$notice.Anchor = 'Bottom,Left,Right'
$notice.Font = New-Object Drawing.Font('Segoe UI',9)
$notice.Text = 'اختر جهازاً للتحقق منه؛ لن تُطبّق المعالجة إلا بعد نجاح التحقق.'
$notice.ForeColor = $script:mutedText
$notice.BackColor = $script:uiBg
$notice.TextAlign = 'MiddleCenter'
$notice.AutoEllipsis = $true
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
$apply.Text = '✓  تطبيق المعالجة على الجهاز'
$apply.Location = [Drawing.Point]::new(64,732)
$apply.Size = New-Object Drawing.Size(546,58)
$apply.Anchor = 'Bottom,Left,Right'
$apply.Enabled = $false
$apply.FlatStyle = 'Flat'
$apply.FlatAppearance.BorderSize = 0
$apply.UseVisualStyleBackColor = $false
$apply.BackColor = $script:uiBg
$apply.ForeColor = [Drawing.Color]::White
$apply.FlatAppearance.MouseOverBackColor = $script:uiBg
$apply.FlatAppearance.MouseDownBackColor = $script:uiBg
$apply.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
$apply.Tag = 'Normal'
$apply.Add_MouseEnter({ $apply.Tag = 'Hover'; $apply.Invalidate() })
$apply.Add_MouseLeave({ $apply.Tag = 'Normal'; $apply.Invalidate() })
$apply.Add_MouseDown({ param($sender,$mouseArgs) if ($mouseArgs.Button -eq [Windows.Forms.MouseButtons]::Left) { $apply.Tag = 'Pressed'; $apply.Invalidate() } })
$apply.Add_MouseUp({ $apply.Tag = 'Hover'; $apply.Invalidate() })
$apply.Add_EnabledChanged({ $apply.Invalidate() })
$apply.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear($script:uiBg)
    $state = [string]$sender.Tag
    if (-not $sender.Enabled) {
        $top = MBC 44 60 74; $bottom = MBC 31 43 56; $edge = MBC 62 82 96; $textColor = MBC 137 157 171
    } elseif ($state -eq 'Pressed') {
        $top = MBC 46 190 126; $bottom = MBC 34 158 106; $edge = MBC 120 240 190; $textColor = MBC 6 38 28
    } elseif ($state -eq 'Hover') {
        $top = MBC 118 246 186; $bottom = MBC 66 220 150; $edge = MBC 170 255 220; $textColor = MBC 6 38 28
    } else {
        $top = MBC 96 238 172; $bottom = MBC 52 208 140; $edge = MBC 150 250 205; $textColor = MBC 6 38 28
    }
    $path = New-MBRoundPath 2 2 ($sender.Width - 5) ($sender.Height - 5) (($sender.Height - 5) / 2)
    $rect = [Drawing.RectangleF]::new(2,2,($sender.Width - 5),($sender.Height - 5))
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$top,$bottom,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $pen = New-Object Drawing.Pen($edge,1.2)
    $g.FillPath($brush,$path)
    $g.DrawPath($pen,$path)
    $brush.Dispose(); $pen.Dispose(); $path.Dispose()
    # The check mark is drawn as a vector icon after the label; strip any glyph prefix.
    $label = ([string]$sender.Text) -replace '^[\u2713\u2714\s]+',''
    $textWidth = [Windows.Forms.TextRenderer]::MeasureText($g,$label,$sender.Font,[Drawing.Size]::new(600,40),([Windows.Forms.TextFormatFlags]::NoPadding)).Width
    $iconSize = 24; $gap = 12
    $groupWidth = $textWidth + $gap + $iconSize
    $left = [int](($sender.Width - $groupWidth) / 2)
    $flags = [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::NoPadding -bor [Windows.Forms.TextFormatFlags]::RightToLeft
    [Windows.Forms.TextRenderer]::DrawText($g,$label,$sender.Font,[Drawing.Rectangle]::new($left,0,($textWidth + 4),$sender.Height),$textColor,$flags)
    Draw-MBIcon $g 'tick' ($left + $textWidth + $gap) (($sender.Height - $iconSize) / 2.0) $iconSize $textColor $null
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
    # again. Keep the last apply receipt internally, but never display it as a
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
            $card.Size = New-Object Drawing.Size(638,84)
            $card.Margin = New-Object Windows.Forms.Padding(0,0,0,8)
            $card.BackColor = $script:uiBg
            if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($card,$true,$null) }
            $card.Add_Paint({
                param($sender,$paintArgs)
                $selected = ($sender.Tag -eq $true)
                if ($selected) {
                    Paint-MBSurface $paintArgs.Graphics $sender.Width $sender.Height 20 (MBC 22 70 62) (MBC 14 44 44) (MBC 62 232 165) 1.8 (MBC 62 232 165 38)
                } else {
                    Paint-MBSurface $paintArgs.Graphics $sender.Width $sender.Height 20 (MBC 27 40 64) (MBC 18 28 48) (MBC 52 72 108) 1.0 ([Drawing.Color]::Transparent)
                }
            })

            # Vector microphone / headset icon (no circle background), accent follows selection.
            $deviceIcon = New-Object Windows.Forms.Panel
            $deviceIcon.Name = 'deviceIcon'
            $deviceIcon.Location = [Drawing.Point]::new(24,22)
            $deviceIcon.Size = New-Object Drawing.Size(40,40)
            $deviceIcon.BackColor = [Drawing.Color]::Transparent
            $deviceIcon.Tag = $(if ([string]$device.Name -match '(?i)headset|headphone|bluetooth|earbud|airpods|سماع') { 'headset' } else { 'mic' })
            $deviceIcon.Add_Paint({
                param($sender,$paintArgs)
                $isSelected = ($sender.Parent.Tag -eq $true)
                $accent = if ($isSelected) { MBC 62 232 165 } else { MBC 128 150 192 }
                Draw-MBIcon $paintArgs.Graphics ([string]$sender.Tag) 3 3 34 $accent $null
            })
            $card.Controls.Add($deviceIcon)

            $check = New-Object MicBridge.ThemedCheckBox
            $check.Name = 'deviceCheck'
            $check.Location = [Drawing.Point]::new(586,28)
            $check.Size = New-Object Drawing.Size(28,28)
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
                    # Give every explicit uncheck a correlation ID, including
                    # requests that are refused or find APO already absent.
                    $detachOperationId = [guid]::NewGuid().ToString('D')
                    Write-UiLog -Stage 'Detach.Request' -Outcome 'RECEIVED' -Detail ('operationId="{0}" endpointId="{1}" phase="presence-preflight"' -f $detachOperationId,($changedEndpointId -replace '"','\"'))
                    $presence = Get-MBEndpointMicBridgePresence -EndpointId $changedEndpointId
                    if ($presence.State -ne 'Absent') {
                        Write-UiLog -Stage 'Detach.Request' -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}" presence={2} detail="{3}"' -f $detachOperationId,($changedEndpointId -replace '"','\"'),$presence.State,($presence.Detail -replace '[
	]+',' ' -replace '"','\"'))
                        $reason = if ($presence.State -eq 'Present') { 'Safe endpoint detach executor is not implemented; no Registry or ACL changes were attempted.' } else { 'Endpoint ownership/presence could not be established safely; detach was refused without system changes.' }
                        Write-UiLog -Stage 'Detach.Refusal' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}" evidence="{3}"' -f $detachOperationId,($changedEndpointId -replace '"','\"'),$reason,($presence.Detail -replace '[
	]+',' ' -replace '"','\"'))
                        $script:suppressSelectionEvents = $true
                        try { $sender.Checked = $true } finally { $script:suppressSelectionEvents = $false }
                        Show-TransientNotice ('لم تتم إزالة APO من هذا الميكروفون. ' + $reason)
                        return
                    }
                    Write-UiLog -Stage 'Detach.Request' -Outcome 'NOT_INSTALLED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}"' -f $detachOperationId,($changedEndpointId -replace '"','\"'),($presence.Detail -replace '"','\"'))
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
                $script:lastApplyResult = $null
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
            $name.Location = [Drawing.Point]::new(84,13)
            $name.Size = New-Object Drawing.Size(400,30)
            $name.Text = [string]$device.Name
            $name.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
            $name.ForeColor = $script:softWhite
            $name.BackColor = [Drawing.Color]::Transparent
            $name.TextAlign = 'MiddleLeft'
            $name.AutoEllipsis = $true
            $card.Controls.Add($name)

            # Sub line: device state + type (the endpoint id stays available as a tooltip).
            $deviceState = New-Object Windows.Forms.Label
            $deviceState.Name = 'deviceState'
            $deviceState.Location = [Drawing.Point]::new(84,45)
            $deviceState.Size = New-Object Drawing.Size(400,24)
            $deviceState.Font = New-Object Drawing.Font('Segoe UI',9.5)
            $deviceState.BackColor = [Drawing.Color]::Transparent
            $deviceState.TextAlign = 'MiddleLeft'
            $deviceState.AutoEllipsis = $true
            switch ([uint32]$device.State) {
                1 { $deviceState.Text = 'نشط • جهاز التقاط صوت'; $deviceState.ForeColor = $script:mutedText }
                2 { $deviceState.Text = 'معطل • جهاز التقاط صوت'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(255,184,112) }
                4 { $deviceState.Text = 'غير موجود • جهاز التقاط صوت'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
                8 { $deviceState.Text = 'غير متصل • جهاز التقاط صوت'; $deviceState.ForeColor = [Drawing.Color]::FromArgb(245,125,135) }
                default { $deviceState.Text = 'حالة أخرى • جهاز التقاط صوت'; $deviceState.ForeColor = $script:mutedText }
            }
            $card.Controls.Add($deviceState)

            $tip = New-Object Windows.Forms.ToolTip
            $tip.SetToolTip($name,[string]$device.Id)
            $tip.SetToolTip($deviceState,[string]$device.Id)

            # Selected pill. It also acts as the click target for the (hidden while
            # selected) checkbox so selection behaviour is unchanged.
            $selectedBadge = New-Object Windows.Forms.Label
            $selectedBadge.Name = 'selectedBadge'
            $selectedBadge.Location = [Drawing.Point]::new(496,22)
            $selectedBadge.Size = New-Object Drawing.Size(120,40)
            $selectedBadge.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
            $selectedBadge.ForeColor = [Drawing.Color]::FromArgb(6,40,30)
            $selectedBadge.BackColor = [Drawing.Color]::Transparent
            $selectedBadge.Cursor = [Windows.Forms.Cursors]::Hand
            $selectedBadge.Visible = $false
            $selectedBadge.Add_Click({
                param($sender,$clickArgs)
                $linkedCheck = $sender.Parent.Controls['deviceCheck']
                if ($null -ne $linkedCheck -and $linkedCheck.Enabled) { $linkedCheck.Checked = -not $linkedCheck.Checked }
            })
            $selectedBadge.Add_Paint({
                param($sender,$paintArgs)
                $g = $paintArgs.Graphics
                $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $r = [Drawing.RectangleF]::new(1,1,($sender.Width - 3),($sender.Height - 3))
                $p = New-MBRoundPath $r.X $r.Y $r.Width $r.Height ($r.Height / 2)
                $b = New-Object Drawing.Drawing2D.LinearGradientBrush($r,(MBC 70 238 176),(MBC 36 200 140),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
                $g.FillPath($b,$p)
                $pen = New-Object Drawing.Pen((MBC 150 255 215 150),1.0)
                $g.DrawPath($pen,$p)
                $pen.Dispose(); $b.Dispose(); $p.Dispose()
                # dark check disc on the left, label on the right
                $disc = New-Object Drawing.SolidBrush((MBC 10 96 70))
                $g.FillEllipse($disc,10,8,22,22); $disc.Dispose()
                $tick = New-Object Drawing.Pen((MBC 235 255 247),2.2)
                $tick.StartCap = [Drawing.Drawing2D.LineCap]::Round; $tick.EndCap = [Drawing.Drawing2D.LineCap]::Round; $tick.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
                $g.DrawLines($tick,(New-MBPoints 15.5,19.5,19,23,26,15))
                $tick.Dispose()
                $textRect = [Drawing.Rectangle]::new(36,0,($sender.Width - 44),$sender.Height)
                $flags = [Windows.Forms.TextFormatFlags]::HorizontalCenter -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::RightToLeft -bor [Windows.Forms.TextFormatFlags]::NoPadding
                [Windows.Forms.TextRenderer]::DrawText($g,'محدد',$sender.Font,$textRect,(MBC 6 40 30),$flags)
            })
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
$progress.Location = [Drawing.Point]::new(64,794)
$progress.Size = New-Object Drawing.Size(546,6)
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
    if ($pageHeight -lt 1) { return }
    $footerY = [Math]::Max(0,$pageHeight - 36)
    $applyY = [Math]::Max(210,$footerY - 16 - 58)
    $verificationY = [Math]::Max(210,$applyY - 10 - 84)
    $noticeY = $verificationY - 24
    $refresh.Location = [Drawing.Point]::new(18,$footerY)
    $lblDevLastUpdate.Location = [Drawing.Point]::new(396,$footerY)
    $apply.Location = [Drawing.Point]::new(64,$applyY)
    $progress.Location = [Drawing.Point]::new(64,($applyY + 61))
    $verificationCard.Location = [Drawing.Point]::new(18,$verificationY)
    $notice.Location = [Drawing.Point]::new(18,$noticeY)
    $list.Height = [Math]::Max(90,($noticeY - 4 - 210))
}
$deviceTab.Add_Resize({ if ($null -ne $script:layoutDevicePage) { & $script:layoutDevicePage } })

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
    try {
        $registryDeviceId = ConvertTo-MBMMDeviceCaptureRegistryId -EndpointId $EndpointId
    } catch {
        return [pscustomobject]@{ Success=$false; Detail=$_.Exception.Message; RegistryDeviceId='' }
    }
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
    $apply.Text = '✓  تطبيق المعالجة على الجهاز'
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
        $apply.Text = '✓  APO مطبق على هذا الميكروفون'
        $apply.BackColor = [Drawing.Color]::FromArgb(24,116,86)
        $apply.ForeColor = [Drawing.Color]::FromArgb(235,255,246)
        $apply.Visible = $true
        $apply.Enabled = $false
        Write-UiLog -Stage 'ApplyButton.State' -Outcome 'ALREADY_APPLIED' -Detail ('endpointId="{0}" registryDeviceId="{1}"' -f ($endpointId -replace '"','\\"'),$binding.RegistryDeviceId)
        return
    }

    $presence = Get-MBEndpointMicBridgePresence -EndpointId $endpointId
    if ($presence.State -eq 'Absent') {
        if ($null -ne $script:lastApplyResult -and
            [string]::Equals([string]$script:lastApplyResult.EndpointId,$endpointId,[StringComparison]::OrdinalIgnoreCase)) {
            $script:lastApplyResult = $null
        }
        $apply.Visible = $true
        $apply.Enabled = $true
        Write-UiLog -Stage 'ApplyButton.State' -Outcome 'READY_TO_APPLY' -Detail ('endpointId="{0}" reason="fresh endpoint check found no MicBridge CLSID"' -f ($endpointId -replace '"','\\"'))
        return
    }

    # A failed fresh read-back invalidates any cached "Applied" claim for this endpoint.
    if ($null -ne $script:lastApplyResult -and
        [string]::Equals([string]$script:lastApplyResult.EndpointId,$endpointId,[StringComparison]::OrdinalIgnoreCase)) {
        $script:lastApplyResult = $null
    }

    # Present-but-inconsistent or unreadable state must not invite a second install.
    $apply.Text = 'حالة APO غير مؤكدة — تم إيقاف التطبيق'
    $apply.BackColor = [Drawing.Color]::FromArgb(91,65,34)
    $apply.ForeColor = [Drawing.Color]::FromArgb(255,220,170)
    $apply.Visible = $true
    $apply.Enabled = $false
    Write-UiLog -Stage 'ApplyButton.State' -Outcome 'BLOCKED_UNCERTAIN' -Detail ('endpointId="{0}" presence={1} bindingDetail="{2}" presenceDetail="{3}"' -f ($endpointId -replace '"','\\"'),$presence.State,($binding.Detail -replace '"','\\"'),($presence.Detail -replace '"','\\"'))
}

$apply.Add_Click({
    $requestedId = if ($script:selectedIds.Count -eq 1) { [string]@($script:selectedIds)[0] } else { 'UNAVAILABLE' }
    $applyOperationId = [guid]::NewGuid().ToString('N')
    if ($null -eq $script:lastVerificationResult -or [string]$script:lastVerificationResult.Status -ne 'Verified' -or $script:selectedIds.Count -ne 1) {
        Write-UiLog -Stage 'Apply.Preflight' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="exactly one freshly verified endpoint is required"' -f $applyOperationId,$requestedId)
        [Windows.Forms.MessageBox]::Show('يجب إكمال التحقق بنجاح قبل تطبيق المعالجة.','MicBridge') | Out-Null
        return
    }
    Write-UiLog -Stage 'Apply.Operation' -Outcome 'START' -Detail ('operationId="{0}" endpointId="{1}"' -f $applyOperationId,$requestedId)
    # Re-enumerate immediately before consent/elevation; the cached list may be stale.
    try {
        $applyDevices = @([MicBridge.DeviceDiscovery]::GetCaptureEndpoints(0xF))
    } catch {
        Write-UiLog -Stage 'Apply.Preflight.Refresh' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="{2}"' -f $applyOperationId,$requestedId,($_.Exception.Message -replace '[\r\n\t]+',' '))
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $true
        Show-TransientNotice ('تعذر إعادة فحص الجهاز قبل التطبيق؛ لم يتم تشغيل المثبّت: ' + $_.Exception.Message)
        return
    }
    $applyMatches = @($applyDevices | Where-Object {
        [string]::Equals([string]$_.Id,$requestedId,[StringComparison]::OrdinalIgnoreCase)
    })
    if ($applyMatches.Count -ne 1) {
        Write-UiLog -Stage 'Apply.Preflight.EndpointResolution' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="expected exactly one current endpoint; matches={2}"' -f $applyOperationId,$requestedId,$applyMatches.Count)
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $true
        Show-TransientNotice 'لم يعد الجهاز المحدد موجوداً بصورة فريدة؛ لم يتم تشغيل المثبّت.'
        return
    }
    if ([uint32]$applyMatches[0].State -ne 1) {
        Write-UiLog -Stage 'Apply.Preflight.EndpointState' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" reason="endpoint is not active" state={2}' -f $applyOperationId,$requestedId,[uint32]$applyMatches[0].State)
        $script:lastVerificationResult = $null
        $apply.Enabled = $false
        $apply.Visible = $true
        Show-TransientNotice 'الجهاز لم يعد نشطاً؛ لم يتم تشغيل المثبّت.'
        return
    }
    if (-not [string]::Equals($requestedId,[string]$script:lastVerificationResult.EndpointId,[StringComparison]::OrdinalIgnoreCase)) {
        Write-UiLog -Stage 'Apply.Preflight.VerificationBinding' -Outcome 'BLOCKED' -Detail ('operationId="{0}" endpointId="{1}" verifiedEndpointId="{2}" reason="verification belongs to another endpoint"' -f $applyOperationId,$requestedId,[string]$script:lastVerificationResult.EndpointId)
        [Windows.Forms.MessageBox]::Show('تغير الجهاز المحدد بعد التحقق. أعد اختيار الجهاز.','MicBridge') | Out-Null
        return
    }
    $installer = Join-Path $PSScriptRoot 'install.ps1'
    $expectedThumbprint = '29BAC42BFC53F2586559A9B95D1FEEB658E8891A'
    $expectedCertSha256 = 'CF4104CA62A9A1384DE546B41B82E5C336462764AEA30488815922105EF7D369'
    try {
        Write-UiLog -Stage 'Apply.Preflight' -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}" installer="{2}"' -f $applyOperationId,$requestedId,$installer)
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
            Write-UiLog -Stage 'Apply.UserConsent' -Outcome 'DECLINED' -Detail ('operationId="{0}" endpointId="{1}" reason="user declined endpoint processing consent"' -f $applyOperationId,$requestedId)
            return
        }
        $publisherConfirmation = [Windows.Forms.MessageBox]::Show(
            ("تم التحقق من توقيع المثبّت وبصمة الناشر:" + [Environment]::NewLine + $expectedThumbprint +
             [Environment]::NewLine + [Environment]::NewLine + "هل تؤكد أنك راجعت الناشر وتوافق على تشغيل المثبّت بصلاحيات المسؤول؟"),
            'تأكيد الناشر والصلاحيات',
            [Windows.Forms.MessageBoxButtons]::YesNo,
            [Windows.Forms.MessageBoxIcon]::Warning)
        if ($publisherConfirmation -ne [Windows.Forms.DialogResult]::Yes) {
            Write-UiLog -Stage 'Apply.PublisherConsent' -Outcome 'DECLINED' -Detail ('operationId="{0}" endpointId="{1}" reason="user declined publisher/elevation consent"' -f $applyOperationId,$requestedId)
            return
        }
        $script:lastApplyResult = $null
        Update-VerificationCard
        $apply.Enabled = $false
        $refresh.Enabled = $false
        $notice.Text = 'جارٍ تطبيق ربط EFX وتفعيل APO…'
        $progress.Visible = $true
        Write-UiLog -Stage 'Apply.LaunchInstaller' -Outcome 'ENTER' -Detail ('operationId="{0}" endpointId="{1}"' -f $applyOperationId,$requestedId)
        $arguments = '-NoProfile -ExecutionPolicy AllSigned -File "{0}" -EndpointId "{1}" -ParentOperationId "{2}" -PublisherSignatureVerified' -f $installer,$requestedId,$applyOperationId
        $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -ArgumentList $arguments -Wait -PassThru -ErrorAction Stop
        if ($process.ExitCode -ne 0) {
            Write-UiLog -Stage 'Apply.Installer' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" exitCode={2}' -f $applyOperationId,$requestedId,$process.ExitCode)
            throw "انتهى المثبّت برمز خطأ $($process.ExitCode). راجع Install.log وRecovery.log."
        }
        Write-UiLog -Stage 'Apply.Installer' -Outcome 'SUCCESS' -Detail ('operationId="{0}" endpointId="{1}" exitCode=0' -f $applyOperationId,$requestedId)
        $bindingCheck = Test-AppliedEndpointBinding -EndpointId $requestedId
        if (-not $bindingCheck.Success) {
            Write-UiLog -Stage 'Apply.PostInstallVerification' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" registryDeviceId="{2}" detail="{3}"' -f $applyOperationId,$requestedId,$bindingCheck.RegistryDeviceId,($bindingCheck.Detail -replace '"','\"'))
            throw ('انتهى المثبّت بنجاح، لكن تعذر إثبات ربط APO بالجهاز المحدد: ' + $bindingCheck.Detail)
        }
        $script:lastApplyResult = [pscustomobject]@{ Status='Applied'; EndpointId=$requestedId; RegistryDeviceId=$bindingCheck.RegistryDeviceId; Detail=$bindingCheck.Detail }
        Update-ApplyButtonState
        Update-VerificationCard
        Write-UiLog -Stage 'Apply.PostInstallVerification' -Outcome 'VERIFIED' -Detail ('operationId="{0}" endpointId="{1}" registryDeviceId="{2}" detail="{3}"' -f $applyOperationId,$requestedId,$bindingCheck.RegistryDeviceId,($bindingCheck.Detail -replace '"','\"'))
        Update-StatusWindow
        Show-TransientNotice 'تم التثبيت والتحقق من تسجيل APO على الجهاز المحدد. حالة المعالجة الحية تظهر عند استخدام الميكروفون.'
    } catch {
        Write-UiLog -Stage 'Apply.Exception' -Outcome 'FAIL' -Detail ('operationId="{0}" endpointId="{1}" HRESULT=0x{2:X8} message="{3}"' -f $applyOperationId,$requestedId,$_.Exception.HResult,($_.Exception.Message -replace '"','\"'))
        Show-TransientNotice ('فشل تطبيق المعالجة: ' + $_.Exception.Message)
    } finally {
        $progress.Visible = $false
        $refresh.Enabled = $true
        foreach ($card in $script:deviceCards) { $card.CheckBox.Enabled = $true }
        Update-ApplyButtonState
    }
})

# Live engine status view (ported from the legacy status window).
$dir = Join-Path $env:ProgramData 'MicBridgeAPO'
$statusFile = Join-Path $dir 'status.txt'
$ctrlFile = Join-Path $dir 'control.ini'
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

# Create a non-audio bootstrap state only when the APO has not published status yet.
# The APO remains the sole writer of live audio telemetry and atomically replaces this file.
function Initialize-StatusFile {
    if (Test-Path -LiteralPath $statusFile -PathType Leaf) { return }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop)
    }
    $stamp = [DateTime]::UtcNow.ToFileTimeUtc()
    $body = "ts=$stamp`r`nstate=WAITING_FOR_APO`r`nendpointId=UNAVAILABLE`r`n"
    $stream = $null
    try {
        $stream = New-Object IO.FileStream($statusFile,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($body)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush()
        Write-UiLog -Stage 'Status.Bootstrap' -Outcome 'CREATED' -Detail 'Created WAITING_FOR_APO status because no APO telemetry file exists'
    } catch {
        if (-not (Test-Path -LiteralPath $statusFile -PathType Leaf)) {
            Write-UiLog -Stage 'Status.Bootstrap' -Outcome 'FAILED' -Detail $_.Exception.ToString()
            throw
        }
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}
Initialize-StatusFile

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
    $p.BackColor = $script:uiBg
    Set-MBSurface $p 20 $script:cardTop $script:cardBottom $script:cardBorder 1.0 ([Drawing.Color]::Transparent)
    $statusTab.Controls.Add($p)
    return $p
}
function New-CardLabel($parent,[int]$x,[int]$y,[int]$w,[int]$h,[string]$fontKind = 'normal') {
    $l = New-Object Windows.Forms.Label
    $l.Location = [Drawing.Point]::new($x,$y)
    $l.Size = New-Object Drawing.Size($w,$h)
    $l.TextAlign = [Drawing.ContentAlignment]::MiddleRight
    $l.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
    $l.BackColor = [Drawing.Color]::Transparent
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
        $meta = $sender.Tag
        Draw-MBIcon $paintArgs.Graphics ([string]$meta.Kind) 0 0 $sender.Width $meta.Accent (MBC 8 40 30)
    })
    $parent.Controls.Add($icon)
    return $icon
}

# Value + status dot used by the four metric tiles.
function Add-StatusDot($parent,[int]$x,[int]$y,$sourceLabel) {
    $dot = New-Object Windows.Forms.Panel
    $dot.Location = [Drawing.Point]::new($x,$y)
    $dot.Size = New-Object Drawing.Size(12,12)
    $dot.BackColor = [Drawing.Color]::Transparent
    $dot.Tag = $sourceLabel
    $dot.Add_Paint({
        param($sender,$paintArgs)
        $g = $paintArgs.Graphics
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $source = $sender.Tag
        $c = if ($null -ne $source) { $source.ForeColor } else { [Drawing.Color]::Gray }
        $halo = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(50,$c.R,$c.G,$c.B))
        $g.FillEllipse($halo,0,0,11,11); $halo.Dispose()
        $core = New-Object Drawing.SolidBrush($c)
        $g.FillEllipse($core,2,2,7,7); $core.Dispose()
    })
    $parent.Controls.Add($dot)
    $sourceLabel.Add_ForeColorChanged({ $dot.Invalidate() }.GetNewClosure())
    return $dot
}
function Set-StatTile($ValueLabel,$SubLabel,$ValueText,$SubText,$Color) {
    $ValueLabel.Text = [string]$ValueText
    $SubLabel.Text = [string]$SubText
    $SubLabel.ForeColor = $Color
}

# ----- Status page: processing state card ------------------------------------
$script:waveActive = $false
$stateCard = New-Object Windows.Forms.Panel
$stateCard.Location = [Drawing.Point]::new(18,6)
$stateCard.Size = New-Object Drawing.Size(638,196)
$stateCard.BackColor = $script:uiBg
$statusTab.Controls.Add($stateCard)
if ($null -ne $doubleBufferedProperty) { [void]$doubleBufferedProperty.SetValue($stateCard,$true,$null) }
$stateCard.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    switch ([string]$stateIcon.Tag) {
        'PROCESSING' { $border = MBC 47 214 153 215; $glow = MBC 47 214 153 34 }
        'FALLBACK' { $border = MBC 255 184 112 190; $glow = MBC 255 184 112 22 }
        'BYPASS' { $border = MBC 125 183 245 170; $glow = [Drawing.Color]::Transparent }
        'DISABLED' { $border = MBC 160 170 185 120; $glow = [Drawing.Color]::Transparent }
        default { $border = MBC 90 150 230 150; $glow = [Drawing.Color]::Transparent }
    }
    Paint-MBSurface $g $sender.Width $sender.Height 24 (MBC 21 40 56) (MBC 14 27 44) $border 1.6 $glow
    if ($script:waveActive) {
        # Spectrum bars along the bottom edge, fading out toward both sides.
        $count = 84
        $x0 = 30.0; $x1 = $sender.Width - 30.0
        $step = ($x1 - $x0) / $count
        $baseline = $sender.Height - 14.0
        $bar = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(200,70,150,255))
        for ($i = 0; $i -lt $count; $i++) {
            $t = $i / ($count - 1.0)
            $envelope = [Math]::Sin([Math]::PI * $t)
            $amp = [Math]::Abs([Math]::Sin($i * 0.62) * [Math]::Cos(($i * 0.21) + 0.7))
            $barHeight = 3.0 + (30.0 * $envelope * (0.25 + (0.75 * $amp)))
            $bar.Color = [Drawing.Color]::FromArgb([int](60 + (170 * $envelope)),70,150,255)
            $g.FillRectangle($bar,[single]($x0 + ($i * $step)),[single]($baseline - $barHeight),[single]2.6,[single]$barHeight)
        }
        $bar.Dispose()
    }
})
$stateIcon = New-Object Windows.Forms.Panel
$stateIcon.Location = [Drawing.Point]::new(26,10)
$stateIcon.Size = New-Object Drawing.Size(140,140)
$stateIcon.BackColor = [Drawing.Color]::Transparent
$stateIcon.Tag = 'PROCESSING'
$stateIcon.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.ScaleTransform(2.5,2.5)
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
    $glowPen = New-Object Drawing.Pen($glow,3.0)
    $ringPen = New-Object Drawing.Pen($ringAccent,1.5)
    $ringPen2 = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150,$ringAccent.R,$ringAccent.G,$ringAccent.B),0.7)
    $g.DrawEllipse($glowPen,3,3,50,50)
    $g.DrawEllipse($ringPen,7,7,42,42)
    $g.DrawEllipse($ringPen2,2,2,52,52)
    $micPen = New-Object Drawing.Pen($micAccent,3.0)
    $micPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $micPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $micPen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
    $capsule = New-MBRoundPath 22 12 12 19 6
    $g.DrawPath($micPen,$capsule); $capsule.Dispose()
    $g.DrawArc($micPen,17,19,22,17,0,180)
    $g.DrawLine($micPen,28,36,28,41)
    $g.DrawLine($micPen,22,41,34,41)
    $glowPen.Dispose(); $ringPen.Dispose(); $ringPen2.Dispose(); $micPen.Dispose()
})
$stateCard.Controls.Add($stateIcon)
$lblState = New-Object Windows.Forms.Label
$lblState.Location = [Drawing.Point]::new(190,36)
$lblState.Size = New-Object Drawing.Size(300,56)
$lblState.TextAlign = 'MiddleLeft'
$lblState.BackColor = [Drawing.Color]::Transparent
$lblState.AutoEllipsis = $true
$lblState.Font = New-Object Drawing.Font('Segoe UI Semibold',22)
$lblState.Text = 'جارٍ قراءة حالة الصوت'
$lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$stateCard.Controls.Add($lblState)
$lblStateDetail = New-Object Windows.Forms.Label
$lblStateDetail.Location = [Drawing.Point]::new(190,98)
$lblStateDetail.Size = New-Object Drawing.Size(420,54)
$lblStateDetail.TextAlign = 'TopLeft'
$lblStateDetail.BackColor = [Drawing.Color]::Transparent
$lblStateDetail.Font = New-Object Drawing.Font('Segoe UI',10.5)
$lblStateDetail.ForeColor = $script:mutedText
$lblStateDetail.Text = 'يتم تحديث البيانات تلقائياً'
$stateCard.Controls.Add($lblStateDetail)
$connectedBadge = New-Object Windows.Forms.Panel
$connectedBadge.Location = [Drawing.Point]::new(502,22)
$connectedBadge.Size = New-Object Drawing.Size(120,40)
$connectedBadge.BackColor = [Drawing.Color]::Transparent
$connectedBadge.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $r = [Drawing.RectangleF]::new(1,1,($sender.Width - 3),($sender.Height - 3))
    $p = New-MBRoundPath $r.X $r.Y $r.Width $r.Height ($r.Height / 2)
    $b = New-Object Drawing.Drawing2D.LinearGradientBrush($r,(MBC 18 82 66),(MBC 14 62 52),[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($b,$p); $b.Dispose()
    $pen = New-Object Drawing.Pen((MBC 47 214 153),1.4)
    $g.DrawPath($pen,$p); $pen.Dispose(); $p.Dispose()
})
$connectedBadge.Visible = $false
$connectedIcon = Add-StatusIcon $connectedBadge 86 8 24 'checkFill' ([Drawing.Color]::FromArgb(62,232,165))
$connectedLabel = New-Object Windows.Forms.Label
$connectedLabel.Location = [Drawing.Point]::new(8,5)
$connectedLabel.Size = New-Object Drawing.Size(74,30)
$connectedLabel.Font = New-Object Drawing.Font('Segoe UI Semibold',11)
$connectedLabel.ForeColor = [Drawing.Color]::FromArgb(105,240,185)
$connectedLabel.BackColor = [Drawing.Color]::Transparent
$connectedLabel.TextAlign = 'MiddleRight'
$connectedLabel.Text = 'متصل'
$connectedBadge.Controls.Add($connectedLabel)
$stateCard.Controls.Add($connectedBadge)

# ----- Status page: endpoint card ---------------------------------------------
$endpointCard = New-Card 18 214 638 92
$endpointIcon = Add-StatusIcon $endpointCard 26 22 48 'headset' ([Drawing.Color]::FromArgb(125,160,205))
$endpointTitle = New-Object Windows.Forms.Label
$endpointTitle.Location = [Drawing.Point]::new(96,12)
$endpointTitle.Size = New-Object Drawing.Size(470,32)
$endpointTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',10.5)
$endpointTitle.ForeColor = [Drawing.Color]::FromArgb(215,228,248)
$endpointTitle.BackColor = [Drawing.Color]::Transparent
$endpointTitle.TextAlign = 'MiddleLeft'
$endpointTitle.Text = 'الجهاز المرتبط فعلياً بـ APO'
$endpointCard.Controls.Add($endpointTitle)
$lblEndpoint = New-Object Windows.Forms.Label
$lblEndpoint.Location = [Drawing.Point]::new(96,44)
$lblEndpoint.Size = New-Object Drawing.Size(470,32)
$lblEndpoint.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
$lblEndpoint.ForeColor = $script:softWhite
$lblEndpoint.BackColor = [Drawing.Color]::Transparent
$lblEndpoint.TextAlign = 'MiddleLeft'
$lblEndpoint.AutoEllipsis = $true
$lblEndpoint.Text = 'بانتظار بيانات الجهاز من المحرك'
$endpointCard.Controls.Add($lblEndpoint)
$endpointAppliedMark = Add-StatusIcon $endpointCard 572 24 44 'checkFill' ([Drawing.Color]::FromArgb(52,214,150))
$endpointAppliedMark.Visible = $false

# ----- Status page: metric tiles ------------------------------------------------
# Row 1: TX / RX packet counters (big value + status line with dot).
$ioCard = New-Card 18 318 311 108
$ioIcon = Add-StatusIcon $ioCard 20 32 44 'arrowUp' ([Drawing.Color]::FromArgb(62,232,165))
$lblIoTitle = New-CardLabel $ioCard 76 10 208 26 'heading'
$lblIoTitle.Text = 'إرسال الميكروفون'
$lblIoTitle.ForeColor = [Drawing.Color]::FromArgb(205,218,238)
$lblIo = New-CardLabel $ioCard 76 34 208 44 'value'
$lblIo.Font = New-Object Drawing.Font('Segoe UI Semibold',22)
$lblIo.Text = '—'
$lblIoSub = New-CardLabel $ioCard 76 78 208 22 'muted'
$lblIoSub.Font = New-Object Drawing.Font('Segoe UI',9.5)
$lblIoSub.Text = 'بانتظار بيانات الإرسال'
$dotIo = Add-StatusDot $ioCard 288 83 $lblIoSub

$qualityCard = New-Card 345 318 311 108
$qualityIcon = Add-StatusIcon $qualityCard 20 32 44 'arrowDown' ([Drawing.Color]::FromArgb(78,160,255))
$lblQualityTitle = New-CardLabel $qualityCard 76 10 208 26 'heading'
$lblQualityTitle.Text = 'استقبال ReaStream'
$lblQualityTitle.ForeColor = [Drawing.Color]::FromArgb(205,218,238)
$lblQuality = New-CardLabel $qualityCard 76 34 208 44 'value'
$lblQuality.Font = New-Object Drawing.Font('Segoe UI Semibold',22)
$lblQuality.Text = '—'
$lblQualitySub = New-CardLabel $qualityCard 76 78 208 22 'muted'
$lblQualitySub.Font = New-Object Drawing.Font('Segoe UI',9.5)
$lblQualitySub.Text = 'بانتظار بيانات الاستقبال'
$dotQuality = Add-StatusDot $qualityCard 288 83 $lblQualitySub

# Row 2: APO flow / link quality (status text with dot).
$latCard = New-Card 18 434 311 90
$latIcon = Add-StatusIcon $latCard 20 23 44 'bars' ([Drawing.Color]::FromArgb(100,140,255))
$lblLatTitle = New-CardLabel $latCard 76 12 208 26 'heading'
$lblLatTitle.Text = 'مرور الصوت عبر APO'
$lblLatTitle.ForeColor = [Drawing.Color]::FromArgb(205,218,238)
$lblLat = New-CardLabel $latCard 76 40 208 34 'value'
$lblLat.Font = New-Object Drawing.Font('Segoe UI Semibold',13)
$lblLat.AutoEllipsis = $true
$lblLat.Text = 'بانتظار حالة المحرك'
$lblLat.ForeColor = $script:mutedText
$dotLat = Add-StatusDot $latCard 288 51 $lblLat

$cpuCard = New-Card 345 434 311 90
$cpuIcon = Add-StatusIcon $cpuCard 20 23 44 'signal' ([Drawing.Color]::FromArgb(62,232,165))
$lblCpuTitle = New-CardLabel $cpuCard 76 12 208 26 'heading'
$lblCpuTitle.Text = 'جودة الاتصال'
$lblCpuTitle.ForeColor = [Drawing.Color]::FromArgb(205,218,238)
$lblCpu = New-CardLabel $cpuCard 76 40 208 34 'value'
$lblCpu.Font = New-Object Drawing.Font('Segoe UI Semibold',13)
$lblCpu.AutoEllipsis = $true
$lblCpu.Text = 'لا توجد جلسة نشطة'
$lblCpu.ForeColor = $script:mutedText
$dotCpu = Add-StatusDot $cpuCard 288 51 $lblCpu
$script:cpuToolTip = New-Object Windows.Forms.ToolTip
$script:cpuToolTip.AutoPopDelay = 12000
$script:cpuToolTip.InitialDelay = 500
$script:cpuToolTip.ReshowDelay = 150

# Audio-format card: not part of the target layout, kept (hidden) so the
# engine telemetry label keeps being updated exactly as before.
$formatCard = New-Card 18 536 638 58
$formatIcon = Add-StatusIcon $formatCard 16 17 26 'wave' ([Drawing.Color]::FromArgb(78,190,255))
$lblFmtTitle = New-CardLabel $formatCard 52 4 550 18 'muted'
$lblFmtTitle.Text = 'تنسيق الصوت'
$lblFmt = New-CardLabel $formatCard 52 22 550 27 'value'
$lblFmt.Text = '—'
$formatCard.Visible = $false

# Engine warning text stays a real label (set by Refresh-Ui); the footer paints it.
$lblWarn = New-CardLabel $statusTab 18 633 638 24 'muted'
$lblWarn.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
$lblWarn.Text = ''
$lblWarn.BackColor = [Drawing.Color]::Transparent
$lblWarn.Visible = $false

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
    $applied = ($null -ne $script:lastApplyResult -and
        [string]$script:lastApplyResult.Status -eq 'Applied' -and
        [string]::Equals([string]$script:lastApplyResult.EndpointId,$EndpointId,[StringComparison]::OrdinalIgnoreCase))
    $endpointAppliedMark.Visible = [bool]$applied
}

$script:verificationSummaryLabel = $null
$script:apoStatusSummaryLabel = $null

# ----- Status page: processing control card ---------------------------------------
$controlCard = New-Object Windows.Forms.Panel
$controlCard.Location = [Drawing.Point]::new(18,536)
$controlCard.Size = New-Object Drawing.Size(638,150)
$controlCard.BackColor = $script:uiBg
Set-MBSurface $controlCard 22 (MBC 22 33 54) (MBC 22 33 54) $script:cardBorder 1.0 ([Drawing.Color]::Transparent)
$statusTab.Controls.Add($controlCard)

$controlTitle = New-Object Windows.Forms.Label
$controlTitle.Location = [Drawing.Point]::new(12,10)
$controlTitle.Size = New-Object Drawing.Size(614,28)
$controlTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',12)
$controlTitle.ForeColor = $script:softWhite
$controlTitle.BackColor = [Drawing.Color]::Transparent
$controlTitle.TextAlign = 'MiddleCenter'
$controlTitle.Text = 'التحكم بالمعالجة'
$controlCard.Controls.Add($controlTitle)

$btn = New-Object Windows.Forms.Button
$btn.Location = [Drawing.Point]::new(26,46)
$btn.Size = New-Object Drawing.Size(586,60)
$btn.Font = New-Object Drawing.Font('Segoe UI Semibold', 11.5)
$btn.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btn.FlatAppearance.BorderSize = 0
$btn.BackColor = [Drawing.Color]::FromArgb(22,33,54)
$btn.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(22,33,54)
$btn.FlatAppearance.MouseDownBackColor = [Drawing.Color]::FromArgb(22,33,54)
$btn.ForeColor = [Drawing.Color]::White
$btn.UseVisualStyleBackColor = $false
$btn.Cursor = [Windows.Forms.Cursors]::Hand
$btn.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي'
$controlCard.Controls.Add($btn)
$btn.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([Drawing.Color]::FromArgb(22,33,54))
    $rect = [Drawing.RectangleF]::new(5,5,($sender.Width - 11),($sender.Height - 11))
    $path = New-MBRoundPath $rect.X $rect.Y $rect.Width $rect.Height ($rect.Height / 2)

    $glowOuter = New-Object Drawing.Pen([Drawing.Color]::FromArgb(24,55,145,255),8.0)
    $glowInner = New-Object Drawing.Pen([Drawing.Color]::FromArgb(40,75,165,255),3.5)
    $g.DrawPath($glowOuter,$path)
    $g.DrawPath($glowInner,$path)
    $glowOuter.Dispose()
    $glowInner.Dispose()

    if ([bool]$sender.Tag) {
        $colorA = [Drawing.Color]::FromArgb(28,112,238)
        $colorB = [Drawing.Color]::FromArgb(58,150,255)
    } else {
        $colorA = [Drawing.Color]::FromArgb(22,102,226)
        $colorB = [Drawing.Color]::FromArgb(44,132,255)
    }
    $gradient = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$colorA,$colorB,[Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $g.FillPath($gradient,$path)
    $gradient.Dispose()
    $outline = New-Object Drawing.Pen([Drawing.Color]::FromArgb(130,140,196,255),1.0)
    $g.DrawPath($outline,$path)
    $outline.Dispose()
    $path.Dispose()

    # Label and pause/play icon are centred together, icon on the right of the label.
    $flags = [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::NoPadding -bor [Windows.Forms.TextFormatFlags]::RightToLeft
    $textWidth = [Windows.Forms.TextRenderer]::MeasureText($g,[string]$sender.Text,$sender.Font,[Drawing.Size]::new(560,40),([Windows.Forms.TextFormatFlags]::NoPadding)).Width
    $iconSize = 24; $gap = 16
    $left = [int](($sender.Width - ($textWidth + $gap + $iconSize)) / 2)
    [Windows.Forms.TextRenderer]::DrawText($g,[string]$sender.Text,$sender.Font,[Drawing.Rectangle]::new($left,0,($textWidth + 4),$sender.Height),[Drawing.Color]::White,$flags)
    $iconKind = if (Get-Enabled) { 'pause' } else { 'play' }
    Draw-MBIcon $g $iconKind ($left + $textWidth + $gap) (($sender.Height - $iconSize) / 2.0) $iconSize ([Drawing.Color]::White) $null
})
$btn.Add_MouseEnter({ $btn.Tag = $true; $btn.Invalidate() })
$btn.Add_MouseLeave({ $btn.Tag = $false; $btn.Invalidate() })

# Hint line: text is centred, info icon sits to the right of it.
$controlHint = New-Object Windows.Forms.Label
$controlHint.Location = [Drawing.Point]::new(26,114)
$controlHint.Size = New-Object Drawing.Size(586,26)
$controlHint.Font = $script:mutedFont
$controlHint.ForeColor = $script:mutedText
$controlHint.BackColor = [Drawing.Color]::Transparent
$controlHint.TextAlign = 'MiddleCenter'
$controlHint.Text = 'عند الإيقاف يستمر صوت الميكروفون الخام دون مؤثرات'
$controlCard.Controls.Add($controlHint)
$hintWidth = [Windows.Forms.TextRenderer]::MeasureText([string]$controlHint.Text,$controlHint.Font).Width
$controlInfoIcon = Add-StatusIcon $controlCard ([int](26 + 293 + ($hintWidth / 2) + 8)) 117 20 'info' ([Drawing.Color]::FromArgb(95,175,255))

# ----- Status page: footer (last update on the left, error state on the right) -------
$footerCard = New-Object Windows.Forms.Panel
$footerCard.Location = [Drawing.Point]::new(18,700)
$footerCard.Size = New-Object Drawing.Size(638,30)
$footerCard.BackColor = $script:uiBg
$footerCard.Anchor = 'Top,Left,Right'
$statusTab.Controls.Add($footerCard)
$footerIcon = Add-StatusIcon $footerCard 4 4 22 'clock' ([Drawing.Color]::FromArgb(125,190,255))
$lblLastUpdate = New-Object Windows.Forms.Label
$lblLastUpdate.Location = [Drawing.Point]::new(34,2)
$lblLastUpdate.Size = New-Object Drawing.Size(300,26)
$lblLastUpdate.Font = New-Object Drawing.Font('Segoe UI',9.5)
$lblLastUpdate.ForeColor = $script:mutedText
$lblLastUpdate.BackColor = $script:uiBg
$lblLastUpdate.TextAlign = 'MiddleLeft'
$lblLastUpdate.Text = 'آخر تحديث: بانتظار بيانات المحرك'
$footerCard.Controls.Add($lblLastUpdate)
$errorFooter = New-Object Windows.Forms.Panel
$errorFooter.Location = [Drawing.Point]::new(338,0)
$errorFooter.Size = New-Object Drawing.Size(300,30)
$errorFooter.BackColor = $script:uiBg
$errorFooter.Anchor = 'Top,Right'
$errorFooter.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $warning = [string]$lblWarn.Text
    $hasWarning = -not [string]::IsNullOrWhiteSpace($warning)
    $text = if ($hasWarning) { $warning } else { 'لا توجد أخطاء' }
    $color = if ($hasWarning) { [Drawing.Color]::FromArgb(255,184,112) } else { [Drawing.Color]::FromArgb(62,232,165) }
    $font = New-Object Drawing.Font('Segoe UI Semibold',9.5)
    $maxText = $sender.Width - 34
    $measured = [Windows.Forms.TextRenderer]::MeasureText($g,$text,$font,[Drawing.Size]::new($maxText,30),([Windows.Forms.TextFormatFlags]::NoPadding)).Width
    $drawWidth = [Math]::Min($measured,$maxText)
    $textRect = [Drawing.Rectangle]::new(($sender.Width - 30 - $drawWidth),0,$drawWidth,$sender.Height)
    $flags = [Windows.Forms.TextFormatFlags]::Left -bor [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::NoPadding -bor [Windows.Forms.TextFormatFlags]::EndEllipsis
    [Windows.Forms.TextRenderer]::DrawText($g,$text,$font,$textRect,$color,$flags)
    $font.Dispose()
    $kind = if ($hasWarning) { 'warn' } else { 'checkCircle' }
    Draw-MBIcon $g $kind ($sender.Width - 25) 4 22 $color $null
})
$footerCard.Controls.Add($errorFooter)
$lblWarn.Add_TextChanged({ $errorFooter.Invalidate() })


function Refresh-Ui {
    Update-AudioDgCpu
    $cpuEstimateText = if ($null -ne $script:cpuPercent) { ('AudioDG التقريبي: {0:N1}%' -f $script:cpuPercent) } else { 'AudioDG التقريبي: غير متاح حالياً' }
    $script:cpuToolTip.SetToolTip($cpuCard,$cpuEstimateText)
    $controlEnabled = Get-Enabled
    if ($controlEnabled) { $btn.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي' } else { $btn.Text = 'تشغيل المعالجة' }
    $btn.Invalidate()
    $h = Read-Status
    $fresh = $false
    $statusAge = $null
    if ($h.ContainsKey('ts')) {
        try {
            $statusAge = ([DateTime]::UtcNow - [DateTime]::FromFileTimeUtc([int64]$h['ts'])).TotalSeconds
            $fresh = ($statusAge -ge 0 -and $statusAge -lt 3.5)
        } catch {}
    }
    if ($null -eq $statusAge) {
        $lblLastUpdate.Text = 'آخر تحديث: لا تتوفر بيانات زمنية'
    } elseif ($fresh) {
        $lblLastUpdate.Text = 'آخر تحديث: الآن'
    } else {
        $lblLastUpdate.Text = 'آخر تحديث: منذ ' + [Math]::Max(0,[Math]::Floor($statusAge)).ToString($inv) + ' ثانية'
    }
    $lblDevLastUpdate.Text = $lblLastUpdate.Text
    $lblWarn.Text = ''
    if ($h['state'] -eq 'WAITING_FOR_APO' -or $h['state'] -eq 'IDLE') {
        $connectedBadge.Visible = $false
        $script:waveActive = $false
        $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
        $lblState.Text = 'انتظار اتصال محرك APO'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
        if ($h['state'] -eq 'WAITING_FOR_APO') {
            $lblStateDetail.Text = 'لم ينشر محرك APO بيانات الجاهزية بعد؛ بانتظار تحميله على جهاز الالتقاط'
            Update-EndpointCard ([string]$h['endpointId']) $false
        } else {
            $lblStateDetail.Text = 'محرك APO جاهز؛ بانتظار تدفق صوت من تطبيق يستخدم الميكروفون'
            Update-EndpointCard ([string]$h['endpointId']) $false
        }
        Set-StatTile $lblIo $lblIoSub '—' 'بانتظار بيانات الإرسال' $script:mutedText
        Set-StatTile $lblQuality $lblQualitySub '—' 'بانتظار بيانات الاستقبال' $script:mutedText
        $lblLat.Text = 'بانتظار حالة المحرك'; $lblLat.ForeColor = $script:mutedText
        $lblCpu.Text = 'لا توجد جلسة نشطة'; $lblCpu.ForeColor = $script:mutedText
        $lblFmt.Text = '—'
        return
    }
    if (-not $fresh) {
        $connectedBadge.Visible = $false
        $script:waveActive = $false
        $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
        $lblState.Text = 'انقطع تحديث محرك APO'
        $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
        $lblStateDetail.Text = 'ملف الحالة يحتوي بيانات سابقة، لكن نبض المحرك لم يتجدد؛ تحقق من خدمة الصوت وسجل MicBridge'
        $endpointId = [string]$h['endpointId']
        if ([string]::IsNullOrWhiteSpace($endpointId) -or $endpointId -eq 'UNAVAILABLE') {
            Update-EndpointCard $endpointId $false
        } else {
            Update-EndpointCard $endpointId $false
        }
        Set-StatTile $lblIo $lblIoSub '—' 'بيانات TX قديمة' $script:warnOrange
        Set-StatTile $lblQuality $lblQualitySub '—' 'بيانات RX قديمة' $script:warnOrange
        $lblLat.Text = 'بيانات APO قديمة'; $lblLat.ForeColor = $script:warnOrange
        $lblCpu.Text = 'بيانات الجودة قديمة'; $lblCpu.ForeColor = $script:warnOrange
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
            $lblState.Text = 'المعالجة نشطة'; $lblState.ForeColor = [Drawing.Color]::FromArgb(65,224,174); $lblStateDetail.Text = 'تم رصد جلسة معالجة نشطة'
        }
        'FALLBACK' {
            $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
            $lblState.Text = 'تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112); $lblStateDetail.Text = 'الجسر غير نشط أو لا تصل بيانات ReaStream حديثة أو لم تُرصد معالجة صوتية فعلية'
        }
        'BYPASS' {
            $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
            $lblState.Text = 'تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198); $lblStateDetail.Text = 'تم إيقاف المعالجة من واجهة MicBridge'
        }
        'DISABLED' {
            $stateIcon.Tag = 'DISABLED'; $stateIcon.Invalidate()
            $lblState.Text = 'المعالجة معطلة'; $lblState.ForeColor = [Drawing.Color]::FromArgb(90,100,115); $lblStateDetail.Text = 'راجع إعدادات التشغيل'
        }
        default {
            $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
            $lblState.Text = [string]$h['state']; $lblState.ForeColor = [Drawing.Color]::FromArgb(75,85,99); $lblStateDetail.Text = 'حالة المحرك الصوتي'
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
    if ($sendOk) { Set-StatTile $lblIo $lblIoSub ('{0:N0}' -f $tx) 'حزمة ناجحة' $script:okGreen } else { Set-StatTile $lblIo $lblIoSub '—' 'لا توجد حزم TX حديثة' $script:warnOrange }
    if ($receiveOk) { Set-StatTile $lblQuality $lblQualitySub ('{0:N0}' -f $rx) 'حزمة ناجحة' $script:okGreen } else { Set-StatTile $lblQuality $lblQualitySub '—' 'لا توجد حزم RX حديثة' $script:warnOrange }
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
$btn.Add_Click({
    try { if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }; Refresh-Ui }
    catch { [Windows.Forms.MessageBox]::Show("تعذر تغيير الحالة: $($_.Exception.Message)", 'MicBridge') | Out-Null }
})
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

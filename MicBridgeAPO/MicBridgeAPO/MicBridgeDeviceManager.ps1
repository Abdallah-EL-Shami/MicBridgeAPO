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
            e.Graphics.Clear(surface);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            int side = 18;
            int x = (Width - side) / 2;
            int y = (Height - side) / 2;
            Rectangle box = new Rectangle(x, y, side, side);
            RectangleF fillRect = new RectangleF(x + 0.5f, y + 0.5f, side - 1f, side - 1f);
            using (GraphicsPath path = new GraphicsPath()) {
                int d = 5;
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
                using (SolidBrush brush = new SolidBrush(fill))
                    e.Graphics.FillPath(brush, path);
                using (Pen pen = new Pen(border, 1.25f))
                    e.Graphics.DrawPath(pen, path);
            }

            if (Checked) {
                using (Pen tick = new Pen(Enabled ? Color.FromArgb(235, 255, 247) : Color.FromArgb(145, 160, 155), 2.2f)) {
                    tick.StartCap = LineCap.Round;
                    tick.EndCap = LineCap.Round;
                    e.Graphics.DrawLines(tick, new Point[] {
                        new Point(x + 4, y + 9),
                        new Point(x + 7, y + 12),
                        new Point(x + 14, y + 5)
                    });
                }
            }

            if (Focused && ShowFocusCues) {
                Rectangle focus = new Rectangle(x - 3, y - 3, side + 6, side + 6);
                ControlPaint.DrawFocusRectangle(e.Graphics, focus, ForeColor, surface);
            }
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
$script:cachedDevices = @()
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

$form = New-Object Windows.Forms.Form
$form.Text = 'MicBridge · مدير الأجهزة'
$form.Size = New-Object Drawing.Size(690, 730)
$form.MinimumSize = New-Object Drawing.Size(690, 650)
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


# Unified two-tab shell. Keep the custom title bar on the form; all functional
# controls live inside their respective pages so both views share one window.
$tabs = New-Object Windows.Forms.TabControl
$tabs.Location = New-Object Drawing.Point(8,48)
$tabs.Size = New-Object Drawing.Size(674,674)
$tabs.Anchor = 'Top,Bottom,Left,Right'
$tabs.Font = New-Object Drawing.Font('Segoe UI Semibold',9)
$tabs.RightToLeft = 'Yes'
$tabs.RightToLeftLayout = $true
$deviceTab = New-Object Windows.Forms.TabPage
$deviceTab.Text = 'اختيار الأجهزة'
$deviceTab.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$deviceTab.UseVisualStyleBackColor = $false
$statusTab = New-Object Windows.Forms.TabPage
$statusTab.Text = 'الحالة'
$statusTab.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$statusTab.UseVisualStyleBackColor = $false
[void]$tabs.TabPages.Add($statusTab)
[void]$tabs.TabPages.Add($deviceTab)
$form.Controls.Add($tabs)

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

function Update-StatusWindow {
    if ($null -eq $script:verificationSummaryLabel -or $script:verificationSummaryLabel.IsDisposed) { return }
    $result = $script:lastVerificationResult
    if ($null -eq $result) {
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
    if ($null -ne $script:lastApplyResult -and [string]$script:lastApplyResult.Status -eq 'Applied') {
        $script:verificationSummaryLabel.Text = 'التحقق من الجهاز وربط APO: تم التأكيد بنجاح'
        $script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
        $script:apoStatusSummaryLabel.Text = 'حالة APO: تم تطبيقه وتأكيد ربطه بالجهاز'
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(65,224,174)
    } else {
        $script:apoStatusSummaryLabel.Text = 'حالة APO: لم يتم تطبيقه أو تأكيد تشغيله'
        $script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
    }
}
$header = New-Object Windows.Forms.Panel
$header.Location = New-Object Drawing.Point(18,58)
$header.Size = New-Object Drawing.Size(638,88)
$header.BackColor = [Drawing.Color]::FromArgb(22,32,51)
New-RoundedRegion $header 18
$deviceTab.Controls.Add($header)

$title = New-Object Windows.Forms.Label
$title.Location = New-Object Drawing.Point(86,12)
$title.Size = New-Object Drawing.Size(520,30)
$title.Text = 'اختر الميكروفون'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold',13)
$title.ForeColor = [Drawing.Color]::FromArgb(235,242,255)
$title.TextAlign = 'MiddleRight'
$header.Controls.Add($title)

$subtitle = New-Object Windows.Forms.Label
$subtitle.Location = New-Object Drawing.Point(86,45)
$subtitle.Size = New-Object Drawing.Size(520,24)
$subtitle.Text = 'حدد جهاز الالتقاط الذي تريد استخدامه، ثم تحقق من صلاحيته قبل تطبيق المعالجة.'
$subtitle.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$subtitle.TextAlign = 'MiddleRight'
$header.Controls.Add($subtitle)

$iconCircle = New-Object Windows.Forms.Panel
$iconCircle.Location = New-Object Drawing.Point(20,16)
$iconCircle.Size = New-Object Drawing.Size(54,54)
$iconCircle.BackColor = [Drawing.Color]::FromArgb(22,64,112)
New-RoundedRegion $iconCircle 27
$header.Controls.Add($iconCircle)
$headsetIcon = New-Object Windows.Forms.Panel
$headsetIcon.Location = New-Object Drawing.Point(2,1)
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

$refresh = New-Object Windows.Forms.Button
$refresh.Text = '⟳  تحديث القائمة'
$refresh.Location = New-Object Drawing.Point(18,580)
$refresh.Size = New-Object Drawing.Size(155,34)
$refresh.Font = New-Object Drawing.Font('Segoe UI Symbol',9)
$refresh.FlatStyle = 'Flat'
$refresh.FlatAppearance.BorderSize = 0
$refresh.BackColor = [Drawing.Color]::FromArgb(28,48,78)
$refresh.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
$refresh.Cursor = 'Hand'
$refresh.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(38,64,104)
New-RoundedRegion $refresh 10
$deviceTab.Controls.Add($refresh)

$deviceCountBar = New-Object Windows.Forms.Panel
$deviceCountBar.Location = New-Object Drawing.Point(18,158)
$deviceCountBar.Size = New-Object Drawing.Size(638,42)
$deviceCountBar.BackColor = [Drawing.Color]::FromArgb(16,27,45)
New-RoundedRegion $deviceCountBar 12
$deviceCountBar.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = New-Object Drawing.Rectangle(1,1,($sender.Width - 3),($sender.Height - 3))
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
$deviceSectionTitle.Location = New-Object Drawing.Point(18,6)
$deviceSectionTitle.Size = New-Object Drawing.Size(240,29)
$deviceSectionTitle.Text = 'أجهزة الالتقاط المكتشفة'
$deviceSectionTitle.Font = $script:headFont
$deviceSectionTitle.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
$deviceSectionTitle.TextAlign = 'MiddleRight'
$deviceCountBar.Controls.Add($deviceSectionTitle)
$countLabel = New-Object Windows.Forms.Label
$countLabel.Location = New-Object Drawing.Point(265,6)
$countLabel.Size = New-Object Drawing.Size(235,29)
$countLabel.TextAlign = 'MiddleRight'
$countLabel.ForeColor = [Drawing.Color]::FromArgb(110,177,255)
$countLabel.Font = $script:smallFont
$deviceCountBar.Controls.Add($countLabel)

$list = New-Object Windows.Forms.FlowLayoutPanel
$list.Location = New-Object Drawing.Point(18,210)
$list.Size = New-Object Drawing.Size(638,270)
$list.Anchor = 'Top,Bottom,Left,Right'
$list.AutoScroll = $true
$list.WrapContents = $false
$list.FlowDirection = 'TopDown'
$list.BackColor = [Drawing.Color]::FromArgb(8,14,27)
$list.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rect = New-Object Drawing.Rectangle(1,1,($sender.ClientSize.Width - 3),($sender.ClientSize.Height - 3))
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

# Keep the native vertical scrollbar hidden until the pointer is over the
# device-list viewport. A lightweight UI timer avoids MouseLeave flicker when
# the pointer moves between the list and its child device cards.
$script:deviceListScrollBarVisible = $false
$deviceListScrollBarTimer = New-Object Windows.Forms.Timer
$deviceListScrollBarTimer.Interval = 120
$deviceListScrollBarTimer.Add_Tick({
    if (-not $list.IsHandleCreated -or $list.IsDisposed) { return }
    $screenOrigin = $list.Parent.PointToScreen($list.Location)
    $listScreenBounds = New-Object Drawing.Rectangle($screenOrigin.X,$screenOrigin.Y,$list.Width,$list.Height)
    $pointerInsideList = $listScreenBounds.Contains([Windows.Forms.Cursor]::Position)
    if ($pointerInsideList -ne $script:deviceListScrollBarVisible) {
        $script:deviceListScrollBarVisible = $pointerInsideList
        [void][MicBridge.NativeScrollBar]::ShowScrollBar($list.Handle,1,$pointerInsideList)
    }
})
$deviceListScrollBarTimer.Start()

$controlCard = New-Object Windows.Forms.Panel
$controlCard.Location = New-Object Drawing.Point(18,532)
$controlCard.Size = New-Object Drawing.Size(638,94)
$controlCard.BackColor = [Drawing.Color]::FromArgb(22,32,51)
Set-RoundedCorners $controlCard 14
$statusTab.Controls.Add($controlCard)

$controlTitle = New-Object Windows.Forms.Label
$controlTitle.Location = New-Object Drawing.Point(12,4)
$controlTitle.Size = New-Object Drawing.Size(614,22)
$controlTitle.Font = $script:headingFont
$controlTitle.ForeColor = [Drawing.Color]::FromArgb(220,232,250)
$controlTitle.TextAlign = 'MiddleCenter'
$controlTitle.Text = 'التحكم بالمعالجة'
$controlCard.Controls.Add($controlTitle)

$btn = New-Object Windows.Forms.Button
$btn.Location = New-Object Drawing.Point(18,29)
$btn.Size = New-Object Drawing.Size(602,40)
$btn.Font = New-Object Drawing.Font('Segoe UI Semibold', 10)
$btn.FlatStyle = [Windows.Forms.FlatStyle]::Flat
$btn.FlatAppearance.BorderSize = 0
$btn.BackColor = $controlCard.BackColor
$btn.ForeColor = [Drawing.Color]::White
$btn.UseVisualStyleBackColor = $false
$btn.Cursor = [Windows.Forms.Cursors]::Hand
$btn.Text = 'إيقاف المعالجة وتمرير الصوت الأصلي'
$controlCard.Controls.Add($btn)
$btn.Add_Paint({
    param($sender,$paintArgs)
    $g = $paintArgs.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear($sender.Parent.BackColor)
    $rect = New-Object Drawing.Rectangle(4,4,($sender.Width-8),($sender.Height-8))
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $rect.Height
    $path.AddArc($rect.X,$rect.Y,$d,$d,90,180)
    $path.AddArc(($rect.Right-$d),$rect.Y,$d,$d,270,180)
    $path.CloseFigure()

    $glowOuter = New-Object Drawing.Pen([Drawing.Color]::FromArgb(24,55,145,255),7.0)
    $glowInner = New-Object Drawing.Pen([Drawing.Color]::FromArgb(38,75,165,255),3.0)
    $g.DrawPath($glowOuter,$path)
    $g.DrawPath($glowInner,$path)
    $glowOuter.Dispose()
    $glowInner.Dispose()

    if ([bool]$sender.Tag) {
        $colorA = [Drawing.Color]::FromArgb(15,91,205)
        $colorB = [Drawing.Color]::FromArgb(48,151,255)
    } else {
        $colorA = [Drawing.Color]::FromArgb(20,112,220)
        $colorB = [Drawing.Color]::FromArgb(58,163,255)
    }
    $gradient = New-Object Drawing.Drawing2D.LinearGradientBrush($rect,$colorA,$colorB,0.0)
    $g.FillPath($gradient,$path)
    $gradient.Dispose()
    $outline = New-Object Drawing.Pen([Drawing.Color]::FromArgb(115,125,190,255),1.0)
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
            (New-Object Drawing.Point(24,($centerY-10))),
            (New-Object Drawing.Point(24,($centerY+10))),
            (New-Object Drawing.Point(40,$centerY))
        ))
    }
    $iconPen.Dispose()

    $textRect = New-Object Drawing.RectangleF(52,0,($sender.Width-66),$sender.Height)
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

$controlInfoIcon = Add-StatusIcon $controlCard 18 72 20 'info' ([Drawing.Color]::FromArgb(95,175,255))
$controlHint = New-Object Windows.Forms.Label
$controlHint.Location = New-Object Drawing.Point(44,69)
$controlHint.Size = New-Object Drawing.Size(570,23)
$controlHint.Font = $script:mutedFont
$controlHint.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$controlHint.TextAlign = 'MiddleRight'
$controlHint.Text = 'عند الإيقاف يستمر صوت الميكروفون الخام دون مؤثرات'
$controlCard.Controls.Add($controlHint)

$verificationCard = New-Object Windows.Forms.Panel
$verificationCard.Location = New-Object Drawing.Point(18,636)
$verificationCard.Size = New-Object Drawing.Size(638,58)
$verificationCard.BackColor = [Drawing.Color]::FromArgb(22,32,51)
Set-RoundedCorners $verificationCard 12
$statusTab.Controls.Add($verificationCard)
$script:verificationSummaryLabel = New-Object Windows.Forms.Label
$verificationIcon = Add-StatusIcon $verificationCard 12 15 26 'check' ([Drawing.Color]::FromArgb(75,220,160))
$script:verificationSummaryLabel.Location = New-Object Drawing.Point(48,2)
$script:verificationSummaryLabel.Size = New-Object Drawing.Size(568,25)
$script:verificationSummaryLabel.Font = $script:mutedFont
$script:verificationSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$script:verificationSummaryLabel.TextAlign = 'MiddleRight'
$script:verificationSummaryLabel.AutoEllipsis = $true
$script:verificationSummaryLabel.Text = 'التحقق من الجهاز: لم يبدأ بعد'
$verificationCard.Controls.Add($script:verificationSummaryLabel)
$script:apoStatusSummaryLabel = New-Object Windows.Forms.Label
$script:apoStatusSummaryLabel.Location = New-Object Drawing.Point(48,29)
$script:apoStatusSummaryLabel.Size = New-Object Drawing.Size(568,25)
$script:apoStatusSummaryLabel.Font = $script:mutedFont
$script:apoStatusSummaryLabel.ForeColor = [Drawing.Color]::FromArgb(255,184,112)
$script:apoStatusSummaryLabel.TextAlign = 'MiddleRight'
$script:apoStatusSummaryLabel.AutoEllipsis = $true
$script:apoStatusSummaryLabel.Text = 'حالة APO: لم يتم تطبيقه أو تأكيد تشغيله'
$verificationCard.Controls.Add($script:apoStatusSummaryLabel)

$footerCard = New-Object Windows.Forms.Panel
$footerCard.Location = New-Object Drawing.Point(18,702)
$footerCard.Size = New-Object Drawing.Size(638,24)
$footerCard.BackColor = [Drawing.Color]::FromArgb(18,27,44)
Set-RoundedCorners $footerCard 8
$statusTab.Controls.Add($footerCard)
$lblLastUpdate = New-Object Windows.Forms.Label
$footerIcon = Add-StatusIcon $footerCard 10 0 22 'clock' ([Drawing.Color]::FromArgb(125,190,255))
$lblLastUpdate.Location = New-Object Drawing.Point(40,1)
$lblLastUpdate.Size = New-Object Drawing.Size(580,22)
$lblLastUpdate.Font = $script:mutedFont
$lblLastUpdate.ForeColor = [Drawing.Color]::FromArgb(151,169,198)
$lblLastUpdate.TextAlign = 'MiddleRight'
$lblLastUpdate.Text = 'آخر تحديث: بانتظار بيانات المحرك'
$footerCard.Controls.Add($lblLastUpdate)

function Refresh-Ui {
    $connectedBadge.Visible = $false
    $script:waveActive = $false
    $stateIcon.Invalidate()
    $stateCard.Invalidate()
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
    $lblWarn.Text = ''
    if ($h['state'] -eq 'WAITING_FOR_APO' -or $h['state'] -eq 'IDLE') {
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
        'FALLBACK' {
            $stateIcon.Tag = 'FALLBACK'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(255,184,112); $lblStateDetail.Text = 'الجسر غير نشط أو لا تصل بيانات ReaStream حديثة أو لم تُرصد معالجة صوتية فعلية'
        }
        'BYPASS' {
            $stateIcon.Tag = 'BYPASS'; $stateIcon.Invalidate()
            $lblState.Text = 'الحالة: تمرير الميكروفون الأصلي'; $lblState.ForeColor = [Drawing.Color]::FromArgb(151,169,198); $lblStateDetail.Text = 'محرك APO يمرر صوت الميكروفون الأصلي دون مؤثرات'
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
$btn.Add_Click({
    try { if (Get-Enabled) { Set-Enabled 0 } else { Set-Enabled 1 }; Refresh-Ui }
    catch { [Windows.Forms.MessageBox]::Show("تعذر تغيير الحالة: $($_.Exception.Message)", 'MicBridge') | Out-Null }
})
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Refresh-Ui })
$timer.Start()
Refresh-Ui

$form.Add_Shown({ Refresh-Devices })
$form.Add_FormClosed({ $verificationTimer.Stop(); $noticeTimer.Stop(); $deviceListScrollBarTimer.Stop(); $timer.Stop() })
[void]$form.ShowDialog()

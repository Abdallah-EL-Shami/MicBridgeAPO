using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace MicBridge.WebView2Prototype
{
    internal sealed class MainForm : Form
    {
        private readonly WebView2 _webView;

        private const int WmNcLButtonDown = 0x00A1;
        private const int HtCaption = 0x0002;

        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        // Keep the custom borderless appearance while enabling native Windows resize handling.
        protected override CreateParams CreateParams
        {
            get
            {
                const int WsThickFrame = 0x00040000;
                var cp = base.CreateParams;
                cp.Style |= WsThickFrame;
                return cp;
            }
        }

        public MainForm()
        {
            Text = "MicBridgeAPO — WebView2 Prototype";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(750, 880);
            MinimumSize = new Size(500, 587);
            MaximumSize = Size.Empty;
            AutoScaleMode = AutoScaleMode.None;
            BackColor = Color.FromArgb(12, 19, 32);
            ShowInTaskbar = true;
            SetRoundedWindowRegion();

            _webView = new WebView2
            {
                Dock = DockStyle.Fill,
                DefaultBackgroundColor = Color.FromArgb(12, 19, 32),
                ZoomFactor = 1.0
            };
            Controls.Add(_webView);
            Load += MainForm_Load;
            Resize += (_, __) => SetRoundedWindowRegion();
        }

        private void SetRoundedWindowRegion()
        {
            using (var path = new GraphicsPath())
            {
                // Match the prototype's proportional corner radii at every window size.
                int radiusX = Math.Max(1, (int)Math.Round(ClientSize.Width * 0.03478));
                int radiusY = Math.Max(1, (int)Math.Round(ClientSize.Height * 0.02474));
                path.AddArc(0, 0, radiusX * 2, radiusY * 2, 180, 90);
                path.AddArc(ClientSize.Width - radiusX * 2 - 1, 0, radiusX * 2, radiusY * 2, 270, 90);
                path.AddArc(ClientSize.Width - radiusX * 2 - 1, ClientSize.Height - radiusY * 2 - 1, radiusX * 2, radiusY * 2, 0, 90);
                path.AddArc(0, ClientSize.Height - radiusY * 2 - 1, radiusX * 2, radiusY * 2, 90, 90);
                path.CloseFigure();
                Region = new Region(path);
            }
        }

        private const int WmNcHitTest = 0x0084;
        private const int WmSizing = 0x0214;
        private const int HtLeft = 10, HtRight = 11, HtTop = 12, HtTopLeft = 13;
        private const int HtTopRight = 14, HtBottom = 15, HtBottomLeft = 16, HtBottomRight = 17;
        private const int WmszLeft = 1, WmszRight = 2, WmszTop = 3, WmszTopLeft = 4;
        private const int WmszTopRight = 5, WmszBottom = 6, WmszBottomLeft = 7, WmszBottomRight = 8;
        private const double WindowAspectRatio = 750.0 / 880.0;
        private const int ResizeGrip = 9;

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeRect
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WmNcHitTest)
            {
                // WM_NCHITTEST carries screen coordinates in lParam; do not rely on Cursor.Position.
                long packed = m.LParam.ToInt64();
                int screenX = unchecked((short)(packed & 0xFFFF));
                int screenY = unchecked((short)((packed >> 16) & 0xFFFF));
                Point point = PointToClient(new Point(screenX, screenY));

                bool left = point.X >= 0 && point.X < ResizeGrip;
                bool right = point.X <= ClientSize.Width && point.X > ClientSize.Width - ResizeGrip;
                bool top = point.Y >= 0 && point.Y < ResizeGrip;
                bool bottom = point.Y <= ClientSize.Height && point.Y > ClientSize.Height - ResizeGrip;

                if (top && left) m.Result = (IntPtr)HtTopLeft;
                else if (top && right) m.Result = (IntPtr)HtTopRight;
                else if (bottom && left) m.Result = (IntPtr)HtBottomLeft;
                else if (bottom && right) m.Result = (IntPtr)HtBottomRight;
                else if (left) m.Result = (IntPtr)HtLeft;
                else if (right) m.Result = (IntPtr)HtRight;
                else if (top) m.Result = (IntPtr)HtTop;
                else if (bottom) m.Result = (IntPtr)HtBottom;
                else
                {
                    base.WndProc(ref m);
                }
                return;
            }

            if (m.Msg == WmSizing)
            {
                base.WndProc(ref m);
                var rect = Marshal.PtrToStructure<NativeRect>(m.LParam);
                int edge = m.WParam.ToInt32();
                int width = rect.Right - rect.Left;
                int height = rect.Bottom - rect.Top;

                if (edge == WmszLeft || edge == WmszRight)
                    height = (int)Math.Round(width / WindowAspectRatio);
                else if (edge == WmszTop || edge == WmszBottom)
                    width = (int)Math.Round(height * WindowAspectRatio);
                else if (width / (double)Math.Max(1, height) > WindowAspectRatio)
                    width = (int)Math.Round(height * WindowAspectRatio);
                else
                    height = (int)Math.Round(width / WindowAspectRatio);

                const int minimumWidth = 500;
                const int minimumHeight = 587;
                if (width < minimumWidth)
                {
                    width = minimumWidth;
                    height = (int)Math.Round(width / WindowAspectRatio);
                }
                if (height < minimumHeight)
                {
                    height = minimumHeight;
                    width = (int)Math.Round(height * WindowAspectRatio);
                }

                if (edge == WmszLeft || edge == WmszTopLeft || edge == WmszBottomLeft)
                    rect.Left = rect.Right - width;
                else
                    rect.Right = rect.Left + width;

                if (edge == WmszTop || edge == WmszTopLeft || edge == WmszTopRight)
                    rect.Top = rect.Bottom - height;
                else
                    rect.Bottom = rect.Top + height;

                Marshal.StructureToPtr(rect, m.LParam, false);
                return;
            }

            base.WndProc(ref m);
        }

        private async void MainForm_Load(object? sender, EventArgs e)
        {
            try
            {
                var webRoot = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Web");
                var startPage = Path.Combine(webRoot, "index.html");
                if (!File.Exists(startPage))
                    throw new FileNotFoundException("The prototype HTML file is missing.", startPage);

                // Experiment-only writable location beside the extracted test build.
                // Production will use an installer-provisioned ProgramData folder; LocalAppData is not used.
                var userData = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "WebView2UserData");
                Directory.CreateDirectory(userData);

                var environment = await CoreWebView2Environment.CreateAsync(null, userData);
                await _webView.EnsureCoreWebView2Async(environment);
                _webView.CoreWebView2.Settings.AreDefaultContextMenusEnabled = false;
                _webView.CoreWebView2.Settings.IsStatusBarEnabled = false;
                _webView.CoreWebView2.Settings.IsZoomControlEnabled = false;
                _webView.CoreWebView2.WebMessageReceived += CoreWebView2_WebMessageReceived;

                var webUri = new Uri(startPage);
                _webView.Source = webUri;
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "تعذر تشغيل واجهة WebView2 التجريبية.\r\n\r\n" + ex.Message +
                    "\r\n\r\nتأكد من تثبيت Microsoft Edge WebView2 Runtime.",
                    "MicBridgeAPO — WebView2",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
                Close();
            }
        }

        private void CoreWebView2_WebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            var message = e.TryGetWebMessageAsString();
            switch (message)
            {
                case "minimize":
                    WindowState = FormWindowState.Minimized;
                    break;
                case "close":
                    Close();
                    break;
                case "begin-drag":
                    ReleaseCapture();
                    SendMessage(Handle, WmNcLButtonDown, new IntPtr(HtCaption), IntPtr.Zero);
                    break;
            }
        }
    }
}
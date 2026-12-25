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

        public MainForm()
        {
            Text = "MicBridgeAPO — WebView2 Prototype";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(750, 880);
            MinimumSize = new Size(750, 880);
            MaximumSize = new Size(750, 880);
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
                const int radiusX = 26;
                const int radiusY = 22;
                path.AddArc(0, 0, radiusX * 2, radiusY * 2, 180, 90);
                path.AddArc(ClientSize.Width - radiusX * 2 - 1, 0, radiusX * 2, radiusY * 2, 270, 90);
                path.AddArc(ClientSize.Width - radiusX * 2 - 1, ClientSize.Height - radiusY * 2 - 1, radiusX * 2, radiusY * 2, 0, 90);
                path.AddArc(0, ClientSize.Height - radiusY * 2 - 1, radiusX * 2, radiusY * 2, 90, 90);
                path.CloseFigure();
                Region = new Region(path);
            }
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
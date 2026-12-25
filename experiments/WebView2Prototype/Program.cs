using System;
using System.Windows.Forms;

namespace MicBridge.WebView2Prototype
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            bool previewMode = Array.Exists(args, arg => string.Equals(arg, "--preview", StringComparison.OrdinalIgnoreCase));
            Application.Run(new MainForm(previewMode));
        }
    }
}
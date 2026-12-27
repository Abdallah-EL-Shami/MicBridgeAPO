using System;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.Threading.Tasks;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Web.Script.Serialization;

namespace MicBridge.WebView2Prototype
{
    // The single JavaScript-facing surface. Internal services are deliberately kept
    // behind this facade; JavaScript never receives file paths or process arguments.
    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.AutoDual)]
    public sealed class MicBridgeWebViewBridge
    {
        private readonly CoreAudioDeviceService _devices = new CoreAudioDeviceService();
        private readonly ProgramDataStateService _state = new ProgramDataStateService();
        private readonly EndpointCommandService _commands = new EndpointCommandService();
        private readonly ConcurrentDictionary<string, EndpointOperationProgressDto> _endpointOperations = new ConcurrentDictionary<string, EndpointOperationProgressDto>(StringComparer.Ordinal);

        public string GetCaptureDevicesJson()
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<IList<CaptureDeviceDto>>
                {
                    Success = true,
                    Data = _devices.GetCaptureDevices()
                });
            }
            catch (Exception ex)
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<object>
                {
                    Success = false,
                    Error = "DEVICE_ENUMERATION_FAILED",
                    Message = ex.Message
                });
            }
        }

        public string VerifyCaptureEndpointJson(string endpointId)
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<CaptureEndpointVerificationDto>
                {
                    Success = true,
                    Data = _devices.VerifyCaptureEndpoint(endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("CAPTURE_ENDPOINT_VERIFY_FAILED", ex);
            }
        }

        public string VerifyEndpointJson(string endpointId)
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<EndpointVerificationDto>
                {
                    Success = true,
                    Data = _commands.Verify(endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("VERIFY_FAILED", ex);
            }
        }

        public string RunEndpointOperationJson(string operation, string endpointId)
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<EndpointOperationDto>
                {
                    Success = true,
                    Data = _commands.RunElevated(operation, endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("ENDPOINT_OPERATION_FAILED", ex);
            }
        }

        public string BeginEndpointOperationJson(string operation, string endpointId)
        {
            string operationId = Guid.NewGuid().ToString("N");
            if (!_endpointOperations.TryAdd(operationId, new EndpointOperationProgressDto { Completed = false }))
                return SerializeError("ENDPOINT_OPERATION_START_FAILED", new InvalidOperationException("Could not register the endpoint operation."));

            Task.Run(() =>
            {
                EndpointOperationProgressDto progress;
                try
                {
                    progress = new EndpointOperationProgressDto
                    {
                        Completed = true,
                        Result = _commands.RunElevated(operation, endpointId)
                    };
                }
                catch (Exception ex)
                {
                    progress = new EndpointOperationProgressDto { Completed = true, Error = ex.Message };
                }
                _endpointOperations[operationId] = progress;
            });

            return new JavaScriptSerializer().Serialize(new BridgeResponse<string>
            {
                Success = true,
                Data = operationId
            });
        }

        public string GetEndpointOperationJson(string operationId)
        {
            EndpointOperationProgressDto progress;
            if (string.IsNullOrWhiteSpace(operationId) || !_endpointOperations.TryGetValue(operationId, out progress))
                return SerializeError("ENDPOINT_OPERATION_NOT_FOUND", new InvalidOperationException("The endpoint operation is no longer available."));

            string response = new JavaScriptSerializer().Serialize(new BridgeResponse<EndpointOperationProgressDto>
            {
                Success = true,
                Data = progress
            });
            if (progress.Completed)
            {
                EndpointOperationProgressDto removed;
                _endpointOperations.TryRemove(operationId, out removed);
            }
            return response;
        }

        public string GetEndpointStatusJson(string endpointId)
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<Dictionary<string, object>>
                {
                    Success = true,
                    Data = _state.ReadEndpointStatus(endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("STATUS_READ_FAILED", ex);
            }
        }

        public string GetControlStateJson(string endpointId)
        {
            try
            {
                return new JavaScriptSerializer().Serialize(new BridgeResponse<Dictionary<string, object>>
                {
                    Success = true,
                    Data = _state.ReadControlState(endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("CONTROL_READ_FAILED", ex);
            }
        }

        public string SetEndpointProcessingJson(string endpointId, bool enabled)
        {
            try
            {
                Dictionary<string, object> status = _state.ReadEndpointStatus(endpointId);
                if (!GetBool(status, "RuntimeReady"))
                    throw new InvalidOperationException("A fresh APO lock and input-process confirmation for this exact endpoint is required.");
                _state.WriteEndpointProcessing(endpointId, enabled);
                return new JavaScriptSerializer().Serialize(new BridgeResponse<Dictionary<string, object>>
                {
                    Success = true,
                    Data = _state.ReadControlState(endpointId)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("ENDPOINT_CONTROL_WRITE_FAILED", ex);
            }
        }

        public string SetGlobalBypassJson(bool bypassEnabled)
        {
            try
            {
                _state.WriteGlobalEnabled(!bypassEnabled);
                return new JavaScriptSerializer().Serialize(new BridgeResponse<Dictionary<string, object>>
                {
                    Success = true,
                    Data = _state.ReadControlState(null)
                });
            }
            catch (Exception ex)
            {
                return SerializeError("GLOBAL_BYPASS_WRITE_FAILED", ex);
            }
        }

        private static bool GetBool(IDictionary<string, object> values, string key)
        {
            object value;
            return values != null && values.TryGetValue(key, out value) && value is bool && (bool)value;
        }

        private static string SerializeError(string code, Exception ex)
        {
            return new JavaScriptSerializer().Serialize(new BridgeResponse<object>
            {
                Success = false,
                Error = code,
                Message = ex.Message
            });
        }
    }

    public sealed class BridgeResponse<T>
    {
        public bool Success { get; set; }
        public T Data { get; set; }
        public string Error { get; set; }
        public string Message { get; set; }
    }

    public sealed class CaptureDeviceDto
    {
        public string EndpointId { get; set; }
        public string Name { get; set; }
        public string State { get; set; }
        public int StateCode { get; set; }
    }

    public sealed class CaptureEndpointVerificationDto
    {
        public string Status { get; set; }
        public string EndpointId { get; set; }
        public string Name { get; set; }
        public string Detail { get; set; }
    }

    public sealed class EndpointVerificationDto
    {
        public string Status { get; set; }
        public string Detail { get; set; }
        public int ExitCode { get; set; }
    }

    public sealed class EndpointOperationDto
    {
        public string Operation { get; set; }
        public bool Success { get; set; }
        public bool ElevationCancelled { get; set; }
        public int ExitCode { get; set; }
        public string Message { get; set; }
    }

    public sealed class EndpointOperationProgressDto
    {
        public bool Completed { get; set; }
        public EndpointOperationDto Result { get; set; }
        public string Error { get; set; }
    }

    internal sealed class EndpointCommandService
    {
        private readonly string _backendPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "MicBridgeClean.exe");

        public EndpointVerificationDto Verify(string endpointId)
        {
            ValidateEndpointId(endpointId);
            if (!File.Exists(_backendPath))
                throw new FileNotFoundException("MicBridgeClean.exe was not found beside the application.", _backendPath);

            var info = new ProcessStartInfo
            {
                FileName = _backendPath,
                Arguments = "verify --endpoint-id " + QuoteArgument(endpointId),
                WorkingDirectory = Path.GetDirectoryName(_backendPath),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using (var process = Process.Start(info))
            {
                if (process == null) throw new InvalidOperationException("Could not start the read-only verification command.");
                if (!process.WaitForExit(30000))
                {
                    try { process.Kill(); } catch { }
                    throw new TimeoutException("Endpoint verification exceeded 30 seconds.");
                }
                string stdout = process.StandardOutput.ReadToEnd();
                string stderr = process.StandardError.ReadToEnd();
                var result = new EndpointVerificationDto
                {
                    Status = process.ExitCode == 0 ? "Verified" :
                        process.ExitCode == 10 ? "NotApplied" : "Inconsistent",
                    Detail = stderr,
                    ExitCode = process.ExitCode
                };
                try
                {
                    var parsed = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(stdout);
                    object value;
                    if (parsed != null && parsed.TryGetValue("detail", out value))
                        result.Detail = Convert.ToString(value, CultureInfo.InvariantCulture);
                    object reportedStatus;
                    if (parsed != null && parsed.TryGetValue("status", out reportedStatus))
                    {
                        string status = Convert.ToString(reportedStatus, CultureInfo.InvariantCulture);
                        if ((process.ExitCode == 0 && status == "Verified") ||
                            (process.ExitCode == 10 && status == "NotApplied") ||
                            (process.ExitCode != 0 && process.ExitCode != 10 && status == "Inconsistent"))
                            result.Status = status;
                        else
                            result.Status = "Inconsistent";
                    }
                }
                catch
                {
                    result.Detail = "Verification JSON could not be parsed; the CLI exit code remains authoritative. " + stderr;
                }
                if (string.IsNullOrWhiteSpace(result.Detail))
                    result.Detail = "MicBridgeClean verification exit code: " + process.ExitCode.ToString(CultureInfo.InvariantCulture) + ".";
                return result;
            }
        }

        public EndpointOperationDto RunElevated(string operation, string endpointId)
        {
            ValidateEndpointId(endpointId);
            if (!string.Equals(operation, "attach", StringComparison.Ordinal) &&
                !string.Equals(operation, "detach", StringComparison.Ordinal))
                throw new ArgumentException("Only the typed attach and detach operations are permitted.", "operation");
            if (!File.Exists(_backendPath))
                throw new FileNotFoundException("MicBridgeClean.exe was not found beside the application.", _backendPath);

            // Re-run the read-only backend verification immediately before consent
            // and elevation. A stale UI result must never authorize an endpoint mutation.
            EndpointVerificationDto preflight = Verify(endpointId);
            bool operationMatchesState =
                (operation == "attach" && preflight.Status == "NotApplied") ||
                (operation == "detach" && preflight.Status == "Verified");
            if (!operationMatchesState)
                throw new InvalidOperationException(
                    "The selected endpoint no longer has the expected verified state. " +
                    "Current status: " + preflight.Status + ". " + preflight.Detail);

            var consent = MessageBox.Show(
                operation == "attach"
                    ? "سيتم تطبيق MicBridge APO على الميكروفون المحدد. هل تريد المتابعة؟"
                    : "سيتم إزالة MicBridge APO من الميكروفون المحدد فقط. هل تريد المتابعة؟",
                "MicBridgeAPO",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Question);
            if (consent != DialogResult.Yes)
                return new EndpointOperationDto { Operation = operation, Success = false, ElevationCancelled = true, ExitCode = 0, Message = "The operation was declined by the user." };

            var info = new ProcessStartInfo
            {
                FileName = _backendPath,
                Arguments = operation + " --endpoint-id " + QuoteArgument(endpointId),
                WorkingDirectory = Path.GetDirectoryName(_backendPath),
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden
            };
            try
            {
                using (var process = Process.Start(info))
                {
                    if (process == null) throw new InvalidOperationException("The elevated endpoint operation did not start.");
                    if (!process.WaitForExit(120000))
                    {
                        try { process.Kill(); } catch { }
                        throw new TimeoutException("The elevated endpoint operation exceeded 120 seconds.");
                    }
                    return new EndpointOperationDto
                    {
                        Operation = operation,
                        Success = process.ExitCode == 0,
                        ExitCode = process.ExitCode,
                        Message = process.ExitCode == 0 ? "Operation completed." : "MicBridgeClean returned exit code " + process.ExitCode.ToString(CultureInfo.InvariantCulture) + "."
                    };
                }
            }
            catch (Win32Exception ex)
            {
                if (ex.NativeErrorCode == 1223)
                    return new EndpointOperationDto { Operation = operation, Success = false, ElevationCancelled = true, ExitCode = 1223, Message = "The administrator approval prompt was cancelled." };
                throw;
            }
        }

        private static void ValidateEndpointId(string endpointId)
        {
            if (string.IsNullOrWhiteSpace(endpointId) || endpointId.Length > 1024 || endpointId.IndexOf('\0') >= 0)
                throw new ArgumentException("A valid capture endpoint ID is required.", "endpointId");
        }

        private static string QuoteArgument(string value)
        {
            var result = new StringBuilder();
            result.Append('"');
            int slashes = 0;
            foreach (char ch in value)
            {
                if (ch == '\\') { slashes++; continue; }
                if (ch == '"')
                {
                    result.Append('\\', slashes * 2 + 1);
                    result.Append('"');
                    slashes = 0;
                    continue;
                }
                if (slashes > 0) { result.Append('\\', slashes); slashes = 0; }
                result.Append(ch);
            }
            if (slashes > 0) result.Append('\\', slashes * 2);
            result.Append('"');
            return result.ToString();
        }
    }

    internal sealed class ProgramDataStateService
    {
        private readonly string _root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "MicBridgeAPO");
        private readonly Dictionary<string, TxObservation> _tx = new Dictionary<string, TxObservation>(StringComparer.Ordinal);

        public Dictionary<string, object> ReadEndpointStatus(string endpointId)
        {
            ValidateEndpointId(endpointId);
            string statusDirectory = Path.Combine(_root, "status");
            var values = new Dictionary<string, string>(StringComparer.Ordinal);
            if (!Directory.Exists(_root)) return EmptyStatusData();
            EnsureExistingDirectory(_root);
            if (!Directory.Exists(statusDirectory)) return EmptyStatusData();
            EnsureExistingDirectory(statusDirectory);
            string path = Path.Combine(statusDirectory, HashEndpoint(endpointId) + ".status");
            if (PathEntryExists(path))
            {
                EnsureRegularFile(path);
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var reader = new StreamReader(stream, Encoding.UTF8, true))
                {
                    string line;
                    while ((line = reader.ReadLine()) != null)
                    {
                        int split = line.IndexOf('=');
                        if (split <= 0) continue;
                        values[line.Substring(0, split).Trim()] = line.Substring(split + 1).Trim();
                    }
                }
            }

            string publishedEndpoint;
            bool matches = values.TryGetValue("endpointId", out publishedEndpoint) &&
                string.Equals(publishedEndpoint, endpointId, StringComparison.Ordinal);
            long timestamp = 0;
            string timestampText;
            bool hasTimestamp = values.TryGetValue("ts", out timestampText) &&
                long.TryParse(timestampText, NumberStyles.Integer, CultureInfo.InvariantCulture, out timestamp);
            double ageMs = double.PositiveInfinity;
            if (hasTimestamp)
            {
                try { ageMs = (DateTime.UtcNow - DateTime.FromFileTimeUtc(timestamp)).TotalMilliseconds; }
                catch { ageMs = double.PositiveInfinity; }
            }
            bool fresh = matches && ageMs >= 0 && ageMs < 3500;
            bool runtimeFresh = matches && ageMs >= 0 && ageMs < 1500;
            bool apoReady = ValueIsOne(values, "apoReady");
            bool inputReady = ValueIsOne(values, "inputReady");
            long processCalls = ParseLong(values, "processCalls");
            bool runtimeReady = runtimeFresh && apoReady && inputReady && processCalls > 0 &&
                !ValueEquals(values, "state", "DISABLED");

            long txCount = ParseLong(values, "tx");
            DateTime now = DateTime.UtcNow;
            TxObservation observation;
            bool sendOk;
            lock (_tx)
            {
                if (!_tx.TryGetValue(endpointId, out observation))
                {
                    // A first sample is only a baseline, not proof of fresh TX.
                    // Require a subsequent counter change before showing active traffic.
                    observation = new TxObservation { Count = txCount, LastChangedUtc = DateTime.MinValue };
                    _tx[endpointId] = observation;
                }
                else if (observation.Count != txCount)
                {
                    observation.Count = txCount;
                    observation.LastChangedUtc = now;
                }
                sendOk = txCount > 0 && observation.LastChangedUtc != DateTime.MinValue &&
                    (now - observation.LastChangedUtc).TotalSeconds < 3.0;
            }
            double rxAgeMs = ParseDouble(values, "rxAgeMs", double.PositiveInfinity);
            bool receiveOk = ParseLong(values, "rx") > 0 && rxAgeMs >= 0 && rxAgeMs < 1500;
            bool waveActive = fresh && ValueEquals(values, "state", "PROCESSING") && sendOk && receiveOk;

            var data = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                { "Available", values.Count > 0 },
                { "EndpointMatches", matches },
                { "Fresh", fresh },
                { "RuntimeFresh", runtimeFresh },
                { "AgeMs", double.IsInfinity(ageMs) || double.IsNaN(ageMs) ? null : (object)ageMs },
                { "RuntimeReady", runtimeReady },
                { "ApoReady", apoReady },
                { "InputReady", inputReady },
                { "ProcessCalls", processCalls },
                { "SendRecent", sendOk },
                { "ReceiveRecent", receiveOk },
                { "WaveActive", waveActive }
            };
            foreach (var pair in values) data[pair.Key] = pair.Value;
            if (!matches)
            {
                data["Fresh"] = false;
                data["RuntimeFresh"] = false;
                data["RuntimeReady"] = false;
                data["WaveActive"] = false;
            }
            return data;
        }

        public Dictionary<string, object> ReadControlState(string endpointId)
        {
            if (PathEntryExists(_root)) EnsureExistingDirectory(_root);
            string stateDirectory = Path.Combine(_root, "State");
            string endpointDirectory = Path.Combine(stateDirectory, "EndpointControl");
            if (PathEntryExists(stateDirectory)) EnsureExistingDirectory(stateDirectory);
            if (PathEntryExists(endpointDirectory)) EnsureExistingDirectory(endpointDirectory);
            bool global = ReadIniEnabled(Path.Combine(_root, "control.ini"), "Control", true);
            bool endpoint = string.IsNullOrWhiteSpace(endpointId) || ReadIniEnabled(
                Path.Combine(endpointDirectory, HashEndpoint(endpointId) + ".ini"), "Endpoint", true);
            return new Dictionary<string, object>
            {
                { "GlobalEnabled", global },
                { "GlobalBypass", !global },
                { "EndpointEnabled", endpoint },
                { "EndpointId", endpointId ?? string.Empty }
            };
        }

        public void WriteEndpointProcessing(string endpointId, bool enabled)
        {
            ValidateEndpointId(endpointId);
            string stateDirectory = Path.Combine(_root, "State");
            string controlDirectory = Path.Combine(stateDirectory, "EndpointControl");
            EnsureExistingDirectory(_root);
            EnsureExistingDirectory(stateDirectory);
            EnsureExistingDirectory(controlDirectory);
            WriteAtomic(Path.Combine(controlDirectory, HashEndpoint(endpointId) + ".ini"),
                "[Endpoint]\r\nEnabled=" + (enabled ? "1" : "0") + "\r\n");
        }

        public void WriteGlobalEnabled(bool enabled)
        {
            EnsureExistingDirectory(_root);
            string stateDirectory = Path.Combine(_root, "State");
            string stagingDirectory = Path.Combine(stateDirectory, "EndpointControl");
            EnsureExistingDirectory(stateDirectory);
            EnsureExistingDirectory(stagingDirectory);

            // The installer grants standard users Modify on control.ini itself,
            // not on the ProgramData product directory. Stage inside the already
            // writable endpoint-control directory, then atomically replace the
            // existing file on the same volume. ReplaceFile preserves the target
            // file's security descriptor; no broader directory ACL is required.
            string target = Path.Combine(_root, "control.ini");
            if (!PathEntryExists(target))
                throw new FileNotFoundException("control.ini must be provisioned by the MicBridge installer.", target);
            WriteAtomic(target,
                "[Control]\r\nEnabled=" + (enabled ? "1" : "0") + "\r\n",
                stagingDirectory);
        }

        private static Dictionary<string, object> EmptyStatusData()
        {
            return new Dictionary<string, object>
            {
                { "Available", false }, { "EndpointMatches", false }, { "Fresh", false },
                { "RuntimeFresh", false }, { "AgeMs", null },
                { "RuntimeReady", false }, { "ApoReady", false }, { "InputReady", false },
                { "ProcessCalls", 0L }, { "SendRecent", false }, { "ReceiveRecent", false },
                { "WaveActive", false }
            };
        }

        private static bool ReadIniEnabled(string path, string section, bool defaultValue)
        {
            if (!PathEntryExists(path))
            {
                string directory = Path.GetDirectoryName(path);
                if (PathEntryExists(directory)) EnsureExistingDirectory(directory);
                return defaultValue;
            }
            EnsureRegularFile(path);
            string content = File.ReadAllText(path, Encoding.ASCII);
            bool inSection = false;
            foreach (string raw in content.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string line = raw.Trim();
                if (line.StartsWith("[", StringComparison.Ordinal) && line.EndsWith("]", StringComparison.Ordinal))
                {
                    inSection = string.Equals(line.Substring(1, line.Length - 2), section, StringComparison.OrdinalIgnoreCase);
                    continue;
                }
                if (!inSection) continue;
                Match match = Regex.Match(line, @"^Enabled\s*=\s*([01])\s*$", RegexOptions.IgnoreCase);
                if (match.Success) return match.Groups[1].Value == "1";
            }
            return defaultValue;
        }

        private static void WriteAtomic(string target, string content, string temporaryDirectory = null)
        {
            if (PathEntryExists(target)) EnsureRegularFile(target);
            string directory = string.IsNullOrWhiteSpace(temporaryDirectory)
                ? Path.GetDirectoryName(target) : temporaryDirectory;
            EnsureExistingDirectory(directory);
            string temporary = Path.Combine(directory,
                Path.GetFileName(target) + "." + Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                File.WriteAllText(temporary, content, Encoding.ASCII);
                if (PathEntryExists(target)) File.Replace(temporary, target, null);
                else File.Move(temporary, target);
            }
            finally
            {
                try { if (File.Exists(temporary)) File.Delete(temporary); } catch { }
            }
        }

        private static bool PathEntryExists(string path)
        {
            try { File.GetAttributes(path); return true; }
            catch (FileNotFoundException) { return false; }
            catch (DirectoryNotFoundException) { return false; }
        }

        private static void EnsureExistingDirectory(string path)
        {
            if (!PathEntryExists(path)) throw new DirectoryNotFoundException("Required ProgramData directory is missing: " + path);
            FileAttributes attributes = File.GetAttributes(path);
            if ((attributes & FileAttributes.Directory) == 0 || (attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Refusing a redirected or invalid ProgramData directory: " + path);
        }

        private static void EnsureRegularFile(string path)
        {
            FileAttributes attributes = File.GetAttributes(path);
            if ((attributes & FileAttributes.Directory) != 0 || (attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Refusing a redirected or non-file ProgramData path: " + path);
        }

        private static string HashEndpoint(string endpointId)
        {
            using (var sha = SHA256.Create())
            {
                byte[] digest = sha.ComputeHash(Encoding.UTF8.GetBytes(endpointId));
                var result = new StringBuilder(64);
                foreach (byte value in digest) result.Append(value.ToString("x2", CultureInfo.InvariantCulture));
                return result.ToString();
            }
        }

        private static void ValidateEndpointId(string endpointId)
        {
            if (string.IsNullOrWhiteSpace(endpointId) || endpointId.Length > 1024 || endpointId.IndexOf('\0') >= 0)
                throw new ArgumentException("A valid capture endpoint ID is required.", "endpointId");
        }

        private static bool ValueIsOne(IDictionary<string, string> values, string key)
        {
            return values.ContainsKey(key) && values[key] == "1";
        }

        private static bool ValueEquals(IDictionary<string, string> values, string key, string expected)
        {
            return values.ContainsKey(key) && string.Equals(values[key], expected, StringComparison.OrdinalIgnoreCase);
        }

        private static long ParseLong(IDictionary<string, string> values, string key)
        {
            long result;
            return values.ContainsKey(key) && long.TryParse(values[key], NumberStyles.Integer, CultureInfo.InvariantCulture, out result) ? result : 0;
        }

        private static double ParseDouble(IDictionary<string, string> values, string key, double fallback)
        {
            double result;
            return values.ContainsKey(key) && double.TryParse(values[key], NumberStyles.Float, CultureInfo.InvariantCulture, out result) ? result : fallback;
        }

        private sealed class TxObservation
        {
            public long Count;
            public DateTime LastChangedUtc;
        }
    }

    internal sealed class CoreAudioDeviceService
    {
        private const int DeviceStateAll = 0x0000000F;
        private const int DataFlowCapture = 1;
        private const int RoleMultimedia = 1;

        public CaptureEndpointVerificationDto VerifyCaptureEndpoint(string endpointId)
        {
            if (string.IsNullOrWhiteSpace(endpointId) || endpointId.Length > 1024 || endpointId.IndexOf('\0') >= 0)
                throw new ArgumentException("A valid capture endpoint ID is required.", "endpointId");

            IList<CaptureDeviceDto> devices = GetCaptureDevices();
            CaptureDeviceDto match = null;
            int matchCount = 0;
            foreach (CaptureDeviceDto device in devices)
            {
                if (!string.Equals(device.EndpointId, endpointId, StringComparison.Ordinal))
                    continue;
                match = device;
                matchCount++;
            }

            if (matchCount == 0)
                return new CaptureEndpointVerificationDto
                {
                    Status = "NotFound",
                    EndpointId = endpointId,
                    Detail = "The selected capture endpoint is not present in the current Windows enumeration."
                };

            if (matchCount != 1)
                return new CaptureEndpointVerificationDto
                {
                    Status = "Duplicate",
                    EndpointId = endpointId,
                    Detail = "The selected endpoint ID matched more than one capture device."
                };

            if (match.StateCode != 0x00000001)
                return new CaptureEndpointVerificationDto
                {
                    Status = "Inactive",
                    EndpointId = endpointId,
                    Name = match.Name,
                    Detail = "The selected capture endpoint exists but is not in the Active state."
                };

            return new CaptureEndpointVerificationDto
            {
                Status = "Verified",
                EndpointId = endpointId,
                Name = match.Name,
                Detail = "Exactly one active capture endpoint matched the selected endpoint ID."
            };
        }

        public IList<CaptureDeviceDto> GetCaptureDevices()
        {
            ValidateInteropLayouts();
            var result = new List<CaptureDeviceDto>();
            IMMDeviceEnumerator enumerator = null;
            IMMDeviceCollection collection = null;
            try
            {
                enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
                Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(DataFlowCapture, DeviceStateAll, out collection));
                uint count;
                Marshal.ThrowExceptionForHR(collection.GetCount(out count));
                for (uint index = 0; index < count; index++)
                {
                    IMMDevice device = null;
                    try
                    {
                        Marshal.ThrowExceptionForHR(collection.Item(index, out device));
                        string id;
                        Marshal.ThrowExceptionForHR(device.GetId(out id));
                        int state;
                        Marshal.ThrowExceptionForHR(device.GetState(out state));
                        string name = ReadFriendlyName(device);
                        result.Add(new CaptureDeviceDto
                        {
                            EndpointId = id,
                            Name = name,
                            StateCode = state,
                            State = GetStateName(state)
                        });
                    }
                    finally
                    {
                        ReleaseCom(device);
                    }
                }
            }
            finally
            {
                ReleaseCom(collection);
                ReleaseCom(enumerator);
            }
            return result;
        }

        private static void ValidateInteropLayouts()
        {
            // The host is intentionally x64. PROPVARIANT contains an 8-byte
            // header followed by a 16-byte union on x64 (24 bytes total).
            // Fail closed before crossing the COM boundary if the runtime
            // layout ever changes due to a build/platform configuration change.
            int propVariantSize = Marshal.SizeOf(typeof(PropVariant));
            long pointerOffset = Marshal.OffsetOf(typeof(PropVariant), "PointerValue").ToInt64();
            int propertyKeySize = Marshal.SizeOf(typeof(PropertyKey));
            if (IntPtr.Size != 8 || propVariantSize != 24 ||
                pointerOffset != 8 || propertyKeySize != 20)
            {
                throw new PlatformNotSupportedException(
                    "Core Audio interop requires x64 layouts: PROPVARIANT=24 bytes, pointer offset=8, PROPERTYKEY=20 bytes.");
            }
        }

        private static string GetStateName(int state)
        {
            if ((state & 0x00000001) != 0) return "ACTIVE";
            if ((state & 0x00000002) != 0) return "DISABLED";
            if ((state & 0x00000004) != 0) return "NOT_PRESENT";
            if ((state & 0x00000008) != 0) return "UNPLUGGED";
            return "UNKNOWN";
        }

        private static string ReadFriendlyName(IMMDevice device)
        {
            IPropertyStore store = null;
            PropVariant value = new PropVariant();
            try
            {
                Marshal.ThrowExceptionForHR(device.OpenPropertyStore(0, out store));
                var key = PropertyKey.DeviceFriendlyName;
                Marshal.ThrowExceptionForHR(store.GetValue(ref key, out value));
                return value.GetString() ?? "Microphone";
            }
            finally
            {
                NativeMethods.PropVariantClear(ref value);
                ReleaseCom(store);
            }
        }

        private static void ReleaseCom(object value)
        {
            if (value != null && Marshal.IsComObject(value))
                Marshal.ReleaseComObject(value);
        }
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr client);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr client);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsctx, IntPtr activationParams, out IntPtr interfacePointer);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore properties);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PropertyKey
    {
        public Guid FormatId;
        public int PropertyId;
        public static PropertyKey DeviceFriendlyName
        {
            get { return new PropertyKey { FormatId = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"), PropertyId = 14 }; }
        }
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    internal struct PropVariant
    {
        [FieldOffset(0)] public ushort VariantType;
        [FieldOffset(8)] private IntPtr PointerValue;
        public string GetString()
        {
            return VariantType == 31 && PointerValue != IntPtr.Zero ? Marshal.PtrToStringUni(PointerValue) : null;
        }
    }

    internal static class NativeMethods
    {
        [DllImport("ole32.dll")]
        internal static extern int PropVariantClear(ref PropVariant value);
    }
}

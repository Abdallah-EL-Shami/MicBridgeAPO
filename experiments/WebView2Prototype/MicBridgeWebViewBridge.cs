using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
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

    internal sealed class CoreAudioDeviceService
    {
        private const int DeviceStateAll = 0x0000000F;
        private const int DataFlowCapture = 1;
        private const int RoleMultimedia = 1;

        public IList<CaptureDeviceDto> GetCaptureDevices()
        {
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

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-C0A7B9A5A3B3"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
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

    [StructLayout(LayoutKind.Explicit)]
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

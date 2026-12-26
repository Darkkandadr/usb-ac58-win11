using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class Ac58Driver
{
    [StructLayout(LayoutKind.Sequential)]
    struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public uint DevInst; public IntPtr Reserved; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SP_DRVINFO_DATA
    {
        public int cbSize; public uint DriverType; public UIntPtr Reserved;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Description;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string MfgName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string ProviderName;
        public System.Runtime.InteropServices.ComTypes.FILETIME DriverDate; public ulong DriverVersion;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SP_DEVINSTALL_PARAMS
    {
        public int cbSize; public uint Flags; public uint FlagsEx; public IntPtr hwndParent;
        public IntPtr InstallMsgHandler; public IntPtr InstallMsgHandlerContext; public IntPtr FileQueue;
        public UIntPtr ClassInstallReserved; public uint Reserved;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string DriverPath;
    }

    [DllImport("setupapi.dll", SetLastError = true)] static extern IntPtr SetupDiCreateDeviceInfoList(IntPtr classGuid, IntPtr hwnd);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetupDiOpenDeviceInfo(IntPtr set, string id, IntPtr hwnd, uint flags, ref SP_DEVINFO_DATA dev);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetupDiGetDeviceInstallParams(IntPtr set, ref SP_DEVINFO_DATA dev, ref SP_DEVINSTALL_PARAMS p);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetupDiSetDeviceInstallParams(IntPtr set, ref SP_DEVINFO_DATA dev, ref SP_DEVINSTALL_PARAMS p);
    [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiBuildDriverInfoList(IntPtr set, ref SP_DEVINFO_DATA dev, uint type);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetupDiEnumDriverInfo(IntPtr set, ref SP_DEVINFO_DATA dev, uint type, uint index, ref SP_DRVINFO_DATA drv);
    [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("newdev.dll", SetLastError = true)] static extern bool DiInstallDevice(IntPtr hwnd, IntPtr set, ref SP_DEVINFO_DATA dev, ref SP_DRVINFO_DATA drv, uint flags, out bool reboot);

    const uint SPDIT_COMPATDRIVER = 2, DI_ENUMSINGLEINF = 0x00010000, DI_FLAGSEX_ALLOWEXCLUDEDDRVS = 0x00000800;

    static void Check(bool ok, string what)
    {
        if (ok) return;
        int e = Marshal.GetLastWin32Error();
        throw new Win32Exception(e, what + " failed: 0x" + e.ToString("X"));
    }

    // Binds the driver from one INF to one device. The INF has to match the device's hardware ID.
    // install=false only looks the driver up. Returns true when Windows asks for a restart.
    public static bool Bind(string instanceId, string infPath, bool install, out string description)
    {
        IntPtr set = SetupDiCreateDeviceInfoList(IntPtr.Zero, IntPtr.Zero);
        try
        {
            var dev = new SP_DEVINFO_DATA(); dev.cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            Check(SetupDiOpenDeviceInfo(set, instanceId, IntPtr.Zero, 0, ref dev), "SetupDiOpenDeviceInfo");
            var p = new SP_DEVINSTALL_PARAMS(); p.cbSize = Marshal.SizeOf(typeof(SP_DEVINSTALL_PARAMS));
            Check(SetupDiGetDeviceInstallParams(set, ref dev, ref p), "SetupDiGetDeviceInstallParams");
            p.Flags |= DI_ENUMSINGLEINF; p.FlagsEx |= DI_FLAGSEX_ALLOWEXCLUDEDDRVS; p.DriverPath = infPath;
            Check(SetupDiSetDeviceInstallParams(set, ref dev, ref p), "SetupDiSetDeviceInstallParams");
            Check(SetupDiBuildDriverInfoList(set, ref dev, SPDIT_COMPATDRIVER), "SetupDiBuildDriverInfoList");
            var drv = new SP_DRVINFO_DATA(); drv.cbSize = Marshal.SizeOf(typeof(SP_DRVINFO_DATA));
            Check(SetupDiEnumDriverInfo(set, ref dev, SPDIT_COMPATDRIVER, 0, ref drv), "SetupDiEnumDriverInfo");
            ulong v = drv.DriverVersion;
            description = drv.Description + ", " + (v >> 48) + "." + ((v >> 32) & 0xffff) + "." + ((v >> 16) & 0xffff) + "." + (v & 0xffff);
            bool reboot = false;
            if (install) Check(DiInstallDevice(IntPtr.Zero, set, ref dev, ref drv, 0, out reboot), "DiInstallDevice");
            return reboot;
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
    }
}

public static class Ac58Usb
{
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, byte[] input, int inLen, byte[] output, int outLen, out int returned, IntPtr overlapped);

    const uint GET_NODE_CONNECTION_INFORMATION_EX = 0x220448, GET_NODE_CONNECTION_INFORMATION_EX_V2 = 0x22045C;

    // 0 = low, 1 = full, 2 = high (USB 2.0), 3 = SuperSpeed (USB 3.x), -1 = unknown
    public static int Speed(string hub, int port)
    {
        using (var h = CreateFile(hub, 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero))
        {
            if (h.IsInvalid) return -1;
            int n;
            // The plain _EX query reports "high speed" even for a device running at SuperSpeed.
            // Only bit 0 of the _EX_V2 flags tells the two apart.
            var v2 = new byte[16];
            BitConverter.GetBytes(port).CopyTo(v2, 0); BitConverter.GetBytes(16).CopyTo(v2, 4); BitConverter.GetBytes(7).CopyTo(v2, 8);
            if (DeviceIoControl(h, GET_NODE_CONNECTION_INFORMATION_EX_V2, v2, 16, v2, 16, out n, IntPtr.Zero) && (v2[12] & 1) != 0) return 3;
            var ex = new byte[4096];
            BitConverter.GetBytes(port).CopyTo(ex, 0);
            return DeviceIoControl(h, GET_NODE_CONNECTION_INFORMATION_EX, ex, ex.Length, ex, ex.Length, out n, IntPtr.Zero) ? ex[23] : -1;
        }
    }
}

using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using NAudio.Wave.Asio;

namespace APTool;

// A process-wide COM manifest would override the installed driver even if the
// portable DLL is missing. Scope the redirect to just one portable activation.
internal static class VoltDriver
{
    private static readonly Guid ClassId = new("B66BBE59-078E-4F67-8E6A-2094F698DAC3");
    private static readonly string PortablePath = Path.Combine(AppContext.BaseDirectory, "APVoltASIO.dll");
    internal static bool PortableAvailable => File.Exists(PortablePath);

    internal static AsioDriver Open()
    {
        try
        {
            return AsioDriver.GetAsioDriverByGuid(ClassId);
        }
        catch (COMException ex) when (ex.HResult is unchecked((int)0x80040154) or unchecked((int)0x8007007E))
        {
            if (!PortableAvailable)
                throw new InvalidOperationException("找不到 Volt 驱动，请安装 APVoltASIO-x64.msi 或将配套 DLL 放回工具目录。",ex);
            return OpenPortable();
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ActivationContext
    {
        public uint Size, Flags;
        public string Source;
        public ushort Processor, Language;
        public nint Directory, Resource, Application, Module;
    }

    [DllImport("kernel32.dll", EntryPoint="CreateActCtxW", ExactSpelling=true, SetLastError=true)]
    private static extern nint CreateActCtx(ref ActivationContext context);
    [DllImport("kernel32.dll",SetLastError=true)]
    private static extern bool ActivateActCtx(nint context,out nuint cookie);
    [DllImport("kernel32.dll")]
    private static extern bool DeactivateActCtx(uint flags,nuint cookie);
    [DllImport("kernel32.dll")]
    private static extern void ReleaseActCtx(nint context);

    internal static AsioDriver OpenPortable()
    {
        const uint ResourceNameValid=8;
        var info=new ActivationContext { Size=(uint)Marshal.SizeOf<ActivationContext>(),
            Flags=ResourceNameValid, Source=PortablePath, Resource=3 };
        var context=CreateActCtx(ref info);
        if(context == -1)
            throw new InvalidOperationException("无法加载便携版驱动，请使用配套的 APVoltASIO.dll 或安装 APVoltASIO-x64.msi。",new Win32Exception());
        try
        {
            if(!ActivateActCtx(context,out var cookie)) throw new Win32Exception();
            try { return AsioDriver.GetAsioDriverByGuid(ClassId); }
            finally { DeactivateActCtx(0,cookie); }
        }
        finally { ReleaseActCtx(context); }
    }
}

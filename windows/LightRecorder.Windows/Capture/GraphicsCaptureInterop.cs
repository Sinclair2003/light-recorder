using System.Runtime.InteropServices;
using SharpDX.Direct3D11;
using Windows.Graphics.Capture;
using Windows.Graphics.DirectX.Direct3D11;
using WinRT;

namespace LightRecorder.Windows.Capture;

internal static class GraphicsCaptureInterop
{
    [ComImport, Guid("3628E81B-3CAC-4C60-B7F4-23CE0E0C3356"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IGraphicsCaptureItemInterop
    {
        IntPtr CreateForWindow(IntPtr window, [In] ref Guid iid);
        IntPtr CreateForMonitor(IntPtr monitor, [In] ref Guid iid);
    }

    [DllImport("d3d11.dll")]
    private static extern int CreateDirect3D11DeviceFromDXGIDevice(IntPtr dxgiDevice, out IntPtr graphicsDevice);

    private static readonly Guid GraphicsCaptureItemIid = new("79C3F95B-31F7-4EC2-A464-632EF5D30760");

    /// 从 HWND 创建 GraphicsCaptureItem（无需打包身份，19041+ 可用）。
    public static GraphicsCaptureItem CreateItemForWindow(IntPtr window)
    {
        var interop = GraphicsCaptureItem.As<IGraphicsCaptureItemInterop>();
        var iid = GraphicsCaptureItemIid;
        var pointer = interop.CreateForWindow(window, ref iid);
        try { return MarshalInterface<GraphicsCaptureItem>.FromAbi(pointer)!; }
        finally { Marshal.Release(pointer); }
    }

    /// 用硬件（回退 WARP）D3D11 设备封装 WinRT IDirect3DDevice。
    public static IDirect3DDevice CreateDevice()
    {
        using var device = new Device(SharpDX.Direct3D.DriverType.Hardware, DeviceCreationFlags.BgraSupport);
        using var dxgi = device.QueryInterface<SharpDX.DXGI.Device3>();
        var hr = CreateDirect3D11DeviceFromDXGIDevice(dxgi.NativePointer, out var winRtPointer);
        if (hr != 0) throw new InvalidOperationException($"CreateDirect3D11DeviceFromDXGIDevice 失败：0x{hr:X8}");
        try { return MarshalInterface<IDirect3DDevice>.FromAbi(winRtPointer)!; }
        finally { Marshal.Release(winRtPointer); }
    }
}

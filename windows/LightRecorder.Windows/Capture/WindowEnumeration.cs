using System.Runtime.InteropServices;

namespace LightRecorder.Windows.Capture;

/// 可截图窗口信息（EnumWindows 枚举）。
public sealed record CapturableWindow(long Handle, string Title, string AppName, string BundleId,
    double Width, double Height, bool IsOnScreen)
{
    public Core.Capture.WindowCandidate ToCandidate() => new(Handle, Title, AppName, BundleId, Width, Height, IsOnScreen);
}

public static class WindowEnumeration
{
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc proc, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int index);

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct WINDOWPLACEMENT { public int length, flags, showCmd; public POINT ptMinPosition, ptMaxPosition; public RECT rcNormalPosition; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }

    private const int GwlExStyle = -20;
    private const int WsExToolWindow = 0x00000080;
    private const int WsExNoActivate = 0x08000000;

    /// 枚举第 0 层可见窗口：面积至少 200×150，有标题与进程。
    public static List<CapturableWindow> List()
    {
        var result = new List<CapturableWindow>();
        var seen = new HashSet<long>();
        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd)) return true;
            var exStyle = GetWindowLong(hWnd, GwlExStyle);
            if ((exStyle & WsExToolWindow) != 0 || (exStyle & WsExNoActivate) != 0) return true;
            if (!GetWindowRect(hWnd, out var rect)) return true;
            var width = rect.Right - rect.Left;
            var height = rect.Bottom - rect.Top;
            if (width < 200 || height < 150) return true;
            var length = GetWindowTextLength(hWnd);

            var builder = new System.Text.StringBuilder(length + 1);
            GetWindowText(hWnd, builder, builder.Capacity);
            var title = builder.ToString().Trim();


            GetWindowThreadProcessId(hWnd, out var pid);
            string appName = "", bundleId = "";
            try
            {
                using var process = System.Diagnostics.Process.GetProcessById((int)pid);
                appName = process.ProcessName;
                bundleId = process.ProcessName;
                try
                {
                    var path = process.MainModule?.FileName;
                    if (path is not null) appName = System.IO.Path.GetFileNameWithoutExtension(path);
                }
                catch { }
            }
            catch { }

            // “在屏上”= 最小化除外（多显示器下不严格判断）。
            if (title.Length == 0 && !appName.Contains("wemeet", StringComparison.OrdinalIgnoreCase)
                && !appName.Contains("TencentMeeting", StringComparison.OrdinalIgnoreCase)) return true;
            var onScreen = !IsIconic(hWnd);
            var handle = hWnd.ToInt64();
            if (seen.Add(handle))
                result.Add(new CapturableWindow(handle, title, appName, bundleId, width, height, onScreen));
            return true;
        }, IntPtr.Zero);
        return result.OrderByDescending(w => w.IsOnScreen).ThenByDescending(w => w.Width * w.Height).ToList();
    }

    public static bool WindowExists(long handle) => handle != 0 && IsWindowVisible((IntPtr)handle) && !IsIconic((IntPtr)handle);
}

using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using LightRecorder.Core.Capture;
using Windows.Graphics;
using Windows.Graphics.Capture;
using Windows.Graphics.DirectX;
using Windows.Graphics.DirectX.Direct3D11;
using Windows.Graphics.Imaging;
using WinRT;

namespace LightRecorder.Windows.Capture;

public sealed record CaptureSettings(double ChangeThreshold = 0.06, double MinimumInterval = 3,
    double DuplicateDistance = 6, double SettleDelay = 1.2)
{
    public static CaptureSettings Default { get; } = new();
}

/// 窗口画面监测引擎：帧到达 → 低分辨率变化检测 → 稳定后整帧存 PNG（dHash 去重）。
/// 与 Mac MeetingCaptureEngine 的策略一致：监测帧低分辨率、保存帧即当前整帧。
public sealed class ScreenCaptureEngine : IDisposable
{
    private readonly SynchronizationContext? _ui;
    private readonly object _gate = new();
    private IDirect3DDevice? _device;
    private GraphicsCaptureItem? _item;
    private Direct3D11CaptureFramePool? _pool;
    private GraphicsCaptureSession? _session;
    private SizeInt32 _lastSize;

    private byte[]? _previousThumb;       // 上一帧的缩略 BGRA
    private SoftwareBitmap? _latest;
    private int _reading;
    private long _nextSample;
    private bool _manualPending;
    private DateTime _lastChangeAt = DateTime.MinValue;
    private DateTime _lastSavedAt = DateTime.MinValue;
    private System.Timers.Timer? _settleTimer;
    private readonly List<ulong> _recentHashes = [];
    private string? _sessionDirectory;
    private MeetingCaptureSession? _metadata;

    public bool IsMonitoring { get; private set; }
    public string RootDirectory { get; }
    public string? CurrentSessionDirectory => _sessionDirectory;
    public event Action<string, string?>? StatusChanged;   // (状态文本, 截图路径?)
    public event Action<MeetingScreenshot>? Captured;
    public event Action<string>? Failed;

    public CaptureSettings Settings { get; set; } = CaptureSettings.Default;
    public bool AutoCapture { get; set; } = true;

    public ScreenCaptureEngine(string rootDirectory)
    {
        RootDirectory = rootDirectory;
        _ui = SynchronizationContext.Current;
    }

    public async Task StartAsync(CapturableWindow window)
    {
        lock (_gate) { if (IsMonitoring) return; }
        _device ??= GraphicsCaptureInterop.CreateDevice();
        _item = GraphicsCaptureInterop.CreateItemForWindow((IntPtr)window.Handle);
        _lastSize = _item.Size;
        _pool = Direct3D11CaptureFramePool.CreateFreeThreaded(_device, DirectXPixelFormat.B8G8R8A8UIntNormalized, 2, _lastSize);
        _pool.FrameArrived += OnFrameArrived;
        _session = _pool.CreateCaptureSession(_item);
        // 19041 上未打包应用必须带黄色边框（IsBorderRequired 为更高 SDK API），走系统默认。
        _session.IsCursorCaptureEnabled = false;


        _previousThumb = null;
        _recentHashes.Clear();
        _lastChangeAt = DateTime.MinValue;
        _lastSavedAt = DateTime.MinValue;
        BeginSession(window);
        IsMonitoring = true;
        _nextSample = 0;
        try { _session.StartCapture(); }
        catch { Stop(); throw; }
        StatusChanged?.Invoke("正在监测画面变化，翻页稳定后会自动保存截图。", null);
        await Task.CompletedTask;
    }

    public void Stop()
    {
        lock (_gate)
        {
            if (!IsMonitoring && _pool is null) return;
            IsMonitoring = false;
            _settleTimer?.Dispose();
            _settleTimer = null;
            _latest?.Dispose();
            _latest = null;
            _manualPending = false;
            try { _session?.Dispose(); } catch { }
            try { _pool?.Dispose(); } catch { }
            _session = null;
            _pool = null;
            _item = null;
            FinalizeSession();
        }
    }

    /// 事件线程：拷出软件位图并做变化检测；触发条件满足后由稳定定时器保存整帧。
    private async void OnFrameArrived(Direct3D11CaptureFramePool sender, object? args)
    {
        if (Interlocked.Exchange(ref _reading, 1) != 0) return;
        try
        {
            using var frame = sender.TryGetNextFrame();
            if (frame is null) return;
            if (Environment.TickCount64 < _nextSample && !_manualPending) return;
            _nextSample = Environment.TickCount64 + 250;
            var softwareBitmap = await SoftwareBitmap.CreateCopyFromSurfaceAsync(frame.Surface);
            using var bitmap = softwareBitmap;
            var (bytes, width, height, stride) = CopyToBytes(bitmap);
            if (width < 9 || height < 8) return;

            // 降采样到 128×80 灰度块比较（与 Mac 一致的监测分辨率）。
            var thumb = Downscale(bytes, width, height, stride, 128, 80);

            lock (_gate)
            {
            if (sender != _pool || !IsMonitoring) return;
            _latest?.Dispose();
            _latest = SoftwareBitmap.Copy(bitmap);
            if (_manualPending)
            {
                _manualPending = false;
                _ = Task.Run(() => SaveStableFrame(force: true));
            }
            if (_previousThumb is null)
            {
                _previousThumb = thumb;
                _lastChangeAt = DateTime.UtcNow;
                ScheduleSettle();
                return;
            }
            var ratio = ChangeRatio(_previousThumb, thumb);
            _previousThumb = thumb;
            if (!AutoCapture) return;
            if (ratio >= Settings.ChangeThreshold)
            {
                _lastChangeAt = DateTime.UtcNow;
                ScheduleSettle();
            }
            }
        }
        catch (Exception error) { Failed?.Invoke(error.Message); }
        finally { Volatile.Write(ref _reading, 0); }
    }

    private static (byte[] Bytes, int Width, int Height, int Stride) CopyToBytes(SoftwareBitmap bitmap)
    {
        var stride = checked(bitmap.PixelWidth * 4);
        var bytes = new byte[checked(stride * bitmap.PixelHeight)];
        bitmap.CopyToBuffer(bytes.AsBuffer());
        return (bytes, bitmap.PixelWidth, bitmap.PixelHeight, stride);
    }

    /// 简单箱式降采样：输出 BGRA 紧凑块（stride = width*4）。
    private static byte[] Downscale(byte[] source, int width, int height, int stride, int targetWidth, int targetHeight)
    {
        var result = new byte[targetWidth * targetHeight * 4];
        for (var y = 0; y < targetHeight; y++)
        {
            var sourceY0 = y * height / targetHeight;
            var sourceY1 = Math.Max(sourceY0 + 1, (y + 1) * height / targetHeight);
            for (var x = 0; x < targetWidth; x++)
            {
                var sourceX0 = x * width / targetWidth;
                var sourceX1 = Math.Max(sourceX0 + 1, (x + 1) * width / targetWidth);
                long b = 0, g = 0, r = 0, count = 0;
                for (var sy = sourceY0; sy < sourceY1; sy++)
                {
                    for (var sx = sourceX0; sx < sourceX1; sx++)
                    {
                        var offset = sy * stride + sx * 4;
                        b += source[offset]; g += source[offset + 1]; r += source[offset + 2];
                        count++;
                    }
                }
                var target = (y * targetWidth + x) * 4;
                result[target] = (byte)(b / count);
                result[target + 1] = (byte)(g / count);
                result[target + 2] = (byte)(r / count);
                result[target + 3] = 255;
            }
        }
        return result;
    }

    private static double ChangeRatio(byte[] previous, byte[] current)
    {
        if (previous.Length != current.Length) return 1;
        var changed = 0;
        var frames = current.Length / 4;
        for (var i = 0; i < frames; i++)
        {
            var o = i * 4;
            var delta = Math.Abs(previous[o] - current[o]) + Math.Abs(previous[o + 1] - current[o + 1]) + Math.Abs(previous[o + 2] - current[o + 2]);
            if (delta > 36) changed++;
        }
        return (double)changed / frames;
    }

    private void ScheduleSettle()
    {
        var delay = Math.Max(50, Settings.SettleDelay * 1000);
        _settleTimer?.Stop();
        _settleTimer?.Dispose();
        _settleTimer = new System.Timers.Timer(delay) { AutoReset = false };
        _settleTimer.Elapsed += (_, _) => SaveStableFrame();
        _settleTimer.Start();
    }

    /// 手动截图：立即保存当前帧（跳过自动开关与去重，仅保留空白检测）。
    public void RequestManualCapture()
    {
        lock (_gate)
        {
            if (_latest is null) { _manualPending = true; return; }
        }
        SaveStableFrame(force: true);
    }

    /// 稳定后保存：截取池里最新一帧（整帧），做空白与去重检查后写 PNG。
    private async void SaveStableFrame(bool force = false)
    {
        try
        {
            lock (_gate)
            {
                if (!IsMonitoring || (!AutoCapture && !force)) return;
                if (!force && DateTime.UtcNow - _lastChangeAt < TimeSpan.FromSeconds(Settings.SettleDelay))
                {
                    ScheduleSettle();
                    return;
                }
                if (!force && _lastSavedAt != DateTime.MinValue && DateTime.UtcNow - _lastSavedAt < TimeSpan.FromSeconds(Settings.MinimumInterval))
                {
                    _settleTimer = new System.Timers.Timer((Settings.MinimumInterval - (DateTime.UtcNow - _lastSavedAt).TotalSeconds) * 1000)
                    { AutoReset = false };
                    _settleTimer.Elapsed += (_, _) => SaveStableFrame();
                    _settleTimer.Start();
                    return;
                }
            }

            // 帧到达时已取走帧池内容。静止页面可能不再发帧，直接保存最近的快照。
            string directory;
            SoftwareBitmap copy;
            lock (_gate)
            {
                if (!IsMonitoring || _latest is null || _sessionDirectory is null) return;
                directory = _sessionDirectory;
                copy = SoftwareBitmap.Copy(_latest);
            }
            using var bitmap = copy;
            var (bytes, width, height, stride) = CopyToBytes(bitmap);
            // 空白/纯色画面过滤：亮度方差过小拒绝（与 Mac 一致）。
            if (!HasVisibleContent(bytes, width, height, stride))
            {
                StatusChanged?.Invoke("目标窗口当前没有可见画面，等待内容出现。", null);
                return;
            }
            // dHash 去重（手动截图跳过）。
            var hash = ContentHash.Compute(bytes.AsSpan(0, stride * height), width, height, stride);
            lock (_gate)
            {
                if (!force && _recentHashes.Count > 0)
                {
                    var duplicate = _recentHashes.Any(h => ContentHash.Distance(h, hash) <= (int)Settings.DuplicateDistance);
                    if (duplicate)
                    {
                        StatusChanged?.Invoke("画面与已保存截图相似，跳过。", null);
                        return;
                    }
                }
            }

            var shot = await SavePngAsync(bitmap, directory);
            lock (_gate)
            {
                if (_sessionDirectory != directory) return;
                _lastSavedAt = DateTime.UtcNow;
                _recentHashes.Add(hash);
                if (_recentHashes.Count > 256) _recentHashes.RemoveAt(0);
            }
            Captured?.Invoke(shot);
            StatusChanged?.Invoke($"已自动保存 {shot.CapturedAt:HH:mm:ss} 的截图。", shot.Url);
        }
        catch (Exception error)
        {
            Failed?.Invoke("截图失败，监测仍在继续：" + error.Message);
        }
    }

    private static bool HasVisibleContent(byte[] bgra, int width, int height, int stride)
    {
        double sum = 0, sumSquares = 0;
        var count = 0;
        for (var y = 0; y < height; y += 4)
        {
            for (var x = 0; x < width; x += 4)
            {
                var offset = y * stride + x * 4;
                var luminance = (114 * bgra[offset] + 587 * bgra[offset + 1] + 299 * bgra[offset + 2]) / 1000.0;
                sum += luminance; sumSquares += luminance * luminance; count++;
            }
        }
        if (count == 0) return false;
        var mean = sum / count;
        var variance = sumSquares / count - mean * mean;
        return variance > 4; // 与 Mac 端阈值量级一致。
    }

    private async Task<MeetingScreenshot> SavePngAsync(SoftwareBitmap bitmap, string directory)
    {
        Directory.CreateDirectory(directory);
        var stamp = DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss_fff", CultureInfo.InvariantCulture);
        var baseName = "截图_" + stamp;
        var path = Path.Combine(directory, baseName + ".png");
        var index = 1;
        while (File.Exists(path))
        {
            index++;
            path = Path.Combine(directory, $"{baseName}_{index}.png");
        }

        using var bgra = SoftwareBitmap.Convert(bitmap, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore);
        using (var fileStream = File.Create(path))
        using (var randomAccess = System.IO.WindowsRuntimeStreamExtensions.AsRandomAccessStream(fileStream))
        {
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, randomAccess);
            encoder.SetSoftwareBitmap(bgra);
            await encoder.FlushAsync();
        }

        var captured = DateTime.Now.ToUniversalTime();
        return new MeetingScreenshot { Url = path, CapturedAt = captured };
    }

    private void BeginSession(CapturableWindow window)
    {
        var startedAt = DateTime.Now;
        var directory = MakeSessionDirectory(startedAt);
        _metadata = new MeetingCaptureSession
        {
            StartedAt = DateTime.SpecifyKind(startedAt, DateTimeKind.Local).ToUniversalTime(),
            WindowTitle = window.Title,
            AppName = window.AppName,
            BundleId = window.BundleId,
            WindowId = window.Handle
        };
        _metadata.Save(directory);
        _sessionDirectory = directory;
    }

    private void FinalizeSession()
    {
        if (_sessionDirectory is null || _metadata is null) return;
        _metadata.EndedAt = DateTime.UtcNow;
        try { _metadata.Save(_sessionDirectory); } catch { }
        // 空会话清理：不保留没有任何截图的目录。
        if (Directory.Exists(_sessionDirectory) &&
            !Directory.EnumerateFiles(_sessionDirectory, "*.png").Any())
        {
            try { Directory.Delete(_sessionDirectory); } catch { }
        }
        _sessionDirectory = null;
        _metadata = null;
    }

    private string MakeSessionDirectory(DateTime date)
    {
        Directory.CreateDirectory(RootDirectory);
        var baseName = date.ToString("yyyy-MM-dd HH-mm-ss", CultureInfo.InvariantCulture);
        var candidate = Path.Combine(RootDirectory, baseName);
        var index = 1;
        while (Directory.Exists(candidate))
        {
            index++;
            candidate = Path.Combine(RootDirectory, $"{baseName}_{index}");
        }
        Directory.CreateDirectory(candidate);
        return candidate;
    }

    public void Dispose()
    {
        Stop();
        try { _device?.Dispose(); } catch { }
    }
}

using System.Diagnostics;
using LightRecorder.Core;
using LightRecorder.Core.Capture;
using LightRecorder.Core.Settings;
using LightRecorder.Windows.Capture;

namespace LightRecorder.Windows.Services;

/// 截图监测控制器：与 Mac MeetingCaptureModel 同构。
/// 监测中断后按候选排序自动重选正确的会议窗口并恢复（腾讯会议优先，排除首页/浮窗）。
public sealed class CaptureService : IDisposable
{
    private readonly ScreenCaptureEngine _engine;
    private readonly System.Timers.Timer _watchdog = new(TimeSpan.FromSeconds(4)) { AutoReset = true };
    private readonly System.Timers.Timer _recovery = new(TimeSpan.FromSeconds(2)) { AutoReset = true };
    private CapturableWindow? _target;
    private int _misses;
    private long _intent;
    private bool _searching;

    public CaptureService(SettingsStore settings)
    {
        var root = settings.Settings.Screenshots.StorageDirectory ?? DefaultPaths.DefaultScreenshotsRoot;
        _engine = new ScreenCaptureEngine(root);
        _engine.Captured += shot =>
        {
            OnCaptured?.Invoke(shot);
            if (_target is not null) Recorder?.RememberFolder(_engine.CurrentSessionDirectory ?? "");
        };
        _engine.StatusChanged += (text, _) => StatusText = text;
        _engine.Failed += message => StatusText = message;
        var dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
        _watchdog.Elapsed += (_, _) => dispatcher.InvokeAsync(WatchdogTickAsync);
        _recovery.Elapsed += (_, _) => dispatcher.InvokeAsync(RecoveryTickAsync);
        RefreshSessions();
    }

    public event Action<MeetingScreenshot>? OnCaptured;
    public event Action? StateChanged;

    public ScreenCaptureEngine Engine => _engine;
    public string StatusText { get; private set; } = "选择要监测的窗口，开始后会在画面变化时自动保存截图。";
    public bool IsMonitoring => _engine.IsMonitoring;
    public bool AutoCapture { get => _engine.AutoCapture; set { _engine.AutoCapture = value; Raise(); } }
    public bool Reconnecting { get; private set; }
    public CapturableWindow? SelectedWindow { get; private set; }
    public List<CapturableWindow> Windows { get; private set; } = [];
    public List<MeetingSession> Sessions { get; private set; } = [];
    public MeetingSession? SelectedSession { get; private set; }
    public bool ExplicitWindow { get; set; }

    public RecorderService? Recorder { get; set; }

    private void Raise() => StateChanged?.Invoke();

    public async Task RefreshWindowsAsync()
    {
        Windows = await Task.Run(WindowEnumeration.List);
        if (SelectedWindow is null || !Windows.Exists(w => w.Handle == SelectedWindow.Handle))
        {
            SelectedWindow = null;
            ExplicitWindow = false;
        }
        Raise();
    }

    public void SelectWindow(CapturableWindow? window)
    {
        SelectedWindow = window;
        ExplicitWindow = window is not null;
        Raise();
    }

    /// 一键会议记录用：在可见腾讯会议窗口里选内容最可能的（内容探测交给启动后的空白检测）。
    public async Task<CapturableWindow?> ChooseBestMeetingWindowAsync()
    {
        await RefreshWindowsAsync();
        var best = Core.Capture.WindowCandidate.Rank(Windows.Select(w => w.ToCandidate())).FirstOrDefault();
        if (best is null) return null;
        SelectedWindow = Windows.First(w => w.Handle == best.Id);
        Raise();
        return SelectedWindow;
    }

    public async Task StartMonitoringAsync(CapturableWindow? window = null)
    {
        var target = window ?? SelectedWindow;
        if (target is null) { StatusText = "请先选择一个要监测的窗口。"; Raise(); return; }
        CancelRecovery();
        if (_engine.IsMonitoring) _engine.Stop();
        try
        {
            await _engine.StartAsync(target);
            _target = target;
            _misses = 0;
            _watchdog.Start();
            await Task.Run(RefreshSessions);
            Raise();
        }
        catch (Exception error)
        {
            _engine.Stop();
            StatusText = "截图监测未能启动：" + error.Message;
            // 腾讯会议目标启动失败时进入恢复循环。
            if (target.ToCandidate().IsTencentMeeting) AwaitMeeting(target);
            Raise();
        }
    }

    public void StopMonitoring()
    {
        CancelRecovery();
        _watchdog.Stop();
        _engine.Stop();
        StatusText = "已停止监测。";
        RefreshSessions();
        Raise();
    }

    private async Task WatchdogTickAsync()
    {
        if (!_engine.IsMonitoring) return;
        await Task.CompletedTask;
        var target = _target;
        if (target is null) return;
        if (!target.ToCandidate().IsTencentMeeting) return;
        var exists = WindowEnumeration.WindowExists(target.Handle);
        _misses = exists ? 0 : _misses + 1;
        if (_misses >= 2)
        {
            _engine.Stop();
            _misses = 0;
            if (AutoCapture) AwaitMeeting(target);
        }
    }

    private async Task RecoveryTickAsync()
    {
        if (!Reconnecting || _searching || !AutoCapture || Recorder?.Paused == true) return;
        var intent = _intent;
        _searching = true;
        try
        {
            var windows = await Task.Run(WindowEnumeration.List);
            if (intent != _intent || !Reconnecting || !AutoCapture || _engine.IsMonitoring) return;
            Windows = windows;
            var best = WindowCandidate.Rank(windows.Select(w => w.ToCandidate()), _target?.ToCandidate()).FirstOrDefault();
            if (best is null) return;
            var window = windows.First(w => w.Handle == best.Id);
            SelectedWindow = window;
            await StartMonitoringAsync(window);
            if (_engine.IsMonitoring) StatusText = "已恢复监测会议窗口。";
        }
        catch (Exception error) { StatusText = "正在重试会议截图：" + error.Message; }
        finally { _searching = false; }
        Raise();
    }

    /// 监测中断后自动寻找正确的会议窗口并恢复。
    public void AwaitMeeting(CapturableWindow? previous = null)
    {
        if (Reconnecting) return;
        if (previous is not null && _target?.Handle != previous.Handle) _target = previous;
        Reconnecting = true;
        _recovery.Start();
        StatusText = "会议窗口暂时不可见，正在等待并自动恢复监测…";
        Raise();
    }

    public void CancelRecovery()
    {
        _intent++;
        Reconnecting = false;
        _recovery.Stop();
        _misses = 0;
    }

    /// 手动截图：立即保存当前帧（跳过去重，但保留空白检测）。
    public async Task CaptureNowAsync()
    {
        if (!_engine.IsMonitoring)
        {
            var target = SelectedWindow;
            if (target is null) { StatusText = "请先选择一个要监测的窗口。"; Raise(); return; }
            await StartMonitoringAsync(target);
        }
        if (IsMonitoring) _engine.RequestManualCapture();
    }

    private void RefreshSessions()
    {
        Sessions = [.. CaptureStorage.ScanSessions(_engine.RootDirectory)];
        SelectedSession = Sessions.FirstOrDefault();
        Raise();
    }

    public void RefreshSessionList() => RefreshSessions();

    public List<MeetingScreenshot> ScreenshotsOf(MeetingSession session) =>
        [.. CaptureStorage.ScreenshotsIn(session.Directory)];

    public void Dispose()
    {
        CancelRecovery();
        _watchdog.Stop();
        _recovery.Stop();
        _watchdog.Dispose();
        _recovery.Dispose();
        _engine.Dispose();
    }
}

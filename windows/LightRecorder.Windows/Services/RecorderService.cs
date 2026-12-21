using System.Diagnostics;
using System.IO;
using LightRecorder.Core;
using LightRecorder.Core.Json;
using LightRecorder.Core.Recording;
using LightRecorder.Core.Review;
using LightRecorder.Core.Settings;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using LightRecorder.Windows.Audio;

namespace LightRecorder.Windows.Services;

public enum RecorderPhase
{
    Idle, Starting, Recording, Pausing, Paused, Resuming, Stopping, Saving
}

/// 录音主控制器：与 Mac RecorderModel 同构。
/// 双源实时混音到 48k 立体声时间线；暂停排除暂停区间；支持录制中切换来源与麦克风、
/// 设备断线重连（退避）、中断恢复按录音时刻快照导出。
public sealed class RecorderService : IDisposable
{
    private readonly object _gate = new();
    private readonly SettingsStore _settings;
    private readonly string _sessionsRoot = DefaultPaths.SessionsRoot;

    private Thread? _mixerThread;
    private CancellationTokenSource? _mixerCancel;
    private SystemLoopbackCapture? _system;
    private MicrophoneCapture? _microphone;
    private RecordingSession? _session;
    private DateTime? _pauseMarked;      // ReviewRecord 暂停区间起点
    private DateTime _lastDataAt = DateTime.UtcNow;
    private DateTime _lastSystemRestartAt = DateTime.MinValue;
    private DateTime _lastMicRestartAt = DateTime.MinValue;
    private long _writtenFrames;
    private float[] _systemBuffer = new float[1200 * 2];
    private float[] _micBuffer = new float[1200 * 2];

    public RecorderPhase Phase { get; private set; } = RecorderPhase.Idle;
    public CaptureMode Mode { get; private set; } = CaptureMode.Both;
    public string MicrophoneId { get; private set; } = "";
    public string MicrophoneName { get; private set; } = "自动（优先内置麦克风）";
    public double Duration => _writtenFrames / 48_000.0;
    public float SystemLevel { get; private set; }
    public float MicLevel { get; private set; }
    public string? ErrorMessage { get; private set; }
    public string Message { get; private set; } = "选择录音来源，点击开始即可。";
    public ReviewRecord LiveReview { get; private set; } = new();
    public List<string> KnownDirectories { get; private set; } = [];
    public event Action? StateChanged;

    public bool Busy => Phase != RecorderPhase.Idle;
    public bool Recording => Phase == RecorderPhase.Recording;
    public bool Paused => Phase == RecorderPhase.Paused;
    public bool HasSession => Phase is RecorderPhase.Recording or RecorderPhase.Paused
        or RecorderPhase.Pausing or RecorderPhase.Resuming;

    public RecorderService(SettingsStore settings)
    {
        _settings = settings;
        Directory.CreateDirectory(_sessionsRoot);
        KnownDirectories = [settings.Settings.Recording.Directory];
    }

    private void Raise() => StateChanged?.Invoke();

    public void RefreshMicrophones()
    {
        using var mic = new MicrophoneCapture();
        if (MicrophoneId.Length == 0)
        {
            var devices = mic.Devices();
            if (devices.Count > 0) MicrophoneName = devices[0].Name;
        }
        else
        {
            MicrophoneName = mic.Devices().FirstOrDefault(d => d.Id == MicrophoneId).Name ?? "已断开（自动回退）";
        }
        Raise();
    }

    public List<(string Id, string Name, bool IsBuiltIn)> Microphones()
    {
        using var mic = new MicrophoneCapture();
        return mic.Devices();
    }

    public async Task StartAsync(StorageSnapshot snapshot, bool pairScreens)
    {
        if (Phase != RecorderPhase.Idle) return;
        lock (_gate)
        {
            LastFile = null;
            Phase = RecorderPhase.Starting;
            ErrorMessage = null;
        }
        Raise();

        try
        {
            var targetDirectory = snapshot.Directory;
            Directory.CreateDirectory(targetDirectory);
            if (RecordingSession.FreeBytes(_sessionsRoot) <= 512L * 1024 * 1024)
                throw new IOException("磁盘空间不足，无法开始录音。");

            _session = new RecordingSession(_sessionsRoot, targetDirectory, DateTime.UtcNow, Mode, snapshot);
            _writtenFrames = 0;
            LiveReview = new ReviewRecord { Began = DateTime.UtcNow };
            lock (_gate)
            {
                _mixerCancel = new CancellationTokenSource();
                _mixerThread = new Thread(MixerLoop) { IsBackground = true, Name = "lr-mixer" };
            }

            if (Mode.NeedsSystem()) StartSystem();
            if (Mode.NeedsMicrophone()) StartMicrophone(MicrophoneId.Length > 0 ? MicrophoneId : null);

            Phase = RecorderPhase.Recording;
            Message = $"{Mode.Title()} · 录音进行中。";
            _mixerThread.Start(_mixerCancel.Token);
        }
        catch (Exception error)
        {
            try { _session?.Finish(interruption: $"启动未成功：{error.Message}"); } catch { }
            _session = null;
            StopSources();
            Phase = RecorderPhase.Idle;
            ErrorMessage = error.Message;
            Message = "录音未开始，请检查后重试。";
        }
        Raise();
        await Task.CompletedTask;
    }

    private void StartSystem()
    {
        var system = new SystemLoopbackCapture();
        system.Failed += exception => ReportIssue(AudioSourceKind.System, exception.Message);
        system.Start();
        lock (_gate) { _system = system; }
    }

    private void StartMicrophone(string? preferred)
    {
        var mic = new MicrophoneCapture();
        mic.Failed += exception => ReportIssue(AudioSourceKind.Microphone, exception.Message);
        mic.Start(preferred);
        if (mic.DeviceId.Length > 0) MicrophoneName = mic.DeviceName;
        lock (_gate) { _microphone = mic; }
    }

    private void ReportIssue(AudioSourceKind kind, string message)
    {
        // 设备拔出/驱动异常：录音进行中自动重连（延迟 1s、节流 2s），静音填补空档保持时间线连续。
        Debug.WriteLine($"采集异常（{kind}）：{message}");
        if (!Recording) return;
        var when = DateTime.UtcNow;
        if (kind == AudioSourceKind.System)
        {
            if ((when - _lastSystemRestartAt).TotalSeconds < 2) return;
            _lastSystemRestartAt = when;
        }
        else
        {
            if ((when - _lastMicRestartAt).TotalSeconds < 2) return;
            _lastMicRestartAt = when;
        }
        Task.Run(async () =>
        {
            await Task.Delay(1000);
            if (!Recording) return;
            try
            {
                if (kind == AudioSourceKind.System)
                {
                    StopSystemSource();
                    if (Mode.NeedsSystem()) StartSystem();
                }
                else
                {
                    StopMicrophoneSource();
                    if (Mode.NeedsMicrophone()) StartMicrophone(MicrophoneId.Length > 0 ? MicrophoneId : null);
                }
                Message = "录音设备异常，已自动重连；切换处可能短暂静音。";
                Raise();
            }
            catch (Exception error) { Debug.WriteLine($"重连失败（{kind}）：{error.Message}"); }
        });
    }

    private void MixerLoop(object? state)
    {
        var token = (CancellationToken)state!;
        var clock = Stopwatch.StartNew();
        long ticks = 0;
        while (!token.IsCancellationRequested)
        {
            var remaining = (++ticks * 25) - clock.ElapsedMilliseconds;
            if (remaining > 0) Thread.Sleep((int)remaining);
            if (remaining < -1000) { clock.Restart(); ticks = 0; }
            if (token.IsCancellationRequested || !Recording) continue;
            try { Tick(); }
            catch (Exception error)
            {
                ErrorMessage = "写入录音失败：" + error.Message;
                Raise();
                break;
            }
        }
    }

    /// 单个混音节拍：拉取各来源本节拍的数据，按来源增益混音后写入会话。
    private void Tick()
    {
        const int framesPerTick = 1200; // 48k * 25ms
        var mode = Mode;
        var systemFrames = 0;
        var micFrames = 0;

        SystemLoopbackCapture? system;
        MicrophoneCapture? microphone;
        lock (_gate) { system = _system; microphone = _microphone; }

        if (mode.NeedsSystem() && system is not null) systemFrames = system.Read(_systemBuffer, framesPerTick);
        if (mode.NeedsMicrophone() && microphone is not null) micFrames = microphone.Read(_micBuffer, framesPerTick);

        var mixed = Math.Max(systemFrames, micFrames);
        if (mixed == 0)
        {
            // 两个来源都无数据：超过 500ms 视为掉线，用静音维持时间线连续。
            if ((DateTime.UtcNow - _lastDataAt).TotalMilliseconds < 500) return;
            var silence = new float[framesPerTick * 2];
            _session?.Write(silence);
            _writtenFrames += framesPerTick;
            SystemLevel = 0; MicLevel = 0;
            return;
        }

        _lastDataAt = DateTime.UtcNow;
        var gainSystem = mode == CaptureMode.Both ? 0.7f : 1f;
        var gainMic = mode == CaptureMode.Both ? 0.7f : 1f;
        var output = new float[mixed * 2];
        float systemPeak = 0, micPeak = 0;

        for (var frame = 0; frame < mixed; frame++)
        {
            float left = 0, right = 0;
            if (frame < systemFrames)
            {
                var s = _systemBuffer[frame * 2];
                left += gainSystem * s; right += gainSystem * _systemBuffer[frame * 2 + 1];
                systemPeak = Math.Max(systemPeak, Math.Abs(s));
            }
            if (frame < micFrames)
            {
                var m = _micBuffer[frame * 2];
                left += gainMic * m; right += gainMic * _micBuffer[frame * 2 + 1];
                micPeak = Math.Max(micPeak, Math.Abs(m));
            }
            output[frame * 2] = Math.Clamp(left, -1f, 1f);
            output[frame * 2 + 1] = Math.Clamp(right, -1f, 1f);
        }

        SystemLevel = systemPeak; MicLevel = micPeak;
        _session?.Write(output);
        _writtenFrames += mixed;
    }

    public async Task PauseAsync()
    {
        if (!Recording) return;
        Phase = RecorderPhase.Pausing;
        Raise();
        _pauseMarked = DateTime.UtcNow;
        // 停采集但保留会话；时长口径冻结在已写入帧数。
        await Task.Run(() =>
        {
            lock (_gate)
            {
                _system?.Stop();
                _system = null;
                _microphone?.Stop();
                _microphone = null;
            }
        });
        _session?.Checkpoint(paused: true);
        Phase = RecorderPhase.Paused;
        Message = "已暂停，暂停时段不计入音频；点击继续接着录，或结束并保存。";
        Raise();
    }

    public async Task ResumeAsync()
    {
        if (!Paused) return;
        Phase = RecorderPhase.Resuming;
        Raise();
        if (Mode.NeedsSystem()) StartSystem();
        if (Mode.NeedsMicrophone()) StartMicrophone(MicrophoneId.Length > 0 ? MicrophoneId : null);
        if (_pauseMarked is { } from)
            LiveReview.Pauses.Add([SwiftJson.ToAppleReference(from), SwiftJson.ToAppleReference(DateTime.UtcNow)]);
        _pauseMarked = null;
        _lastDataAt = DateTime.UtcNow;
        _session?.Checkpoint(paused: false);
        Phase = RecorderPhase.Recording;
        Message = "已继续录音，保存到同一个文件；暂停时段已排除。";
        Raise();
        await Task.CompletedTask;
    }

    public async Task StopAsync(bool normalFinish = true, Func<StorageSnapshot?, string>? onExported = null)
    {
        if (!HasSession) return;
        Phase = RecorderPhase.Stopping;
        Raise();
        await Task.Run(() =>
        {
            lock (_gate)
            {
                _mixerCancel?.Cancel();
                _mixerCancel?.Dispose();
                _mixerCancel = null;
            }
        });
        await Task.Run(() => _mixerThread?.Join());
        StopSources();
        if (_pauseMarked is { } from)
            LiveReview.Pauses.Add([SwiftJson.ToAppleReference(from), SwiftJson.ToAppleReference(DateTime.UtcNow)]);
        _pauseMarked = null;

        var session = _session;
        if (session is null) { Phase = RecorderPhase.Idle; Raise(); return; }
        session.Finish(normalFinish ? null : "录音异常结束，已保存成功采集的内容。");
        Phase = RecorderPhase.Saving;
        Message = "正在生成完整音频，请稍候…";
        Raise();

        try
        {
            // review.json 按导出后的音频路径保存。
            var url = await Task.Run(() => session.Export(new MediaFoundationAacWriter()));
            try { LiveReview.Write(url, DefaultPaths.ReviewsRoot); } catch { }
            Message = normalFinish ? "录音已保存，可在列表中选择播放。" : "已保存中断前的内容。";
            ErrorMessage = null;
            onExported?.Invoke(session.Info.Storage);
            LastFile = url;
        }
        catch (Exception error)
        {
            if (session.Info.Storage is not null)
            {
                try
                {
                    session.FallbackToLegacyDestination(_settings.Settings.Recording.Directory);
                    Message = "导出失败，录音缓存已保留。已改用当前保存位置，可再次恢复保存。";
                }
                catch { }
            }
            else
            {
                Message = "导出失败，录音缓存已保留。可选择其他保存位置后重试。";
            }
            ErrorMessage = error.Message;
        }
        _session = null;
        _writtenFrames = 0;
        Phase = RecorderPhase.Idle;
        SystemLevel = 0; MicLevel = 0;
        Raise();
    }

    public string? LastFile { get; private set; }

    /// 录制中切换来源：下一节拍立即生效，被停用来源的已缓冲数据一并丢弃。
    public void ChangeMode(CaptureMode target)
    {
        Mode = target;
        try { _session?.RecordMode(target); } catch { }
        if (Recording)
        {
            if (!target.NeedsSystem()) StopSystemSource();
            else if (_system is null) StartSystem();
            if (!target.NeedsMicrophone()) StopMicrophoneSource();
            else if (_microphone is null)
                StartMicrophone(MicrophoneId.Length > 0 ? MicrophoneId : null);
            Message = $"来源已切换：{target.Title()}。本次录音继续。";
        }
        Raise();
    }

    public void ChangeMicrophone(string deviceId, string name)
    {
        MicrophoneId = deviceId;
        MicrophoneName = name;
        if (Recording && Mode.NeedsMicrophone())
        {
            StopMicrophoneSource();
            StartMicrophone(deviceId.Length > 0 ? deviceId : null);
            Message = "麦克风选择已更新，本次录音继续；切换处可能短暂静音。";
        }
        Raise();
    }

    private void StopSystemSource()
    {
        lock (_gate)
        {
            _system?.Stop();
            _system?.Dispose();
            _system = null;
        }
    }

    private void StopMicrophoneSource()
    {
        lock (_gate)
        {
            _microphone?.Stop();
            _microphone?.Dispose();
            _microphone = null;
        }
    }

    private void StopSources()
    {
        StopSystemSource();
        StopMicrophoneSource();
    }

    /// 恢复一段中断录音：按录音开始时的快照导出；旧会话回退当前目录。
    public async Task RecoverAsync(RecoverableSession candidate)
    {
        if (Busy) return;
        try
        {
            var session = new RecordingSession(candidate);
            if (session.Info.Storage is null) session.SetDestination(_settings.Settings.Recording.Directory);
            Phase = RecorderPhase.Saving;
            Message = "正在恢复录音，请稍候…";
            Raise();
            var url = await Task.Run(() => session.Export(new MediaFoundationAacWriter()));
            LastFile = url;
            Message = "恢复完成，录音已保存。";
            ErrorMessage = null;
        }
        catch (Exception error)
        {
            ErrorMessage = error.Message;
            Message = "恢复未完成，缓存已保留，可重试。";
        }
        Phase = RecorderPhase.Idle;
        Raise();
    }

    public void RememberFolder(string folder)
    {
        if (!HasSession || string.IsNullOrWhiteSpace(folder)) return;
        if (!LiveReview.Folders.Contains(folder)) LiveReview.Folders.Add(folder);
    }

    public void AddMark()
    {
        if (!Recording) return;
        LiveReview.Marks.Add(Duration);
        Raise();
    }

    public List<RecoverableSession> Recoverables() => [.. RecordingSession.RecoverableIn(_sessionsRoot)];

    public void Dispose()
    {
        lock (_gate)
        {
            _mixerCancel?.Cancel();
        }
        try { _mixerThread?.Join(500); } catch { }
        StopSources();
        _mixerCancel?.Dispose();
    }
}

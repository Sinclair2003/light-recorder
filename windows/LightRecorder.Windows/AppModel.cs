using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows;
using LightRecorder.Core;
using LightRecorder.Core.Capture;
using LightRecorder.Core.Materials;
using LightRecorder.Core.Recording;
using LightRecorder.Core.Review;
using LightRecorder.Core.Settings;
using LightRecorder.Core.Transcription;
using LightRecorder.Windows.Audio;
using LightRecorder.Windows.Services;

namespace LightRecorder.Windows;

/// 应用状态中枢：聚合录音、截图、转写、播放与设置，供 UI 绑定。
public sealed class AppModel : IDisposable
{
    public SettingsStore Settings { get; }
    public RecorderService Recorder { get; }
    public CaptureService Capture { get; }
    public TranscriptionService Transcription { get; }
    public PlaybackService Playback { get; } = new();

    public ObservableCollection<RecordingEntry> Recordings { get; } = [];
    public ObservableCollection<RecoverableSession> Recoveries { get; } = [];
    public ObservableCollection<MeetingSession> CaptureSessions { get; } = [];
    public ObservableCollection<MeetingScreenshot> Screenshots { get; } = [];
    public ObservableCollection<(string Id, string Name, bool IsBuiltIn)> Microphones { get; } = [];

    public event Action? Changed;

    public AppModel()
    {
        PlatformSetup.Register();
        Settings = new SettingsStore();
        Recorder = new RecorderService(Settings);
        Capture = new CaptureService(Settings);
        Transcription = new TranscriptionService(Settings);
        Capture.Recorder = Recorder;
        Capture.StateChanged += () => Changed?.Invoke();
        Recorder.StateChanged += () => Changed?.Invoke();
        Transcription.StateChanged += () => Changed?.Invoke();
        Transcription.MaterialsResult += (job, document) =>
        {
            LastQueueDocument = document;
            TryExportMaterials(job, document);
            Changed?.Invoke();
        };
        Changed += OnChanged;
        _pairScreens = Settings.Settings.PairScreens;
        Capture.AutoCapture = Settings.Settings.Screenshots.AutoCapture;
        RefreshLibrary();
        RefreshRecoveries();
        RefreshMicrophones();
    }

    public TranscriptDocument? LastQueueDocument { get; private set; }

    private void OnChanged()
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    // ----- 录音控制 -----

    public async Task StartAsync()
    {
        if (Recorder.Busy) return;
        var snapshot = Settings.Settings.PlannedStorage();
        var pending = Settings.Settings.NextSessionOverride;
        _activeSnapshot = snapshot;
        await Recorder.StartAsync(snapshot, pairScreens: PairScreens);
        if (!Recorder.Recording) { _activeSnapshot = null; return; }
        if (pending is not null) Settings.Update(s => s.RecordingDidStart(pending));
        if (PairScreens) await StartScreensAsync();
        Changed?.Invoke();
    }

    public async Task StartScreensAsync()
    {
        var review = Recorder.LiveReview;
        if (PairScreens && Recorder.Recording)
        {
            Capture.AutoCapture = true;
            var best = Capture.ExplicitWindow ? Capture.SelectedWindow : await Capture.ChooseBestMeetingWindowAsync();
            if (!PairScreens || !Recorder.Recording || Recorder.LiveReview != review) return;
            if (best is null)
            {
                Capture.AutoCapture = true;
                Capture.AwaitMeeting();
                CaptureNotice = null;
            }
            else
            {
                await Capture.StartMonitoringAsync(best);
                Recorder.RememberFolder(Capture.Engine.CurrentSessionDirectory ?? "");
            }
        }
        Changed?.Invoke();
    }

    /// 录音时自动开启会议截图（持久化，对应 Mac 的 pairScreens）。
    public bool PairScreens
    {
        get => _pairScreens;
        set
        {
            if (_pairScreens == value) return;
            _pairScreens = value;
            Settings.Update(s => s.PairScreens = value);
            Changed?.Invoke();
        }
    }

    private bool _pairScreens;

    /// 截图自动保存开关（持久化，对应 Mac 的 meetingAutoCapture）。
    public void SetAutoCapture(bool enabled)
    {
        Capture.AutoCapture = enabled;
        Settings.Update(s => s.Screenshots.AutoCapture = enabled);
    }

    public string? CaptureNotice { get; private set; }

    public async Task StopAsync()
    {
        var snapshot = _activeSnapshot;
        var folders = Recorder.LiveReview.Folders.ToList();
        var began = Recorder.LiveReview.Began;
        if (PairScreens) Capture.StopMonitoring();
        await Recorder.StopAsync(normalFinish: true);
        RefreshLibrary();
        RefreshRecoveries();
        // 录音正常结束 → 按快照/设置入队素材导出（转写+截图）。
        if (snapshot is not null && Settings.Settings.ShouldGenerate(snapshot, true) && Recorder.LastFile is not null)
        {
            Transcription.Enqueue(MaterialsJob.FromSnapshot(Recorder.LastFile, folders, began, snapshot));
        }
        _activeSnapshot = null;
        Changed?.Invoke();
    }

    private StorageSnapshot? _activeSnapshot;

    /// 队列转写完成回调：有素材任务时执行导出（写 TXT + 复制/移动截图）。
    private void TryExportMaterials(MaterialsJob job, TranscriptDocument document)
    {
        if (document.AudioFile != job.Audio) return;
        if (string.IsNullOrWhiteSpace(document.Text.Trim())) return;
        try
        {

            var (folder, status) = MaterialsExporter.Export(job, document);
            MaterialsStatus = status;
            MaterialsFolder = folder;
        }
        catch (Exception error)
        {
            MaterialsStatus = "素材整理未完成：" + error.Message;
        }
    }

    public string MaterialsStatus { get; private set; } = "";
    public string? MaterialsFolder { get; private set; }

    /// 取消「仅下次」的恢复循环等收尾。
    public void Shutdown()
    {
        if (Recorder.Busy)
        {
            var _ = Recorder.StopAsync(normalFinish: false);
        }
        Capture.Dispose();
        Transcription.Dispose();
        Recorder.Dispose();
        Playback.Dispose();
    }

    // ----- 库与回看 -----

    public RecordingEntry? SelectedRecording { get; private set; }
    public ReviewRecord? SelectedReview { get; private set; }
    public string? SelectedAudio { get; private set; }

    public void SelectRecording(RecordingEntry entry)
    {
        if (Recorder.Busy) return;
        SelectedRecording = entry;
        SelectedAudio = entry.Url;
        if (!Playback.Load(entry.Url))
        {
            SelectedAudio = null;
            Changed?.Invoke();
            return;
        }
        SelectedReview = LoadReview(entry.Url);
        Transcription.Open(entry.Url);
        RefreshCaptureSessions();
        Changed?.Invoke();
    }

    private ReviewRecord LoadReview(string audio)
    {
        try { return ReviewRecord.Read(audio, DefaultPaths.ReviewsRoot); }
        catch { return new ReviewRecord(); }
    }

    public void RefreshLibrary()
    {
        var directories = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            Settings.Settings.Recording.Directory
        };
        foreach (var extra in Recorder.KnownDirectories) directories.Add(extra);
        var scan = RecordingLibrary.Scan(directories.ToList(), DefaultPaths.SessionsRoot);
        Recordings.Clear();
        foreach (var entry in scan.Entries) Recordings.Add(entry);
        Changed?.Invoke();
    }

    public void RefreshRecoveries()
    {
        Recoveries.Clear();
        foreach (var item in Recorder.Recoverables()) Recoveries.Add(item);
        Changed?.Invoke();
    }

    public void RefreshMicrophones()
    {
        Microphones.Clear();
        foreach (var device in Recorder.Microphones()) Microphones.Add(device);
        Changed?.Invoke();
    }

    public void RefreshCaptureSessions()
    {
        CaptureSessions.Clear();
        var folders = SelectedReview?.Folders ?? [];
        foreach (var session in Capture.Sessions)
            CaptureSessions.Add(session);
        // 关联会话优先显示。
        var linked = CaptureSessions.FirstOrDefault(s => folders.Contains(s.Directory));
        if (linked is not null)
        {
            LoadScreenshotsOf(linked);
        }
        else if (CaptureSessions.Count > 0)
        {
            LoadScreenshotsOf(CaptureSessions[0]);
        }
        Changed?.Invoke();
    }

    public void LoadScreenshotsOf(MeetingSession session)
    {
        Screenshots.Clear();
        foreach (var shot in Capture.ScreenshotsOf(session)) Screenshots.Add(shot);
        SelectedScreenshotSession = session;
        Changed?.Invoke();
    }

    public MeetingSession? SelectedScreenshotSession { get; private set; }

    public void SaveReview(string audio, ReviewRecord review)
    {
        try { review.Write(audio, DefaultPaths.ReviewsRoot); }
        catch { }
    }

    public void ToggleMark(double position)
    {
        if (SelectedReview is null || SelectedAudio is null) return;
        var existing = SelectedReview.Marks.FirstOrDefault(m => Math.Abs(m - position) < 0.1);
        if (existing > 0) SelectedReview.Marks.Remove(existing);
        else
        {
            SelectedReview.Marks.Add(position);
            SelectedReview.Marks.Sort();
        }
        SaveReview(SelectedAudio, SelectedReview);
        Changed?.Invoke();
    }

    public void SaveNotes(string notes)
    {
        if (SelectedReview is null || SelectedAudio is null) return;
        SelectedReview.Notes = notes;
        SaveReview(SelectedAudio, SelectedReview);
    }

    public void Dispose() => Shutdown();
}

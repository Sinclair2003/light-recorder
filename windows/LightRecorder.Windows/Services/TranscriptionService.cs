using System.Diagnostics;
using System.IO;
using System.Text;
using LightRecorder.Core;
using LightRecorder.Core.Materials;
using LightRecorder.Core.Settings;
using LightRecorder.Core.Transcription;

namespace LightRecorder.Windows.Services;

public sealed record TranscriptionRunState(bool IsRunning, string Status, int CompletedChunks, int TotalChunks,
    string? Error);

/// 单次转写执行：拉起 Python worker 子进程，解析 LIGHTREC_EVENT 行，维护结果与状态。
public sealed class TranscriptionWorker : IDisposable
{
    private Process? _process;
    private readonly StringBuilder _stderr = new();
    private readonly object _gate = new();
    private List<string> _storageRoots = [];

    public bool IsRunning { get; private set; }
    public bool Cancelling { get; private set; }
    public string Status { get; private set; } = "准备就绪";
    public string? Error { get; private set; }
    public int CompletedChunks { get; private set; }
    public int TotalChunks { get; private set; }
    public string? AudioPath { get; private set; }
    public string? JobDirectory { get; private set; }
    public event Action? StateChanged;


    private void Raise() => StateChanged?.Invoke();

    public bool Start(string audioPath, string engineRoot, string? storageRoot)
    {
        lock (_gate)
        {
            if (IsRunning) return false;
            if (!EngineInstaller.EngineIsValid(engineRoot))
            {
                Error = "转写环境不完整，请先下载或选择本地环境。";
                Raise();
                return false;
            }
            var workerPath = Path.Combine(AppContext.BaseDirectory, "TranscribeWorker.py");
            if (!File.Exists(workerPath))
            {
                Error = "转写组件不可用，请重新安装轻录。";
                Raise();
                return false;
            }

            var key = Core.Review.ReviewRecord.Key(audioPath);
            var primaryRoot = storageRoot ?? DefaultPaths.TranscriptionsRoot;
            var job = Path.Combine(primaryRoot, key, Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(job);
            _storageRoots = storageRoot is null
                ? [DefaultPaths.TranscriptionsRoot]
                : [storageRoot, DefaultPaths.TranscriptionsRoot];

            var python = Path.Combine(engineRoot, @"python\python3.11\python.exe");

            var start = new ProcessStartInfo
            {
                FileName = python,
                ArgumentList = { "-X", "utf8", "-B", "-u", workerPath, "--audio", audioPath, "--engine-root", engineRoot, "--job-dir", job },
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
            };
            var env = start.Environment;
            env["PYTHONNOUSERSITE"] = "1";
            env["PYTHONDONTWRITEBYTECODE"] = "1";
            env["PYTHONUNBUFFERED"] = "1";
            env["OMP_NUM_THREADS"] = "2";
            env["OPENBLAS_NUM_THREADS"] = "2";
            env["HF_HUB_OFFLINE"] = "1";
            env["TRANSFORMERS_OFFLINE"] = "1";
            env["MODELSCOPE_OFFLINE"] = "1";
            env.Remove("PYTHONPATH");
            var numbaCache = Path.Combine(Path.GetTempPath(), "LightRecorder-Numba");
            Directory.CreateDirectory(numbaCache);
            env["NUMBA_CACHE_DIR"] = numbaCache;

            var process = new Process { StartInfo = start, EnableRaisingEvents = true };
            _stderr.Clear();

            process.OutputDataReceived += (_, args) =>
            {
                if (args.Data is null) return;
                lock (_gate) { ConsumeLine(args.Data); }
            };
            process.ErrorDataReceived += (_, args) =>
            {
                if (args.Data is null) return;
                lock (_gate)
                {
                    if (_stderr.Length < 32_768) _stderr.AppendLine(args.Data);
                }
            };
            process.Exited += (_, _) => Task.Run(() => Finish(process.ExitCode));
            try
            {
                process.Start();
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
            }
            catch (Exception error)
            {
                Error = "无法启动转写：" + error.Message;
                Raise();
                return false;
            }
            _process = process;
            IsRunning = true;
            Cancelling = false;
            AudioPath = audioPath;
            JobDirectory = job;
            Status = "正在准备转写…";
            Error = null;
            CompletedChunks = 0; TotalChunks = 0;
            Raise();
            return true;
        }
    }

    private void ConsumeLine(string line)
    {
        const string prefix = "LIGHTREC_EVENT ";
        if (!line.StartsWith(prefix)) return;
        var json = line[prefix.Length..];
        try
        {
            var document = System.Text.Json.JsonDocument.Parse(json);
            var root = document.RootElement;
            var kind = root.GetProperty("kind").GetString();
            if (kind == "status")
            {
                Status = root.GetProperty("message").GetString() ?? Status;
                if (Status.Contains("加载")) { CompletedChunks = 0; TotalChunks = 0; }
            }
            else if (kind == "error")
            {
                Error = root.GetProperty("message").GetString();
            }
            else if (kind == "progress")
            {
                CompletedChunks = root.GetProperty("completed").GetInt32();
                TotalChunks = root.GetProperty("total").GetInt32();
                if (!Cancelling) Status = $"正在转写 · 已完成 {CompletedChunks}/{TotalChunks} 段";
            }
            else if (kind == "done")
            {
                // 结束态在 Finish 里统一发布。
            }
        }
        catch { /* 非法事件行忽略 */ }
        Raise();
    }

    private void Finish(int exitCode)
    {
        Process? process;
        lock (_gate)
        {
            process = _process;
            _process = null;
        }
        try { process?.Dispose(); } catch { }

        lock (_gate)
        {
            IsRunning = false;
            var wasCancelling = Cancelling;
            Cancelling = false;
            var job = JobDirectory;
            var audio = AudioPath;
            // 保留目录，供完成回调精确读取本次结果。
            AudioPath = null;

            // 从 manifest 提取子进程记录的错误。
            if (Error is null && job is not null)
            {
                var manifest = Path.Combine(job, "manifest.json");
                if (File.Exists(manifest))
                {
                    try
                    {
                        var document = System.Text.Json.JsonDocument.Parse(File.ReadAllText(manifest));
                        if (document.RootElement.TryGetProperty("error", out var node) && node.GetString() is { } message)
                            Error = message;
                    }
                    catch { }
                }
            }
            // 清理中间产物。
            foreach (var temp in new[] { "decoded.wav", "chunk.wav" })
            {
                try { File.Delete(Path.Combine(job ?? "", temp)); } catch { }
            }

            var hasPartial = job is not null && (File.Exists(Path.Combine(job, "baseline.json"))
                                                  || File.Exists(Path.Combine(job, "baseline.partial.json")));
            if (exitCode == 0)
            {
                var document = audio is null ? null : TranscriptDocument.Latest(audio, _storageRoots, job)?.Document;
                var hasText = (document?.Text.Trim().Length ?? 0) > 0;
                Status = hasText ? "转写完成" : "未检测到可识别的语音";
                Error = null;
            }
            else if (wasCancelling || exitCode == 130)
            {
                Status = hasPartial ? "已停止转写，已完成的文字已保留" : "已停止转写";
            }
            else
            {
                Status = "转写未完成，已有文字已保留";
                Error ??= $"转写进程退出（{exitCode}）。{_stderr}";
            }
        }
        Raise();
    }

    public void Cancel()
    {
        lock (_gate)
        {
            if (!IsRunning || Cancelling) return;
            Cancelling = true;
            Status = "正在停止转写…";
            try { _process?.Kill(entireProcessTree: true); } catch { }
            Raise();
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            try { _process?.Kill(entireProcessTree: true); } catch { }
            try { _process?.Dispose(); } catch { }
            _process = null;
            IsRunning = false;
        }
    }
}

/// 转写服务：后台队列 + 手动启动 + 结果加载 + 全库搜索。
/// 与 Mac v0.7.0 一致：只做全文转写（不区分说话人），上一场转写时可录制下一场。
public sealed class TranscriptionService : IDisposable
{
    private readonly SettingsStore _settings;
    private readonly MaterialsQueue _queue = new();
    private readonly object _gate = new();
    private Task? _consumer;
    private CancellationTokenSource? _loopCancel;

    public string? EngineRoot { get; private set; }
    public bool InstallingEngine { get; private set; }
    public string InstallStatus { get; private set; } = "";
    public string? Error { get; private set; }

    public string? CurrentAudio { get; private set; }
    public string? ShownAudio { get; private set; }
    public TranscriptDocument? Transcript { get; private set; }
    public string? ResultPath { get; private set; }
    public bool SourceChanged { get; private set; }

    public bool IsRunning => CurrentWorker is not null;
    public TranscriptionWorker? CurrentWorker { get; private set; }
    public event Action? StateChanged;

    private void Raise() => StateChanged?.Invoke();

    public TranscriptionService(SettingsStore settings)
    {
        _settings = settings;
        LoadEngineRoot();
    }

    private void LoadEngineRoot()
    {
        var candidates = new List<string>();
        var configured = _settings.Settings.Transcription.StorageDirectory;
        if (configured is not null) candidates.Add(Path.Combine(configured, "FunASREngine"));
        candidates.Add(EngineInstaller.Root);
        EngineRoot = candidates.FirstOrDefault(EngineInstaller.EngineIsValid);
    }

    public bool EngineAvailable => EngineRoot is not null && EngineInstaller.EngineIsValid(EngineRoot);

    public void SelectEngine(string root)
    {
        if (!EngineInstaller.EngineIsValid(root))
        {
            Error = "这个文件夹没有完整的 FunASR 环境或中文模型。";
            Raise();
            return;
        }
        EngineRoot = root;
        Error = null;
        Raise();
    }

    public async Task DownloadEngineAsync()
    {
        if (InstallingEngine || IsRunning) return;
        InstallingEngine = true;
        InstallStatus = "";
        Raise();
        try
        {
            EngineRoot = await Task.Run(() => new EngineInstaller().InstallAsync(null,
                status => { InstallStatus = status; Raise(); },
                () => false, CancellationToken.None));
            Error = null;
        }
        catch (Exception error)
        {
            Error = "转写环境安装失败：" + error.Message;
        }
        InstallingEngine = false;
        InstallStatus = EngineAvailable ? "转写环境已安装，可以开始转写。" : InstallStatus;
        Raise();
    }

    public void Open(string audio)
    {
        ShownAudio = audio;
        LoadLatest(audio);
        Raise();
    }

    private IReadOnlyList<string> StorageRoots()
    {
        var roots = new List<string> { DefaultPaths.TranscriptionsRoot };
        if (_settings.Settings.Transcription.StorageDirectory is { } configured)
            roots.Insert(0, configured);
        return roots.Distinct(StringComparer.Ordinal).ToList();
    }

    private void LoadLatest(string audio, string? preferredJob = null)
    {
        var found = TranscriptDocument.Latest(audio, StorageRoots(), preferredJob);
        if (found is null)
        {
            Transcript = null; ResultPath = null; SourceChanged = false;
            return;
        }
        Transcript = found.Value.Document;
        ResultPath = found.Value.Path;
        var info = new FileInfo(audio);
        SourceChanged = false; // 变化检测：转写 JSON 没带指纹时保守视为未变。
    }

    /// 手动启动一次转写（前台显示）。
    public bool Start(string audio, bool recorderBusy)
    {
        if (IsRunning || HasPending || recorderBusy) return false;
        if (EngineRoot is null)
        {
            Error = "请先下载或选择转写环境。";
            Raise();
            return false;
        }
        var worker = new TranscriptionWorker();
        if (!worker.Start(audio, EngineRoot, _settings.Settings.Transcription.StorageDirectory))
        {
            Error = worker.Error;
            Raise();
            return false;
        }
        CurrentWorker = worker;
        CurrentAudio = audio;
        ShownAudio = audio;
        worker.StateChanged += () =>
        {
            if (!worker.IsRunning && CurrentWorker == worker)
            {
                CurrentWorker = null;
                CurrentAudio = null;
            }
            if (ShownAudio == audio) LoadLatest(audio, worker.JobDirectory);
            Raise();
        };
        Raise();
        return true;
    }

    /// 后台队列转写：录音结束后自动入队，逐个消费，不阻塞下一场录音。
    // 在 WPF 上下文串行管理队列，识别进程独立运行，导出交给后台线程。
    public void Enqueue(MaterialsJob job)
    {
        if (_queue.Enqueue(job))
        {
            _loopCancel?.Dispose();
            _loopCancel = new CancellationTokenSource();
            _consumer = ConsumeQueueAsync(_loopCancel.Token);
        }
        Raise();
    }

    private async Task ConsumeQueueAsync(CancellationToken token)
    {
        while (_queue.Current is { } job)
        {
            try
            {
                while (IsRunning) await Task.Delay(250, token);
                token.ThrowIfCancellationRequested();
                if (EngineRoot is null) { Error = "请先在设置下载转写环境，再手动转写。"; continue; }
                using var worker = new TranscriptionWorker();
                if (!worker.Start(job.Audio, EngineRoot, job.Transcription.StorageDirectory))
                { Error = worker.Error; continue; }
                CurrentWorker = worker;
                CurrentAudio = job.Audio;
                Error = null;
                Raise();
                var directory = worker.JobDirectory!;
                while (worker.IsRunning) await Task.Delay(300, token);
                token.ThrowIfCancellationRequested();
                var latest = TranscriptDocument.Latest(job.Audio, StorageRoots(), directory);
                if (latest is { } result && result.Document.Complete &&
                    result.Path == Path.Combine(directory, "baseline.json"))
                {
                    if (ShownAudio == job.Audio) LoadLatest(job.Audio, directory);
                    await Task.Run(() => MaterialsResult?.Invoke(job, result.Document), token);
                }
                else Error = worker.Error ?? "转写未完成。";
            }
            catch (OperationCanceledException) { return; }
            catch (Exception error) { Error = error.Message; }
            finally
            {
                CurrentWorker = null;
                CurrentAudio = null;
                _queue.FinishCurrent();
                Raise();
            }
        }
    }

    public bool HasPending => _queue.Current is not null;
    public event Action<MaterialsJob, TranscriptDocument>? MaterialsResult;

    /// 全库搜索：命中转写文本的录音 URL 集合。
    public HashSet<string> SearchLibrary(string key, IEnumerable<string> urls)
    {
        var matches = new HashSet<string>(StringComparer.Ordinal);
        foreach (var url in urls)
        {
            if (TranscriptDocument.Latest(url, StorageRoots(), null) is { } found &&
                found.Document.Text.Contains(key, StringComparison.OrdinalIgnoreCase))
                matches.Add(url);
        }
        return matches;
    }

    public bool HasSavedTranscript(string url) =>
        TranscriptDocument.Latest(url, StorageRoots(), null) is not null;

    public void Dispose()
    {
        _loopCancel?.Cancel();
        CurrentWorker?.Dispose();
    }
}

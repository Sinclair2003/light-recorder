namespace LightRecorder.Core.Materials;

/// 录音结束时固定输入。队首的任务执行完毕（包括失败）才出队。
public sealed record MaterialsJob(
    string Audio,
    IReadOnlyList<string> Folders,
    DateTime? MeetingStart,
    MaterialsSettings Materials,
    TranscriptionSettings Transcription)
{
    public static MaterialsJob FromSnapshot(string audio, IReadOnlyList<string> folders, DateTime? meetingStart, StorageSnapshot snapshot)
    {
        return new MaterialsJob(audio, folders, meetingStart,
            snapshot.Materials ?? new MaterialsSettings { ExportDirectory = snapshot.Directory },
            snapshot.Transcription ?? new TranscriptionSettings());
    }
}

/// 与 Swift MaterialsQueue 同构：仅空队列收到首个任务时启动消费者。
public sealed class MaterialsQueue
{
    private readonly List<MaterialsJob> _jobs = [];

    public MaterialsJob? Current => _jobs.Count > 0 ? _jobs[0] : null;
    public int Waiting => Math.Max(0, _jobs.Count - 1);

    /// 返回 true 表示这是首个任务，应启动消费者。
    public bool Enqueue(MaterialsJob job)
    {
        _jobs.Add(job);
        return _jobs.Count == 1;
    }

    public void FinishCurrent() => _jobs.RemoveAt(0);
}

public static class MaterialsExporter
{
    public static string TranscriptText(TranscriptDocument document)
    {
        if (document.Sentences.Count == 0) return document.Text;
        return string.Join("\n",
            document.Sentences.Select(s => $"[{TranscriptDocument.TimeText(s.StartMs / 1000.0)}] {s.Text}"));
    }

    /// 执行一个素材任务：写转写 TXT + 导出截图（复制或移动）。
    /// 返回 (导出目录, 状态文本)。
    public static (string Folder, string Status) Export(MaterialsJob job, TranscriptDocument document)
    {
        var folder = job.Materials.ExportDirectory;
        Directory.CreateDirectory(folder);
        var start = job.MeetingStart
                    ?? SessionStart(job.Folders.Count > 0 ? job.Folders[0] : null)
                    ?? (File.Exists(job.Audio) ? File.GetCreationTimeUtc(job.Audio) : DateTime.UtcNow);

        var textBase = NameTemplate.Render(job.Materials.TranscriptNameTemplate, start);
        var textTarget = StorageNaming.UniquePath(folder, textBase, "txt");
        File.WriteAllText(textTarget, TranscriptText(document), System.Text.Encoding.UTF8);

        var exported = 0;
        foreach (var path in job.Folders)
        {
            exported += ExportScreenshots(path, folder, job.Materials.ScreenshotNameTemplate, start, job.Materials.ScreenshotAction);
        }
        return (folder, exported == 0
            ? $"已导出：{Path.GetFileName(textTarget)}"
            : $"已导出转写和 {exported} 张截图");
    }

    private static int ExportScreenshots(string directory, string folder, string template,
        DateTime start, ScreenshotExportAction action)
    {
        if (!Directory.Exists(directory)) return 0;
        var shots = CaptureStorage.ScreenshotsIn(directory);
        if (shots.Count == 0) return 0;
        var ordered = shots.OrderBy(s => s.Url, StringComparer.Ordinal).ToList(); // 文件名含毫秒，旧到新。
        var exported = 0;
        foreach (var (index, shot) in ordered.Enumerate())
        {
            var baseName = NameTemplate.Render(template, start, index: index + 1);
            var target = StorageNaming.UniquePath(folder, baseName, "png");
            try
            {
                if (action == ScreenshotExportAction.Move) File.Move(shot.Url, target);
                else File.Copy(shot.Url, target);
                exported++;
            }
            catch
            {
                // 单张失败不中断其余截图；会话目录不会删除，方便重试。
            }
        }
        return exported;
    }

    private static DateTime? SessionStart(string? directory)
    {
        if (directory is null) return null;
        return Capture.MeetingCaptureSession.Load(directory)?.StartedAt.ToUniversalTime();
    }
}

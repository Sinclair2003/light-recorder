using LightRecorder.Core.Capture;
using LightRecorder.Core.Materials;
using LightRecorder.Core.Settings;
using LightRecorder.Core.Transcription;
using Xunit;

namespace LightRecorder.Core.Tests;

public class MaterialsQueueTests
{
    [Fact]
    public void FirstEnqueueTriggersConsumer()
    {
        var queue = new MaterialsQueue();
        Assert.Null(queue.Current);
        Assert.True(queue.Enqueue(Job("a.m4a")));
        Assert.False(queue.Enqueue(Job("b.m4a")));
        Assert.Equal("a.m4a", queue.Current!.Audio);
        Assert.Equal(1, queue.Waiting);
        queue.FinishCurrent();
        Assert.Equal("b.m4a", queue.Current!.Audio);
        Assert.Equal(0, queue.Waiting);
        queue.FinishCurrent();
        Assert.Null(queue.Current);
    }

    private static MaterialsJob Job(string audio) => new(audio, [], null,
        new MaterialsSettings { ExportDirectory = "/tmp" }, new TranscriptionSettings());

    [Fact]
    public void ExporterWritesTranscriptAndScreenshots()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        var captureDir = Path.Combine(root, "session-2026-12-17 15-30-07");
        Directory.CreateDirectory(captureDir);
        var shot = Path.Combine(captureDir, "截图_2026-12-17_15-30-08_123.png");
        File.WriteAllText(shot, "png");
        var exportDir = Path.Combine(root, "export");
        Directory.CreateDirectory(exportDir);

        var start = new DateTime(2026, 12, 17, 15, 30, 7, DateTimeKind.Utc);
        new MeetingCaptureSession { StartedAt = start, WindowTitle = "会议", AppName = "腾讯会议" }
            .Save(captureDir);

        var settings = new MaterialsSettings
        {
            ExportDirectory = exportDir,
            TranscriptNameTemplate = "转写_{日期}",
            ScreenshotNameTemplate = "截图_{日期}_{序号}",
            ScreenshotAction = ScreenshotExportAction.Copy
        };
        var job = new MaterialsJob(Path.Combine(root, "a.m4a"), [captureDir], start, settings, new TranscriptionSettings());
        var document = new TranscriptDocument { Text = "你好\n世界", Sentences = [new() { StartMs = 0, EndMs = 500, Text = "你好" }] };

        var (folder, status) = MaterialsExporter.Export(job, document);
        Assert.Equal(exportDir, folder);
        Assert.Contains("1 张截图", status);
        Assert.True(File.Exists(Path.Combine(exportDir, "转写_2026-12-17.txt")));
        Assert.True(File.Exists(Path.Combine(exportDir, "截图_2026-12-17_001.png")));
        Assert.True(File.Exists(shot)); // 复制保留原图。
        var text = File.ReadAllText(Path.Combine(exportDir, "转写_2026-12-17.txt"));
        Assert.Contains("[00:00:00] 你好", text);

        // 移动模式原图被移走。
        settings.ScreenshotAction = ScreenshotExportAction.Move;
        Directory.CreateDirectory(Path.Combine(root, "move"));
        var (_, _) = MaterialsExporter.Export(new MaterialsJob(Path.Combine(root, "a.m4a"), [captureDir], start,
            new MaterialsSettings { ExportDirectory = Path.Combine(root, "move"), ScreenshotAction = ScreenshotExportAction.Move }, new TranscriptionSettings()), document);
        Assert.True(!File.Exists(shot));
    }
}

public class CaptureFormatTests
{
    [Fact]
    public void SessionMetadataRoundtripsIsoDates()
    {
        var dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var started = DateTime.Parse("2026-12-17T15:30:07Z").ToUniversalTime();
            var session = new MeetingCaptureSession
            {
                StartedAt = started,
                EndedAt = DateTime.Parse("2026-12-17T16:00:00Z").ToUniversalTime(),
                WindowTitle = "腾讯会议窗口",
                AppName = "腾讯会议",
                BundleId = "com.tencent.meeting",
                WindowId = 12345
            };
            session.Save(dir);
            var json = File.ReadAllText(Path.Combine(dir, "session.json"));
            Assert.Contains("\"startedAt\": \"2026-12-17T15:30:07Z\"", json);
            var loaded = MeetingCaptureSession.Load(dir);
            Assert.NotNull(loaded);
            Assert.Equal(started, loaded!.StartedAt.ToUniversalTime());
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void ScreenshotsScanByFilename()
    {
        var dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            File.WriteAllText(Path.Combine(dir, "截图_2026-12-17_15-30-08_123.png"), "x");
            File.WriteAllText(Path.Combine(dir, "截图_2026-12-17_15-30-09_456.png"), "x");
            File.WriteAllText(Path.Combine(dir, "note.txt"), "x");
            var shots = CaptureStorage.ScreenshotsIn(dir);
            Assert.Equal(2, shots.Count);
            Assert.Equal("截图_2026-12-17_15-30-09_456.png", Path.GetFileName(shots[0].Url)); // 新到旧。
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void WindowRankingExcludesHomeAndPrefersMeetingContent()
    {
        var windows = new List<WindowCandidate>
        {
            new(1, "腾讯会议", "腾讯会议", "com.tencent.meeting", 400, 300, true),          // 首页，排除
            new(2, "TencentMeeting", "腾讯会议", "com.tencent.meeting", 1280, 720, false), // 不可见，排除
            new(3, "", "腾讯会议", "com.tencent.meeting", 1020, 674, true),                // 无标题大窗口
            new(4, "腾讯会议窗口", "腾讯会议", "com.tencent.meeting", 1339, 674, true),    // 标题命中优先
            new(5, "文档", "Word", "com.microsoft.word", 900, 700, true)                   // 非腾讯会议，排除
        };
        var ranked = WindowCandidate.Rank(windows);
        Assert.Equal(4, ranked[0].Id);
        Assert.Equal(3, ranked[1].Id);
        Assert.Equal(2, ranked.Count);

        // previous 优先恢复。
        var withPrevious = WindowCandidate.Rank(windows, previous: ranked[1]);
        Assert.Equal(3, withPrevious[0].Id);
    }

    [Fact]
    public void ContentHashMatchesMacAlgorithm()
    {
        // 构造 9×8 块亮度：亮度随 x 严格递减 → 每行 8 位全 1 → 0xFFFFFFFFFFFFFFFF。
        // （块列宽 = width/9；须保证相邻块平均亮度严格递减，不能简单左亮右暗劈半。）
        const int width = 18, height = 16, stride = width * 4;
        var pixels = new byte[stride * height];
        for (var y = 0; y < height; y++)
        {
            for (var x = 0; x < width; x++)
            {
                var value = (byte)(200 - x * 6);
                var offset = y * stride + x * 4;
                pixels[offset] = value;   // B
                pixels[offset + 1] = value; // G
                pixels[offset + 2] = value; // R
            }
        }
        var hash = ContentHash.Compute(pixels, width, height, stride);
        Assert.Equal(ulong.MaxValue, hash);
        Assert.Equal(0, ContentHash.Distance(hash, hash));
        Assert.Equal(64, ContentHash.Distance(0, ulong.MaxValue));
    }
}

public class TranscriptDocumentTests
{
    [Fact]
    public void LoadsWorkerJson()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
        File.WriteAllText(path, """
            {"schema":1,"audio_file":"/a/b.m4a","duration_seconds":12.5,"completed_chunks":1,"total_chunks":1,
             "complete":true,"speaker_labels":false,"text":"你好","language":"zh","model":"FunASR Paraformer",
             "sentences":[{"start_ms":0,"end_ms":500,"text":"你好"}]}
            """);
        var document = TranscriptDocument.Load(path);
        Assert.NotNull(document);
        Assert.True(document!.Complete);
        Assert.Equal("/a/b.m4a", document.AudioFile);
        Assert.Single(document.Sentences);
        Assert.Equal("[00:00:00] 你好", document.DisplayText());
        File.Delete(path);
    }

    [Fact]
    public void LatestPrefersCompleteOverPartial()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        var audio = Path.Combine(root, "a.m4a");
        Directory.CreateDirectory(root);
        try
        {
            var key = Review.ReviewRecord.Key(audio);
            var job = Path.Combine(root, "T", key, Guid.NewGuid().ToString());
            Directory.CreateDirectory(job);
            File.WriteAllText(Path.Combine(job, "baseline.partial.json"),
                $$"""{"schema":1,"audio_file":"{{audio.Replace("\\", "\\\\")}}","duration_seconds":1,"completed_chunks":0,"total_chunks":2,"complete":false,"text":"部分","sentences":[]}""");
            var found = TranscriptDocument.Latest(audio, [Path.Combine(root, "T")], null);
            Assert.NotNull(found);
            Assert.False(found!.Value.Document.Complete);

            File.WriteAllText(Path.Combine(job, "baseline.json"),
                $$"""{"schema":1,"audio_file":"{{audio.Replace("\\", "\\\\")}}","duration_seconds":1,"completed_chunks":2,"total_chunks":2,"complete":true,"text":"完整","sentences":[]}""");
            var complete = TranscriptDocument.Latest(audio, [Path.Combine(root, "T")], null);
            Assert.True(complete!.Value.Document.Complete);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }
}

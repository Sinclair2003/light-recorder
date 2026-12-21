using System.Text.Json;
using LightRecorder.Core.Json;
using LightRecorder.Core.Recording;
using LightRecorder.Core.Review;
using LightRecorder.Core.Settings;
using Xunit;

namespace LightRecorder.Core.Tests;

/// 假 AAC 写入器：把分段 PCM 串联成一个 4 字节/帧 的“M4A”，并统计长度。
/// 用于在无 AAC 编码器的平台上测试导出流程（命名、校验、缓存清理、完成标记）。
public sealed class FakeAacWriter : IAacWriter
{
    public long WriteSegments(IReadOnlyList<string> segmentPaths, string outputTempPath)
    {
        using var output = File.Create(outputTempPath);
        long frames = 0;
        foreach (var path in segmentPaths)
        {
            using var input = File.OpenRead(path);
            input.CopyTo(output);
            frames += input.Length / 4;
        }
        return frames;
    }

    public long FrameCountOf(string m4aPath) => new FileInfo(m4aPath).Length / 4;
}

public class RecordingSessionTests
{
    private static DateTime LocalDate() =>
        new DateTime(2026, 12, 17, 15, 30, 7, DateTimeKind.Local);

    private static string Temp()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        return path;
    }

    private static void WriteSine(RecordingSession session, int seconds)
    {
        var block = new float[4800 * 2];
        for (var i = 0; i < 4800; i++)
        {
            var amplitude = (float)(Math.Sin(i * 2 * Math.PI * 440 / 48000) * 0.25);
            block[i * 2] = amplitude;
            block[i * 2 + 1] = amplitude;
        }
        for (var i = 0; i < seconds * 10; i++) session.Write(block);
    }

    [Fact]
    public void SegmentsExportWithArchiveAndTemplate()
    {
        var root = Temp();
        var output = Path.Combine(root, "导出");
        var date = LocalDate();
        var snapshot = new StorageSnapshot
        {
            Directory = output,
            ArchiveDepth = ArchiveDepth.YearMonth,
            NameTemplate = "会议_{日期}_{时}{分}{秒}"
        };
        var session = new RecordingSession(root, output, date, CaptureMode.Both, snapshot);
        WriteSine(session, 2);
        session.Finish();
        var url = session.Export(new FakeAacWriter());

        Assert.Equal("12", Path.GetFileName(Path.GetDirectoryName(url)));
        Assert.Equal("2026", Path.GetFileName(Path.GetDirectoryName(Path.GetDirectoryName(url))));
        Assert.Equal("会议_2026-12-17_153007.m4a", Path.GetFileName(url));

        // 重名追加 _2。
        var second = new RecordingSession(root, output, date, CaptureMode.Both, new StorageSnapshot
        {
            Directory = output,
            ArchiveDepth = ArchiveDepth.YearMonth,
            NameTemplate = "会议_{日期}_{时}{分}{秒}"
        });
        WriteSine(second, 1);
        second.Finish();
        var url2 = second.Export(new FakeAacWriter());
        Assert.Equal("会议_2026-12-17_153007_2.m4a", Path.GetFileName(url2));

        // 导出后缓存清理。
        Assert.Empty(Directory.EnumerateFiles(session.Directory, "*.pcm"));
    }

    [Fact]
    public void InterruptedRenderIncludesSuffix()
    {
        var root = Temp();
        var output = Path.Combine(root, "导出");
        var date = LocalDate();
        var session = new RecordingSession(root, output, date, CaptureMode.Microphone, new StorageSnapshot
        {
            Directory = output,
            NameTemplate = "{来源}_{日期时间}{中断}"
        });
        WriteSine(session, 1);
        session.Finish(interruption: "测试中断");
        var url = session.Export(new FakeAacWriter());
        Assert.Equal("仅麦克风_2026-12-17_15-30-07_中断录音.m4a", Path.GetFileName(url));
    }

    [Fact]
    public void CrashRecoveryKeepsRecordingTimeSnapshot()
    {
        var root = Temp();
        var snapshotDirectory = Path.Combine(root, "快照目录");
        var date = LocalDate();
        var snapshot = new StorageSnapshot
        {
            Directory = snapshotDirectory,
            ArchiveDepth = ArchiveDepth.Year,
            NameTemplate = "恢复_{日期}_{uuid}{中断}"
        };
        // 模拟崩溃：写入后不调用 Finish，直接丢引用（文件句柄在析构时关闭，但这里手动保留段文件完整性）。
        var session = new RecordingSession(root, root, date, CaptureMode.Both, snapshot);
        WriteSine(session, 3);
        // 用只读方式“忘掉”会话——通过反射拿到目录即可，实际崩溃中句柄由 OS 关闭。

        var candidate = RecordingSession.RecoverableIn(root).First();
        var recovered = new RecordingSession(candidate);
        Assert.NotNull(recovered.Info.Storage);
        Assert.Equal(snapshot.Directory, recovered.Info.Storage.Directory);
        var url = recovered.Export(new FakeAacWriter());
        Assert.Equal("快照目录", Path.GetFileName(Path.GetDirectoryName(Path.GetDirectoryName(url))));
        Assert.StartsWith("恢复_2026-12-17_", Path.GetFileName(url));
        Assert.Contains("_中断录音", Path.GetFileName(url));
    }

    [Fact]
    public void FailedSnapshotFallsBackToLegacyDestination()
    {
        var root = Temp();
        // 用一个普通文件占位，使快照目录不可创建。
        var blocked = Path.Combine(root, "blocked");
        File.WriteAllText(blocked, "x");
        var date = LocalDate();
        var session = new RecordingSession(root, root, date, CaptureMode.Both, new StorageSnapshot
        {
            Directory = blocked,
            NameTemplate = "会议_{日期}"
        });
        WriteSine(session, 1);
        session.Finish();
        Assert.ThrowsAny<Exception>(() => session.Export(new FakeAacWriter()));
        session.FallbackToLegacyDestination(root);
        Assert.Null(session.Info.Storage);
        var url = session.Export(new FakeAacWriter());
        Assert.Equal(root, Path.GetDirectoryName(url));
        Assert.StartsWith("录音_2026-12-17_15-30-07", Path.GetFileName(url));
    }

    [Fact]
    public void EmptyAndUnfinishedSessionsNeverExport()
    {
        var root = Temp();
        var session = new RecordingSession(root, root, mode: CaptureMode.Both);
        session.Finish();
        Assert.ThrowsAny<Exception>(() => session.Export(new FakeAacWriter()));
        Assert.Empty(RecordingSession.RecoverableIn(root));
    }
}

public class RecordingLibraryTests
{
    [Fact]
    public void DeepScanFindsArchivedFiles()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            void Touch(string relative)
            {
                var path = Path.Combine(root, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllText(path, "x");
            }
            Touch("flat.m4a");
            Touch(Path.Combine("2026", "year.m4a"));
            Touch(Path.Combine("2026", "12", "month.m4a"));
            Touch(Path.Combine("a", "b", "c", "too-deep.m4a"));
            Touch(".hidden.m4a");

            var scan = RecordingLibrary.Scan(new[] { root }, Path.Combine(root, "none"));
            var names = scan.Entries.Select(e => Path.GetFileName(e.Url)).ToHashSet();
            Assert.Equal(new HashSet<string> { "flat.m4a", "year.m4a", "month.m4a" }, names);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }

    [Fact]
    public void SessionInfoEnrichesEntries()
    {
        var root = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        var sessionsRoot = Path.Combine(root, "sessions");
        Directory.CreateDirectory(sessionsRoot);
        try
        {
            var exported = Path.Combine(root, "audio.m4a");
            File.WriteAllText(exported, "x");
            var sessionDir = Path.Combine(sessionsRoot, Guid.NewGuid().ToString());
            Directory.CreateDirectory(sessionDir);
            var session = new RecordingSession(sessionDir, root, DateTime.UtcNow, CaptureMode.System);
            session.Finish();
            // 正常流程由 Export 写入 exportedPath；这里手工补上以驱动扫描。
            session.GetType().GetProperty(nameof(RecordingSession.Info))!.GetValue(session, null); // 确认可读
            var options = LightRecorder.Core.Json.SwiftJson.AppleDates();
            options.Converters.Add(new System.Text.Json.Serialization.JsonStringEnumConverter(System.Text.Json.JsonNamingPolicy.CamelCase));
            var info = session.Info;
            info.ExportedPath = exported;
            File.WriteAllText(Path.Combine(sessionDir, "session.json"),
                System.Text.Json.JsonSerializer.Serialize(info, options));

            var scan = RecordingLibrary.Scan(new[] { root }, sessionsRoot);
            var entry = scan.Entries.Single(e => Path.GetFileName(e.Url) == "audio.m4a");
            Assert.Equal(CaptureMode.System, entry.Mode);
            Assert.Single(entry.ModeHistory);
        }
        finally
        {
            Directory.Delete(root, true);
        }
    }
}

public class ReviewRecordTests
{
    private static readonly JsonSerializerOptions Options = SwiftJson.AppleDates();

    [Fact]
    public void RoundtripsSwiftCompatibleJson()
    {
        // 由 Swift JSONEncoder 生成的真实字节（见开发记录），验证 C# 端可逐字段读回。
        const string swiftJson =
            """{"began":700000000,"pauses":[[700000000,700010000]],"marks":[12.5],"folders":["/a/b"],"notes":"hi"}""";
        var record = System.Text.Json.JsonSerializer.Deserialize<ReviewRecord>(swiftJson, Options)!;
        Assert.NotNull(record.Began);
        Assert.Equal(SwiftJson.FromAppleReference(700000000), record.Began.Value);
        Assert.Equal(12.5, record.Marks.Single());
        Assert.Equal("/a/b", record.Folders.Single());
        Assert.Equal("hi", record.Notes);
        Assert.Equal(2, record.Pauses[0].Length);

        // 写回的 JSON 可被 Swift 端解码（同样的键、Apple 参考日期）。
        var json = System.Text.Json.JsonSerializer.Serialize(record, Options);
        Assert.Contains("\"began\":700000000", json);
        var again = System.Text.Json.JsonSerializer.Deserialize<ReviewRecord>(json, Options)!;
        Assert.Equal(record.Began, again.Began);
    }

    [Fact]
    public void OffsetMapsThroughPauses()
    {
        var began = SwiftJson.FromAppleReference(700000000);
        var record = new ReviewRecord
        {
            Began = began,
            Pauses = [[700000000, 700000100]]
        };
        // 截图时刻在暂停区间内 → 不可定位。
        Assert.Null(record.OffsetFor(SwiftJson.FromAppleReference(700000050), 3600));
        // 暂停后 150 秒的截图 → 音频内 50 秒。
        Assert.Equal(50, record.OffsetFor(SwiftJson.FromAppleReference(700000150), 3600));
        // 超出时长 → 不可定位。
        Assert.Null(record.OffsetFor(SwiftJson.FromAppleReference(7000000000), 3600));
    }

    [Fact]
    public void KeyIsStableShaOfPath()
    {
        var left = ReviewRecord.Key("/a/b.m4a");
        var right = ReviewRecord.Key("/a/b.m4a");
        var other = ReviewRecord.Key("/a/c.m4a");
        Assert.Equal(left, right);
        Assert.NotEqual(left, other);
        Assert.Equal(64, left.Length);
    }
}

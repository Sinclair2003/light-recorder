using LightRecorder.Core.Recording;
using LightRecorder.Core.Settings;
using Xunit;

namespace LightRecorder.Core.Tests;

public class NameTemplateTests
{
    private static DateTime FixedDate()
    {
        // 与 Mac 测试同构的本地时间基准：2026-12-17 15:30:07（Asia/Shanghai UTC+8）。
        var offset = new DateTimeOffset(2026, 12, 17, 15, 30, 7, TimeSpan.FromHours(8));
        return offset.UtcDateTime;
    }

    [Fact]
    public void DefaultTemplateMatchesLegacyNaming()
    {
        var date = FixedDate();
        Assert.Equal("录音_2026-12-17_15-30-07_A1B2C3",
            NameTemplate.Render(NameTemplate.DefaultRecording, date, "A1B2C3D4", CaptureMode.Both));
        Assert.Equal("录音_2026-12-17_15-30-07_中断录音_A1B2C3",
            NameTemplate.Render(NameTemplate.DefaultRecording, date, "A1B2C3D4", CaptureMode.Both, interrupted: true));
    }

    [Fact]
    public void RendersComponentVariables()
    {
        var date = FixedDate();
        Assert.Equal("2026-12-17 15-30-07 2026 12 17 15 30 07",
            NameTemplate.Render("{日期} {时间} {年} {月} {日} {时} {分} {秒}", date));
    }

    [Fact]
    public void RendersModeAndIndex()
    {
        var date = FixedDate();
        Assert.Equal("仅麦克风_012",
            NameTemplate.Render("{来源}_{序号}", date, mode: CaptureMode.Microphone, index: 12));
        // 全部变量为空时回退默认模板，避免空文件名。
        Assert.StartsWith("录音_", NameTemplate.Render("{来源}", date));
    }

    [Fact]
    public void PreservesUnknownVariablesAndSanitizes()
    {
        var date = FixedDate();
        Assert.Equal("会议{占位}", NameTemplate.Render("会议{占位}", date));
        Assert.Equal("a_b_c", NameTemplate.Render("a/b:c", date));
    }

    [Fact]
    public void UniquePathAppendsCounter()
    {
        var dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var first = Path.Combine(dir, "a.m4a");
            File.WriteAllText(first, "x");
            var second = StorageNaming.UniquePath(dir, "a", "m4a");
            Assert.EndsWith("a_2.m4a", second);
            File.WriteAllText(second, "x");
            var third = StorageNaming.UniquePath(dir, "a", "m4a");
            Assert.EndsWith("a_3.m4a", third);
            var fresh = StorageNaming.UniquePath(dir, "b", "txt");
            Assert.EndsWith("b.txt", fresh);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }
}

public class AppSettingsTests
{
    private sealed class StubDefaults : IDefaultsReader
    {
        public Dictionary<string, object?> Values { get; } = [];
        public string? String(string key) => Values.TryGetValue(key, out var v) ? v as string : null;
        public object? Object(string key) => Values.TryGetValue(key, out var v) ? v : null;
    }

    [Fact]
    public void FreshDefaultsMatchLegacyBehavior()
    {
        var settings = AppSettingsMigration.Migrate(new StubDefaults(), "/tmp/rec", "/tmp/out");
        Assert.Equal("/tmp/rec", settings.Recording.Directory);
        Assert.Equal(ArchiveDepth.None, settings.Recording.ArchiveDepth);
        Assert.Equal(NameTemplate.DefaultRecording, settings.Recording.NameTemplate);
        Assert.True(settings.Materials.AutoGenerate);
        Assert.Equal("/tmp/out", settings.Materials.ExportDirectory);
        Assert.Equal(ScreenshotExportAction.Copy, settings.Materials.ScreenshotAction);
        Assert.Null(settings.Transcription.StorageDirectory);
        Assert.Null(settings.Screenshots.StorageDirectory);
    }

    [Fact]
    public void MigratesLegacyKeys()
    {
        var stub = new StubDefaults
        {
            Values = { ["destination"] = @"C:\Users\Example\Music\旧目录", ["autoGenerateMeetingMaterials"] = false }
        };
        var settings = AppSettingsMigration.Migrate(stub, "/tmp/rec", "/tmp/out");
        Assert.Equal(@"C:\Users\Example\Music\旧目录", settings.Recording.Directory);
        Assert.False(settings.Materials.AutoGenerate);
    }

    [Fact]
    public void FileRoundtripKeepsValues()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"), "Settings.json");
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        try
        {
            var settings = AppSettings.Defaults("/tmp/rec", "/tmp/out");
            settings.Recording.ArchiveDepth = ArchiveDepth.YearMonth;
            settings.Recording.NameTemplate = "会议_{日期}_{时}{分}{秒}";
            settings.Transcription.StorageDirectory = "/tmp/transcripts";
            settings.NextSessionOverride = new NextSessionOverride { Directory = "/tmp/once", AutoGenerate = false };
            SettingsFile.Save(settings, path);
            var loaded = SettingsFile.Load(path);
            Assert.NotNull(loaded);
            Assert.Equal(settings.Recording.Directory, loaded.Recording.Directory);
            Assert.Equal(ArchiveDepth.YearMonth, loaded.Recording.ArchiveDepth);
            Assert.Equal(settings.Recording.NameTemplate, loaded.Recording.NameTemplate);
            Assert.Equal("/tmp/transcripts", loaded.Transcription.StorageDirectory);
            Assert.NotNull(loaded.NextSessionOverride);
            Assert.Equal("/tmp/once", loaded.NextSessionOverride.Directory);
            Assert.False(loaded.NextSessionOverride.AutoGenerate);

            // JSON 枚举键与 Swift 端一致。
            var json = File.ReadAllText(path);
            Assert.Contains("\"yearMonth\"", json);
            Assert.Contains("\"copy\"", json);
        }
        finally
        {
            Directory.Delete(Path.GetDirectoryName(path)!, true);
        }
    }

    [Fact]
    public void RejectsCorruptAndFutureSchema()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
        File.WriteAllText(path, "not json");
        Assert.Null(SettingsFile.Load(path));
        var settings = AppSettings.Defaults("/a", "/b");
        settings.SchemaVersion = AppSettings.CurrentSchemaVersion + 1;
        SettingsFile.Save(settings, path);
        Assert.Null(SettingsFile.Load(path));
    }

    [Fact]
    public void DecodesLegacySessionJsonWithoutStorage()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".json");
        File.WriteAllText(path,
            """{"createdAt":"2026-10-27T14:01:35Z","destination":"/tmp/rec","id":"6B81C5D2-0000-0000-0000-000000000001","state":"completed"}""");
        var options = LightRecorder.Core.Json.SwiftJson.AppleDates();
        options.Converters.Add(new System.Text.Json.Serialization.JsonStringEnumConverter(System.Text.Json.JsonNamingPolicy.CamelCase));
        var info = System.Text.Json.JsonSerializer.Deserialize<SessionInfo>(File.ReadAllText(path), options);
        Assert.NotNull(info);
        Assert.Null(info.Storage);
        Assert.Equal(DateTime.Parse("2026-10-27T14:01:35Z").ToUniversalTime(), info.CreatedAt.ToUniversalTime());
        File.Delete(path);
    }

    [Fact]
    public void PlannedStorageAppliesOverride()
    {
        var settings = AppSettings.Defaults("/default", "/desktop");
        Assert.Equal("/default", settings.PlannedStorage().Directory);
        Assert.True(settings.PlannedStorage().MaterialsAutoGenerate);
        settings.NextSessionOverride = new NextSessionOverride { Directory = "/once", AutoGenerate = false };
        Assert.Equal("/once", settings.PlannedStorage().Directory);
        Assert.False(settings.PlannedStorage().MaterialsAutoGenerate);
        // 启动期间另设新选择时保留新选择。
        var pending = settings.NextSessionOverride;
        settings.RecordingDidStart(pending);
        Assert.Null(settings.NextSessionOverride);
        Assert.True(settings.PlannedStorage().MaterialsAutoGenerate);
    }
}

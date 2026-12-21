using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using LightRecorder.Core.Json;

namespace LightRecorder.Core.Settings;

/// 录音文件的归档层级：平铺、按年、按年-月。JSON 用 camelCase 字符串（none/year/yearMonth），与 Swift 端一致。
public enum ArchiveDepth
{
    None = 0,
    Year = 1,
    YearMonth = 2
}

public static class ArchiveDepthExtensions
{
    public static string Title(this ArchiveDepth depth) => depth switch
    {
        ArchiveDepth.None => "不分层",
        ArchiveDepth.Year => "按年分层",
        _ => "按年-月分层"
    };
}

/// 素材导出时截图的处理方式：复制副本或移动原图。JSON 为 copy/move。
public enum ScreenshotExportAction
{
    Copy = 0,
    Move = 1
}

public static class ScreenshotExportActionExtensions
{
    public static string Title(this ScreenshotExportAction action) => action == ScreenshotExportAction.Copy ? "复制副本" : "移动原图";
}

public sealed class RecordingSettings
{
    public string Directory { get; set; } = "";
    public ArchiveDepth ArchiveDepth { get; set; } = ArchiveDepth.None;
    public string NameTemplate { get; set; } = LightRecorder.Core.Settings.NameTemplate.DefaultRecording;
}

public sealed class MaterialsSettings
{
    public bool AutoGenerate { get; set; } = true;
    public string ExportDirectory { get; set; } = "";
    public string TranscriptNameTemplate { get; set; } = LightRecorder.Core.Settings.NameTemplate.DefaultTranscript;
    public string ScreenshotNameTemplate { get; set; } = LightRecorder.Core.Settings.NameTemplate.DefaultScreenshot;
    public ScreenshotExportAction ScreenshotAction { get; set; } = ScreenshotExportAction.Copy;
}

public sealed class TranscriptionSettings
{
    public string? StorageDirectory { get; set; }
}

public sealed class ScreenshotStorageSettings
{
    public string? StorageDirectory { get; set; }

    /// 画面变化后是否自动保存截图（对应 Mac 的 meetingAutoCapture）。
    public bool AutoCapture { get; set; } = true;
}

/// 下一次录音的一次性覆盖（仅下次）：先写入会话快照，启动成功后才清除。
public sealed class NextSessionOverride
{
    public string? Directory { get; set; }
    public bool? AutoGenerate { get; set; }

    [JsonIgnore]
    public bool IsEmpty => Directory == null && AutoGenerate == null;
}

public sealed class AppSettings
{
    public const int CurrentSchemaVersion = 1;

    public int SchemaVersion { get; set; } = CurrentSchemaVersion;
    public RecordingSettings Recording { get; set; } = new();
    public MaterialsSettings Materials { get; set; } = new();
    public TranscriptionSettings Transcription { get; set; } = new();
    public ScreenshotStorageSettings Screenshots { get; set; } = new();
    public NextSessionOverride? NextSessionOverride { get; set; }

    /// 开始录音时是否自动开启会议截图监测（对应 Mac 的 pairScreens）。
    public bool PairScreens { get; set; }

    public StorageSnapshot PlannedStorage()
    {
        return new StorageSnapshot
        {
            Directory = NextSessionOverride?.Directory ?? Recording.Directory,
            ArchiveDepth = Recording.ArchiveDepth,
            NameTemplate = Recording.NameTemplate,
            MaterialsAutoGenerate = NextSessionOverride?.AutoGenerate ?? Materials.AutoGenerate,
            Materials = Materials,
            Transcription = Transcription
        };
    }

    /// 启动设备期间若用户另设下一次配置，保留新的选择。
    public void RecordingDidStart(NextSessionOverride? pending)
    {
        if (pending != null && NextSessionOverride == pending) NextSessionOverride = null;
    }

    public bool ShouldGenerate(StorageSnapshot? storage, bool normalFinish)
        => normalFinish && (storage?.MaterialsAutoGenerate ?? Materials.AutoGenerate);

    public static AppSettings Defaults(string recordingDirectory, string exportDirectory) => new()
    {
        Recording = new RecordingSettings { Directory = recordingDirectory },
        Materials = new MaterialsSettings { ExportDirectory = exportDirectory }
    };
}

/// 供迁移读取旧版配置的最小接口；测试可注入桩。
public interface IDefaultsReader
{
    string? String(string key);
    object? Object(string key);
}

public static class AppSettingsMigration
{
    /// 从旧版配置迁移：只读取历史键，缺省值与默认行为一致，老用户无感知。
    public static AppSettings Migrate(IDefaultsReader defaults, string defaultRecordingDirectory, string defaultExportDirectory)
    {
        var settings = AppSettings.Defaults(defaultRecordingDirectory, defaultExportDirectory);
        settings.Recording.Directory = defaults.String("destination") ?? defaultRecordingDirectory;
        settings.Materials.AutoGenerate = defaults.Object("autoGenerateMeetingMaterials") as bool? ?? true;
        settings.PairScreens = defaults.Object("pairScreens") as bool? ?? false;
        settings.Screenshots.AutoCapture = defaults.Object("meetingAutoCapture") as bool? ?? true;
        return settings;
    }
}

public static class SettingsFile
{
    private static readonly JsonSerializerOptions Options = Create();

    private static JsonSerializerOptions Create()
    {
        var options = SwiftJson.AppleDatesIndented;
        options.Converters.Add(new System.Text.Json.Serialization.JsonStringEnumConverter(JsonNamingPolicy.CamelCase));
        return options;
    }

    /// 配置文件读写。损坏、缺失或更高版本时返回 null，由调用方走迁移路径。
    public static AppSettings? Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var settings = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(path), Options);
            return settings is { SchemaVersion: <= AppSettings.CurrentSchemaVersion } ? settings : null;
        }
        catch
        {
            return null;
        }
    }

    public static void Save(AppSettings settings, string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, JsonSerializer.Serialize(settings, Options));
    }
}

/// 命名模板：把变量渲染成文件名。未知变量原样保留；替换文件系统保留字符；空结果回退默认模板。
public static class NameTemplate
{
    public const string DefaultRecording = "录音_{日期时间}{中断}_{uuid}";
    public const string DefaultTranscript = "转写_{日期时间}";
    public const string DefaultScreenshot = "截图_{日期时间}_{序号}";

    public static readonly string[] Variables =
    [
        "{日期时间}", "{日期}", "{时间}", "{年}", "{月}", "{日}", "{时}", "{分}", "{秒}", "{uuid}", "{来源}", "{中断}", "{序号}"
    ];

    public static string Render(string template, DateTime date, string uuid = "",
        CaptureMode? mode = null, bool interrupted = false, int? index = null)
    {
        var rendered = ReplaceVariables(template, date, uuid, mode, interrupted, index);
        var sanitized = Sanitize(rendered);
        return sanitized.Length == 0
            ? Sanitize(ReplaceVariables(DefaultRecording, date, uuid, mode, interrupted, index))
            : sanitized;
    }

    private static string ReplaceVariables(string template, DateTime date, string uuid, CaptureMode? mode,
        bool interrupted, int? index)
    {
        var local = TimeZoneInfo.ConvertTimeFromUtc(date.ToUniversalTime(), TimeZoneInfo.Local);
        var pairs = new (string Token, string Value)[]
        {
            ("{日期时间}", local.ToString("yyyy-MM-dd_HH-mm-ss", CultureInfo.InvariantCulture)),
            ("{日期}", local.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)),
            ("{时间}", local.ToString("HH-mm-ss", CultureInfo.InvariantCulture)),
            ("{年}", local.ToString("yyyy", CultureInfo.InvariantCulture)),
            ("{月}", local.ToString("MM", CultureInfo.InvariantCulture)),
            ("{日}", local.ToString("dd", CultureInfo.InvariantCulture)),
            ("{时}", local.ToString("HH", CultureInfo.InvariantCulture)),
            ("{分}", local.ToString("mm", CultureInfo.InvariantCulture)),
            ("{秒}", local.ToString("ss", CultureInfo.InvariantCulture)),
            ("{uuid}", uuid.Length > 6 ? uuid[..6] : uuid),
            ("{来源}", mode?.Title() ?? ""),
            ("{中断}", interrupted ? "_中断录音" : ""),
            ("{序号}", index.HasValue ? index.Value.ToString("000", CultureInfo.InvariantCulture) : "")
        };
        var result = template;
        foreach (var (token, value) in pairs) result = result.Replace(token, value);
        return result;
    }

    /// 替换两个平台文件系统都不允许的字符。
    private static string Sanitize(string name)
    {
        var chars = name.ToCharArray();
        for (var i = 0; i < chars.Length; i++)
        {
            var c = chars[i];
            if ("\\/:*?\"<>|".IndexOf(c) >= 0 || c < 32) chars[i] = '_';
        }
        return new string(chars);
    }
}

/// 目录内唯一文件名：重名时追加 _2、_3。
public static class StorageNaming
{
    public static string UniquePath(string directory, string baseName, string extension)
    {
        var path = Path.Combine(directory, baseName + "." + extension);
        var index = 2;
        while (File.Exists(path))
        {
            path = Path.Combine(directory, $"{baseName}_{index}.{extension}");
            index++;
        }
        return path;
    }
}

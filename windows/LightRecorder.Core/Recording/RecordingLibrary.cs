using System.Text.Json;
using System.Text.Json.Serialization;
using LightRecorder.Core.Json;

namespace LightRecorder.Core.Recording;

public sealed class RecordingEntry
{
    public required string Url { get; init; }
    [JsonIgnore]
    public string Id => Url;
    public DateTime CreatedAt { get; init; }
    public double? Duration { get; init; }
    public long Bytes { get; init; }
    public CaptureMode? Mode { get; init; }
    public List<CaptureMode> ModeHistory { get; init; } = [];
    public List<string> Notices { get; init; } = [];
    public string? Interruption { get; init; }
    [JsonIgnore]
    public string Title => Path.GetFileNameWithoutExtension(Url);
    [JsonIgnore]
    public string? ModeTitle => ModeHistory.Distinct().Count() > 1 ? "来源已切换" : Mode is null ? null : Mode.Value.Title();
}

public sealed class LibraryScan
{
    public List<RecordingEntry> Entries { get; init; } = [];
    public List<string> Warnings { get; init; } = [];
}

public static class RecordingLibrary
{
    private static readonly HashSet<string> Extensions = new(StringComparer.OrdinalIgnoreCase)
        { "m4a", "wav", "caf", "mp3", "aif", "aiff" };

    private static readonly JsonSerializerOptions JsonOptions = SwiftJson.AppleDates();

    static RecordingLibrary()
    {
        JsonOptions.Converters.Add(new System.Text.Json.Serialization.JsonStringEnumConverter(System.Text.Json.JsonNamingPolicy.CamelCase));
    }

    public static void MoveToTrash(string url)
    {
        var extension = Path.GetExtension(url).TrimStart('.').ToLowerInvariant();
        if (!Extensions.Contains(extension) || !File.Exists(url))
            throw new FileNotFoundException("仅支持删除音频文件。", url);
        // File 卓越约定：移入回收站。平台层用 SHFileOperation/IFileManager 实现。
        PlatformTrash.MoveToTrash(url);
    }

    public static LibraryScan Scan(IReadOnlyList<string> directories, string sessionsRoot)
    {
        var infos = new Dictionary<string, SessionInfo>(StringComparer.Ordinal);
        var roots = new List<string>(directories);
        if (Directory.Exists(sessionsRoot))
        {
            foreach (var folder in Directory.EnumerateDirectories(sessionsRoot))
            {
                var path = Path.Combine(folder, "session.json");
                if (!File.Exists(path)) continue;
                SessionInfo? info;
                try { info = JsonSerializer.Deserialize<SessionInfo>(File.ReadAllText(path), JsonOptions); }
                catch { continue; }
                if (info?.ExportedPath is null) continue;
                infos[Path.GetFullPath(info.ExportedPath)] = info;
                roots.Add(Path.GetDirectoryName(info.ExportedPath)!);
            }
        }

        var seen = new HashSet<string>(StringComparer.Ordinal);
        var scanned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var entries = new List<RecordingEntry>();
        var warnings = new List<string>();

        foreach (var directory in roots)
        {
            if (!scanned.Add(Path.GetFullPath(directory))) continue;
            ScanDirectory(directory, 0, infos, seen, entries, warnings, scanned);
        }

        return new LibraryScan
        {
            Entries = entries
                .OrderByDescending(e => e.CreatedAt)
                .ThenBy(e => e.Id, StringComparer.Ordinal)
                .ToList(),
            Warnings = warnings
        };
    }

    /// 扫描单个目录并按归档层级向下递归（最多 2 层子目录，覆盖按年/按年-月布局）。
    private static void ScanDirectory(string directory, int depth, Dictionary<string, SessionInfo> infos,
        HashSet<string> seen, List<RecordingEntry> entries, List<string> warnings, HashSet<string> scanned)
    {
        string[] children;
        try { children = Directory.EnumerateFileSystemEntries(directory).ToArray(); }
        catch (Exception error) { warnings.Add($"无法读取 {Path.GetFileName(directory)}：{error.Message}"); return; }

        foreach (var child in children)
        {
            var name = Path.GetFileName(child);
            if (name.StartsWith('.')) continue; // 跳过隐藏文件与临时文件。
            if (Directory.Exists(child))
            {
                if (depth >= 2 || !scanned.Add(Path.GetFullPath(child))) continue;
                ScanDirectory(child, depth + 1, infos, seen, entries, warnings, scanned);
                continue;
            }
            var extension = Path.GetExtension(child).TrimStart('.').ToLowerInvariant();
            if (!Extensions.Contains(extension)) continue;
            var url = Path.GetFullPath(child);
            if (!seen.Add(url)) continue;
            try
            {
                var created = File.GetCreationTimeUtc(child);
                var modified = File.GetLastWriteTimeUtc(child);
                infos.TryGetValue(url, out var info);
                var fallback = created < modified ? created : modified;
                entries.Add(new RecordingEntry
                {
                    Url = url,
                    CreatedAt = info?.CreatedAt.ToUniversalTime() ?? fallback,
                    Duration = DurationProbe(url),
                    Bytes = new FileInfo(child).Length,
                    Mode = CaptureModeExtensions.FromRaw(info?.Mode),
                    ModeHistory = info?.SourceModes is { Count: > 0 } modes
                        ? modes.Select(CaptureModeExtensions.FromRaw).OfType<CaptureMode>().ToList()
                        : [],
                    Notices = info?.Notices ?? [],
                    Interruption = info?.Interruption
                });
            }
            catch (Exception error)
            {
                warnings.Add($"无法读取 {name}：{error.Message}");
            }
        }
    }

    /// 音频时长探测：平台层注入（Windows 用 Media Foundation；测试可省略）。
    public static Func<string, double?> DurationProbe { get; set; } = _ => null;
}

/// 回收站抽象，平台各自实现；默认抛出阻止误用。
public static class PlatformTrash
{
    public static Action<string> MoveToTrash { get; set; } = _ => throw new PlatformNotSupportedException("未注册回收站实现。");
}

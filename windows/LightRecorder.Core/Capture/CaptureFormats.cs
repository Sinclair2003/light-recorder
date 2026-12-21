using System.Text.Json;
using System.Text.Json.Serialization;
using LightRecorder.Core.Json;

namespace LightRecorder.Core.Capture;

/// 与 Swift MeetingCaptureSession 同构的截图会话元数据（ISO8601 日期）。
public sealed class MeetingCaptureSession
{
    [JsonPropertyName("startedAt")]
    [JsonConverter(typeof(SwiftJson.IsoDateConverter))]
    public DateTime StartedAt { get; set; }

    [JsonPropertyName("endedAt")]
    [JsonConverter(typeof(SwiftJson.IsoNullableDateConverter))]
    public DateTime? EndedAt { get; set; }

    [JsonPropertyName("windowTitle")] public string WindowTitle { get; set; } = "";
    [JsonPropertyName("appName")] public string AppName { get; set; } = "";
    [JsonPropertyName("bundleID")] public string BundleId { get; set; } = "";
    [JsonPropertyName("windowID")] public long WindowId { get; set; }

    private static readonly JsonSerializerOptions Options = SwiftJson.AppleDatesIndented;

    public static MeetingCaptureSession? Load(string directory)
    {
        var path = Path.Combine(directory, "session.json");
        if (!File.Exists(path)) return null;
        try { return JsonSerializer.Deserialize<MeetingCaptureSession>(File.ReadAllText(path), Options); }
        catch { return null; }
    }

    public void Save(string directory)
    {
        Directory.CreateDirectory(directory);
        File.WriteAllText(Path.Combine(directory, "session.json"), JsonSerializer.Serialize(this, Options));
    }
}

public sealed class MeetingSession
{
    public required string Directory { get; init; }
    public required MeetingCaptureSession Metadata { get; init; }
    public string Id => Directory;
    public List<MeetingScreenshot> Screenshots { get; } = [];
}

public sealed class MeetingScreenshot
{
    public required string Url { get; init; }
    public required DateTime CapturedAt { get; init; }
    public string Id => Url;
}

public static class CaptureStorage
{
    /// 枚举截图根目录下的会话，新到旧排序。
    public static List<MeetingSession> ScanSessions(string root)
    {
        var result = new List<MeetingSession>();
        if (!Directory.Exists(root)) return result;
        foreach (var directory in Directory.EnumerateDirectories(root))
        {
            var meta = MeetingCaptureSession.Load(directory);
            if (meta is null) continue;
            var session = new MeetingSession { Directory = directory, Metadata = meta };
            session.Screenshots.AddRange(ScreenshotsIn(directory));
            result.Add(session);
        }
        return result
            .OrderByDescending(s => s.Metadata.StartedAt.ToUniversalTime())
            .ToList();
    }

    /// 按文件名时间戳列出一个会话里的截图（截图_yyyy-MM-dd_HH-mm-ss_SSS.png），新到旧。
    public static List<MeetingScreenshot> ScreenshotsIn(string directory)
    {
        var result = new List<MeetingScreenshot>();
        if (!Directory.Exists(directory)) return result;
        foreach (var file in Directory.EnumerateFiles(directory, "*.png"))
        {
            var name = Path.GetFileName(file);
            const string prefix = "截图_";
            if (!name.StartsWith(prefix, StringComparison.Ordinal)) continue;
            var stamp = name[prefix.Length..].Split('_')[0];
            DateTime captured;
            try
            {
                var parts = stamp.Split('-');
                if (parts.Length == 3)
                    captured = new DateTime(int.Parse(parts[0]), int.Parse(parts[1]), int.Parse(parts[2]));
                else
                    captured = File.GetCreationTimeUtc(file).ToUniversalTime();
            }
            catch { captured = File.GetCreationTimeUtc(file).ToUniversalTime(); }
            result.Add(new MeetingScreenshot { Url = file, CapturedAt = DateTime.SpecifyKind(captured, DateTimeKind.Utc) });
        }
        return result.OrderByDescending(s => s.Url, StringComparer.Ordinal).ToList();
    }
}

/// 窗口截图候选排序：与 Mac 端 candidates() 同构。
/// 腾讯会议首页和会议画面是两个不同窗口；首页只能由用户明确选择。
public sealed record WindowCandidate(long Id, string Title, string AppName, string BundleId,
    double Width, double Height, bool IsOnScreen)
{
    public bool IsTencentMeeting =>
        BundleId.Equals("com.tencent.meeting", StringComparison.OrdinalIgnoreCase) ||
        AppName.Contains("wemeet", StringComparison.OrdinalIgnoreCase) ||
        AppName.Contains("腾讯会议", StringComparison.Ordinal) ||
        AppName.Contains("TencentMeeting", StringComparison.OrdinalIgnoreCase);

    public static List<WindowCandidate> Rank(IEnumerable<WindowCandidate> windows, WindowCandidate? previous = null)
    {
        var excluded = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            { "腾讯会议", "tencentmeeting", "voovmeeting", "设置", "聊天", "成员", "会议列表" };
        return windows
            .Where(w =>
            {
                if (!w.IsTencentMeeting || !w.IsOnScreen) return false;
                if (previous is not null && w.Id == previous.Id) return true;
                if (w.Width < 480 || w.Height < 300) return false;
                var title = w.Title.Replace(" ", "");
                return !excluded.Contains(title);
            })
            .OrderByDescending(w => RankOf(w, previous))
            .ThenByDescending(w => w.Width * w.Height)
            .ToList();
    }

    private static int RankOf(WindowCandidate w, WindowCandidate? previous)
    {
        if (previous is not null && w.Id == previous.Id) return 3;
        if (previous is not null && w.Title == previous.Title) return 2;
        if (w.Title is "腾讯会议窗口" or "未命名窗口" or "" || w.Title.Contains("共享")) return 1;
        return 0;
    }
}

/// dHash 内容指纹：与 Mac 端 contentHash 逐位一致（9×8 灰度块、BGRA、64 位）。
public static class ContentHash
{
    public static ulong Compute(ReadOnlySpan<byte> bgra, int width, int height, int bytesPerRow)
    {
        const int columns = 9, rows = 8;
        if (width < columns || height < rows || bgra.Length < bytesPerRow * height) return 0;
        var sums = new ulong[columns * rows];
        var counts = new uint[columns * rows];
        for (var y = 0; y < height; y++)
        {
            var rowStart = y * bytesPerRow;
            var cellRow = Math.Min(rows - 1, y * rows / height);
            for (var x = 0; x < width; x++)
            {
                var offset = rowStart + x * 4;
                var cellColumn = Math.Min(columns - 1, x * columns / width);
                var index = cellRow * columns + cellColumn;
                var luminance = 114UL * bgra[offset] + 587UL * bgra[offset + 1] + 299UL * bgra[offset + 2];
                sums[index] += luminance;
                counts[index]++;
            }
        }
        ulong hash = 0;
        for (var row = 0; row < rows; row++)
        {
            for (var column = 0; column < columns - 1; column++)
            {
                var left = sums[row * columns + column] / Math.Max(counts[row * columns + column], 1);
                var right = sums[row * columns + column + 1] / Math.Max(counts[row * columns + column + 1], 1);
                hash <<= 1;
                if (left > right) hash |= 1;
            }
        }
        return hash;
    }

    public static int Distance(ulong a, ulong b)
    {
        var x = a ^ b;
        var count = 0;
        while (x != 0)
        {
            x &= x - 1;
            count++;
        }
        return count;
    }
}

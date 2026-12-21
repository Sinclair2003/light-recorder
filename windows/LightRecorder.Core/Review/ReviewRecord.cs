using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using LightRecorder.Core.Json;

namespace LightRecorder.Core.Review;

/// 截图时刻与音频起点共享同一时钟。只有保留进音频的时间段才参与定位。
/// JSON 与 Swift ReviewRecord 逐字节兼容：日期为 Apple 参考秒数，pauses 为 [起,止] 数组。
public sealed class ReviewRecord
{
    [JsonConverter(typeof(SwiftJson.AppleNullableDateConverter))]
    public DateTime? Began { get; set; }

    public List<string> Folders { get; set; } = [];
    public List<double[]> Pauses { get; set; } = [];
    public List<double> Marks { get; set; } = [];
    public string Notes { get; set; } = "";

    /// 截图时刻 → 音频内秒数；落在暂停区间或录音外时返回 null。
    public double? OffsetFor(DateTime date, double duration)
    {
        if (Began is null) return null;
        var beganUtc = Began.Value;
        if (date < beganUtc) return null;
        var seconds = (date - beganUtc).TotalSeconds;
        foreach (var pause in Pauses)
        {
            var start = SwiftJson.FromAppleReference(pause[0]);
            var end = SwiftJson.FromAppleReference(pause[1]);
            if (date >= start)
            {
                if (date < end) return null;
                seconds -= (end - start).TotalSeconds;
            }
        }
        return seconds >= 0 && seconds < duration ? seconds : null;
    }

    public static string Key(string audioPath)
    {
        var normalized = Path.GetFullPath(audioPath);
        var hash = SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(normalized));
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    public void Write(string audioPath, string root)
    {
        Directory.CreateDirectory(root);
        var options = SwiftJson.AppleDates(writeIndented: true);
        File.WriteAllText(Path.Combine(root, Key(audioPath) + ".json"), JsonSerializer.Serialize(this, options));
    }

    public static ReviewRecord Read(string audioPath, string root)
    {
        var file = Path.Combine(root, Key(audioPath) + ".json");
        if (!File.Exists(file)) return new ReviewRecord();
        return JsonSerializer.Deserialize<ReviewRecord>(File.ReadAllText(file), SwiftJson.AppleDates())
               ?? new ReviewRecord();
    }
}

public sealed class TranscriptSearchHit
{
    public required int Row { get; init; }
    public required Range IndexRange { get; init; }
}

public sealed class TranscriptSearch
{
    public List<TranscriptSearchHit> Matches { get; } = [];
    public Dictionary<int, List<int>> ByRow { get; } = [];

    public TranscriptSearch(IReadOnlyList<string> lines, string query)
    {
        var key = query.Trim();
        if (key.Length == 0) return;
        for (var i = 0; i < lines.Count; i++)
        {
            var text = lines[i];
            var from = 0;
            while (from < text.Length)
            {
                var at = text.IndexOf(key, from, StringComparison.OrdinalIgnoreCase);
                if (at < 0) break;
                ByRow.TryAdd(i, []);
                ByRow[i].Add(Matches.Count);
                Matches.Add(new TranscriptSearchHit { Row = i, IndexRange = at..(at + key.Length) });
                from = at + Math.Max(1, key.Length);
            }
        }
    }
}

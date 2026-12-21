using System.Text.Json;
using System.Text.Json.Serialization;

namespace LightRecorder.Core.Transcription;

/// 与 Python worker 输出（schema 1）及 Swift TranscriptDocument 同构的转写结果。
public sealed class TranscriptSentence
{
    [JsonPropertyName("start_ms")] public int StartMs { get; set; }
    [JsonPropertyName("end_ms")] public int EndMs { get; set; }
    public string Text { get; set; } = "";
}

public sealed class TranscriptDocument
{
    [JsonPropertyName("audio_file")] public string AudioFile { get; set; } = "";
    [JsonPropertyName("duration_seconds")] public double DurationSeconds { get; set; }
    [JsonPropertyName("completed_chunks")] public int CompletedChunks { get; set; }
    [JsonPropertyName("total_chunks")] public int TotalChunks { get; set; }
    public bool Complete { get; set; }
    public string Text { get; set; } = "";
    public List<TranscriptSentence> Sentences { get; set; } = [];

    public bool IsEmpty => string.IsNullOrWhiteSpace(Text.Trim());

    private static readonly JsonSerializerOptions Options = new()
    {
        // worker 输出为 camelCase（complete/text/…），显式 start_ms 等不受 policy 影响。
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        NumberHandling = JsonNumberHandling.AllowReadingFromString,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    public static TranscriptDocument? Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            return JsonSerializer.Deserialize<TranscriptDocument>(File.ReadAllText(path), Options);
        }
        catch
        {
            return null;
        }
    }

    /// 按音频查找最新转写：storageRoots/<key(path)>/<uuid>/{baseline.json,baseline.partial.json}。
    public static (string Path, TranscriptDocument Document)? Latest(string audioPath, IReadOnlyList<string> storageRoots, string? preferredJob)
    {
        var key = Review.ReviewRecord.Key(audioPath);
        var jobs = new List<(string Job, DateTime Created)>();
        foreach (var root in storageRoots)
        {
            var keyed = Path.Combine(root, key);
            if (!Directory.Exists(keyed)) continue;
            foreach (var job in Directory.EnumerateDirectories(keyed))
            {
                try { jobs.Add((job, Directory.GetCreationTimeUtc(job))); }
                catch { /* 单个目录读取失败跳过 */ }
            }
        }
        var ordered = jobs.OrderByDescending(j => j.Created).Select(j => j.Job).ToList();
        if (preferredJob is not null)
            ordered = [.. new[] { preferredJob }, .. ordered.Where(j => !string.Equals(j, preferredJob, StringComparison.Ordinal))];

        foreach (var job in ordered)
        {
            foreach (var name in new[] { "baseline.json", "baseline.partial.json" })
            {
                var candidate = Path.Combine(job, name);
                var document = Load(candidate);
                if (document is not null && string.Equals(document.AudioFile, Path.GetFullPath(audioPath), StringComparison.Ordinal))
                    return (candidate, document);
            }
        }
        return null;
    }

    /// 转写全文（带时间戳行），与素材导出的 TXT 一致。
    public string DisplayText()
    {
        if (Sentences.Count == 0) return Text;
        return string.Join("\n", Sentences.Select(s => $"[{TimeText(s.StartMs / 1000.0)}] {s.Text}"));
    }

    public static string TimeText(double seconds)
    {
        var total = Math.Max(0, (int)Math.Round(seconds));
        return string.Format(System.Globalization.CultureInfo.InvariantCulture, "{0:00}:{1:00}:{2:00}",
            total / 3600, total % 3600 / 60, total % 60);
    }
}

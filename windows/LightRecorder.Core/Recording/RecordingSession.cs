using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using LightRecorder.Core.Json;

namespace LightRecorder.Core.Recording;

public enum CaptureMode
{
    System,
    Microphone,
    Both
}

public static class CaptureModeExtensions
{
    public static string Title(this CaptureMode mode) => mode switch
    {
        CaptureMode.System => "仅系统声音",
        CaptureMode.Microphone => "仅麦克风",
        _ => "两者都录"
    };

    public static string RawValue(this CaptureMode mode) => mode switch
    {
        CaptureMode.System => "system",
        CaptureMode.Microphone => "microphone",
        _ => "both"
    };

    public static CaptureMode? FromRaw(string? raw) => raw switch
    {
        "system" => CaptureMode.System,
        "microphone" => CaptureMode.Microphone,
        "both" => CaptureMode.Both,
        _ => null
    };

    public static bool NeedsMicrophone(this CaptureMode mode) => mode != CaptureMode.System;
    public static bool NeedsSystem(this CaptureMode mode) => mode != CaptureMode.Microphone;
    public static float MixerGain(this CaptureMode mode) => mode == CaptureMode.Both ? 0.7f : 1f;
}

/// 一次录音开始时的存储决策快照。中断恢复导出时按它落盘，不受之后的全局设置变化影响。
public sealed class StorageSnapshot
{
    public string Directory { get; set; } = "";
    public ArchiveDepth ArchiveDepth { get; set; } = ArchiveDepth.None;
    public string NameTemplate { get; set; } = "";
    public bool MaterialsAutoGenerate { get; set; }
    public MaterialsSettings? Materials { get; set; }
    public TranscriptionSettings? Transcription { get; set; }
}

/// 与 Swift SessionInfo 同构；date 用 ISO8601。
public sealed class SessionInfo
{
    [JsonConverter(typeof(SwiftJson.IsoDateConverter))]
    public DateTime CreatedAt { get; set; }
    public string Destination { get; set; } = "";
    public Guid Id { get; set; }
    public string? Interruption { get; set; }
    public string? Mode { get; set; }
    public List<string>? Notices { get; set; }
    public string? ExportedPath { get; set; }
    public List<string>? SourceModes { get; set; }
    public string State { get; set; } = "recording";
    public StorageSnapshot? Storage { get; set; }
}

public sealed class RecoverableSession
{
    public required string Directory { get; init; }
    public required SessionInfo Info { get; init; }
    public long Frames { get; init; }
    public string Id => System.IO.Path.GetFileName(Directory);
    public double Seconds => Frames / 48_000.0;
}

/// AAC 编码抽象：Windows 用 Media Foundation 实现；测试用桩替换。
public interface IAacWriter
{
    /// 把分段 PCM（48k 立体声 Int16 LE）编码为 M4A 写到 outputTempPath。
    /// 返回写出的总帧数。实现负责在返回前完成并关闭文件。
    long WriteSegments(IReadOnlyList<string> segmentPaths, string outputTempPath);

    /// 读回 M4A 的帧数（导出校验用）。
    long FrameCountOf(string m4aPath);
}

/// 与 Swift RecordingSession 同构：48kHz 立体声 Int16 LE 分段 PCM + session.json。
/// 同一实例只能在所属线程串行调用（与 Swift 单属主约定一致）。
public sealed class RecordingSession
{
    public const int SampleRate = 48_000;
    private const int SegmentFrames = 480_000; // 10 秒
    private static readonly JsonSerializerOptions JsonOptions = CreateJsonOptions();

    private readonly object _gate = new();
    private FileStream? _handle;
    private int _segmentIndex;
    private int _segmentFrames;
    private bool _finished;
    private long _totalFrames;

    public string Directory { get; }
    public SessionInfo Info { get; private set; }

    public long TotalFrames => _totalFrames;
    public bool Finished => _finished;

    private static JsonSerializerOptions CreateJsonOptions()
    {
        var options = SwiftJson.AppleDatesIndented;
        options.Converters.Add(new System.Text.Json.Serialization.JsonStringEnumConverter(JsonNamingPolicy.CamelCase));
        return options;
    }

    public RecordingSession(string root, string destination, DateTime? now = null, CaptureMode? mode = null, StorageSnapshot? storage = null)
    {
        var id = Guid.NewGuid();
        Directory = System.IO.Path.Combine(root, id.ToString());
        Info = new SessionInfo
        {
            Id = id,
            CreatedAt = now ?? DateTime.UtcNow,
            Destination = destination,
            State = "recording",
            Mode = mode?.RawValue(),
            SourceModes = mode is null ? null : [mode.Value.RawValue()],
            Storage = storage
        };
        System.IO.Directory.CreateDirectory(Directory);
        Persist();
    }

    public RecordingSession(RecoverableSession candidate)
    {
        Directory = candidate.Directory;
        Info = candidate.Info;
        _totalFrames = candidate.Frames;
        if (Info.State is "recording" or "paused")
        {
            Info.State = "interrupted";
            Info.Interruption = "应用意外退出；本文件仅包含成功写入的录音。";
        }
        _finished = true;
        Persist();
    }

    public void Write(float[] interleaved)
    {
        lock (_gate)
        {
            if (_finished) throw new InvalidOperationException("会话已结束，不能再写入音频。");
            if (interleaved.Length % 2 != 0) throw new InvalidDataException("音频必须为立体声（交错存储）。");
            var offset = 0;
            var frames = interleaved.Length / 2;
            while (offset < frames)
            {
                if (_handle is null)
                {
                    var path = System.IO.Path.Combine(Directory, string.Create(CultureInfo.InvariantCulture, $"{_segmentIndex:000000}.pcm"));
                    _handle = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.Read);
                }
                var count = Math.Min(SegmentFrames - _segmentFrames, frames - offset);
                var bytes = new byte[count * 4];
                for (var i = 0; i < count * 2; i++)
                {
                    var x = Math.Clamp(interleaved[offset * 2 + i], -1f, 1f);
                    var v = (short)Math.Round(x * 32767);
                    bytes[i * 2] = (byte)(v & 0xff);
                    bytes[i * 2 + 1] = (byte)((v >> 8) & 0xff);
                }
                _handle.Write(bytes, 0, bytes.Length);
                offset += count;
                _segmentFrames += count;
                _totalFrames += count;
                if (_segmentFrames == SegmentFrames) SealSegment();
            }
        }
    }

    private void SealSegment()
    {
        if (_handle is null) return;
        _handle.Flush(true);
        _handle.Dispose();
        _handle = null;
        _segmentFrames = 0;
        _segmentIndex++;
    }

    public void Finish(string? interruption = null)
    {
        lock (_gate)
        {
            if (_finished) return;
            SealSegment();
            Info.State = interruption == null ? "ready" : "interrupted";
            Info.Interruption = interruption;
            _finished = true;
            Persist();
        }
    }

    public void SetDestination(string path)
    {
        lock (_gate)
        {
            Info.Destination = path;
            Persist();
        }
    }

    /// 快照目录导出失败时的逃生舱：丢弃快照，改用指定目录并按旧版固定命名导出。
    public void FallbackToLegacyDestination(string path)
    {
        lock (_gate)
        {
            Info.Storage = null;
            Info.Destination = path;
            Persist();
        }
    }

    public void AddNotice(string notice)
    {
        lock (_gate)
        {
            var notices = Info.Notices ?? [];
            if (notices.LastOrDefault() != notice) notices.Add(notice);
            Info.Notices = notices;
            Persist();
        }
    }

    public void Checkpoint(bool paused)
    {
        lock (_gate)
        {
            if (_finished) return;
            _handle?.Flush(true);
            Info.State = paused ? "paused" : "recording";
            Persist();
        }
    }

    public void RecordMode(CaptureMode mode)
    {
        lock (_gate)
        {
            var modes = Info.SourceModes ?? (Info.Mode is null ? [] : [Info.Mode]);
            if (modes.LastOrDefault() != mode.RawValue()) modes.Add(mode.RawValue());
            Info.SourceModes = modes;
            Persist();
        }
    }

    private void Persist()
    {
        var json = JsonSerializer.Serialize(Info, JsonOptions);
        File.WriteAllText(System.IO.Path.Combine(Directory, "session.json"), json);
    }

    public static IReadOnlyList<RecoverableSession> RecoverableIn(string root)
    {
        var result = new List<RecoverableSession>();
        if (!System.IO.Directory.Exists(root)) return result;
        foreach (var folder in System.IO.Directory.EnumerateDirectories(root))
        {
            SessionInfo? info;
            try
            {
                var path = System.IO.Path.Combine(folder, "session.json");
                if (!File.Exists(path)) continue;
                info = JsonSerializer.Deserialize<SessionInfo>(File.ReadAllText(path), JsonOptions);
            }
            catch { continue; }
            if (info is null || info.State == "completed") continue;

            var segments = SegmentsIn(folder);
            if (segments.Count == 0) continue; // 没有音频的失败启动不算可恢复录音。
            long frames;
            try { frames = segments.Sum(p => new FileInfo(p).Length / 4); }
            catch { continue; }
            if (frames <= 0) continue;
            result.Add(new RecoverableSession { Directory = folder, Info = info, Frames = frames });
        }
        return result.OrderBy(r => r.Info.CreatedAt).ToList();
    }

    /// 分段完整性校验：文件名必须连续（000000.pcm 起），除最后一段外必须恰好 10 秒。
    private static List<string> SegmentsIn(string directory)
    {
        var segments = System.IO.Directory.Exists(directory)
            ? System.IO.Directory.EnumerateFiles(directory, "*.pcm")
                .OrderBy(p => System.IO.Path.GetFileName(p), StringComparer.Ordinal)
                .ToList()
            : [];
        for (var i = 0; i < segments.Count; i++)
        {
            var expected = string.Create(CultureInfo.InvariantCulture, $"{i:000000}.pcm");
            if (System.IO.Path.GetFileName(segments[i]) != expected)
                throw new InvalidDataException("录音缓存分段不连续。");
            var size = new FileInfo(segments[i]).Length;
            if (size > (long)SegmentFrames * 4)
                throw new InvalidDataException("录音缓存分段损坏。");
            if (i < segments.Count - 1 && size != (long)SegmentFrames * 4)
                throw new InvalidDataException("录音缓存分段不完整。");
        }
        return segments;
    }

    public static long FreeBytes(string path)
    {
        var driveRoot = System.IO.Path.GetPathRoot(Path.GetFullPath(path))!;
        foreach (var drive in DriveInfo.GetDrives())
        {
            if (string.Equals(drive.Name, driveRoot, StringComparison.OrdinalIgnoreCase))
                return drive.AvailableFreeSpace;
        }
        return 0;
    }

    /// 计算导出目标目录与不含扩展名的基础文件名。有快照时按快照（含归档层级、命名模板），
    /// 否则保持旧版行为：info.Destination 平铺 + 固定命名。
    private (string Directory, string BaseName) ExportTarget()
    {
        var date = Info.CreatedAt;
        if (Info.Storage is { } snapshot)
        {
            var directory = snapshot.Directory;
            foreach (var component in ArchiveComponents(snapshot.ArchiveDepth, date))
                directory = System.IO.Path.Combine(directory, component);
            var name = NameTemplate.Render(snapshot.NameTemplate, date, Info.Id.ToString(),
                CaptureModeExtensions.FromRaw(Info.Mode), Info.Interruption != null);
            return (directory, name);
        }
        var formatter = "yyyy-MM-dd_HH-mm-ss";
        var stamp = date.ToString(formatter, CultureInfo.InvariantCulture);
        var suffix = Info.Interruption == null ? "" : "_中断录音";
        return (Info.Destination, $"录音_{stamp}{suffix}_{Info.Id.ToString()[..6]}");
    }

    private static string[] ArchiveComponents(ArchiveDepth depth, DateTime date)
    {
        var local = TimeZoneInfo.ConvertTimeFromUtc(date.ToUniversalTime(), TimeZoneInfo.Local);
        return depth switch
        {
            ArchiveDepth.None => [],
            ArchiveDepth.Year => [local.ToString("yyyy", CultureInfo.InvariantCulture)],
            _ => [local.ToString("yyyy", CultureInfo.InvariantCulture), local.ToString("MM", CultureInfo.InvariantCulture)]
        };
    }

    /// 失败时永不删除缓存；解码并校验长度后才发布输出。
    public string Export(IAacWriter writer, Action<double>? progress = null)
    {
        if (!_finished) throw new InvalidOperationException("会话尚未结束。");
        var files = SegmentsIn(Directory);
        var frameCount = files.Sum(f => new FileInfo(f).Length) / 4;
        if (frameCount <= 0) throw new InvalidDataException("录音没有可导出的音频。");
        var (targetDirectory, baseName) = ExportTarget();
        System.IO.Directory.CreateDirectory(targetDirectory);
        var estimatedBytes = frameCount / SampleRate * 24_000 + 64L * 1024 * 1024;
        if (FreeBytes(targetDirectory) <= estimatedBytes) throw new IOException("目标磁盘空间不足。");

        var temporary = System.IO.Path.Combine(targetDirectory, "." + Info.Id + ".partial.m4a");
        if (File.Exists(temporary)) File.Delete(temporary);
        try
        {
            writer.WriteSegments(files, temporary);
            var verified = writer.FrameCountOf(temporary);
            if (Math.Abs(verified - frameCount) > 2048)
                throw new InvalidDataException($"导出校验失败：期望 {frameCount} 帧，实际 {verified} 帧。");
            var final = StorageNaming.UniquePath(targetDirectory, baseName, "m4a");
            File.Move(temporary, final);
            Info.State = "completed";
            Info.ExportedPath = final;
            Persist();
            // 只有在校验通过并持久化完成标记后才清理缓存。
            foreach (var file in files)
            {
                try { File.Delete(file); } catch { /* 清理失败不影响结果 */ }
            }
            progress?.Invoke(1.0);
            return final;
        }
        catch
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); } catch { }
            throw;
        }
    }
}

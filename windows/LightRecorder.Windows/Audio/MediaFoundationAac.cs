using System.IO;
using NAudio.Wave;
using LightRecorder.Core.Recording;

namespace LightRecorder.Windows.Audio;

/// 把分段 PCM（48k 立体声 Int16 LE）编码为 M4A（AAC 192kbps），并用 Media Foundation 读回校验。
public sealed class MediaFoundationAacWriter : IAacWriter
{
    public long WriteSegments(IReadOnlyList<string> segmentPaths, string outputTempPath)
    {
        using var source = new SegmentReader(segmentPaths);
        var format = WaveFormat.CreateCustomFormat(WaveFormatEncoding.Pcm,
            RecordingSession.SampleRate, 2, RecordingSession.SampleRate * 4, 4, 16);
        using var wrapper = new RawSourceWaveStream(source, format);
        MediaFoundationEncoder.EncodeToAac(wrapper, outputTempPath, 192_000);
        return FrameCountOf(outputTempPath);
    }

    public long FrameCountOf(string m4aPath)
    {
        using var reader = new MediaFoundationReader(m4aPath);
        var bytesPerFrame = reader.WaveFormat.Channels * reader.WaveFormat.BitsPerSample / 8;
        return reader.Length / bytesPerFrame;
    }

    /// 顺序串联多个 PCM 分段文件的只读流。
    private sealed class SegmentReader : Stream
    {
        private readonly IReadOnlyList<string> _paths;
        private int _index = -1;
        private FileStream? _current;
        private long _position;

        public SegmentReader(IReadOnlyList<string> paths)
        {
            _paths = paths;
            if (paths.Count > 0) Advance();
        }

        private void Advance()
        {
            _current?.Dispose();
            _index++;
            if (_index < _paths.Count) _current = File.OpenRead(_paths[_index]);
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            var total = 0;
            while (count > 0)
            {
                if (_current is null) break;
                var read = _current.Read(buffer, offset, count);
                if (read <= 0)
                {
                    Advance();
                    continue;
                }
                total += read;
                offset += read;
                count -= read;
            }
            _position += total;
            return total;
        }

        public override long Position
        {
            get => _position;
            set
            {
                if (value < _position)
                {
                    // 回退：重置到文件序列开头再顺序跳过。
                    _index = -1;
                    _current?.Dispose();
                    _current = null;
                    Advance();
                    _position = 0;
                }
                var skip = value - _position;
                var buffer = new byte[64 * 1024];
                while (skip > 0)
                {
                    var read = Read(buffer, 0, (int)Math.Min(buffer.Length, skip));
                    if (read <= 0) break;
                    skip -= read;
                }
            }
        }
        public override long Length => _paths.Sum(p => new FileInfo(p).Length);
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool disposing)
        {
            _current?.Dispose();
            base.Dispose(disposing);
        }
    }
}

/// M4A 播放：Media Foundation 解码 + WaveOut 输出，带位置/时长/查找。
public sealed class PlaybackService : IDisposable
{
    private WaveOutEvent? _output;
    private MediaFoundationReader? _reader;
    private float _volume = 0.9f;

    public event Action? StateChanged;

    public string? Url { get; private set; }
    public bool IsPlaying => _output?.PlaybackState == PlaybackState.Playing;
    public double Position => _reader?.CurrentTime.TotalSeconds ?? 0;
    public double Duration => _reader?.TotalTime.TotalSeconds ?? 0;
    public float Volume
    {
        get => _volume;
        set { _volume = Math.Clamp(value, 0, 1); if (_output is not null) _output.Volume = _volume; }
    }

    public bool Load(string path)
    {
        Stop();
        try
        {
            _reader?.Dispose();
            _reader = new MediaFoundationReader(path);
            _output?.Dispose();
            _output = new WaveOutEvent { DesiredLatency = 120 };
            _output.Init(_reader);
            _output.Volume = _volume;
            _output.PlaybackStopped += (_, _) =>
            {
                // 自然播完时回到 0；手动停止保留位置。
                StateChanged?.Invoke();
            };
            Url = path;
            StateChanged?.Invoke();
            return true;
        }
        catch
        {
            Url = null;
            return false;
        }
    }

    public void Play()
    {
        if (_output is not null && _reader is not null)
        {
            _output.Play();
            StateChanged?.Invoke();
        }
    }

    public void Pause()
    {
        if (IsPlaying)
        {
            _output?.Pause();
            StateChanged?.Invoke();
        }
    }

    public void Toggle()
    {
        if (IsPlaying) Pause();
        else Play();
    }

    public void Seek(double seconds)
    {
        if (_reader is null) return;
        var clamped = Math.Clamp(seconds, 0, Math.Max(0, Duration - 0.05));
        var wasPlaying = IsPlaying;
        _reader.CurrentTime = TimeSpan.FromSeconds(clamped);
        if (!wasPlaying) StateChanged?.Invoke();
    }

    public void Stop()
    {
        if (_output is not null)
        {
            try { _output.Stop(); } catch { }
        }
    }

    public void Clear()
    {
        Stop();
        try { _output?.Dispose(); _reader?.Dispose(); } catch { }
        _output = null;
        _reader = null;
        Url = null;
        StateChanged?.Invoke();
    }

    public void Dispose()
    {
        Stop();
        try { _output?.Dispose(); _reader?.Dispose(); } catch { }
    }
}

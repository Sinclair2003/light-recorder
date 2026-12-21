using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace LightRecorder.Windows.Audio;

/// 录音来源。
public enum AudioSourceKind
{
    System,
    Microphone
}

/// WASAPI 系统声环回采集：录制默认输出设备混音；跟随输出设备重启。
public sealed class SystemLoopbackCapture : IDisposable
{
    private readonly object _gate = new();
    private WasapiLoopbackCapture? _capture;
    private BufferedWaveProvider? _upstream;
    private MediaFoundationResampler? _resampler;
    private WaveToSampleProvider? _sampleReader;

    public WaveFormat OutputFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(48_000, 2);
    public event Action<Exception>? Failed;

    public void Start()
    {
        lock (_gate) { StopLocked(); StartLocked(); }
    }

    private void StartLocked()
    {
        var device = WasapiLoopbackCapture.GetDefaultLoopbackCaptureDevice();
        var capture = new WasapiLoopbackCapture(device);
        var upstream = new BufferedWaveProvider(capture.WaveFormat)
        {
            BufferDuration = TimeSpan.FromSeconds(10),
            DiscardOnBufferOverflow = true
        };
        var resampler = new MediaFoundationResampler(upstream, OutputFormat) { ResamplerQuality = 60 };
        capture.DataAvailable += (_, args) =>
        {
            if (args.BytesRecorded > 0) upstream.AddSamples(args.Buffer, 0, args.BytesRecorded);
        };
        capture.RecordingStopped += (_, args) => { if (args.Exception is not null) Failed?.Invoke(args.Exception); };
        _capture = capture;
        _upstream = upstream;
        _resampler = resampler;
        _sampleReader = new WaveToSampleProvider(resampler);
        capture.StartRecording();
    }

    /// 读取重采样后的 48k 立体声 float 帧；返回帧数（每帧 2 个 float）。
    public int Read(float[] destination, int frames)
    {
        lock (_gate)
        {
            if (_sampleReader is null) return 0;
            var samples = _sampleReader.Read(destination, 0, frames * 2);
            return samples / 2;
        }
    }

    public void Stop()
    {
        lock (_gate) StopLocked();
    }

    private void StopLocked()
    {
        try { _capture?.StopRecording(); } catch { }
        try { _capture?.Dispose(); } catch { }
        _capture = null;
        try { _resampler?.Dispose(); } catch { }
        _resampler = null;
        _upstream = null;
        _sampleReader = null;
    }

    public void Dispose() => Stop();
}

/// WASAPI 麦克风采集（共享模式）：支持指定设备，缺省用系统默认。
public sealed class MicrophoneCapture : IDisposable
{
    private readonly object _gate = new();
    private readonly MMDeviceEnumerator _enumerator = new();
    private WasapiCapture? _capture;
    private BufferedWaveProvider? _upstream;
    private MediaFoundationResampler? _resampler;
    private WaveToSampleProvider? _sampleReader;

    public WaveFormat OutputFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(48_000, 2);
    public event Action<Exception>? Failed;

    public string DeviceId { get; private set; } = "";
    public string DeviceName { get; private set; } = "";

    /// 枚举可用麦克风；内置设备排前。
    public List<(string Id, string Name, bool IsBuiltIn)> Devices()
    {
        var list = new List<(string Id, string Name, bool IsBuiltIn)>();
        foreach (var device in _enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active))
        {
            using var _ = device;
            var friendly = device.FriendlyName ?? "";
            var isBuiltIn = friendly.Contains("麦克风阵列", StringComparison.OrdinalIgnoreCase) ||
                            friendly.Contains("Microphone Array", StringComparison.OrdinalIgnoreCase) ||
                            friendly.Contains("内置", StringComparison.Ordinal) ||
                            friendly.Contains("Built-in", StringComparison.OrdinalIgnoreCase);
            list.Add((device.ID, friendly, isBuiltIn));
        }
        return list.OrderBy(d => d.IsBuiltIn ? 0 : 1).ToList();
    }

    public void Start(string? preferredId)
    {
        MMDevice device;
        try { device = preferredId is not null ? _enumerator.GetDevice(preferredId) : _enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications); }
        catch
        {
            try { device = _enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console); }
            catch { return; } // 没有可用麦克风；上层按等待重连处理。
        }
        DeviceId = device.ID;
        DeviceName = device.FriendlyName ?? "";

        var capture = new WasapiCapture(device, true, 40);
        var upstream = new BufferedWaveProvider(capture.WaveFormat)
        {
            BufferDuration = TimeSpan.FromSeconds(10),
            DiscardOnBufferOverflow = true
        };

        capture.DataAvailable += (_, args) =>
        {
            if (args.BytesRecorded > 0) upstream.AddSamples(args.Buffer, 0, args.BytesRecorded);
        };
        capture.RecordingStopped += (_, args) => { if (args.Exception is not null) Failed?.Invoke(args.Exception); };
        lock (_gate)
        {
            StopLocked();
            _upstream = upstream;
            _resampler = new MediaFoundationResampler(upstream, OutputFormat) { ResamplerQuality = 60 };
            _sampleReader = new WaveToSampleProvider(_resampler);
            _capture = capture;
        }
        capture.StartRecording();
    }

    public int Read(float[] destination, int frames)
    {
        lock (_gate)
        {
            if (_sampleReader is null) return 0;
            var samples = _sampleReader.Read(destination, 0, frames * 2);
            return samples / 2;
        }
    }

    private void StopLocked()
    {
        try { _capture?.StopRecording(); } catch { }
        try { _capture?.Dispose(); } catch { }
        _capture = null;
        try { _resampler?.Dispose(); } catch { }
        _resampler = null;
        _upstream = null;
        _sampleReader = null;
    }

    public void Stop() { lock (_gate) StopLocked(); }
    public void Dispose() { Stop(); _enumerator.Dispose(); }
}

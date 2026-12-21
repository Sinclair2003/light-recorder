using System.IO;
using System.Net.Http;
using System.Security.Cryptography;

namespace LightRecorder.Windows.Services;

/// 转写运行环境（Windows）：Python 3.11 嵌入版 + FunASR 依赖 + 中文模型（ASR/VAD/标点）。
/// 首次使用按需下载，完成后可完全断网转写。
public sealed class EngineInstaller
{
    public const string Version = "v0.7.0-win";

    public sealed record Asset(string File, string Sha256, string Label, string Destination);

    /// 发布资产清单。runtime.zip（Python+依赖）与 vad.zip 需要先用
    /// scripts/prepare-windows-engine.py 打包上传到 GitHub Releases；asr/punc 复用既有资产。
    public static readonly Asset[] Assets =
    [
        new("runtime.zip", "299c0c03bcc92dbb74571cf32955f10fef71da054b846d513cb808b651d2c9f2", "转写运行环境（Windows）", ""),
        new("vad.zip", "cfb7420518e0a47e26693f863aa1fcab37cd40d24b4bd77bf99ad42569403205", "语音活动检测模型", @"FunASREngine\.cache\modelscope\models"),
        new("asr.zip", "cf43ece6ef8f3f7573290f4441cb0bd71692c2a6a209f20f762d1a6de46e2a4f", "语音识别模型", @"FunASREngine\.cache\modelscope\models"),
        new("punc.zip", "b84b87feca6768c994c92c9bf2ee8e509027418b766b23d696c695000ad0568b", "标点模型", @"FunASREngine\.cache\modelscope\models")
    ];

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromHours(2) };

    public static string Root => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "LightRecorder", "Engines", Version, "FunASREngine");

    public static string DefaultBaseUrl =>
        "https://github.com/Sinclair2003/light-recorder/releases/download/";

    /// 本地环境是否完整：python.exe + 三个模型（asr/vad/punc）。
    public static bool EngineIsValid(string root)
    {
        if (string.IsNullOrWhiteSpace(root) || !Directory.Exists(root)) return false;
        var python = Path.Combine(root, "python", "python3.11", "python.exe");
        if (!File.Exists(python)) return false;
        foreach (var model in new[]
                 {
                     "iic--speech_seaco_paraformer_large_asr_nat-zh-cn-16k-common-vocab8404-pytorch",
                     "iic--speech_fsmn_vad_zh-cn-16k-common-pytorch",
                     "iic--punc_ct-transformer_cn-en-common-vocab471067-large"
                 })
        {
            var snapshot = Path.Combine(root, ".cache", "modelscope", "models", model, "snapshots", "master");
            if (!File.Exists(Path.Combine(snapshot, "model.pt")) ||
                !File.Exists(Path.Combine(snapshot, "config.yaml")))
                return false;
        }
        return true;
    }

    public Task<string> InstallAsync(string? baseUrl, Action<string> progress,
        Func<bool> shouldCancel, CancellationToken cancellation) =>
        InstallIntoAsync(Root, Http, Assets, baseUrl, progress, shouldCancel, cancellation);

    internal static async Task<string> InstallIntoAsync(string root, HttpClient client, Asset[] assets,
        string? baseUrl, Action<string> progress, Func<bool> shouldCancel, CancellationToken cancellation)
    {
        var parent = Directory.GetParent(Directory.GetParent(root)!.FullName)!.FullName;
        Directory.CreateDirectory(parent);
        var stage = Path.Combine(parent, $".download-{Guid.NewGuid():N}");
        Directory.CreateDirectory(stage);
        try
        {
            for (var index = 0; index < assets.Length; index++)
            {
                cancellation.ThrowIfCancellationRequested();
                if (shouldCancel()) throw new OperationCanceledException();
                var asset = assets[index];
                progress($"正在下载{asset.Label}（{index + 1}/{assets.Length}）");
                var tag = asset.File is "asr.zip" or "punc.zip" ? "v0.6.1" : Version;
                var url = (baseUrl ?? DefaultBaseUrl).TrimEnd('/') + "/" + tag + "/" + asset.File;
                using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellation);
                response.EnsureSuccessStatusCode();
                var archive = Path.Combine(stage, asset.File);
                await using (var file = File.Create(archive))
                    await response.Content.CopyToAsync(file, cancellation);

                progress($"正在校验{asset.Label}…");
                if (await Sha256Async(archive) != asset.Sha256)
                    throw new InvalidDataException($"{asset.Label}校验失败，请重试。");

                progress($"正在安装{asset.Label}…");
                System.IO.Compression.ZipFile.ExtractToDirectory(archive, Path.Combine(stage, asset.Destination.Replace('\\', Path.DirectorySeparatorChar)), true);
                File.Delete(archive);
            }
            var stagedRoot = Path.Combine(stage, "FunASREngine");
            if (!EngineIsValid(stagedRoot)) throw new InvalidDataException("转写环境不完整，请重试。");
            var versionDirectory = Directory.GetParent(root)!.FullName;
            if (Directory.Exists(versionDirectory))
                throw new InvalidOperationException("已存在转写环境，请检查后重试。");
            Directory.Move(stage, versionDirectory);
            return root;
        }
        finally
        {
            try { Directory.Delete(stage, true); } catch { }
        }
    }

    private static async Task<string> Sha256Async(string path)
    {
        await using var stream = File.OpenRead(path);
        using var sha = SHA256.Create();
        var hash = await sha.ComputeHashAsync(stream);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }
}

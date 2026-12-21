using System.IO.Compression;
using System.Security.Cryptography;
using LightRecorder.Windows.Services;
using Xunit;

namespace LightRecorder.Core.Tests;

public class EngineInstallerTests
{
    private sealed class Files(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            var key = request.RequestUri!.AbsolutePath;
            return Task.FromResult(new HttpResponseMessage { Content = new ByteArrayContent(files[key]) });
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task FreshInstallVerifiesBeforePublishing(bool corrupt)
    {
        var parent = Directory.CreateTempSubdirectory();
        try
        {
            var root = Path.Combine(parent.FullName, "v0.7.0-win", "FunASREngine");
            var files = new Dictionary<string, byte[]>();
            var assets = EngineInstaller.Assets.Select(asset =>
            {
                Assert.Matches("^[a-f0-9]{64}$", asset.Sha256);
                var model = asset.File switch
                {
                    "vad.zip" => "iic--speech_fsmn_vad_zh-cn-16k-common-pytorch",
                    "asr.zip" => "iic--speech_seaco_paraformer_large_asr_nat-zh-cn-16k-common-vocab8404-pytorch",
                    "punc.zip" => "iic--punc_ct-transformer_cn-en-common-vocab471067-large",
                    _ => null
                };
                using var bytes = new MemoryStream();
                using (var zip = new ZipArchive(bytes, ZipArchiveMode.Create, true))
                {
                    if (model is null) zip.CreateEntry("FunASREngine/python/python3.11/python.exe");
                    else foreach (var file in new[] { "model.pt", "config.yaml" })
                        zip.CreateEntry($"{model}/snapshots/master/{file}");
                }
                var tag = asset.File is "runtime.zip" or "vad.zip" ? "v0.7.0-win" : "v0.6.1";
                var data = bytes.ToArray();
                var sha = Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
                if (corrupt && asset.File == "punc.zip") data[^1] ^= 1;
                files.Add($"/{tag}/{asset.File}", data);
                return asset with { Sha256 = sha };
            }).ToArray();
            using var http = new HttpClient(new Files(files));
            var install = EngineInstaller.InstallIntoAsync(root, http, assets, "https://fixture.invalid/",
                _ => { }, () => false, CancellationToken.None);
            if (corrupt)
            {
                await Assert.ThrowsAsync<InvalidDataException>(() => install);
                Assert.Empty(parent.GetFileSystemInfos());
            }
            else
            {
                Assert.Equal(root, await install);
                Assert.True(EngineInstaller.EngineIsValid(root));
            }
        }
        finally { parent.Delete(true); }
    }
}

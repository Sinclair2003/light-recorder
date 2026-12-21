using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using LightRecorder.Core.Recording;

namespace LightRecorder.Windows;

/// Windows 平台钩子注册：回收站（Shell）、M4A 时长探测（Media Foundation）。
public static class PlatformSetup
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 1)]
    private struct ShFileOpStruct
    {
        public IntPtr hwnd;
        public uint wFunc;
        [MarshalAs(UnmanagedType.LPWStr)] public string pFrom;
        public IntPtr pTo;
        public ushort fFlags;
        public bool fAnyOperationsAborted;
        public IntPtr hNameMappings;
        [MarshalAs(UnmanagedType.LPWStr)] public string lpszProgressTitle;
    }

    private const uint FoDelete = 3;
    private const ushort FofAllowUndo = 0x40;
    private const ushort FofNoConfirmation = 0x10;
    private const ushort FofSilent = 0x4;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHFileOperation(ref ShFileOpStruct operation);

    private static readonly string[] AudioExtensions = { ".m4a", ".wav", ".mp3", ".aif", ".aiff", ".caf" };

    public static void Register()
    {
        // 删除进回收站（与 Mac trashItem 行为一致），仅接受音频文件。
        PlatformTrash.MoveToTrash = url =>
        {
            var extension = Path.GetExtension(url).ToLowerInvariant();
            if (!AudioExtensions.Contains(extension) || !File.Exists(url))
                throw new FileNotFoundException("仅支持删除音频文件。", url);
            var operation = new ShFileOpStruct
            {
                wFunc = FoDelete,
                pFrom = url + "\0\0",
                fFlags = FofAllowUndo | FofNoConfirmation | FofSilent
            };
            if (SHFileOperation(ref operation) != 0 || operation.fAnyOperationsAborted)
                throw new IOException("无法移入回收站。");
        };

        // 时长探测：Media Foundation 读 M4A/WAV 时长。
        RecordingLibrary.DurationProbe = url =>
        {
            try
            {
                using var reader = new NAudio.Wave.MediaFoundationReader(url);
                return reader.TotalTime.TotalSeconds;
            }
            catch
            {
                return null;
            }
        };
    }
}

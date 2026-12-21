namespace LightRecorder.Core;

public static class Extensions
{
    public static IEnumerable<(int Index, T Item)> Enumerate<T>(this IEnumerable<T> source)
    {
        var index = 0;
        foreach (var item in source)
        {
            yield return (index, item);
            index++;
        }
    }
}

/// 各平台默认路径约定。
public static class DefaultPaths
{
    public static string AppDataRoot()
    {
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        return Path.Combine(appData, "LightRecorder");
    }

    public static string SettingsPath => Path.Combine(AppDataRoot(), "Settings.json");
    public static string SessionsRoot => Path.Combine(AppDataRoot(), "Sessions");
    public static string TranscriptionsRoot => Path.Combine(AppDataRoot(), "Transcriptions");
    public static string ReviewsRoot => Path.Combine(AppDataRoot(), "Reviews");

    public static string DefaultRecordingDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyMusic), "轻录");

    public static string DefaultExportDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory));

    public static string DefaultScreenshotsRoot =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "轻录截图");

    public static string EnginesRoot => Path.Combine(AppDataRoot(), "Engines");
}

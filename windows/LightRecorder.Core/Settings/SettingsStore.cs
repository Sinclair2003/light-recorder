namespace LightRecorder.Core.Settings;

/// 配置中心：加载/持久化 AppSettings，并负责从旧版配置一次性迁移。
/// 线程模型：所有可变方法都在 UI 线程调用（与 Swift @MainActor 同构）。
public sealed class SettingsStore
{
    public AppSettings Settings { get; private set; }
    public string FilePath { get; }
    private readonly IDefaultsReader? _legacyDefaults;

    public event Action? SettingsChanged;

    public SettingsStore(string? filePath = null, IDefaultsReader? legacyDefaults = null)
    {
        FilePath = filePath ?? DefaultPaths.SettingsPath;
        _legacyDefaults = legacyDefaults;
        Settings = SettingsFile.Load(FilePath)
                   ?? AppSettingsMigration.Migrate(
                       legacyDefaults ?? new EmptyDefaults(),
                       DefaultPaths.DefaultRecordingDirectory,
                       DefaultPaths.DefaultExportDirectory);
        if (!File.Exists(FilePath)) Persist();
    }

    public void Update(Action<AppSettings> change)
    {
        change(Settings);
        Persist();
        SettingsChanged?.Invoke();
    }

    public void Reload()
    {
        var loaded = SettingsFile.Load(FilePath);
        if (loaded is not null)
        {
            Settings = loaded;
            SettingsChanged?.Invoke();
        }
    }

    /// 取出并清除「仅下次」覆盖。录音开始时调用。
    public NextSessionOverride? ConsumeOverride()
    {
        if (Settings.NextSessionOverride is not { } over || over.IsEmpty) return null;
        var pending = Settings.NextSessionOverride;
        Update(s => s.NextSessionOverride = null);
        return pending;
    }

    public void SetOverride(Action<NextSessionOverride> change)
    {
        Update(s =>
        {
            var over = s.NextSessionOverride ?? new NextSessionOverride();
            change(over);
            s.NextSessionOverride = over.IsEmpty ? null : over;
        });
    }

    public void Persist()
    {
        SettingsFile.Save(Settings, FilePath);
    }

    private sealed class EmptyDefaults : IDefaultsReader
    {
        public string? String(string key) => null;
        public object? Object(string key) => null;
    }
}

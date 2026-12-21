import Combine
import Foundation
import RecorderCore

/// 全局配置中心：加载/持久化 AppSettings，并负责从旧版 UserDefaults 一次性迁移。
/// 首次加载后旧键不再被读取；「仅下次」覆盖在确认录音启动后清除。
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published private(set) var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            persist()
        }
    }
    let fileURL: URL

    nonisolated static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LightRecorder/Settings.json")
    }
    nonisolated static var defaultRecordingDirectory: String {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return music.appendingPathComponent("轻录", isDirectory: true).path
    }
    nonisolated static var defaultExportDirectory: String {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return desktop.path
    }

    init(fileURL: URL? = nil, defaults: DefaultsReading = UserDefaults.standard) {
        let resolvedURL = fileURL ?? SettingsStore.defaultFileURL
        self.fileURL = resolvedURL
        if let loaded = SettingsFile.load(url: resolvedURL) {
            settings = loaded
        } else {
            settings = AppSettings.migrated(from: defaults,
                                            defaultRecordingDirectory: Self.defaultRecordingDirectory,
                                            defaultExportDirectory: Self.defaultExportDirectory)
            persist()
        }
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        settings = next
    }

    func setOverride(_ change: (inout NextSessionOverride) -> Void) {
        update {
            var override = $0.nextSessionOverride ?? NextSessionOverride()
            change(&override)
            $0.nextSessionOverride = override.isEmpty ? nil : override
        }
    }

    private func persist() {
        do { try SettingsFile.save(settings, to: fileURL) }
        catch { /* 配置写失败不阻断录音；下次修改会再尝试写入 */ }
    }
}

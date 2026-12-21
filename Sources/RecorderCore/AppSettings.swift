import Foundation

/// 录音文件的归档层级：平铺、按年、按年-月。
public enum ArchiveDepth: String, Codable, Sendable, CaseIterable, Identifiable {
    case none, year, yearMonth
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: return "不分层"
        case .year: return "按年分层"
        case .yearMonth: return "按年-月分层"
        }
    }
}

/// 素材导出时截图的处理方式：复制副本（保留应用内截图会话）或移动原图。
public enum ScreenshotExportAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case copy, move
    public var id: String { rawValue }
    public var title: String { self == .copy ? "复制副本" : "移动原图" }
}

public struct RecordingSettings: Codable, Sendable, Equatable {
    /// 录音导出根目录（绝对路径）。
    public var directory: String
    public var archiveDepth: ArchiveDepth
    public var nameTemplate: String
    public init(directory: String, archiveDepth: ArchiveDepth = .none, nameTemplate: String = NameTemplate.defaultRecording) {
        self.directory = directory
        self.archiveDepth = archiveDepth
        self.nameTemplate = nameTemplate
    }
}

public struct MaterialsSettings: Codable, Sendable, Equatable {
    /// 录音正常结束后是否自动转写并导出文本和已有截图。
    public var autoGenerate: Bool
    /// 素材导出目录（绝对路径），默认桌面。
    public var exportDirectory: String
    public var transcriptNameTemplate: String
    public var screenshotNameTemplate: String
    public var screenshotAction: ScreenshotExportAction
    public init(autoGenerate: Bool = true,
                exportDirectory: String,
                transcriptNameTemplate: String = NameTemplate.defaultTranscript,
                screenshotNameTemplate: String = NameTemplate.defaultScreenshot,
                screenshotAction: ScreenshotExportAction = .copy) {
        self.autoGenerate = autoGenerate
        self.exportDirectory = exportDirectory
        self.transcriptNameTemplate = transcriptNameTemplate
        self.screenshotNameTemplate = screenshotNameTemplate
        self.screenshotAction = screenshotAction
    }
}

public struct TranscriptionSettings: Codable, Sendable, Equatable {
    /// 转写结果存储目录；nil 表示使用应用默认位置。
    public var storageDirectory: String?
    public init(storageDirectory: String? = nil) { self.storageDirectory = storageDirectory }
}

public struct ScreenshotStorageSettings: Codable, Sendable, Equatable {
    /// 截图会话存储目录；nil 表示使用应用默认位置（~/Pictures/轻录截图）。
    public var storageDirectory: String?
    public init(storageDirectory: String? = nil) { self.storageDirectory = storageDirectory }
}

/// 下一次录音的一次性覆盖（仅下次）：先写入会话快照，启动成功后才清除。
public struct NextSessionOverride: Codable, Sendable, Equatable {
    public var directory: String?
    public var autoGenerate: Bool?
    public init(directory: String? = nil, autoGenerate: Bool? = nil) {
        self.directory = directory
        self.autoGenerate = autoGenerate
    }
    public var isEmpty: Bool { directory == nil && autoGenerate == nil }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var recording: RecordingSettings
    public var materials: MaterialsSettings
    public var transcription: TranscriptionSettings
    public var screenshots: ScreenshotStorageSettings
    public var nextSessionOverride: NextSessionOverride?

    public init(schemaVersion: Int = AppSettings.currentSchemaVersion,
                recording: RecordingSettings,
                materials: MaterialsSettings,
                transcription: TranscriptionSettings = TranscriptionSettings(),
                screenshots: ScreenshotStorageSettings = ScreenshotStorageSettings(),
                nextSessionOverride: NextSessionOverride? = nil) {
        self.schemaVersion = schemaVersion
        self.recording = recording
        self.materials = materials
        self.transcription = transcription
        self.screenshots = screenshots
        self.nextSessionOverride = nextSessionOverride
    }

    public func plannedStorage() -> StorageSnapshot {
        StorageSnapshot(directory: nextSessionOverride?.directory ?? recording.directory,
                        archiveDepth: recording.archiveDepth, nameTemplate: recording.nameTemplate,
                        materialsAutoGenerate: nextSessionOverride?.autoGenerate ?? materials.autoGenerate,
                        materials: materials, transcription: transcription)
    }

    /// 启动设备期间若用户另设下一次配置，保留新的选择。
    public mutating func recordingDidStart(using pending: NextSessionOverride?) {
        if let pending, nextSessionOverride == pending { nextSessionOverride = nil }
    }

    public func shouldGenerate(storage: StorageSnapshot?, normalFinish: Bool) -> Bool {
        normalFinish && (storage?.materialsAutoGenerate ?? materials.autoGenerate)
    }

    /// 默认值复现既有硬编码行为：录音命名、桌面导出、复制副本、自动转写开启。
    public static func defaults(recordingDirectory: String, exportDirectory: String) -> AppSettings {
        AppSettings(recording: RecordingSettings(directory: recordingDirectory),
                    materials: MaterialsSettings(exportDirectory: exportDirectory))
    }

    /// 从旧版 UserDefaults 迁移：只读取历史键，缺省值与默认行为一致，旧用户无感知。
    public static func migrated(from defaults: DefaultsReading,
                                defaultRecordingDirectory: String,
                                defaultExportDirectory: String) -> AppSettings {
        let recordingDirectory = defaults.string(forKey: "destination") ?? defaultRecordingDirectory
        let autoGenerate = (defaults.object(forKey: "autoGenerateMeetingMaterials") as? Bool) ?? true
        var settings = AppSettings.defaults(recordingDirectory: defaultRecordingDirectory, exportDirectory: defaultExportDirectory)
        settings.recording.directory = recordingDirectory
        settings.materials.autoGenerate = autoGenerate
        return settings
    }
}

/// 供迁移读取旧配置的最小接口；UserDefaults 已实现，测试可注入桩。
public protocol DefaultsReading {
    func string(forKey key: String) -> String?
    func object(forKey key: String) -> Any?
}
extension UserDefaults: DefaultsReading {}

/// 配置文件的读写。损坏或缺失时返回 nil，由调用方走迁移路径。
public enum SettingsFile {
    public static func load(url: URL) -> AppSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return nil }
        return settings.schemaVersion <= AppSettings.currentSchemaVersion ? settings : nil
    }

    public static func save(_ settings: AppSettings, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}

/// 命名模板：把变量渲染成文件名。未知变量原样保留，方便在预览中看到笔误。
/// 渲染结果会替换文件系统保留字符；为空时回退默认模板。
public enum NameTemplate {
    public static let defaultRecording = "录音_{日期时间}{中断}_{uuid}"
    public static let defaultTranscript = "转写_{日期时间}"
    public static let defaultScreenshot = "截图_{日期时间}_{序号}"
    public static let variables = ["{日期时间}", "{日期}", "{时间}", "{年}", "{月}", "{日}", "{时}", "{分}", "{秒}", "{uuid}", "{来源}", "{中断}", "{序号}"]

    public static func render(_ template: String,
                              date: Date,
                              uuid: String = "",
                              mode: CaptureMode? = nil,
                              interrupted: Bool = false,
                              index: Int? = nil) -> String {
        let rendered = replaceVariables(template, date: date, uuid: uuid, mode: mode, interrupted: interrupted, index: index)
        let sanitized = sanitize(rendered)
        return sanitized.isEmpty ? sanitize(replaceVariables(defaultRecording, date: date, uuid: uuid, mode: mode, interrupted: interrupted, index: index)) : sanitized
    }

    private static func replaceVariables(_ template: String, date: Date, uuid: String, mode: CaptureMode?, interrupted: Bool, index: Int?) -> String {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int, _ width: Int = 2) -> String { String(format: "%0\(width)d", value) }
        var result = template
        let pairs: [(String, String)] = [
            ("{日期时间}", posix("yyyy-MM-dd_HH-mm-ss", date)),
            ("{日期}", posix("yyyy-MM-dd", date)),
            ("{时间}", posix("HH-mm-ss", date)),
            ("{年}", String(components.year ?? 0)),
            ("{月}", pad(components.month ?? 0)),
            ("{日}", pad(components.day ?? 0)),
            ("{时}", pad(components.hour ?? 0)),
            ("{分}", pad(components.minute ?? 0)),
            ("{秒}", pad(components.second ?? 0)),
            ("{uuid}", String(uuid.prefix(6))),
            ("{来源}", mode?.title ?? ""),
            ("{中断}", interrupted ? "_中断录音" : ""),
            ("{序号}", index.map { String(format: "%03d", $0) } ?? "")
        ]
        for (token, value) in pairs { result = result.replacingOccurrences(of: token, with: value) }
        return result
    }

    private static func posix(_ format: String, _ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// 替换两个平台文件系统都不允许的字符，保证跨平台可迁移。
    private static func sanitize(_ name: String) -> String {
        String(name.map { character in
            "\\/:*?\"<>|".contains(character) || character.asciiValue.map { $0 < 32 } == true ? "_" : character
        })
    }
}

/// 目录内唯一文件名：重名时追加 _2、_3（保持既有素材导出的命名习惯）。
public enum StorageNaming {
    public static func uniqueURL(in directory: URL, baseName: String, pathExtension ext: String) -> URL {
        let fm = FileManager.default
        var url = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
        var index = 2
        while fm.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(baseName)_\(index)").appendingPathExtension(ext)
            index += 1
        }
        return url
    }
}

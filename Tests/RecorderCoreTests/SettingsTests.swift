import AVFoundation
import Foundation
import RecorderCore

private final class DefaultsStub: DefaultsReading {
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func object(forKey key: String) -> Any? { values[key] }
}

final class SettingsTests: CheckSuite {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testMaterialsQueue() throws {
        var config = AppSettings.defaults(recordingDirectory: "/audio", exportDirectory: "/export")
        var queue = MaterialsQueue()
        for i in 1...3 {
            config.materials.exportDirectory = "/out/\(i)"
            config.transcription.storageDirectory = "/text/\(i)"
            let data = try JSONEncoder().encode(config.plannedStorage())
            let snapshot = try JSONDecoder().decode(StorageSnapshot.self, from: data)
            let job = MaterialsJob(audio: URL(fileURLWithPath: "/audio/\(i).m4a"), folders: ["/shots/\(i)"],
                                   meetingStart: Date(timeIntervalSince1970: Double(i)), snapshot: snapshot)
            expectEqual(queue.enqueue(job), i == 1)
        }
        for i in 1...3 {
            expectEqual(queue.waiting, 3 - i)
            expectEqual(queue.current?.audio.lastPathComponent, "\(i).m4a")
            expectEqual(queue.current?.folders, ["/shots/\(i)"])
            expectEqual(queue.current?.materials.exportDirectory, "/out/\(i)")
            expectEqual(queue.current?.transcription.storageDirectory, "/text/\(i)")
            expectEqual(queue.current?.meetingStart, Date(timeIntervalSince1970: Double(i)))
            queue.finishCurrent()
        }
        expectNil(queue.current)
    }

    func testOneShotStart() throws {
        var config = AppSettings.defaults(recordingDirectory: "/regular", exportDirectory: "/export")
        let file = try temporary().appendingPathComponent("occupied")
        let pending = NextSessionOverride(directory: file.path, autoGenerate: false)
        config.nextSessionOverride = pending
        let snapshot = config.plannedStorage()
        expectEqual(snapshot.directory, file.path)
        // 目录创建失败，不进入 recording。再次启动仍用相同配置。
        try Data().write(to: file)
        expectThrows(try FileManager.default.createDirectory(at: URL(fileURLWithPath: snapshot.directory), withIntermediateDirectories: true))
        expectEqual(config.plannedStorage().directory, file.path)
        expectEqual(config.nextSessionOverride, pending)
        config.recordingDidStart(using: pending)
        expectNil(config.nextSessionOverride)
        expectEqual(config.plannedStorage().directory, "/regular")
        config.nextSessionOverride = NextSessionOverride(autoGenerate: true)
        config.recordingDidStart(using: pending)
        expectEqual(config.nextSessionOverride?.autoGenerate, true)
    }

    func testAutomaticTranscript() {
        var config = AppSettings.defaults(recordingDirectory: "/regular", exportDirectory: "/export")
        config.materials.autoGenerate = false
        config.nextSessionOverride = NextSessionOverride(autoGenerate: true)
        let enabled = config.plannedStorage()
        config.recordingDidStart(using: config.nextSessionOverride)
        expectTrue(config.shouldGenerate(storage: enabled, normalFinish: true))
        expectFalse(config.shouldGenerate(storage: enabled, normalFinish: false))
        let disabled = config.plannedStorage()
        config.materials.autoGenerate = true
        expectFalse(config.shouldGenerate(storage: disabled, normalFinish: true))
        expectTrue(config.shouldGenerate(storage: nil, normalFinish: true))
    }

    private func fixedDate() -> Date {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 17
        components.hour = 15; components.minute = 30; components.second = 7
        return Calendar.current.date(from: components)!
    }

    private func writeSine(_ session: RecordingSession, seconds: Int) throws {
        let block = (0..<4800).flatMap { index -> [Float] in
            let amplitude = Float(sin(Double(index) * 2 * .pi * 440 / 48000) * 0.25)
            return [amplitude, amplitude]
        }
        for _ in 0..<(seconds * 10) { try session.write(block) }
    }

    func testTemplateRendering() throws {
        let date = fixedDate()
        // 默认模板与旧版固定命名完全一致（无中断时）。
        expectEqual(NameTemplate.render(NameTemplate.defaultRecording, date: date, uuid: "A1B2C3D4", mode: .both),
                    "录音_2026-12-17_15-30-07_A1B2C3")
        // 中断时自动带后缀，与旧版一致。
        expectEqual(NameTemplate.render(NameTemplate.defaultRecording, date: date, uuid: "A1B2C3D4", mode: .both, interrupted: true),
                    "录音_2026-12-17_15-30-07_中断录音_A1B2C3")
        // 单独的日期/时间与分量变量。
        expectEqual(NameTemplate.render("{日期} {时间} {年} {月} {日} {时} {分} {秒}", date: date),
                    "2026-12-17 15-30-07 2026 12 17 15 30 07")
        // 来源与序号变量。
        expectEqual(NameTemplate.render("{来源}_{序号}", date: date, mode: .microphone, index: 12), "仅麦克风_012")
        // 变量全部为空时回退默认模板，避免产生空文件名。
        expectTrue(NameTemplate.render("{来源}", date: date).hasPrefix("录音_"))
        // 未知变量原样保留，方便在预览里看到笔误。
        expectEqual(NameTemplate.render("会议{占位}", date: date), "会议{占位}")
        // 文件系统保留字符被替换；空结果回退默认模板。
        expectEqual(NameTemplate.render("a/b:c", date: date), "a_b_c")
        expectTrue(NameTemplate.render("{uuid}", date: date, uuid: "").hasPrefix("录音_"))
    }

    func testMigrationAndFileRoundtrip() throws {
        let root = try temporary()
        let file = root.appendingPathComponent("Settings.json")

        // 空旧配置 → 全部默认值，行为与旧版硬编码一致。
        let fresh = AppSettings.migrated(from: DefaultsStub(), defaultRecordingDirectory: "/tmp/rec", defaultExportDirectory: "/tmp/out")
        expectEqual(fresh.recording.directory, "/tmp/rec")
        expectEqual(fresh.recording.archiveDepth, .none)
        expectEqual(fresh.recording.nameTemplate, NameTemplate.defaultRecording)
        expectTrue(fresh.materials.autoGenerate)
        expectEqual(fresh.materials.exportDirectory, "/tmp/out")
        expectEqual(fresh.materials.screenshotAction, .copy)
        expectNil(fresh.transcription.storageDirectory)
        expectNil(fresh.screenshots.storageDirectory)

        // 旧 UserDefaults 键读入：保存目录与自动转写开关。
        let stub = DefaultsStub()
        stub.values["destination"] = "/Users/Example/Music/旧目录"
        stub.values["autoGenerateMeetingMaterials"] = false
        let migrated = AppSettings.migrated(from: stub, defaultRecordingDirectory: "/tmp/rec", defaultExportDirectory: "/tmp/out")
        expectEqual(migrated.recording.directory, "/Users/Example/Music/旧目录")
        expectFalse(migrated.materials.autoGenerate)

        // 文件读写往返保持一致。
        var changed = migrated
        changed.recording.archiveDepth = .yearMonth
        changed.recording.nameTemplate = "会议_{日期}_{时}{分}{秒}"
        changed.transcription.storageDirectory = "/tmp/transcripts"
        changed.nextSessionOverride = NextSessionOverride(directory: "/tmp/once", autoGenerate: false)
        try SettingsFile.save(changed, to: file)
        let loaded = try requireValue(SettingsFile.load(url: file))
        expectEqual(loaded, changed)

        // 损坏内容和更高版本拒绝加载（走迁移路径）。
        try Data("not json".utf8).write(to: file)
        expectNil(SettingsFile.load(url: file))
        var future = loaded
        future.schemaVersion = AppSettings.currentSchemaVersion + 1
        try SettingsFile.save(future, to: file)
        expectNil(SettingsFile.load(url: file))

        // 旧 session.json 不含 storage 字段时仍可解码，storage 为 nil。
        let legacyJSON = """
        {"id":"6B81C5D2-0000-0000-0000-000000000001","createdAt":"2026-10-27T14:01:35Z","destination":"/tmp/rec","state":"completed"}
        """
        let legacyFile = root.appendingPathComponent("legacy-session.json")
        try Data(legacyJSON.utf8).write(to: legacyFile)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let info = try requireValue(try? decoder.decode(SessionInfo.self, from: Data(contentsOf: legacyFile)))
        expectNil(info.storage)
    }

    func testSnapshotExportAndArchive() throws {
        let root = try temporary()
        let output = root.appendingPathComponent("导出", isDirectory: true)
        let date = fixedDate()
        let snapshot = StorageSnapshot(directory: output.path, archiveDepth: .yearMonth,
                                       nameTemplate: "会议_{日期}_{时}{分}{秒}", materialsAutoGenerate: false)
        let session = try RecordingSession(root: root, destination: output, now: date, mode: .both, storage: snapshot)
        try writeSine(session, seconds: 2)
        try session.finish()
        let url = try session.export()
        // 按 createdAt 归档到 年/月 子目录，名称来自模板。
        expectEqual(url.deletingLastPathComponent().lastPathComponent, "12")
        expectEqual(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "2026")
        expectEqual(url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "导出")
        expectEqual(url.lastPathComponent, "会议_2026-12-17_153007.m4a")
        expectTrue(FileManager.default.fileExists(atPath: url.path))

        // 重名时自动追加 _2，不覆盖已有文件（同一归档目录下同名）。
        let second = try RecordingSession(root: root, destination: output, now: date, mode: .both,
                                          storage: StorageSnapshot(directory: output.path, archiveDepth: .yearMonth,
                                                                    nameTemplate: "会议_{日期}_{时}{分}{秒}", materialsAutoGenerate: false))
        try writeSine(second, seconds: 1)
        try second.finish()
        let url2 = try second.export()
        expectEqual(url2.deletingLastPathComponent(), url.deletingLastPathComponent())
        expectEqual(url2.lastPathComponent, "会议_2026-12-17_153007_2.m4a")

        // 中断会话渲染 {中断} 变量。
        let third = try RecordingSession(root: root, destination: output, now: date, mode: .microphone,
                                          storage: StorageSnapshot(directory: output.path, archiveDepth: .none,
                                                                   nameTemplate: "{来源}_{日期时间}{中断}", materialsAutoGenerate: true))
        try writeSine(third, seconds: 1)
        try third.finish(interruption: "测试中断")
        let url3 = try third.export()
        expectEqual(url3.lastPathComponent, "仅麦克风_2026-12-17_15-30-07_中断录音.m4a")
    }

    func testSnapshotRecoveryKeepsRecordingTimeConfig() throws {
        let root = try temporary()
        let snapshotDirectory = root.appendingPathComponent("快照目录", isDirectory: true)
        let date = fixedDate()
        let snapshot = StorageSnapshot(directory: snapshotDirectory.path, archiveDepth: .year,
                                       nameTemplate: "恢复_{日期}_{uuid}{中断}", materialsAutoGenerate: true)
        var original: RecordingSession? = try RecordingSession(root: root, destination: root, now: date, mode: .both, storage: snapshot)
        try writeSine(original!, seconds: 3)
        // 模拟崩溃：不调用 finish，直接释放。
        original = nil
        let candidate = try requireValue(RecordingSession.recoverable(in: root).first)
        let recovered = try RecordingSession(recovering: candidate)
        // 恢复会话保留录音开始时的存储快照。
        expectEqual(recovered.info.storage, snapshot)
        let url = try recovered.export()
        // 导出到快照目录（按年归档），而不是当前的默认目录；名字来自快照模板并带中断后缀。
        expectEqual(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "快照目录")
        expectEqual(url.deletingLastPathComponent().lastPathComponent, "2026")
        expectTrue(url.lastPathComponent.hasPrefix("恢复_2026-12-17_"))
        expectTrue(url.lastPathComponent.contains("_中断录音"))
        expectTrue(url.lastPathComponent.hasSuffix(".m4a"))
    }

    func testSnapshotFallbackDestination() throws {
        let root = try temporary()
        // 用一个普通文件占位，使快照目录不可创建。
        let blocked = root.appendingPathComponent("blocked")
        try Data([1]).write(to: blocked)
        let date = fixedDate()
        let snapshot = StorageSnapshot(directory: blocked.path, archiveDepth: .none,
                                        nameTemplate: "会议_{日期}", materialsAutoGenerate: true)
        let session = try RecordingSession(root: root, destination: root, now: date, mode: .both, storage: snapshot)
        try writeSine(session, seconds: 1)
        try session.finish()
        expectThrows(try session.export())
        // 逃生舱：丢弃快照后按旧版命名导出到可用目录。
        try session.fallbackToLegacyDestination(root)
        expectNil(session.info.storage)
        let url = try session.export()
        expectEqual(url.deletingLastPathComponent().path, root.path)
        expectTrue(url.lastPathComponent.hasPrefix("录音_2026-12-17_15-30-07"))
        expectTrue(url.lastPathComponent.hasSuffix(".m4a"))
    }

    func testLibraryDeepScan() throws {
        let root = try temporary()
        let fm = FileManager.default
        func touch(_ path: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        try touch("flat.m4a")
        try touch("2026/year.m4a")
        try touch("2026/12/month.m4a")
        try touch("a/b/c/too-deep.m4a")
        try touch(".hidden.m4a")
        let scan = RecordingLibrary.scan(directories: [root], sessionsRoot: root.appendingPathComponent("none"))
        let names = Set(scan.entries.map { $0.url.lastPathComponent })
        // 平铺、按年、按年-月都能扫到；超过 2 层与隐藏文件不扫。
        expectEqual(names, ["flat.m4a", "year.m4a", "month.m4a"])
    }
}

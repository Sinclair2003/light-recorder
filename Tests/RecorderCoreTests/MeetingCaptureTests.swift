import Foundation
import CoreGraphics
import RecorderCore

// 会议截图核心的纯离线单元测试：帧差判定、设置边界、会话扫描、截图排序、废纸篓安全。
// 不启动屏幕/音频采集，只操作自建 UUID 临时目录中的 fixture。
final class MeetingCaptureTests: CheckSuite {
    func testMeetingRecovery() {
        func window(_ id: CGWindowID, _ title: String, _ width: CGFloat = 1160,
                    visible: Bool = true, bundle: String = "com.tencent.meeting") -> MeetingCaptureWindow {
            MeetingCaptureWindow(windowID: id, title: title, appName: "腾讯会议", bundleID: bundle,
                                 frame: CGRect(x: 0, y: 0, width: width, height: 746), isOnScreen: visible)
        }
        let original = window(2543, "未命名窗口")
        let other = window(3001, "共享屏幕", 1800)
        let invalid = [window(2534, "腾讯会议"), window(2537, "TencentMeeting", 1280),
                       window(22, "腾讯会议窗口", 360), window(23, "共享屏幕", bundle: "other"),
                       window(2543, "未命名窗口", visible: false)]
        expectEqual(MeetingCaptureWindow.candidates(invalid, previous: original), [])
        expectEqual(MeetingCaptureWindow.candidates(invalid + [original]), [original])
        expectEqual(MeetingCaptureWindow.candidates([other, original], previous: original).first, original)
        let replacement = window(3000, "未命名窗口")
        expectEqual(MeetingCaptureWindow.candidates(invalid + [other, replacement], previous: original),
                    [replacement, other])
        for reason: MeetingCaptureStopReason in [.windowClosed, .streamInterrupted, .windowNotVisible, .displayDisconnected] {
            expectEqual(reason.shouldReconnect, true)
        }
        for reason: MeetingCaptureStopReason in [.screenLocked, .sleep, .userRequested] {
            expectEqual(reason.shouldReconnect, false)
        }
    }

    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    // MARK: - 帧构造辅助

    /// 构造 BGRA 帧，每行统一填充给定灰度值。
    private func frame(width: Int, height: Int, rowValue: (Int) -> UInt8) -> MeetingFrameSnapshot {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            let value = rowValue(y)
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = value      // B
                pixels[offset + 1] = value  // G
                pixels[offset + 2] = value  // R
                pixels[offset + 3] = 255    // A
            }
        }
        return MeetingFrameSnapshot(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
    }

    private func uniform(_ width: Int, _ height: Int, _ value: UInt8) -> MeetingFrameSnapshot {
        frame(width: width, height: height) { _ in value }
    }

    private func pattern(width: Int, height: Int, pixel: (Int, Int) -> UInt8) -> MeetingFrameSnapshot {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let value = pixel(x, y)
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = value
                pixels[offset + 1] = value
                pixels[offset + 2] = value
                pixels[offset + 3] = 255
            }
        }
        return MeetingFrameSnapshot(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
    }

    // MARK: - 1. 帧差与设置边界

    func testFrameChangeAndSettings() {
        let width = 8, height = 6

        // 相同帧 → 0
        let base = uniform(width, height, 0)
        expectEqual(MeetingCaptureEngine.changeRatio(previous: base, current: base), 0, accuracy: 0.000001)

        // 全部像素每通道差 100（>= 12）→ 1.0
        let bright = uniform(width, height, 100)
        expectEqual(MeetingCaptureEngine.changeRatio(previous: base, current: bright), 1, accuracy: 0.000001)

        // 只改一半行 → 约 0.5
        let half = frame(width: width, height: height) { y in y < height / 2 ? 100 : 0 }
        expectEqual(MeetingCaptureEngine.changeRatio(previous: base, current: half), 0.5, accuracy: 0.02)

        // 少量像素（2/48 ≈ 0.0417）低于 0.06 阈值
        var fewPixels = base.pixels
        for index in [0, 1] {
            let offset = index * 4
            fewPixels[offset] = 100
            fewPixels[offset + 1] = 100
            fewPixels[offset + 2] = 100
        }
        let sparse = MeetingFrameSnapshot(width: width, height: height, bytesPerRow: width * 4, pixels: fewPixels)
        let sparseRatio = MeetingCaptureEngine.changeRatio(previous: base, current: sparse)
        expectGreaterThan(0.06, sparseRatio)
        expectGreaterThan(sparseRatio, 0)

        // 尺寸不一致 → 1
        expectEqual(MeetingCaptureEngine.changeRatio(previous: base, current: uniform(4, 4, 0)), 1, accuracy: 0.000001)

        // 设置边界
        expectEqual(MeetingCaptureSettings(changeThreshold: 0.5).changeThreshold, 0.2, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(changeThreshold: 0).changeThreshold, 0.02, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(minimumInterval: 1).minimumInterval, 2, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(minimumInterval: 20).minimumInterval, 10, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(settleDelay: 0).settleDelay, 0.1, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(settleDelay: 5).settleDelay, 2, accuracy: 0.000001)
        expectEqual(MeetingCaptureSettings(duplicateDistance: -4).duplicateDistance, 0)
        expectEqual(MeetingCaptureSettings(duplicateDistance: 99).duplicateDistance, 20)
    }

    // MARK: - 1b. 内容指纹与重复画面过滤

    func testContentHashAndDuplicateFilter() {
        let width = 90, height = 80
        let checker = pattern(width: width, height: height) { x, y in
            ((x / 10) + (y / 10)) % 2 == 0 ? 30 : 220
        }
        let inverted = pattern(width: width, height: height) { x, y in
            ((x / 10) + (y / 10)) % 2 == 0 ? 220 : 30
        }
        let stripes = pattern(width: width, height: height) { x, _ in
            (x / 10) % 2 == 0 ? 20 : 230
        }
        let hash = MeetingCaptureEngine.contentHash(checker)
        let invertedHash = MeetingCaptureEngine.contentHash(inverted)
        let stripeHash = MeetingCaptureEngine.contentHash(stripes)

        // 同一画面指纹一致；不同画面差异明显。
        expectEqual(MeetingCaptureEngine.contentHash(checker), hash)
        expectEqual(MeetingCaptureEngine.hashDistance(hash, hash), 0)
        expectGreaterThan(MeetingCaptureEngine.hashDistance(hash, invertedHash), 6)
        expectGreaterThan(MeetingCaptureEngine.hashDistance(hash, stripeHash), 6)

        // 单个光标/像素闪烁不应被当成新画面。
        var pixels = checker.pixels
        let offset = (height / 2) * checker.bytesPerRow + (width / 2) * 4
        pixels[offset] = 255
        pixels[offset + 1] = 255
        pixels[offset + 2] = 255
        let tiny = MeetingFrameSnapshot(width: width, height: height, bytesPerRow: checker.bytesPerRow, pixels: pixels)
        expectTrue(MeetingCaptureEngine.hashDistance(hash, MeetingCaptureEngine.contentHash(tiny)) <= 6)

        // 模拟 A→B→A 来回滚动：历史里已有 A，回到 A 应被过滤，真正的新画面 C 仍会保留。
        let history = [hash, invertedHash]
        expectTrue(history.contains { MeetingCaptureEngine.hashDistance($0, hash) <= 6 })
        expectFalse(history.contains { MeetingCaptureEngine.hashDistance($0, stripeHash) <= 6 })
    }

    func testSavedViewComparison() {
        typealias Signature = MeetingCaptureEngine.ViewSignature
        let page = uniform(128, 80, 240)
        let toolbar = frame(width: 128, height: 80) { $0 < 8 ? 20 : 240 }
        let next = frame(width: 128, height: 80) { (24..<36).contains($0) ? 20 : 240 }
        let cursor = pattern(width: 128, height: 80) { x, y in
            (40..<44).contains(x) && (30..<34).contains(y) ? 10 : 240
        }
        let first = Signature(page)
        expectTrue(first.matches(Signature(page), distance: 0))
        expectTrue(first.matches(Signature(toolbar), distance: 6))
        expectFalse(first.matches(Signature(toolbar), distance: 1))
        expectTrue(first.matches(Signature(cursor), distance: 6))
        expectFalse(first.matches(Signature(cursor), distance: 0))
        expectEqual(MeetingCaptureEngine.contentHash(page), MeetingCaptureEngine.contentHash(next))
        expectFalse(first.matches(Signature(next), distance: 6))
        let history = [first, Signature(next)]
        expectTrue(history.contains { $0.matches(Signature(toolbar), distance: 6) })
        expectFalse(history.contains { $0.matches(Signature(uniform(128, 80, 60)), distance: 6) })
    }

    func testReviewSearchAndTime() throws {
        let text = ["风险风险🌟ＡＢＣ", "回撤和风险", "abc"]
        let search = TranscriptSearch(lines: text, query: " 风险 ")
        expectEqual(search.matches.map(\.row), [0,0,1])
        expectEqual(search.byRow[0], [0,1])
        for hit in search.matches { expectEqual(String(text[hit.row][hit.range]), "风险") }
        expectEqual(TranscriptSearch(lines: text, query: "abc").matches.map(\.row), [0,2])
        expectTrue(TranscriptSearch(lines: text, query: "").matches.isEmpty)
        expectTrue(TranscriptSearch(lines: text, query: ".*").matches.isEmpty)
        let start = Date(timeIntervalSince1970: 1200)
        var item = ReviewRecord(began: start)
        item.pauses = [start.addingTimeInterval(4)...start.addingTimeInterval(9),
                       start.addingTimeInterval(15)...start.addingTimeInterval(25)]
        item.marks = [3, 10]
        item.folders = ["/tmp/demo"]
        item.notes = "核实风险敞口"
        for (delta, expected): (Double, Double?) in [(-1,nil),(0,0),(3,3),(4,nil),(7,nil),(9,4),(12,7),(24,nil),(26,11),(45,nil)] {
            expectEqual(item.offset(for: start.addingTimeInterval(delta), duration: 30), expected)
        }
        let root = try temporary()
        let file = root.appendingPathComponent("音频.m4a")
        try item.write(audio: file, root: root)
        expectEqual(try ReviewRecord.read(audio: file, root: root), item)
        expectEqual(try ReviewRecord.read(audio: root.appendingPathComponent("其他.m4a"), root: root), ReviewRecord())
    }

    func testLiveSettingsUpdate() throws {
        let engine = MeetingCaptureEngine(root: try temporary())
        expectEqual(engine.currentSettings.changeThreshold, 0.06, accuracy: 0.000001)
        expectEqual(engine.currentSettings.duplicateDistance, 6)

        engine.updateSettings(MeetingCaptureSettings(changeThreshold: 0.12, minimumInterval: 6, duplicateDistance: 3))
        expectEqual(engine.currentSettings.changeThreshold, 0.12, accuracy: 0.000001)
        expectEqual(engine.currentSettings.minimumInterval, 6, accuracy: 0.000001)
        expectEqual(engine.currentSettings.duplicateDistance, 3)

        engine.updateSettings(MeetingCaptureSettings(changeThreshold: 0.03, minimumInterval: 2, duplicateDistance: 16))
        expectEqual(engine.currentSettings.changeThreshold, 0.03, accuracy: 0.000001)
        expectEqual(engine.currentSettings.minimumInterval, 2, accuracy: 0.000001)
        expectEqual(engine.currentSettings.duplicateDistance, 16)
    }

    // MARK: - 2. 空白画面判定

    func testVisibleContentDetection() throws {
        let gray = try requireValue(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        let black = try requireValue(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        func image(draw: (CGContext) -> Void) throws -> CGImage {
            let context = try requireValue(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            draw(context)
            return try requireValue(context.makeImage())
        }
        let blank = try image { context in
            context.setFillColor(gray)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        expectFalse(MeetingCaptureEngine.hasVisibleContent(blank))

        let content = try image { context in
            context.setFillColor(gray)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            context.setFillColor(black)
            context.fill(CGRect(x: 8, y: 24, width: 40, height: 10))
        }
        expectTrue(MeetingCaptureEngine.hasVisibleContent(content))
    }

    // MARK: - 3. 会话删除安全

    func testSessionTrashRejectsUnsafeTargets() throws {
        let root = try temporary()
        let sessionDir = root.appendingPathComponent("2026-01-01 10-00-00", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let metadata = MeetingCaptureSession(startedAt: Date(), windowTitle: "测试窗口", appName: "测试",
                                              bundleID: "com.tencent.meeting", windowID: 1)
        try writeSession(metadata, to: sessionDir)
        try Data([1, 2, 3]).write(to: sessionDir.appendingPathComponent("shot.png"))

        // 根目录、普通子目录、根外会话目录都必须拒绝
        expectThrows(try MeetingCaptureEngine.moveSessionToTrash(root, root: root))
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        expectThrows(try MeetingCaptureEngine.moveSessionToTrash(plain, root: root))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try writeSession(metadata, to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        expectThrows(try MeetingCaptureEngine.moveSessionToTrash(outside, root: root))

        // 合法会话整体移入废纸篓，再恢复自建 fixture
        let trashed = try MeetingCaptureEngine.moveSessionToTrash(sessionDir, root: root)
        defer {
            if FileManager.default.fileExists(atPath: trashed.path), !FileManager.default.fileExists(atPath: sessionDir.path) {
                do { try FileManager.default.moveItem(at: trashed, to: sessionDir) }
                catch { try? FileManager.default.removeItem(at: trashed) }
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: sessionDir.path))
        expectTrue(FileManager.default.fileExists(atPath: trashed.path))
    }

    // MARK: - 4. 会话扫描与截图排序

    private func writeSession(_ session: MeetingCaptureSession, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(session)
        try data.write(to: directory.appendingPathComponent("session.json"))
    }

    /// 设置创建时间与修改时间；若系统不允许设置创建时间则至少设置修改时间，避免误判失败。
    private func setTime(_ date: Date, for url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: url.path)
    }

    func testSessionScanAndScreenshotOrder() throws {
        let root = try temporary()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let earlier = base
        let later = base.addingTimeInterval(3600)

        // 两个会话目录 + 一个无 session.json 的目录
        let olderDir = root.appendingPathComponent("older", isDirectory: true)
        let newerDir = root.appendingPathComponent("newer", isDirectory: true)
        let noiseDir = root.appendingPathComponent("noise", isDirectory: true)
        for dir in [olderDir, newerDir, noiseDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let olderMeta = MeetingCaptureSession(startedAt: earlier, windowTitle: "旧会议", appName: "腾讯会议",
                                              bundleID: "com.tencent.meeting", windowID: 11)
        let newerMeta = MeetingCaptureSession(startedAt: later, endedAt: later.addingTimeInterval(60),
                                              windowTitle: "新会议", appName: "腾讯会议",
                                              bundleID: "com.tencent.meeting", windowID: 22)
        try writeSession(olderMeta, to: olderDir)
        try writeSession(newerMeta, to: newerDir)

        // 扫描：只含 session.json 的目录，按 startedAt 倒序
        let sessions = MeetingCaptureEngine.scanSessions(root: root)
        expectEqual(sessions.count, 2)
        expectEqual(try requireValue(sessions.first).metadata.windowTitle, "新会议")
        expectEqual(try requireValue(sessions.last).metadata.windowTitle, "旧会议")
        expectTrue(sessions[0].metadata.startedAt > sessions[1].metadata.startedAt)

        // session.json 用 ISO8601 回读且字段一致
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let raw = try Data(contentsOf: newerDir.appendingPathComponent("session.json"))
        let decoded = try decoder.decode(MeetingCaptureSession.self, from: raw)
        expectEqual(decoded.startedAt, newerMeta.startedAt)
        expectEqual(try requireValue(decoded.endedAt), newerMeta.endedAt!)
        expectEqual(decoded.windowTitle, newerMeta.windowTitle)
        expectEqual(decoded.appName, newerMeta.appName)
        expectEqual(decoded.bundleID, newerMeta.bundleID)
        expectEqual(decoded.windowID, newerMeta.windowID)

        // 较晚会话写入 2 个 .png 和 1 个 .txt，并设置不同时间
        let olderShot = newerDir.appendingPathComponent("shot_1.png")
        let newerShot = newerDir.appendingPathComponent("shot_2.png")
        let text = newerDir.appendingPathComponent("note.txt")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: olderShot)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00]).write(to: newerShot)
        try Data([1, 2, 3]).write(to: text)
        setTime(earlier, for: olderShot)
        setTime(later, for: newerShot)

        let shots = MeetingCaptureEngine.screenshots(in: newerDir)
        expectEqual(shots.count, 2)
        expectTrue(shots.allSatisfy { $0.url.pathExtension.lowercased() == "png" })
        expectTrue(shots[0].capturedAt >= shots[1].capturedAt)
        // 较新文件应排在前（文件名与时间两种策略都指向 shot_2）
        expectEqual(shots.first?.url.lastPathComponent, "shot_2.png")
        expectEqual(shots.last?.url.lastPathComponent, "shot_1.png")
    }

    // MARK: - 3. 废纸篓拒绝不安全目标

    func testTrashRejectsUnsafeTargets() throws {
        let root = try temporary()
        let png = root.appendingPathComponent("shot-\(UUID().uuidString).png")
        let txt = root.appendingPathComponent("note-\(UUID().uuidString).txt")
        try Data([1, 2, 3]).write(to: png)
        try Data([4]).write(to: txt)

        // 非 png 必须 throw
        expectThrows(try MeetingCaptureEngine.moveToTrash(txt, root: root))
        // root 外的 png 必须 throw
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).png")
        try Data([5]).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        expectThrows(try MeetingCaptureEngine.moveToTrash(outside, root: root))
        // 被拒绝的文件仍在原处
        expectTrue(FileManager.default.fileExists(atPath: png.path))
        expectTrue(FileManager.default.fileExists(atPath: txt.path))

        // root 内 png 移入废纸篓，然后恢复自建 fixture
        let trashed = try MeetingCaptureEngine.moveToTrash(png, root: root)
        defer {
            if FileManager.default.fileExists(atPath: trashed.path), !FileManager.default.fileExists(atPath: png.path) {
                do { try FileManager.default.moveItem(at: trashed, to: png) }
                catch {
                    // 系统不支持从废纸篓恢复时，删除该自建 fixture，避免永久遗留。
                    try? FileManager.default.removeItem(at: trashed)
                }
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: png.path))
        expectTrue(FileManager.default.fileExists(atPath: trashed.path))
    }
}

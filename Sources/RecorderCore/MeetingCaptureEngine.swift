import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// 会议截图核心：窗口枚举、低分辨率变化监测、稳定后全分辨率 PNG 截图、会话存储。
// 只做本地屏幕采集，不联网、不读取音频。

public struct MeetingCaptureWindow: Identifiable, Sendable, Equatable {
    public let windowID: CGWindowID
    public let title: String
    public let appName: String
    public let bundleID: String
    public let frame: CGRect
    public let isOnScreen: Bool
    public var id: CGWindowID { windowID }
    public init(windowID: CGWindowID, title: String, appName: String, bundleID: String,
                frame: CGRect, isOnScreen: Bool) {
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
        self.frame = frame
        self.isOnScreen = isOnScreen
    }

    // 腾讯会议首页和会议画面是两个不同窗口。首页只能由用户明确选择。
    public static func candidates(_ windows: [Self], previous: Self? = nil) -> [Self] {
        windows.filter { w in
            guard w.isTencentMeeting, w.isOnScreen else { return false }
            if w.id == previous?.id { return true }
            guard w.frame.width >= 480, w.frame.height >= 300 else { return false }
            let title = w.title.lowercased().replacingOccurrences(of: " ", with: "")
            return !["腾讯会议", "tencentmeeting", "voovmeeting", "设置", "聊天", "成员", "会议列表"].contains(title)
        }.sorted { a, b in
            func rank(_ w: Self) -> Int {
                if w.id == previous?.id { return 3 }
                if w.title == previous?.title { return 2 }
                if ["腾讯会议窗口", "未命名窗口", ""].contains(w.title) || w.title.contains("共享") { return 1 }
                return 0
            }
            if rank(a) != rank(b) { return rank(a) > rank(b) }
            return a.frame.width * a.frame.height > b.frame.width * b.frame.height
        }
    }

    public var isTencentMeeting: Bool { bundleID == "com.tencent.meeting" }
}

public struct MeetingCaptureSettings: Sendable, Equatable {
    public let changeThreshold: Double
    public let minimumInterval: Double
    public let settleDelay: Double
    /// 数值越大，允许的指纹距离和局部变化越大。
    public let duplicateDistance: Int
    public init(changeThreshold: Double = 0.06,
                minimumInterval: Double = 3,
                settleDelay: Double = 0.5,
                duplicateDistance: Int = 6) {
        self.changeThreshold = min(max(changeThreshold, 0.02), 0.20)
        self.minimumInterval = min(max(minimumInterval, 2), 10)
        self.settleDelay = min(max(settleDelay, 0.1), 2)
        self.duplicateDistance = min(max(duplicateDistance, 0), 20)
    }
}

public struct MeetingFrameSnapshot: Sendable {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let pixels: [UInt8]
    public init(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.pixels = pixels
    }
}

public struct MeetingCaptureSession: Codable, Sendable {
    public var startedAt: Date
    public var endedAt: Date?
    public var windowTitle: String
    public var appName: String
    public let bundleID: String
    public let windowID: CGWindowID
    public init(startedAt: Date, endedAt: Date? = nil, windowTitle: String, appName: String, bundleID: String, windowID: CGWindowID) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.windowTitle = windowTitle
        self.appName = appName
        self.bundleID = bundleID
        self.windowID = windowID
    }
}

public struct MeetingSession: Identifiable, Sendable {
    public let directory: URL
    public let metadata: MeetingCaptureSession
    public var id: String { directory.path }
    public var startedAt: Date { metadata.startedAt }
    public var endedAt: Date? { metadata.endedAt }
    public init(directory: URL, metadata: MeetingCaptureSession) {
        self.directory = directory
        self.metadata = metadata
    }
}

public struct MeetingScreenshot: Identifiable, Sendable, Equatable {
    public let url: URL
    public let capturedAt: Date
    public var id: String { url.path }
    public init(url: URL, capturedAt: Date) {
        self.url = url
        self.capturedAt = capturedAt
    }
}

public enum MeetingCaptureError: LocalizedError, Sendable {
    case permissionDenied
    case windowUnavailable
    case windowNotVisible
    case invalidTarget
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要屏幕录制权限才能截取会议窗口，请前往系统设置授权。"
        case .windowUnavailable:
            return "目标窗口已关闭或不可见。"
        case .windowNotVisible:
            return "目标窗口不在当前可见桌面。请先切换到腾讯会议窗口（不要最小化），再开始截图。"
        case .invalidTarget:
            return "还没有可截图的窗口，请先选择目标窗口。"
        case .captureFailed(let message):
            return message
        }
    }
}

public enum MeetingCaptureStopReason: String, Sendable {
    case userRequested
    case windowClosed
    case windowNotVisible
    case streamInterrupted
    case displayDisconnected
    case sleep
    case screenLocked

    public var shouldReconnect: Bool {
        switch self {
        case .windowClosed, .windowNotVisible, .streamInterrupted, .displayDisconnected: return true
        case .userRequested, .sleep, .screenLocked: return false
        }
    }

    public var message: String {
        switch self {
        case .userRequested: return "截图监测已停止。"
        case .windowClosed: return "目标窗口已关闭，截图监测已停止。"
        case .windowNotVisible: return "目标窗口不在当前可见桌面，截图监测已停止。请切换到腾讯会议窗口后重新开始。"
        case .streamInterrupted: return "画面采集中断，截图监测已停止。"
        case .displayDisconnected: return "显示器已断开，截图监测已停止。"
        case .sleep: return "电脑进入睡眠，截图监测已停止。"
        case .screenLocked: return "屏幕已锁定，截图监测已停止。"
        }
    }
}

public enum MeetingCaptureEvent: Sendable {
    /// 自动变化截图成功。手动 captureNow 通过返回值提供结果。
    case captured(MeetingScreenshot)
    /// 截图失败，但监测仍在继续（窗口关闭除外，会转为 stopped）。
    case failed(String)
    /// 监测结束，附带原因。
    case stopped(reason: MeetingCaptureStopReason)
}

/// 会议截图引擎。所有可变状态都在私有串行队列上访问；async 公共方法只做桥接。
/// 事件回调可能在任意线程触发，调用方需自行切回主线程。
public final class MeetingCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let rootDirectory: URL
    private let defaultSettings: MeetingCaptureSettings
    private let eventHandler: @Sendable (MeetingCaptureEvent) -> Void
    private let queue = DispatchQueue(label: "cn.local.lightrecorder.meeting-capture", qos: .utility)

    // 以下状态只在 queue 上读写。
    private var stream: SCStream?
    private var running = false
    private var starting = false
    private var expectingStop = false
    private var activeWindowID: CGWindowID?
    private var sessionDirectory: URL?
    private var metadata: MeetingCaptureSession?
    private var settings: MeetingCaptureSettings
    private var previousFrame: MeetingFrameSnapshot?
    private var lastChangeAt: Date?
    private var lastSavedAt: Date?
    private var settleTimer: DispatchSourceTimer?
    private var settleToken = UUID()
    private var isCapturing = false
    private var generation = UUID()
    private var autoCaptureEnabled = true
    /// 本会话已保存画面的内容指纹，用于屏蔽“来回滚动但回到看过的画面”。
    private var recentViews: [ViewSignature] = []

    public init(root: URL? = nil,
                settings: MeetingCaptureSettings = MeetingCaptureSettings(),
                eventHandler: @escaping @Sendable (MeetingCaptureEvent) -> Void = { _ in }) {
        self.rootDirectory = (root ?? Self.defaultRoot()).standardizedFileURL
        self.defaultSettings = settings
        self.eventHandler = eventHandler
        self.settings = settings
        super.init()
    }

    deinit {
        settleTimer?.cancel()
    }

    // MARK: - 公共状态

    public var isMonitoring: Bool { queue.sync { running } }
    public var currentWindowID: CGWindowID? { queue.sync { activeWindowID } }
    public var currentSessionDirectory: URL? { queue.sync { sessionDirectory } }
    public var currentSettings: MeetingCaptureSettings { queue.sync { settings } }

    /// 监测过程中也能实时调整灵敏度、最小间隔和重复画面过滤。
    public func updateSettings(_ newSettings: MeetingCaptureSettings) {
        queue.sync { self.settings = newSettings }
    }

    /// 开关自动变化截图；关闭后 process(_:) 不再触发保存，手动 captureNow 不受影响。
    public func setAutoCaptureEnabled(_ enabled: Bool) {
        queue.sync {
            self.autoCaptureEnabled = enabled
            if !enabled {
                self.settleTimer?.cancel()
                self.settleTimer = nil
                self.settleToken = UUID()
                self.lastChangeAt = nil
            }
        }
    }

    public static func defaultRoot() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return pictures.appendingPathComponent("轻录截图", isDirectory: true)
    }

    // MARK: - 窗口枚举

    /// 枚举可捕获窗口：仅第 0 层、面积至少 200×150、有归属应用与标题。
    /// 排序：腾讯会议优先，其次面积从大到小。
    public static func shareableWindows() async throws -> [MeetingCaptureWindow] {
        // 允许列出其他 Space 的窗口，实际截图仍以 windowID 为准；最小化窗口可能不可捕获。
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw mapError(error)
        }
        var windows: [MeetingCaptureWindow] = []
        windows.reserveCapacity(content.windows.count)
        for window in content.windows {
            guard window.windowLayer == 0 else { continue }
            let frame = window.frame
            guard let app = window.owningApplication else { continue }
            let isTencent = app.bundleIdentifier == "com.tencent.meeting"
            // 腾讯会议加入会议后会生成无标题的大窗口，必须保留；迷你浮窗按尺寸排除。
            let minimumWidth: CGFloat = isTencent ? 320 : 200
            let minimumHeight: CGFloat = isTencent ? 240 : 150
            guard frame.width >= minimumWidth, frame.height >= minimumHeight else { continue }
            let trimmed = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? (isTencent ? "腾讯会议窗口" : "") : trimmed
            guard !title.isEmpty else { continue }
            windows.append(MeetingCaptureWindow(windowID: window.windowID, title: title,
                                                appName: app.applicationName, bundleID: app.bundleIdentifier,
                                                frame: frame, isOnScreen: window.isOnScreen))
        }
        windows.sort { lhs, rhs in
            if lhs.isTencentMeeting != rhs.isTencentMeeting { return lhs.isTencentMeeting }
            let leftArea = lhs.frame.width * lhs.frame.height
            let rightArea = rhs.frame.width * rhs.frame.height
            if lhs.isTencentMeeting {
                // 腾讯会议优先选大窗口（共享内容/会议主画面），小浮窗不参与自动选择。
                if leftArea != rightArea { return leftArea > rightArea }
                if lhs.isOnScreen != rhs.isOnScreen { return lhs.isOnScreen }
            } else {
                if lhs.isOnScreen != rhs.isOnScreen { return lhs.isOnScreen }
                if leftArea != rightArea { return leftArea > rightArea }
            }
            return lhs.windowID < rhs.windowID
        }
        return windows
    }

    // MARK: - 启动 / 停止

    public func start(windowID: CGWindowID) async throws {
        try await start(windowID: windowID, settings: defaultSettings)
    }

    /// 按 windowID 重新获取 SCWindow，建立低分辨率监测流。
    public func start(windowID: CGWindowID, settings: MeetingCaptureSettings) async throws {
        // 静默结束上一个会话，避免遗留未写 endedAt 的目录。
        await performStop(reason: .userRequested, emitEvent: false)

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Self.mapError(error)
        }
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw MeetingCaptureError.windowUnavailable
        }
        let info = WindowInfo(window)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = Self.monitorConfiguration(for: window.frame)
        let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            throw Self.mapError(error)
        }

        do {
            try queue.sync {
                try self.beginSession(info: info, windowID: windowID, settings: settings, stream: capture)
            }
        } catch {
            throw Self.mapError(error)
        }

        do {
            try await capture.startCapture()
        } catch {
            queue.sync {
                guard self.stream === capture else { return }
                self.discardCurrentSessionIfEmpty()
                self.clearState()
            }
            try? await capture.stopCapture()
            throw Self.mapError(error)
        }

        let active = queue.sync { () -> Bool in
            guard self.stream === capture, !self.expectingStop else { return false }
            self.starting = false
            self.running = true
            return true
        }
        if !active {
            try? await capture.stopCapture()
            throw CancellationError()
        }
    }

    /// 停止监测并收尾会话。默认原因为用户主动停止。
    public func stop(reason: MeetingCaptureStopReason = .userRequested) async {
        await performStop(reason: reason, emitEvent: true)
    }

    /// 供模型在睡眠 / 锁屏 / 显示器断开时调用。
    public func handleSystemInterruption(_ reason: MeetingCaptureStopReason) async {
        await performStop(reason: reason, emitEvent: true)
    }

    private func performStop(reason: MeetingCaptureStopReason, emitEvent: Bool, expectedGeneration: UUID? = nil) async {
        let snapshot = queue.sync { () -> (SCStream?, UUID?) in
            guard expectedGeneration == nil || expectedGeneration == self.generation else { return (nil, nil) }
            guard self.running || self.starting || self.stream != nil || self.sessionDirectory != nil else {
                return (nil, nil)
            }
            self.expectingStop = true
            self.running = false
            self.starting = false
            self.settleTimer?.cancel()
            self.settleTimer = nil
            self.settleToken = UUID()
            return (self.stream, self.generation)
        }
        guard let stopping = snapshot.1 else { return }
        if let capture = snapshot.0 { try? await capture.stopCapture() }
        let stopped = queue.sync { () -> Bool in
            guard self.generation == stopping else { return false }
            self.finalizeSession()
            self.clearState()
            return true
        }
        if stopped && emitEvent { emit(.stopped(reason: reason)) }
    }

    // MARK: - 手动截图

    /// 按当前会话的 windowID（或显式传入的 windowID）直接截一张全分辨率 PNG。
    /// 还没有会话时会新建一个会话目录并写入 session.json。
    @discardableResult
    public func captureNow(windowID: CGWindowID? = nil) async throws -> MeetingScreenshot {
        let requested: CGWindowID? = queue.sync { windowID ?? self.activeWindowID ?? self.metadata?.windowID }
        guard let target = requested else { throw MeetingCaptureError.invalidTarget }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Self.mapError(error)
        }
        guard let window = content.windows.first(where: { $0.windowID == target }) else {
            throw MeetingCaptureError.windowUnavailable
        }
        let info = WindowInfo(window)

        let directory: URL
        do {
            directory = try queue.sync { try self.ensureSession(info: info, windowID: target) }
        } catch {
            throw Self.mapError(error)
        }
        let gen = queue.sync { self.generation }
        let job = CaptureJob(windowID: target, directory: directory, capturedAt: Date(), generation: gen)
        guard let shot = try await runCapture(job: job, automatic: false) else {
            throw MeetingCaptureError.captureFailed("截图会话已结束。")
        }
        return shot
    }

    // MARK: - 会话扫描 / 删除

    public static func scanSessions(root: URL? = nil) -> [MeetingSession] {
        let root = (root ?? defaultRoot()).standardizedFileURL
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: .skipsHiddenFiles) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var sessions: [MeetingSession] = []
        for folder in folders {
            let metaURL = folder.appendingPathComponent("session.json")
            guard fm.fileExists(atPath: metaURL.path),
                  let data = try? Data(contentsOf: metaURL),
                  let meta = try? decoder.decode(MeetingCaptureSession.self, from: data) else { continue }
            sessions.append(MeetingSession(directory: folder.standardizedFileURL, metadata: meta))
        }
        return sessions.sorted {
            $0.metadata.startedAt == $1.metadata.startedAt ? $0.id < $1.id : $0.metadata.startedAt > $1.metadata.startedAt
        }
    }

    public static func screenshots(in directory: URL) -> [MeetingScreenshot] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory,
                                                      includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey, .contentModificationDateKey],
                                                      options: .skipsHiddenFiles) else { return [] }
        var shots: [MeetingScreenshot] = []
        for file in files where file.pathExtension.lowercased() == "png" {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let date = values?.creationDate ?? values?.contentModificationDate ?? .distantPast
            shots.append(MeetingScreenshot(url: file.standardizedFileURL, capturedAt: date))
        }
        return shots.sorted {
            $0.capturedAt == $1.capturedAt ? $0.url.lastPathComponent > $1.url.lastPathComponent : $0.capturedAt > $1.capturedAt
        }
    }

    /// 将整个截图会话目录移入废纸篓。只接受截图根目录下、包含 session.json 的普通目录。
    @discardableResult
    public static func moveSessionToTrash(_ directory: URL, root: URL? = nil) throws -> URL {
        let rootURL = (root ?? defaultRoot()).standardizedFileURL.resolvingSymlinksInPath()
        let target = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard target.path != rootURL.path,
              target.deletingLastPathComponent().path == rootURL.path,
              (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              FileManager.default.fileExists(atPath: target.appendingPathComponent("session.json").path) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: target, resultingItemURL: &resultingURL)
        guard let resultingURL else { throw CocoaError(.fileNoSuchFile) }
        return resultingURL as URL
    }

    /// 只接受截图根目录下的 .png 普通文件，移入废纸篓，绝不永久删除。
    @discardableResult
    public static func moveToTrash(_ url: URL, root: URL? = nil) throws -> URL {
        let rootPath = (root ?? defaultRoot()).standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        guard target.pathExtension.lowercased() == "png",
              target.path.hasPrefix(rootPath + "/"),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: target, resultingItemURL: &resultingURL)
        guard let resultingURL else { throw CocoaError(.fileNoSuchFile) }
        return resultingURL as URL
    }

    // MARK: - 帧差

    /// 逐像素比较 BGRA 帧的 RGB 平均差，平均差超过 pixelThreshold/255 记为变化像素，返回变化像素占比。
    public static func changeRatio(previous: MeetingFrameSnapshot,
                                   current: MeetingFrameSnapshot,
                                   pixelThreshold: Int = 12) -> Double {
        guard previous.width == current.width, previous.height == current.height,
              previous.width > 0, previous.height > 0,
              previous.pixels.count >= previous.bytesPerRow * previous.height,
              current.pixels.count >= current.bytesPerRow * current.height else { return 1 }
        let width = previous.width
        let height = previous.height
        var changed = 0
        previous.pixels.withUnsafeBufferPointer { old in
            current.pixels.withUnsafeBufferPointer { new in
                for y in 0..<height {
                    let oldRow = y * previous.bytesPerRow
                    let newRow = y * current.bytesPerRow
                    for x in 0..<width {
                        let o = oldRow + x * 4
                        let n = newRow + x * 4
                        let db = abs(Int(old[o]) - Int(new[n]))
                        let dg = abs(Int(old[o + 1]) - Int(new[n + 1]))
                        let dr = abs(Int(old[o + 2]) - Int(new[n + 2]))
                        if db + dg + dr > pixelThreshold * 3 { changed += 1 }
                    }
                }
            }
        }
        return Double(changed) / Double(width * height)
    }

    /// 对整帧做 9×8 灰度块平均后计算 64 位 dHash，用于识别“同一画面”。
    /// 尺寸变化、轻微光标闪烁不会改变指纹；翻页/滚动到新内容会明显改变指纹。
    public static func contentHash(_ snapshot: MeetingFrameSnapshot) -> UInt64 {
        let columns = 9, rows = 8
        guard snapshot.width >= columns, snapshot.height >= rows,
              snapshot.pixels.count >= snapshot.bytesPerRow * snapshot.height else { return 0 }
        var sums = [UInt64](repeating: 0, count: columns * rows)
        var counts = [UInt32](repeating: 0, count: columns * rows)
        snapshot.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<snapshot.height {
                let rowStart = y * snapshot.bytesPerRow
                let cellRow = min(rows - 1, y * rows / snapshot.height)
                for x in 0..<snapshot.width {
                    let offset = rowStart + x * 4
                    let cellColumn = min(columns - 1, x * columns / snapshot.width)
                    let index = cellRow * columns + cellColumn
                    let luminance = 114 * UInt64(pixels[offset])
                        + 587 * UInt64(pixels[offset + 1])
                        + 299 * UInt64(pixels[offset + 2])
                    sums[index] += luminance
                    counts[index] += 1
                }
            }
        }
        var hash: UInt64 = 0
        for row in 0..<rows {
            for column in 0..<(columns - 1) {
                let leftIndex = row * columns + column
                let rightIndex = leftIndex + 1
                let left = sums[leftIndex] / UInt64(max(counts[leftIndex], 1))
                let right = sums[rightIndex] / UInt64(max(counts[rightIndex], 1))
                hash <<= 1
                if left > right { hash |= 1 }
            }
        }
        return hash
    }

    /// 两个内容指纹的汉明距离：0 表示同一画面，越大差异越明显。
    public static func hashDistance(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }

    /// 仅在准备写入时缩小实际截图，避免监测帧与最终 PNG 不一致。
    public static func thumbnail(_ image: CGImage) -> MeetingFrameSnapshot? {
        let width = 128, height = 80, stride = width * 4
        var bytes = [UInt8](repeating: 0, count: stride * height)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: flags) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return rendered ? MeetingFrameSnapshot(width: width, height: height, bytesPerRow: stride, pixels: bytes) : nil
    }

    public struct ViewSignature: Sendable {
        private let frame: MeetingFrameSnapshot
        private let hash: UInt64

        public init(_ frame: MeetingFrameSnapshot) {
            self.frame = frame
            self.hash = MeetingCaptureEngine.contentHash(frame)
        }

        public func matches(_ other: Self, distance: Int) -> Bool {
            let a = frame, b = other.frame
            guard a.width == b.width, a.height == b.height, a.width >= 9, a.height >= 8 else { return false }
            let level = min(20, max(0, distance))
            if level == 0 { return a.pixels == b.pixels }
            // 相同版式可能有相同哈希。正文变化明显时仍保留新页。
            let similar = MeetingCaptureEngine.hashDistance(hash, other.hash) <= level
            let margin = a.height / 10
            let area = a.width * (a.height - 2 * margin)
            let limit = area * level * (similar ? 6 : 3) / 1000
            var changed = 0
            var edgeChanges = 0
            for y in 0..<a.height {
                for x in 0..<a.width {
                    let i = y * a.bytesPerRow + x * 4, j = y * b.bytesPerRow + x * 4
                    let delta = abs(Int(a.pixels[i]) - Int(b.pixels[j]))
                        + abs(Int(a.pixels[i+1]) - Int(b.pixels[j+1]))
                        + abs(Int(a.pixels[i+2]) - Int(b.pixels[j+2]))
                    if delta <= 36 { continue }
                    if y < margin || y >= a.height - margin {
                        edgeChanges += 1
                    } else {
                        changed += 1
                        if changed > limit { return false }
                    }
                }
            }
            // 上下工具栏可变化，低等级仍保留边缘差异较大的截图。
            return edgeChanges <= a.width * margin * min(6, level) / 3
        }
    }

    // MARK: - SCStream 回调（在 queue 上执行）

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        autoreleasepool {
            guard Self.isCompleteFrame(sampleBuffer), let snapshot = Self.snapshot(from: sampleBuffer) else { return }
            self.process(snapshot)
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { [weak self] in
            guard let self else { return }
            let snapshot = self.queue.sync { () -> (Bool, Bool, SCStream?, CGWindowID?, UUID) in
                (self.running, self.expectingStop, self.stream, self.activeWindowID, self.generation)
            }
            guard snapshot.0, !snapshot.1, snapshot.2 === stream else { return }
            let stillExists: Bool
            if let id = snapshot.3 {
                stillExists = await Self.windowExists(id)
            } else {
                stillExists = false
            }
            await self.performStop(reason: stillExists ? .streamInterrupted : .windowClosed, emitEvent: true, expectedGeneration: snapshot.4)
        }
    }

    // MARK: - 会话内部（queue）

    private func beginSession(info: WindowInfo, windowID: CGWindowID, settings: MeetingCaptureSettings, stream: SCStream) throws {
        let startedAt = Date()
        let directory = try makeSessionDirectory(for: startedAt)
        let meta = MeetingCaptureSession(startedAt: startedAt, endedAt: nil, windowTitle: info.title,
                                         appName: info.appName, bundleID: info.bundleID, windowID: windowID)
        do {
            try writeSession(meta, to: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw MeetingCaptureError.captureFailed("无法创建截图会话：\(error.localizedDescription)")
        }
        self.stream = stream
        self.sessionDirectory = directory
        self.metadata = meta
        self.activeWindowID = windowID
        self.settings = settings
        self.previousFrame = nil
        self.lastChangeAt = nil
        self.lastSavedAt = nil
        self.isCapturing = false
        self.recentViews = []
        self.expectingStop = false
        self.starting = true
        self.running = false
        self.settleToken = UUID()
        self.settleTimer?.cancel()
        self.settleTimer = nil
        self.generation = UUID()
    }

    private func ensureSession(info: WindowInfo, windowID: CGWindowID) throws -> URL {
        if let directory = sessionDirectory, metadata != nil { return directory }
        let startedAt = Date()
        let directory = try makeSessionDirectory(for: startedAt)
        let meta = MeetingCaptureSession(startedAt: startedAt, endedAt: nil, windowTitle: info.title,
                                         appName: info.appName, bundleID: info.bundleID, windowID: windowID)
        try writeSession(meta, to: directory)
        self.sessionDirectory = directory
        self.metadata = meta
        self.activeWindowID = windowID
        return directory
    }

    private func finalizeSession() {
        guard let directory = sessionDirectory, var meta = metadata else { return }
        meta.endedAt = Date()
        metadata = meta
        try? writeSession(meta, to: directory)
    }

    private func clearState() {
        settleTimer?.cancel()
        settleTimer = nil
        settleToken = UUID()
        generation = UUID()
        stream = nil
        running = false
        starting = false
        expectingStop = false
        activeWindowID = nil
        sessionDirectory = nil
        metadata = nil
        previousFrame = nil
        lastChangeAt = nil
        lastSavedAt = nil
        isCapturing = false
        recentViews = []
    }

    private func discardCurrentSessionIfEmpty() {
        guard let directory = sessionDirectory else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        if !contents.contains(where: { $0.lowercased().hasSuffix(".png") }) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeSessionDirectory(for date: Date) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let base = Self.sessionFormatter().string(from: date)
        var candidate = rootDirectory.appendingPathComponent(base, isDirectory: true)
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            index += 1
            candidate = rootDirectory.appendingPathComponent("\(base)_\(index)", isDirectory: true)
        }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
        return candidate
    }

    private func writeSession(_ session: MeetingCaptureSession, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(session)
        try data.write(to: directory.appendingPathComponent("session.json"), options: .atomic)
    }

    // MARK: - 帧处理（queue）

    private func process(_ snapshot: MeetingFrameSnapshot) {
        guard running, !expectingStop else { return }
        defer { previousFrame = snapshot }
        guard autoCaptureEnabled else { return }
        guard let previous = previousFrame else { return }
        let ratio = Self.changeRatio(previous: previous, current: snapshot)
        guard ratio >= settings.changeThreshold else { return }
        let now = Date()
        lastChangeAt = now
        scheduleSettle(after: settings.settleDelay, generation: generation)
    }

    private func scheduleSettle(after delay: TimeInterval, generation gen: UUID) {
        settleTimer?.cancel()
        let token = UUID()
        settleToken = token
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + max(0.05, delay), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.settleToken == token else { return }
            self.settleToken = UUID()
            self.settleTimer = nil
            self.settleFired(generation: gen)
        }
        settleTimer = timer
        timer.resume()
    }

    private func settleFired(generation gen: UUID) {
        guard gen == generation, running, !expectingStop, let changedAt = lastChangeAt else { return }
        let now = Date()
        let stableFor = now.timeIntervalSince(changedAt)
        if stableFor < settings.settleDelay {
            scheduleSettle(after: settings.settleDelay - stableFor, generation: gen)
            return
        }
        if let savedAt = lastSavedAt {
            let elapsed = now.timeIntervalSince(savedAt)
            if elapsed < settings.minimumInterval {
                scheduleSettle(after: settings.minimumInterval - elapsed, generation: gen)
                return
            }
        }
        guard !isCapturing else {
            scheduleSettle(after: 0.5, generation: gen)
            return
        }
        guard let directory = sessionDirectory, let windowID = activeWindowID else { return }
        lastChangeAt = nil
        isCapturing = true
        let job = CaptureJob(windowID: windowID, directory: directory, capturedAt: Date(), generation: gen)
        Task { [weak self] in
            guard let self else { return }
            do {
                let shot = try await self.runCapture(job: job, automatic: true)
                let stillActive = self.queue.sync { () -> Bool in
                    guard self.generation == gen else { return false }
                    self.isCapturing = false
                    return true
                }
                if stillActive, let shot { self.emit(.captured(shot)) }
            } catch {
                self.queue.sync {
                    if self.generation == gen {
                        self.isCapturing = false
                    }
                }
                let stillActive = self.queue.sync { self.generation == gen }
                if let captureError = error as? MeetingCaptureError {
                    switch captureError {
                    case .windowUnavailable:
                        await self.performStop(reason: .windowClosed, emitEvent: true, expectedGeneration: gen)
                    case .windowNotVisible:
                        await self.performStop(reason: .windowNotVisible, emitEvent: true, expectedGeneration: gen)
                    default:
                        if stillActive { self.emit(.failed(Self.describe(error))) }
                    }
                } else if stillActive {
                    self.emit(.failed(Self.describe(error)))
                }
            }
        }
    }

    // MARK: - 截图任务

    /// 对候选窗口做一次低分辨率探测；不保存文件，只判断是否有实际画面。
    /// 腾讯会议会同时存在多个底层窗口，必须用内容探测避开透明/空白浮窗。
    public func probeVisibleContent(windowID: CGWindowID) async -> Bool {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else { return false }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: Self.monitorConfiguration(for: window.frame))
            return Self.hasVisibleContent(image)
        } catch {
            return false
        }
    }

    private struct CaptureJob: Sendable {
        let windowID: CGWindowID
        let directory: URL
        let capturedAt: Date
        let generation: UUID
    }

    private func runCapture(job: CaptureJob, automatic: Bool) async throws -> MeetingScreenshot? {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw Self.mapError(error)
        }
        guard let window = content.windows.first(where: { $0.windowID == job.windowID }) else {
            throw MeetingCaptureError.windowUnavailable
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = Self.screenshotConfiguration(for: window.frame)
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw Self.mapError(error)
        }
        guard Self.hasVisibleContent(image) else {
            throw MeetingCaptureError.captureFailed("目标窗口当前没有可见画面，请将腾讯会议窗口切到前台后重试。")
        }
        let signature = Self.thumbnail(image).map(ViewSignature.init)
        return try queue.sync {
            guard generation == job.generation, sessionDirectory == job.directory, !expectingStop else { return nil }
            if automatic {
                guard running, autoCaptureEnabled else { return nil }
                if let signature, recentViews.reversed().contains(where: {
                    $0.matches(signature, distance: settings.duplicateDistance)
                }) { return nil }
            }
            let screenshot = try writePNG(image, to: job.directory, capturedAt: job.capturedAt)
            lastSavedAt = job.capturedAt
            if let signature {
                recentViews.append(signature)
                if recentViews.count > 256 { recentViews.removeFirst() }
            }
            return screenshot
        }
    }

    private func writePNG(_ image: CGImage, to directory: URL, capturedAt date: Date) throws -> MeetingScreenshot {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let base = "截图_" + Self.fileFormatter().string(from: date)
        var url = directory.appendingPathComponent(base + ".png")
        var index = 1
        while fm.fileExists(atPath: url.path) {
            index += 1
            url = directory.appendingPathComponent("\(base)_\(index).png")
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw MeetingCaptureError.captureFailed("无法创建截图文件。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MeetingCaptureError.captureFailed("截图保存失败。")
        }
        return MeetingScreenshot(url: url, capturedAt: date)
    }

    // MARK: - 工具

    private struct WindowInfo {
        let title: String
        let appName: String
        let bundleID: String
        let frame: CGRect
        init(_ window: SCWindow) {
            let trimmed = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            title = trimmed.isEmpty ? "未命名窗口" : trimmed
            appName = window.owningApplication?.applicationName ?? ""
            bundleID = window.owningApplication?.bundleIdentifier ?? ""
            frame = window.frame
        }
    }

    private static func monitorConfiguration(for frame: CGRect) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let width = 320
        let aspect = max(frame.height, 1) / max(frame.width, 1)
        var height = Int((CGFloat(width) * aspect).rounded())
        if height < 2 { height = 2 }
        if height % 2 != 0 { height += 1 }
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(seconds: 0.5, preferredTimescale: 600)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 3
        return config
    }

    private static func screenshotConfiguration(for frame: CGRect) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = displayBackingScale()
        let rawWidth = max(frame.width, 1) * scale
        let rawHeight = max(frame.height, 1) * scale
        let maxWidth: CGFloat = 2560
        let factor = rawWidth > maxWidth ? maxWidth / rawWidth : 1
        var width = Int((rawWidth * factor).rounded())
        var height = Int((rawHeight * factor).rounded())
        width -= width % 2
        height -= height % 2
        config.width = max(width, 2)
        config.height = max(height, 2)
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }

    /// 缩到 32×32 灰度后判断亮度方差；整张纯色/空白画面返回 false。
    public static func hasVisibleContent(_ image: CGImage) -> Bool {
        let width = 32, height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return true }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var sum = 0.0, sumSquares = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = 0.299 * Double(pixels[index]) + 0.587 * Double(pixels[index + 1]) + 0.114 * Double(pixels[index + 2])
            sum += luminance
            sumSquares += luminance * luminance
        }
        let count = Double(width * height)
        let mean = sum / count
        let variance = max(0, sumSquares / count - mean * mean)
        return variance.squareRoot() >= 1.5
    }

    private static func displayBackingScale() -> CGFloat {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 2 }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return 2 }
        let scales = displays.compactMap { display -> CGFloat? in
            guard let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return nil }
            return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
        }
        return scales.max() ?? 2
    }

    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let raw = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    private static func snapshot(from sampleBuffer: CMSampleBuffer) -> MeetingFrameSnapshot? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let count = bytesPerRow * height
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let pixels = [UInt8](UnsafeBufferPointer(start: bytes, count: count))
        return MeetingFrameSnapshot(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
    }

    private static func windowExists(_ id: CGWindowID) async -> Bool {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return true
        }
        return content.windows.contains { $0.windowID == id }
    }

    static func mapError(_ error: Error) -> MeetingCaptureError {
        if let error = error as? MeetingCaptureError { return error }
        let ns = error as NSError
        if ns.code == -3801 { return .permissionDenied }
        if ns.domain.contains("SCStreamError") || ns.domain.contains("SCError") {
            switch ns.code {
            case -3802, -3804, -3805, -3813, -3815:
                return .windowUnavailable
            case -3801:
                return .permissionDenied
            default:
                break
            }
        }
        return .captureFailed(ns.localizedDescription)
    }

    private static func describe(_ error: Error) -> String {
        (error as? MeetingCaptureError)?.errorDescription ?? error.localizedDescription
    }

    private static func sessionFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter
    }

    private static func fileFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss_SSS"
        return formatter
    }

    private func emit(_ event: MeetingCaptureEvent) {
        eventHandler(event)
    }
}

import AppKit
import Combine
import Foundation
import RecorderCore

/// 会议截图状态模型：窗口选择、监测控制、会话与截图浏览、系统生命周期收尾。
/// 与录音完全独立，不读取也不修改 RecorderModel 的状态。
@MainActor
final class MeetingCaptureModel: ObservableObject {
    @Published private(set) var windows: [MeetingCaptureWindow] = []
    var explicitWindow = false
    @Published var selectedWindowID: CGWindowID?
    @Published private(set) var isMonitoring = false
    @Published private(set) var isBusy = false
    @Published private(set) var statusText = "选择要监测的窗口，开始后会在画面变化时自动保存截图。"
    @Published private(set) var errorMessage: String?
    @Published private(set) var permissionDenied = false
    @Published var autoCapture: Bool = true {
        didSet {
            guard oldValue != autoCapture else { return }
            UserDefaults.standard.set(autoCapture, forKey: "meetingAutoCapture")
            engine.setAutoCaptureEnabled(autoCapture)
        }
    }
    @Published var changeThreshold: Double = 0.06 {
        didSet {
            let clamped = min(max(changeThreshold, 0.02), 0.20)
            if clamped != changeThreshold { changeThreshold = clamped; return }
            guard oldValue != clamped else { return }
            UserDefaults.standard.set(clamped, forKey: "meetingChangeThreshold")
            applySettings()
        }
    }
    @Published var minimumInterval: Double = 3 {
        didSet {
            let clamped = min(max(minimumInterval, 2), 10)
            if clamped != minimumInterval { minimumInterval = clamped; return }
            guard oldValue != clamped else { return }
            UserDefaults.standard.set(clamped, forKey: "meetingMinimumInterval")
            applySettings()
        }
    }
    /// 重复画面过滤：与已保存画面的指纹距离不超过该值时不重复截图。
    /// 0 表示最严格（几乎只过滤完全相同的画面），16 表示过滤更多近似画面。
    @Published var duplicateDistance: Double = 6 {
        didSet {
            let clamped = min(max(duplicateDistance, 0), 16)
            if clamped != duplicateDistance { duplicateDistance = clamped; return }
            guard oldValue != clamped else { return }
            UserDefaults.standard.set(clamped, forKey: "meetingDuplicateDistance")
            applySettings()
        }
    }
    @Published private(set) var sessions: [MeetingSession] = []
    @Published var selectedSessionID: String? {
        didSet { if oldValue != selectedSessionID { loadScreenshots() } }
    }
    @Published private(set) var screenshots: [MeetingScreenshot] = []
    weak var recorder: RecorderModel?
    @Published private(set) var currentSessionDirectory: URL? {
        didSet {
            if oldValue != currentSessionDirectory, let currentSessionDirectory {
                recorder?.rememberFolder(currentSessionDirectory)
            }
        }
    }
    @Published private(set) var lastCapturedAt: Date?

    var selectedSession: MeetingSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }
    var selectedWindow: MeetingCaptureWindow? {
        windows.first { $0.windowID == selectedWindowID }
    }
    var selectedWindowIsVisible: Bool { selectedWindow?.isOnScreen ?? false }
    var preferredVisibleTencentWindow: MeetingCaptureWindow? {
        windows.first { $0.isTencentMeeting && $0.isOnScreen }
    }
    var hiddenTencentWindowExists: Bool {
        windows.contains { $0.isTencentMeeting && !$0.isOnScreen }
    }
    var rootDirectory: URL { engine.rootDirectory }
    var currentFolder: URL? { selectedSession?.directory ?? currentSessionDirectory }

    private let engine: MeetingCaptureEngine
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    init(root: URL? = nil) {
        let defaults = UserDefaults.standard
        let rootURL = (root ?? MeetingCaptureEngine.defaultRoot()).standardizedFileURL
        autoCapture = defaults.object(forKey: "meetingAutoCapture") as? Bool ?? true
        let threshold = defaults.object(forKey: "meetingChangeThreshold") as? Double ?? 0.06
        changeThreshold = min(max(threshold, 0.02), 0.20)
        let interval = defaults.object(forKey: "meetingMinimumInterval") as? Double ?? 3
        minimumInterval = min(max(interval, 2), 10)
        let duplicate = defaults.object(forKey: "meetingDuplicateDistance") as? Double ?? 6
        duplicateDistance = min(max(duplicate, 0), 16)

        let relay = MeetingCaptureEventRelay()
        engine = MeetingCaptureEngine(root: rootURL) { event in relay.forward(event) }
        relay.handler = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }
        engine.setAutoCaptureEnabled(autoCapture)
        refreshSessions()
        installObservers()
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        for token in distributedObservers { DistributedNotificationCenter.default().removeObserver(token) }
    }

    // MARK: - 窗口

    func refreshWindows() async {
        do {
            let list = try await MeetingCaptureEngine.shareableWindows()
            windows = list
            permissionDenied = false
            errorMessage = nil
            if let current = selectedWindowID, list.contains(where: { $0.windowID == current }) {
                // 保持当前选择。
            } else {
                explicitWindow = false
                selectedWindowID = defaultWindow(in: list)?.windowID
            }
            if !isMonitoring {
                statusText = list.isEmpty
                    ? "没有找到可截图的窗口，请先打开腾讯会议或目标文档窗口。"
                    : "已找到 \(list.count) 个可截图窗口。"
            }
        } catch {
            report(error)
        }
    }

    // MARK: - 监测控制

    /// 一键会议记录用：刷新窗口后探测腾讯会议候选窗口，选择真正有画面的最大窗口。
    func chooseBestMeetingWindow() async -> MeetingCaptureWindow? {
        await refreshWindows()
        let candidates = windows.filter(\.isTencentMeeting)
        for candidate in candidates {
            if await engine.probeVisibleContent(windowID: candidate.windowID) {
                selectedWindowID = candidate.windowID
                return candidate
            }
        }
        let fallback = candidates.first
        if let fallback { selectedWindowID = fallback.windowID }
        return fallback
    }

    /// 参数一变就推给引擎，监测中也可立即生效。
    private func applySettings() {
        let current = engine.currentSettings
        engine.updateSettings(MeetingCaptureSettings(changeThreshold: changeThreshold,
                                                     minimumInterval: minimumInterval,
                                                     settleDelay: current.settleDelay,
                                                     duplicateDistance: Int(duplicateDistance.rounded())))
    }

    func startMonitoring() async {
        guard !isBusy, !isMonitoring else { return }
        guard let windowID = selectedWindowID else {
            statusText = "请先选择一个要监测的窗口。"
            errorMessage = "请先选择一个要监测的窗口。"
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let settings = MeetingCaptureSettings(changeThreshold: changeThreshold,
                                              minimumInterval: minimumInterval,
                                              duplicateDistance: Int(duplicateDistance.rounded()))
        do {
            try await engine.start(windowID: windowID, settings: settings)
            engine.setAutoCaptureEnabled(autoCapture)
            isMonitoring = true
            currentSessionDirectory = engine.currentSessionDirectory
            lastCapturedAt = nil
            refreshSessions()
            if let directory = currentSessionDirectory {
                selectedSessionID = sessionID(for: directory) ?? sessions.first?.id
                screenshots = MeetingCaptureEngine.screenshots(in: directory)
            }
            statusText = "正在监测画面变化，翻页稳定后会自动保存截图。"
            // 开始监测时先保存当前画面，避免首屏静止时用户以为没有截图。
            do {
                let initial = try await engine.captureNow(windowID: windowID)
                lastCapturedAt = initial.capturedAt
                screenshots.removeAll { $0.id == initial.id }
                screenshots.insert(initial, at: 0)
                statusText = "已开始监测，并保存当前画面。"
            } catch {
                statusText = "正在监测画面变化；当前窗口暂无可见画面，切换到会议画面后会自动保存。"
            }
        } catch {
            isMonitoring = false
            currentSessionDirectory = engine.currentSessionDirectory
            report(error)
        }
    }

    func stopMonitoring(reason: MeetingCaptureStopReason = .userRequested) async {
        guard isMonitoring || engine.currentSessionDirectory != nil else { return }
        isBusy = true
        defer { isBusy = false }
        await engine.stop(reason: reason)
        isMonitoring = false
        currentSessionDirectory = engine.currentSessionDirectory
        statusText = reason.message
        refreshSessions()
        selectedSessionID = sessions.first?.id
    }

    func captureNow() async {
        guard !isBusy else { return }
        guard let windowID = selectedWindowID ?? engine.currentWindowID else {
            statusText = "请先选择一个要截图的窗口。"
            errorMessage = "请先选择一个要截图的窗口。"
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let shot = try await engine.captureNow(windowID: windowID)
            currentSessionDirectory = engine.currentSessionDirectory
            lastCapturedAt = shot.capturedAt
            refreshSessions()
            if let directory = currentSessionDirectory {
                selectedSessionID = sessionID(for: directory) ?? sessions.first?.id
                var list = MeetingCaptureEngine.screenshots(in: directory)
                list.removeAll { $0.id == shot.id }
                list.insert(shot, at: 0)
                screenshots = list
            }
            statusText = "已保存 \(Self.timeText(shot.capturedAt))"
        } catch {
            report(error)
        }
    }

    /// 供 AppDelegate 退出前调用：结束仍在进行或尚未收尾的会话。
    func prepareForTermination() async {
        guard isMonitoring || engine.currentSessionDirectory != nil else { return }
        await engine.stop(reason: .userRequested)
        isMonitoring = false
        currentSessionDirectory = engine.currentSessionDirectory
        statusText = MeetingCaptureStopReason.userRequested.message
        refreshSessions()
    }

    // MARK: - 会话与截图

    func refreshSessions() {
        sessions = MeetingCaptureEngine.scanSessions(root: engine.rootDirectory)
        if sessions.isEmpty {
            selectedSessionID = nil
            screenshots = []
        } else if let id = selectedSessionID, sessions.contains(where: { $0.id == id }) {
            loadScreenshots()
        } else {
            selectedSessionID = sessions.first?.id
        }
    }

    func showLinked(_ paths: [String]) {
        selectedSessionID = sessions.first { paths.contains($0.directory.path) }?.id
        loadScreenshots()
    }

    func selectSession(_ session: MeetingSession) {
        selectedSessionID = session.id
        loadScreenshots()
    }

    /// 删除整个截图会话。正在监测时禁止删除当前会话，避免截图流继续写入已删除目录。
    func deleteSession(_ session: MeetingSession) async {
        if isMonitoring, session.directory.standardizedFileURL == currentSessionDirectory?.standardizedFileURL {
            errorMessage = "请先停止监测，再删除正在写入的截图会话。"
            return
        }
        if engine.currentSessionDirectory?.standardizedFileURL == session.directory.standardizedFileURL {
            await engine.stop(reason: .userRequested)
            currentSessionDirectory = engine.currentSessionDirectory
        }
        do {
            _ = try MeetingCaptureEngine.moveSessionToTrash(session.directory, root: engine.rootDirectory)
            if selectedSessionID == session.id { selectedSessionID = nil }
            refreshSessions()
            statusText = "截图会话已移到废纸篓，可在 Finder 中恢复。"
            errorMessage = nil
        } catch {
            errorMessage = "无法删除截图会话，未永久删除文件：\(error.localizedDescription)"
        }
    }

    func deleteScreenshot(_ screenshot: MeetingScreenshot) {
        do {
            _ = try MeetingCaptureEngine.moveToTrash(screenshot.url, root: engine.rootDirectory)
            loadScreenshots()
            statusText = "已移到废纸篓，可在 Finder 中恢复。"
            errorMessage = nil
        } catch {
            errorMessage = "无法移到废纸篓，未永久删除文件：\(error.localizedDescription)"
        }
    }

    func reveal(_ screenshot: MeetingScreenshot) {
        NSWorkspace.shared.activateFileViewerSelecting([screenshot.url])
    }

    func openCurrentFolder() {
        let folder = currentFolder ?? rootDirectory
        do {
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            NSWorkspace.shared.open(folder)
        } catch {
            errorMessage = "无法打开截图文件夹：\(error.localizedDescription)"
        }
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 事件与系统生命周期

    private func handle(_ event: MeetingCaptureEvent) {
        switch event {
        case .captured(let shot):
            lastCapturedAt = shot.capturedAt
            currentSessionDirectory = engine.currentSessionDirectory
            if let directory = currentSessionDirectory?.standardizedFileURL,
               shot.url.deletingLastPathComponent().standardizedFileURL == directory,
               selectedSessionID == sessionID(for: directory) {
                screenshots.removeAll { $0.id == shot.id }
                screenshots.insert(shot, at: 0)
            }
            statusText = "已自动保存 \(Self.timeText(shot.capturedAt)) 的截图。"
        case .failed(let message):
            statusText = "截图失败，监测仍在继续：\(message)"
        case .stopped(let reason):
            isMonitoring = false
            currentSessionDirectory = engine.currentSessionDirectory
            statusText = reason.message
            refreshSessions()
            selectedSessionID = sessions.first?.id
        }
    }

    private func installObservers() {
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.stopMonitoring(reason: .sleep) }
        })
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.stopMonitoring(reason: .screenLocked) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.screenParametersChanged() }
        })
    }

    private func screenParametersChanged() async {
        let previous = selectedWindowID
        await refreshWindows()
        guard isMonitoring, let previous else { return }
        if !windows.contains(where: { $0.windowID == previous }) {
            await stopMonitoring(reason: .displayDisconnected)
        }
    }

    private func loadScreenshots() {
        guard let session = selectedSession else {
            screenshots = []
            return
        }
        screenshots = MeetingCaptureEngine.screenshots(in: session.directory)
    }

    private func defaultWindow(in list: [MeetingCaptureWindow]) -> MeetingCaptureWindow? {
        // 核心已按“腾讯会议优先、大窗口优先”排序，首项就是最可能的会议内容窗口。
        list.first { $0.isTencentMeeting }
            ?? list.first { $0.isOnScreen }
            ?? list.first
    }

    private func sessionID(for directory: URL) -> String? {
        let target = directory.standardizedFileURL
        return sessions.first { $0.directory.standardizedFileURL == target }?.id
    }

    private func report(_ error: Error) {
        if error is CancellationError {
            errorMessage = "截图监测未能启动，请重试。"
            return
        }
        if let captureError = error as? MeetingCaptureError {
            if case .permissionDenied = captureError {
                permissionDenied = true
                errorMessage = nil
                statusText = "需要屏幕录制权限，请前往系统设置授权后重试。"
                return
            }
            errorMessage = captureError.errorDescription ?? captureError.localizedDescription
            return
        }
        errorMessage = error.localizedDescription
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static func timeText(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

/// 引擎事件进入模型的转发器：引擎要求初始化时提供回调，此时 self 尚未可用，先用它中转。
private final class MeetingCaptureEventRelay: @unchecked Sendable {
    var handler: (@Sendable (MeetingCaptureEvent) -> Void)?
    func forward(_ event: MeetingCaptureEvent) { handler?(event) }
}

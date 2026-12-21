import AppKit
import Combine
import ImageIO
import RecorderCore
import SwiftUI

/// 会议截图页面：与录音库并排，预览时仍可操作播放器。
struct MeetingCapturePage: View {
    @ObservedObject var model: MeetingCaptureModel

    @State private var showingControls = false
    @State private var showingAdvanced = false
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var review: ReviewStore
    @Binding var previewScreenshot: MeetingScreenshot?
    @State private var folded = true
    @State private var hidden = Set<String>()
    @State private var activeID: String?
    @State private var pendingDeletion: MeetingScreenshot?
    @State private var pendingSessionDeletion: MeetingSession?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let screenshot = previewScreenshot {
                ScreenshotPreview(screenshot: screenshot, screenshots: model.screenshots,
                    onSelect: { previewScreenshot = $0 },
                    onReveal: { model.reveal(screenshot) },
                    onClose: { previewScreenshot = nil },
                    onDelete: { previewScreenshot = nil; pendingDeletion = screenshot })
            } else {
                HStack {
                    Text("截图 \(model.screenshots.count) 张").font(.headline)
                    Spacer()
                    if !hidden.isEmpty {
                        Button(folded ? "展开相似图 +\(hidden.count)" : "折叠相似图") { folded.toggle() }.buttonStyle(.link).font(.caption)
                    }
                    Button {
                        if model.selectedWindowID == nil || (!model.isMonitoring && !model.explicitWindow) { showingControls = true }
                        else { Task { await model.captureNow() } }
                    } label: { Image(systemName: "camera") }.disabled(model.isBusy || recorder.paused).help("立即截图")
                    Button { showingControls.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                        .help("截图设置与历史会话")
                        .popover(isPresented: $showingControls) {
                            ScrollView { controlPanel.padding(16) }.frame(width: 380, height: 500)
                                .task { await model.refreshWindows() }
                        }
                }
                if model.reconnecting {
                    Text(recorder.paused ? "截图重连已暂停" : "正在寻找腾讯会议画面，找到后自动恢复截图…")
                        .font(.caption).foregroundStyle(.orange)
                } else if let error = model.errorMessage ?? recorder.captureNotice {
                    Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
                } else if model.isMonitoring || recorder.preparingScreens {
                    Text(recorder.preparingScreens ? "正在寻找目标窗口…" : (model.autoCapture ? "自动截图中 · " : "自动截图已暂停 · ") + (model.selectedWindow?.title ?? ""))
                        .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                } else if !model.screenshots.isEmpty {
                    Text(linked ? "点截图回听，点放大图标查看大图" : "独立截图会话 · 点图查看大图")
                        .font(.caption).foregroundStyle(.secondary)
                }
                screenshotArea
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.screenshots) { _, shots in
            if let previewScreenshot, !shots.contains(previewScreenshot) { self.previewScreenshot = nil }
        }
        .onChange(of: model.selectedSessionID) { _, _ in previewScreenshot = nil; folded = true; hidden = [] }
        .task(id: model.isMonitoring ? [] : model.screenshots) {
            guard !model.isMonitoring else { hidden = []; return }
            let shots = model.screenshots
            let task = Task.detached(priority: .utility) { Self.similarImages(shots) }
            let ids = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled { hidden = ids }
        }
        .alert(
            "将截图移到废纸篓？",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { screenshot in
            Button("移到废纸篓", role: .destructive) { model.deleteScreenshot(screenshot) }
            Button("取消", role: .cancel) {}
        } message: { screenshot in
            Text("“\(screenshot.url.lastPathComponent)”会移到废纸篓，可在 Finder 中恢复。")
        }
        .alert(
            "将整个截图会话移到废纸篓？",
            isPresented: Binding(get: { pendingSessionDeletion != nil }, set: { if !$0 { pendingSessionDeletion = nil } }),
            presenting: pendingSessionDeletion
        ) { session in
            Button("移到废纸篓", role: .destructive) {
                Task { await model.deleteSession(session) }
            }
            Button("取消", role: .cancel) {}
        } message: { session in
            let count = MeetingCaptureEngine.screenshots(in: session.directory).count
            Text("\(sessionLabel(session)) 中的 \(count) 张截图都会移到废纸篓，可在 Finder 中恢复。")
        }
    }

    // MARK: - 截图设置

    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("目标窗口").font(.headline)

            if model.windows.isEmpty {
                Text("尚未列出窗口。请先打开腾讯会议或目标文档，再点“刷新窗口”。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("目标窗口", selection: windowBinding) {
                    ForEach(model.windows) { window in
                        Text(windowLabel(window)).tag(Optional(window.windowID))
                    }
                }
                .labelsHidden()
                .disabled(model.isBusy || model.isMonitoring)

                if let selected = model.selectedWindow, !selected.isOnScreen {
                    Text("该窗口当前不在前台；仍会尝试截图，若画面为空请将其切到前台。")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.refreshWindows() }
                } label: {
                    Label("刷新窗口", systemImage: "arrow.clockwise")
                }
                .disabled(model.isBusy)
                Button("立即截图") {
                    model.explicitWindow = true
                    Task { await model.captureNow() }
                }.disabled(model.isBusy || recorder.paused || model.selectedWindowID == nil)
            }
            if let selected = model.selectedWindow, !model.explicitWindow && !model.isMonitoring {
                Button("使用所选窗口随录音截图") {
                    model.explicitWindow = true
                    model.selectedWindowID = selected.id
                    Task { await recorder.setScreens(true) }
                }.disabled(model.isBusy || recorder.paused)
            }
            Button(model.reconnecting ? "取消重连" : (model.isMonitoring ? "停止监测" : "开始监测")) {
                Task {
                    if model.isMonitoring || model.reconnecting {
                        await model.stopMonitoring()
                        if recorder.hasSession { await recorder.setScreens(false) }
                    } else {
                        model.autoCapture = true
                        if recorder.hasSession {
                            model.explicitWindow = true
                            await recorder.setScreens(true)
                        } else { await model.startMonitoring() }
                    }
                }
            }.disabled(model.isBusy || recorder.paused || (!model.isMonitoring && !model.reconnecting && model.selectedWindowID == nil))

            DisclosureGroup("高级", isExpanded: $showingAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("变化阈值（越小越敏感）")
                        Spacer()
                        Text("\(Int((model.changeThreshold * 100).rounded()))%")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $model.changeThreshold, in: 0.02...0.20)
                        .accessibilityLabel("变化阈值")
                    HStack {
                        Text("最小间隔")
                        Spacer()
                        Text("\(Int(model.minimumInterval)) 秒")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $model.minimumInterval, in: 2...10, step: 1)
                        .accessibilityLabel("最小保存间隔")
                    HStack {
                        Text("重复画面过滤")
                        Spacer()
                        Text("\(Int(model.duplicateDistance)) 级")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $model.duplicateDistance, in: 0...16, step: 1)
                        .accessibilityLabel("重复画面过滤")
                    Text("数值越大，越容易过滤工具栏变化和相似画面。若漏掉细微改动，可调低或点「立即截图」。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.isMonitoring {
                        Text("当前生效：阈值 \(Int((model.changeThreshold * 100).rounded()))%，最小间隔 \(Int(model.minimumInterval)) 秒，去重 \(Int(model.duplicateDistance)) 级")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 6)
            }

            Divider()

            Text(model.statusText)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = model.errorMessage {
                Text(error)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if model.permissionDenied {
                Label("需要屏幕录制权限，授权后可自动识别画面变化。", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("打开系统设置") { model.openPrivacySettings() }.font(.caption)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("历史截图会话").font(.headline)
                if !model.sessions.isEmpty {
                    Picker("历史截图", selection: sessionBinding) {
                        Text("选择会话").tag(String?.none)
                        ForEach(model.sessions) { session in
                            Text(sessionLabel(session)).tag(Optional(session.id))
                        }
                    }.labelsHidden().disabled(model.isMonitoring || model.isBusy)
                    if let session = model.selectedSession {
                        Button("删除截图会话", role: .destructive) {
                            showingControls = false
                            pendingSessionDeletion = session
                        }.disabled(model.isBusy || model.isMonitoring)
                    }
                }
                if let session = model.selectedSession {
                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.callout.weight(.medium))
                    Text(session.metadata.windowTitle.isEmpty ? session.metadata.appName : "\(session.metadata.appName) · \(session.metadata.windowTitle)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text("共 \(model.screenshots.count) 张截图")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("还没有截图会话").font(.caption).foregroundStyle(.secondary)
                }
                Button("打开截图文件夹", systemImage: "folder") { model.openCurrentFolder() }
                    .font(.caption)
            }
        }
    }

    // MARK: - 右侧截图区

    private var linked: Bool {
        guard !recorder.busy, let folder = model.selectedSession?.directory else { return false }
        return review.value.folders.contains(folder.path) && review.audio == recorder.playback.url
    }

    private func offset(_ shot: MeetingScreenshot) -> Double? {
        guard linked else { return nil }
        return review.value.offset(for: shot.capturedAt, duration: recorder.playback.duration)
    }

    private var screenshotArea: some View {
        let shots = model.screenshots.filter { !folded || !hidden.contains($0.id) }
        return Group {
            if shots.isEmpty {
                ContentUnavailableView {
                    Label("暂无截图", systemImage: "photo.on.rectangle")
                } description: {
                    Text("开启自动截图后随录音保存，也可选择历史会话。")
                } actions: {
                    Button("截图设置与历史会话") { showingControls = true }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 12) {
                            ForEach(recorder.busy ? shots : Array(shots.reversed())) { shot in
                                ScreenshotCard(screenshot: shot, offset: offset(shot),
                                    onOpen: {
                                        if let time = offset(shot) {
                                            recorder.playback.seek(to: time)
                                            if !recorder.playback.isPlaying { recorder.playback.play() }
                                        } else { previewScreenshot = shot }
                                    },
                                    onZoom: { previewScreenshot = shot },
                                    onReveal: { model.reveal(shot) },
                                    onDelete: { pendingDeletion = shot })
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(activeID == shot.id && linked ? Color.accentColor : .clear, lineWidth: 2))
                                .id(shot.id)
                            }
                        }.padding(3)
                    }
                    .onReceive(recorder.playback.$position) { position in
                        guard linked else { return }
                        let id = shots.first { (offset($0) ?? .infinity) <= position }?.id
                        if id != activeID {
                            activeID = id
                            if let id { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    nonisolated private static func similarImages(_ shots: [MeetingScreenshot]) -> Set<String> {
        var previous: MeetingCaptureEngine.ViewSignature?
        var result = Set<String>()
        for shot in shots.reversed() {
            if Task.isCancelled { break }
            let signature: MeetingCaptureEngine.ViewSignature? = autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(shot.url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary),
                      let frame = MeetingCaptureEngine.thumbnail(image) else { return nil }
                return MeetingCaptureEngine.ViewSignature(frame)
            }
            if let signature, previous?.matches(signature, distance: 12) == true { result.insert(shot.id) }
            else { previous = signature }
        }
        return result
    }

    // MARK: - 绑定与文案

    private var windowBinding: Binding<CGWindowID?> {
        Binding(
            get: { model.selectedWindowID },
            set: { newValue in if let newValue { model.explicitWindow = true; model.selectedWindowID = newValue } }
        )
    }

    private var sessionBinding: Binding<String?> {
        Binding(
            get: { model.selectedSessionID },
            set: { newValue in
                guard let newValue, let session = model.sessions.first(where: { $0.id == newValue }) else { return }
                model.selectSession(session)
            }
        )
    }

    private func windowLabel(_ window: MeetingCaptureWindow) -> String {
        let title = window.title.isEmpty ? "未命名窗口" : window.title
        let meeting = window.isTencentMeeting ? "（腾讯会议）" : ""
        let size = "（\(Int(window.frame.width))×\(Int(window.frame.height))）"
        let visibility = window.isOnScreen ? "" : "（不可见）"
        return "\(window.appName) · \(title)\(meeting)\(size)\(visibility)"
    }

    private func sessionLabel(_ session: MeetingSession) -> String {
        let windowName = session.metadata.windowTitle.isEmpty
            ? session.metadata.appName
            : session.metadata.windowTitle
        return "\(session.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(windowName)"
    }
}

// MARK: - 截图卡片与缩略图

private struct ScreenshotCard: View {
    let screenshot: MeetingScreenshot
    let offset: Double?
    let onOpen: () -> Void
    let onZoom: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onOpen) {
                ScreenshotThumbnail(url: screenshot.url)
                    .aspectRatio(16/9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            HStack(spacing: 6) {
                Text(offset.map(audioTimeText) ?? screenshot.capturedAt.formatted(date: .omitted, time: .standard))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: onZoom) { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption) }
                    .buttonStyle(.borderless).help("放大截图")
                Button(action: onDelete) {
                    Image(systemName: "trash").font(.caption)
                }
                .buttonStyle(.borderless)
                .help("移到废纸篓")
                .accessibilityLabel("删除截图")
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .contextMenu {
            Button("在 Finder 中显示", systemImage: "folder", action: onReveal)
            Button(role: .destructive, action: onDelete) {
                Label("移到废纸篓", systemImage: "trash")
            }
        }
        .accessibilityLabel("截图 \(screenshot.capturedAt.formatted(date: .abbreviated, time: .standard))")
    }
}

private struct ScreenshotThumbnail: View {
    let url: URL
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1))
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            thumbnail = nil
            if let cgImage = await ImageLoading.thumbnail(for: url, maxPixel: 480) {
                thumbnail = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
            }
        }
    }
}

// MARK: - 预览

private struct ScreenshotPreview: View {
    let screenshot: MeetingScreenshot
    let screenshots: [MeetingScreenshot]
    let onSelect: (MeetingScreenshot) -> Void
    let onReveal: () -> Void
    let onClose: () -> Void
    let onDelete: () -> Void

    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if let index = screenshots.firstIndex(of: screenshot) {
                    // 列表按时间倒序排列，往右看时间更晚的截图。
                    Button { onSelect(screenshots[index + 1]) } label: { Image(systemName: "chevron.left") }
                        .disabled(index + 1 >= screenshots.count).help("上一张")
                    Text("\(screenshots.count - index) / \(screenshots.count)").monospacedDigit()
                    Button { onSelect(screenshots[index - 1]) } label: { Image(systemName: "chevron.right") }
                        .disabled(index == 0).help("下一张")
                }
                Spacer()
                Text(screenshot.capturedAt.formatted(date: .abbreviated, time: .standard))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.06))
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 12) {
                Button("在 Finder 中显示", systemImage: "folder", action: onReveal)
                Button(role: .destructive, action: onDelete) {
                    Label("移到废纸篓", systemImage: "trash")
                }
                Spacer()
                Button("全部截图", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: screenshot.url) {
            image = nil
            if let cgImage = await ImageLoading.fullImage(for: screenshot.url), !Task.isCancelled {
                image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
            }
        }
    }
}

// MARK: - 后台图片加载

private enum ImageLoading {
    /// CGImage 不可变且解码完成，可安全跨线程传递。
    private struct LoadedImage: @unchecked Sendable {
        let cgImage: CGImage
    }

    static func thumbnail(for url: URL, maxPixel: Int) async -> CGImage? {
        await Task.detached(priority: .utility) { () -> LoadedImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return LoadedImage(cgImage: cgImage)
        }.value?.cgImage
    }

    static func fullImage(for url: URL) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { () -> LoadedImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return LoadedImage(cgImage: cgImage)
        }.value?.cgImage
    }
}

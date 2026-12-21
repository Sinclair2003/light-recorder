import SwiftUI
import AppKit
import RecorderCore
import UniformTypeIdentifiers

struct RecorderView: View {
    @EnvironmentObject var recorder: RecorderModel
    @EnvironmentObject var transcription: TranscriptionModel
    @EnvironmentObject var meetingCapture: MeetingCaptureModel
    @State private var preview: MeetingScreenshot?
    @State private var settings = false

    var body: some View {
        VStack(spacing: 0) {
            controls.padding(.horizontal, 20).padding(.vertical, 12)
            status
            HStack(spacing: 0) {
                RecordingLibraryView(recorder: recorder, playback: recorder.playback, transcription: transcription, materials: recorder.materials, live: live)
                    .frame(width: 214)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 21))
                    .overlay(RoundedRectangle(cornerRadius: 21).stroke(.white.opacity(0.24)))
                    .padding(.leading, 10)
                HStack(spacing: 0) {
                    ZStack {
                        if live {
                            livePanel
                        } else {
                            TranscriptionPanel(recorder: recorder, transcription: transcription, review: recorder.review, materials: recorder.materials)
                        }
                    }.frame(minWidth: 322, maxWidth: .infinity)
                    .frame(width: preview == nil ? nil : 0)
                    .clipped().opacity(preview == nil ? 1 : 0)
                    .disabled(preview != nil).accessibilityHidden(preview != nil)
                    if preview == nil { Divider().opacity(0.45).padding(.vertical, 20) }
                    MeetingCapturePage(model: meetingCapture, recorder: recorder, review: recorder.review, previewScreenshot: $preview)
                        .padding(12).frame(minWidth: 305, maxWidth: meetingCapture.screenshots.isEmpty ? 305 : .infinity)
                }
                .background(Color(nsColor: .textBackgroundColor).opacity(0.94), in: RoundedRectangle(cornerRadius: 21))
                .padding(.horizontal, 10)
            }
            if !live {
                PlaybackView(playback: recorder.playback, review: recorder.review, disabled: recorder.deletingRecording)
            }
        }
        .frame(minWidth: 940, minHeight: 620)
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                RadialGradient(colors: [Color(red:0.38,green:0.69,blue:1).opacity(0.25), .clear], center:.topLeading,startRadius:0,endRadius:620)
                RadialGradient(colors: [Color.blue.opacity(0.09), .clear],center:.bottomTrailing,startRadius:0,endRadius:460)
            }.ignoresSafeArea()
        }
        .onReceive(recorder.playback.$url) { url in
            guard recorder.review.audio != url else { return }
            preview = nil
            recorder.review.open(url)
            if !live { meetingCapture.showLinked(recorder.review.value.folders) }
            if let url, transcription.shownAudio != url { transcription.open(url) }
        }
        .onChange(of: live) { _, active in
            preview = nil
            if active { recorder.playback.pause() }
        }
        .onChange(of: recorder.hasSession) { _, active in if active { preview = nil } }
        .onChange(of: recorder.recordings.map(\.id), initial: true) { _, _ in
            if recorder.playback.url == nil, !recorder.busy, let first = recorder.recordings.first {
                recorder.selectRecording(first)
            }
        }
    }

    private var live: Bool { recorder.busy || meetingCapture.isMonitoring }

    private var livePanel: some View {
        VStack(spacing: 14) {
            MilkFrogBadge(size: 88)
            Label(recorder.busy ? recorder.phaseText : "正在监测窗口",
                  systemImage: recorder.busy ? "waveform" : "viewfinder")
                .font(.headline).foregroundStyle(.secondary)
            if recorder.busy {
                Text(recorder.timeText).font(.system(size: 38, weight: .medium, design: .rounded)).monospacedDigit()
            }
            HStack(spacing: 18) {
                if recorder.hasSession { Label("\(recorder.liveReview.marks.count) 个重点", systemImage: "star") }
                Label("\(meetingCapture.screenshots.count) 张截图", systemImage: "photo.stack")
            }.foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            HStack(spacing: 9) {
                MilkFrogBadge(size: 42)
                Text("轻录").font(.system(size: 19, weight: .semibold, design: .rounded))
            }.frame(width: 182, alignment: .leading)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text("录音来源").font(.caption).foregroundStyle(.secondary)
                Picker("录音来源", selection: Binding(get: { recorder.mode }, set: { mode in Task { await recorder.changeMode(mode) } })) {
                    ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("captureMode")
            }.frame(maxWidth: 348).disabled(!recorder.canConfigure)
            VStack(alignment: .leading, spacing: 4) {
                Text("麦克风").font(.caption).foregroundStyle(.secondary)
                Picker("麦克风", selection: Binding(get: { recorder.microphoneID }, set: { id in Task { await recorder.changeMicrophone(id) } })) {
                    Text("自动（优先内置）").tag("")
                    ForEach(recorder.microphones, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    if !recorder.microphoneID.isEmpty && !recorder.microphones.contains(where: { $0.uniqueID == recorder.microphoneID }) {
                        Text("已断开（自动回退）").tag(recorder.microphoneID)
                    }
                }.labelsHidden().frame(width: 162).help(recorder.microphoneStatus)
            }.disabled(!recorder.canConfigure || !recorder.mode.needsMicrophone)
            Toggle("自动截图", isOn: Binding(get: { recorder.pairScreens }, set: { enabled in Task { await recorder.setScreens(enabled) } }))
                .toggleStyle(.switch).controlSize(.small)
                .disabled(recorder.preparingScreens || meetingCapture.isBusy || !(recorder.recording || !recorder.busy))
                .help("随录音监测指定窗口，未指定时寻找腾讯会议。可在截图设置中更改目标。")
            if recorder.hasSession {
                Button("结束录音") { Task { await recorder.stop() } }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    .disabled(!(recorder.recording || recorder.paused) || recorder.changingControls || meetingCapture.isBusy)
            } else {
                Button { Task { await recorder.start() } } label: {
                    HStack(spacing: 8) {
                        Circle().fill(.red).frame(width: 11, height: 11).padding(3).background(.red.opacity(0.12), in: Circle())
                        Text(recorder.busy ? recorder.phaseText : "开始录音").fontWeight(.medium)
                    }.padding(.horizontal, 14).frame(height: 37).frogGlass()
                }.buttonStyle(.plain)
                    .disabled(recorder.busy || recorder.deletingRecording || recorder.preparingScreens || meetingCapture.isBusy)
                NextTimeOverrideControl().disabled(recorder.busy)
            }
            Button { settings.toggle() } label: { Image(systemName: "slider.horizontal.3").frame(width: 37,height: 37).frogGlass() }.buttonStyle(.plain)
                .help("保存位置、命名、自动转写和恢复").popover(isPresented: $settings) {
                    SettingsPane(recorder: recorder, transcription: transcription)
                }
        }
    }

    @ViewBuilder private var status: some View {
        if recorder.busy {
            HStack(spacing: 16) {
                Text(recorder.phaseText).foregroundStyle(recorder.paused ? Color.orange : .red)
                Text(recorder.timeText).monospacedDigit().font(.title3)
                if recorder.phase == .saving { ProgressView(value: recorder.progress) }
                if recorder.hasSession {
                    LevelMeter(title: "系统声音", icon: "speaker.wave.2", level: recorder.systemLevel, color: .blue, enabled: recorder.mode.needsSystem)
                    LevelMeter(title: "麦克风", icon: "mic", level: recorder.micLevel, color: .teal, enabled: recorder.mode.needsMicrophone)
                    Button("重点 \(recorder.liveReview.marks.count)", systemImage: "star") {
                        recorder.liveReview.marks.append(recorder.duration)
                    }.disabled(!recorder.recording)
                    Button(recorder.paused ? "继续" : "暂停", systemImage: recorder.paused ? "play" : "pause") {
                        Task { if recorder.paused { await recorder.resume() } else { await recorder.pause() } }
                    }.disabled(!recorder.canConfigure || recorder.preparingScreens)
                }
            }.padding(.horizontal, 18).padding(.bottom, 10)
        }
        if let error = recorder.errorMessage {
            HStack { Text(error).foregroundStyle(.red).textSelection(.enabled)
                Button("隐私设置") { recorder.openPrivacy() }
            }.font(.caption).padding(.bottom, 6)
        } else if recorder.busy, let notice = recorder.routeNotice {
            Text(notice).foregroundStyle(.secondary).font(.caption).padding(.bottom, 6)
        }
        if !recorder.recoveries.isEmpty && !recorder.busy {
            Button("有 \(recorder.recoveries.count) 段录音可恢复，打开设置") { settings = true }.buttonStyle(.link).padding(.bottom, 6)
        }
        MaterialsStatus(model: recorder.materials)
    }
}

private struct MaterialsStatus: View {
    @ObservedObject var model: MeetingMaterialsModel
    @State private var dismissed = false
    var body: some View {
        HStack {
            if let job = model.queue.current {
                ProgressView().controlSize(.small)
                Text("后台 · " + job.audio.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(model.status).lineLimit(1)
                if model.queue.waiting > 0 { Text("另有 \(model.queue.waiting) 段排队") }
                if model.canCancel { Button("停止本段转写") { model.cancelCurrent() }.buttonStyle(.link) }
            }
            else if !dismissed && (model.error != nil || model.outputFolder != nil) {
                Text(model.error ?? model.status)
                if let folder = model.outputFolder { Button("打开导出文件夹") { NSWorkspace.shared.open(folder) } }
                Button("关闭") { dismissed = true }.buttonStyle(.link)
            }
        }.font(.caption).onChange(of: model.isGenerating) { _, _ in dismissed = false }
    }
}
struct LevelMeter: View {
    let title: String
    let icon: String
    let level: Float
    let color: Color
    let enabled: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(enabled ? title : "\(title)（未启用）", systemImage: icon).font(.caption).foregroundStyle(.secondary)
            GeometryReader { proxy in
                Capsule().fill(color.opacity(0.12))
                Capsule().fill(color).frame(width: proxy.size.width * (enabled ? min(1, max(0, Double(level))) : 0))
            }.frame(height: 5)
        }.opacity(enabled ? 1 : 0.45)
    }
}

private enum AppArtwork {
    static let image: NSImage? = Bundle.main.url(forResource: "MilkFrog", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
}

struct MilkFrogBadge: View {
    let size: CGFloat
    var body: some View {
        if let icon = AppArtwork.image {
            Image(nsImage: icon).resizable().scaledToFill()
                .frame(width: size, height: size).scaleEffect(1.21)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.255, style: .continuous))
                .shadow(color: Color.blue.opacity(0.13), radius: 5, y: 2)
                .accessibilityLabel("奶蛙")
        }
    }
}

extension View {
    @ViewBuilder func frogGlass() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.35)))
                .shadow(color: .black.opacity(0.07), radius: 6, y: 2)
        }
    }
}

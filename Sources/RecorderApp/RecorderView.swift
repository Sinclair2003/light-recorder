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
    @AppStorage("autoGenerateMeetingMaterials") private var autoExport = true

    var body: some View {
        VStack(spacing: 0) {
            controls.padding(14)
            status
            Divider()
            HStack(spacing: 0) {
                RecordingLibraryView(recorder: recorder, playback: recorder.playback, transcription: transcription)
                    .frame(width: 212).background(.quaternary.opacity(0.35))
                Divider()
                HStack(spacing: 0) {
                    ZStack {
                        TranscriptionPanel(recorder: recorder, transcription: transcription, review: recorder.review)
                            .frame(minWidth: 322, maxWidth: .infinity)
                    }
                    .frame(width: preview == nil ? nil : 0)
                    .clipped().opacity(preview == nil ? 1 : 0)
                    .disabled(preview != nil).accessibilityHidden(preview != nil)
                    if preview == nil { Divider() }
                    MeetingCapturePage(model: meetingCapture, recorder: recorder, review: recorder.review, previewScreenshot: $preview)
                        .padding(12).frame(minWidth: 305, maxWidth: meetingCapture.screenshots.isEmpty ? 305 : .infinity)
                }
            }
            Divider()
            PlaybackView(playback: recorder.playback, review: recorder.review, disabled: recorder.busy || recorder.deletingRecording)
        }
        .frame(minWidth: 940, minHeight: 620)
        .onReceive(recorder.playback.$url) { url in
            guard recorder.review.audio != url else { return }
            preview = nil
            recorder.review.open(url)
            if !meetingCapture.isMonitoring { meetingCapture.showLinked(recorder.review.value.folders) }
            if let url, transcription.shownAudio != url { transcription.open(url) }
        }
        .onChange(of: recorder.hasSession) { _, active in if active { preview = nil } }
        .onChange(of: recorder.recordings.map(\.id), initial: true) { _, _ in
            if recorder.playback.url == nil, !recorder.busy, let first = recorder.recordings.first {
                recorder.selectRecording(first)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if let icon = AppArtwork.image { Image(nsImage: icon).resizable().frame(width: 38,height: 38) }
            Text("轻录").font(.title2.bold())
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text("录音来源").font(.caption).foregroundStyle(.secondary)
                Picker("录音来源", selection: Binding(get: { recorder.mode }, set: { mode in Task { await recorder.changeMode(mode) } })) {
                    ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("captureMode")
            }.disabled(!recorder.canConfigure)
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
                Button(recorder.busy ? recorder.phaseText : "开始录音", systemImage: "record.circle") { Task { await recorder.start() } }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    .disabled(recorder.busy || recorder.deletingRecording || transcription.isRunning || recorder.preparingScreens || recorder.materials.isGenerating || meetingCapture.isBusy)
            }
            Button { settings.toggle() } label: { Image(systemName: "gearshape") }.buttonStyle(.plain)
                .help("保存位置、自动转写和恢复").popover(isPresented: $settings) { preferences }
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
            Button("有 \(recorder.recoveries.count) 段录音可恢复，打开保存设置") { settings = true }.buttonStyle(.link).padding(.bottom, 6)
        }
        MaterialsStatus(model: recorder.materials)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存与转写").font(.headline)
            Text(recorder.destination.path).font(.caption).textSelection(.enabled)
            HStack {
                Button("更改保存位置…") { recorder.chooseDestination() }.disabled(recorder.busy)
                Button("刷新麦克风") { recorder.refreshDevices() }
            }
            Toggle("带截图的录音结束后自动转写并导出副本到桌面", isOn: $autoExport)
            if !transcription.engineAvailable {
                Button(transcription.installingEngine ? transcription.installStatus : "下载转写模型（约 2.2 GB）") { transcription.downloadEngine() }
                    .disabled(transcription.installingEngine)
            }
            Button("选择本地转写环境…") { transcription.selectEngine() }.disabled(transcription.isRunning)
            Text("关闭窗口后仍会录音。录音时暂停回放，避免重复收音。").font(.caption).foregroundStyle(.secondary)
            ForEach(recorder.recoveries) { item in
                HStack {
                    Text(dateTitle(item.info.createdAt) + " · " + audioTimeText(item.seconds))
                    Button("恢复保存") { Task { await recorder.recover(item) } }.disabled(recorder.busy || transcription.isRunning)
                }
            }
        }.padding(18).frame(width: 390)
    }
}

private struct MaterialsStatus: View {
    @ObservedObject var model: MeetingMaterialsModel
    @State private var dismissed = false
    var body: some View {
        HStack {
            if model.isGenerating { ProgressView().controlSize(.small); Text(model.status) }
            else if !dismissed && (model.error != nil || model.outputFolder != nil) {
                Text(model.error ?? model.status)
                if let folder = model.outputFolder { Button("打开桌面") { NSWorkspace.shared.open(folder) } }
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
    static let image: NSImage? = Bundle.main.url(forResource: "AppIcon", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
}

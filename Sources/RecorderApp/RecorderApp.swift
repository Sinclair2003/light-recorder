import SwiftUI
import AppKit
import RecorderCore

@main
struct LightRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var recorder = RecorderModel()
    @StateObject private var transcription = TranscriptionModel()
    @StateObject private var meetingCapture = MeetingCaptureModel()

    var body: some Scene {
        WindowGroup("轻录", id: "recorder") {
            RecorderView().environmentObject(recorder).environmentObject(transcription)
                .environmentObject(meetingCapture)
                .onAppear {
                    meetingCapture.recorder = recorder
                    recorder.capture = meetingCapture
                    recorder.transcription = transcription
                    delegate.recorder = recorder
                    delegate.transcription = transcription
                    delegate.meetingCapture = meetingCapture
                    delegate.applyWindowLayout()
                }
        }
        .defaultSize(width: 1190, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("打开录音文件夹") { NSWorkspace.shared.open(recorder.destination) }
            }
        }
        MenuBarExtra {
            MenuBarContent(recorder: recorder, transcription: transcription, meetingCapture: meetingCapture)
        } label: {
            if recorder.recording {
                Label("\(recorder.timeText)", systemImage: "record.circle.fill")
            } else if recorder.paused {
                Label("已暂停 \(recorder.timeText)", systemImage: "pause.circle.fill")
            } else {
                Label(recorder.phase == .saving ? "正在保存" : "轻录", systemImage: "waveform")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var recorder: RecorderModel?
    weak var transcription: TranscriptionModel?
    weak var meetingCapture: MeetingCaptureModel?
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "LightRecorder", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
    }

    func applyWindowLayout() {
        // Restore the two-column window once, then respect the user's resizing.
        guard UserDefaults.standard.integer(forKey: "uiLayoutVersion") < 6 else { return }
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("recorder") == true || $0.title == "轻录" }) else { return }
            window.setContentSize(NSSize(width: 1190, height: 760))
            window.center()
            UserDefaults.standard.set(6, forKey: "uiLayoutVersion")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recorder?.materials.isGenerating == true ||
            (recorder?.busy == true && transcription?.isRunning == true) {
            let alert = NSAlert()
            alert.messageText = "仍有后台任务"
            alert.informativeText = "请等待转写和素材导出完成，或在主窗口停止转写后再退出。"
            alert.runModal()
            return .terminateCancel
        }
        if let transcription, transcription.isRunning {
            let alert = NSAlert()
            alert.messageText = "转写正在进行"
            alert.informativeText = "停止转写后，已处理的文字会保留。"
            alert.addButton(withTitle: "继续转写")
            alert.addButton(withTitle: "停止并退出")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            transcription.cancelThen {
                Task { @MainActor in
                    // 转写与截图可能同时存在，退出前先收尾截图会话。
                    await self.meetingCapture?.prepareForTermination()
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        if let recorder, recorder.busy {
            if recorder.phase == .recording || recorder.paused, !terminating {
                terminating = true
                Task { @MainActor in
                    await recorder.stop(generateMaterials: false)
                    // 录音与截图可同时存在，退出前一并收尾截图会话。
                    await meetingCapture?.prepareForTermination()
                    terminating = false
                    // A failed export stays visible and recoverable instead of silently quitting.
                    sender.reply(toApplicationShouldTerminate: recorder.errorMessage == nil)
                }
                return .terminateLater
            }
            let alert = NSAlert()
            alert.messageText = "正在准备或保存录音"
            alert.informativeText = "请等待完成后退出。录音缓存会持续保留。"
            alert.runModal()
            return .terminateCancel
        }
        // 录音不在进行或保存中：只有截图监测或未收尾的手动截图会话需要先安全收尾。
        if meetingCapture?.isMonitoring == true || meetingCapture?.currentSessionDirectory != nil, !terminating {
            terminating = true
            Task { @MainActor in
                await meetingCapture?.prepareForTermination()
                terminating = false
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }
}

struct MenuBarContent: View {
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var transcription: TranscriptionModel
    @ObservedObject var meetingCapture: MeetingCaptureModel
    @Environment(\.openWindow) var openWindow

    var body: some View {
        Text("轻录 · \(recorder.phaseText)")
        Text(recorder.mode.title)
        if transcription.isRunning { Text("转写 Beta · \(transcription.status)") }
        if meetingCapture.isMonitoring { Text("会议截图 · 正在监测") }
        if recorder.hasSession { Text(recorder.timeText) }
        Button("显示录音窗口") {
            openWindow(id: "recorder")
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        Divider()
        if recorder.hasSession {
            Button(recorder.paused ? "继续录音" : "暂停录音") {
                Task { if recorder.paused { await recorder.resume() } else { await recorder.pause() } }
            }.disabled(!recorder.canConfigure)
            Button("结束并保存") { Task { await recorder.stop() } }
                .disabled((!recorder.recording && !recorder.paused) || recorder.changingControls)
        } else {
            Button("开始录音") { Task { await recorder.start() } }.disabled(recorder.busy || recorder.deletingRecording || recorder.preparingScreens || meetingCapture.isBusy)
        }
        Picker("录音来源", selection: Binding(get: { recorder.mode }, set: { value in Task { await recorder.changeMode(value) } })) {
            ForEach(CaptureMode.allCases) { mode in Text(mode.title).tag(mode) }
        }.disabled(!recorder.canConfigure)
        Button("打开录音文件夹") { NSWorkspace.shared.open(recorder.destination) }
        Divider()
        Button("退出轻录") { NSApplication.shared.terminate(nil) }
    }
}

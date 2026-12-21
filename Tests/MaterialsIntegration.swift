// 用临时转写结果测试应用层队列，无需设备、模型或用户录音。
import Foundation
import RecorderCore

@main
struct MaterialsIntegration {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let foreground = TranscriptionModel(storage: TranscriptionSettings(storageDirectory: root.path))
        let selected = root.appendingPathComponent("current.m4a")
        foreground.open(selected)
        let model = MeetingMaterialsModel()
        for n in 1...3 {
            let audio = root.appendingPathComponent("clip-\(n).m4a")
            let shots = root.appendingPathComponent("shots-\(n)")
            let transcripts = root.appendingPathComponent("asr-\(n)")
            let job = transcripts.appendingPathComponent(ReviewRecord.key(audio)).appendingPathComponent("test")
            let output = root.appendingPathComponent("out-\(n)")
            try fm.createDirectory(at: shots, withIntermediateDirectories: true)
            try fm.createDirectory(at: job, withIntermediateDirectories: true)
            try Data([UInt8(n)]).write(to: shots.appendingPathComponent("shot.png"))
            let document: [String: Any] = ["audio_file": audio.standardizedFileURL.path, "duration_seconds": 3,
                "completed_chunks": 1, "total_chunks": 1, "complete": true, "speaker_labels": false,
                "text": "clip-\(n)", "sentences": []]
            try JSONSerialization.data(withJSONObject: document).write(to: job.appendingPathComponent("baseline.json"))
            // 故意令第二段导出失败，第三段应继续执行。
            if n == 2 { try Data().write(to: output) }
            var settings = AppSettings.defaults(recordingDirectory: root.path, exportDirectory: output.path)
            settings.transcription.storageDirectory = transcripts.path
            model.enqueue(audio: audio, folders: [shots.path], meetingStart: Date(),
                          transcription: foreground, snapshot: settings.plannedStorage())
        }
        precondition(model.queue.waiting == 2)
        for _ in 0..<500 where model.isGenerating {
            try await Task.sleep(for: .milliseconds(10))
            precondition(foreground.shownAudio == selected.standardizedFileURL)
        }
        precondition(!model.isGenerating && model.error?.contains("clip-2.m4a") == true)
        for n in [1, 3] {
            let files = try fm.contentsOfDirectory(at: root.appendingPathComponent("out-\(n)"), includingPropertiesForKeys: nil)
            let text = try String(contentsOf: files.first { $0.pathExtension == "txt" }!, encoding: .utf8)
            let shot = try Data(contentsOf: files.first { $0.pathExtension == "png" }!)
            precondition(text == "clip-\(n)" && shot == Data([UInt8(n)]))
        }
        print("PASS: foreground selection, isolated transcripts and screenshots, continue after failure")
    }
}

import AppKit
import Foundation
import RecorderCore

/// 会议结束后：把转写文字和截图导出到用户配置的目录（默认桌面）。
/// 保留原会话，便于在应用内回看；截图处理方式（复制/移动）由设置决定。
@MainActor
final class MeetingMaterialsModel: ObservableObject {
    @Published private(set) var queue = MaterialsQueue()
    var isGenerating: Bool { queue.current != nil }
    @Published private(set) var canCancel = false
    private var worker: TranscriptionModel?
    func cancelCurrent() { worker?.cancel(); canCancel = false }
    @Published private(set) var status = ""
    @Published private(set) var outputFolder: URL?
    @Published private(set) var error: String?

    func enqueue(audio: URL, folders: [String], meetingStart: Date?,
                 transcription: TranscriptionModel, snapshot: StorageSnapshot? = nil) {
        let job = MaterialsJob(audio: audio, folders: folders, meetingStart: meetingStart,
                               snapshot: snapshot ?? SettingsStore.shared.settings.plannedStorage())
        guard queue.enqueue(job) else { return }
        error = nil
        outputFolder = nil
        Task {
            while let next = queue.current {
                await process(next, foreground: transcription)
                queue.finishCurrent()
            }
        }
    }

    private func process(_ job: MaterialsJob, foreground: TranscriptionModel) async {
        do {
            status = "等待手动转写完成"
            while foreground.isRunning || foreground.installingEngine {
                try await Task.sleep(for: .milliseconds(300))
            }
            let isolated = TranscriptionModel(storage: job.transcription)
            worker = isolated
            status = "正在转写…"
            let document = try await transcript(for: job.audio, transcription: isolated)
            status = "正在导出文字和截图…"
            let result = try await Task.detached(priority: .utility) {
                try Self.export(job, document: document)
            }.value
            outputFolder = result.0
            status = result.1
        } catch {
            let detail = job.audio.lastPathComponent + "：" + error.localizedDescription
            self.error = [self.error, detail].compactMap { $0 }.joined(separator: "\n")
            status = "素材整理未完成"
        }
        worker = nil
        if foreground.shownAudio == job.audio && !foreground.isRunning {
            foreground.open(job.audio)
        }
    }

    private func transcript(for audio: URL, transcription: TranscriptionModel) async throws -> TranscriptDocument {
        transcription.open(audio)
        if let existing = transcription.transcript, existing.complete, !transcription.sourceChanged,
           !existing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }
        transcription.start(audio: audio, recorderBusy: false)
        canCancel = transcription.isRunning
        defer { canCancel = false }
        while transcription.isRunning {
            status = transcription.status
            try await Task.sleep(for: .milliseconds(500))
        }
        guard transcription.shownAudio == audio.standardizedFileURL, let document = transcription.transcript, document.complete, !transcription.sourceChanged,
              !document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MaterialsError("转写未完成：\(transcription.error ?? transcription.status)")
        }
        return document
    }

    // MARK: - 写入导出目录

    nonisolated private static func export(_ job: MaterialsJob, document: TranscriptDocument) throws -> (URL, String) {
        let settings = job.materials
        let folder = try exportDirectory(settings.exportDirectory)
        let start = job.meetingStart ?? sessionStart(in: job.folders.first.map { URL(fileURLWithPath: $0) })
            ?? (try? job.audio.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let text = try writeTranscript(document, to: folder, template: settings.transcriptNameTemplate, date: start)
        var count = 0
        for path in job.folders {
            count += try exportScreenshots(from: URL(fileURLWithPath: path), to: folder,
                                           template: settings.screenshotNameTemplate, date: start,
                                           action: settings.screenshotAction)
        }
        return (folder, count == 0 ? "已导出：\(text.lastPathComponent)" : "已导出转写和 \(count) 张截图")
    }

    nonisolated private static func exportDirectory(_ path: String) throws -> URL {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { throw MaterialsError("无法写入导出目录：\(folder.path)") }
        return folder
    }

    nonisolated private static func writeTranscript(_ document: TranscriptDocument, to folder: URL, template: String, date: Date) throws -> URL {
        let base = NameTemplate.render(template, date: date)
        let target = StorageNaming.uniqueURL(in: folder, baseName: base, pathExtension: "txt")
        try Self.transcriptText(document).write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    nonisolated private static func exportScreenshots(from directory: URL?, to folder: URL,
                                    template: String, date: Date,
                                    action: ScreenshotExportAction) throws -> Int {
        guard let directory else { return 0 }
        // screenshots(in:) 返回新到旧，这里反过来按时间顺序编号。
        let shots = Array(MeetingCaptureEngine.screenshots(in: directory).reversed())
        guard !shots.isEmpty else { return 0 }
        var exported = 0
        for (index, shot) in shots.enumerated() {
            let base = NameTemplate.render(template, date: date, index: index + 1)
            let target = StorageNaming.uniqueURL(in: folder, baseName: base, pathExtension: "png")
            do {
                if action == .move { try FileManager.default.moveItem(at: shot.url, to: target) }
                else { try FileManager.default.copyItem(at: shot.url, to: target) }
                exported += 1
            } catch {
                // 单张失败不中断其余截图；会话目录不会删除，方便重试。
            }
        }
        if exported < shots.count { throw MaterialsError("已导出 \(exported)/\(shots.count) 张截图，未导出的原图保留在会议截图中。") }
        return exported
    }

    nonisolated private static func transcriptText(_ document: TranscriptDocument) -> String {
        guard !document.sentences.isEmpty else { return document.text }
        return document.sentences.map { sentence in
            let time = timeText(Double(sentence.start_ms) / 1000)
            return "[\(time)] \(sentence.text)"
        }.joined(separator: "\n")
    }

    nonisolated private static func sessionStart(in directory: URL?) -> Date? {
        guard let directory else { return nil }
        let url = directory.appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MeetingCaptureSession.self, from: data))?.startedAt
    }

    nonisolated private static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

private struct MaterialsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

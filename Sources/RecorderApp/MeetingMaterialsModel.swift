import AppKit
import Foundation
import RecorderCore

/// 会议结束后：把转写文字写到桌面，并导出本次截图的副本。
/// 保留原会话，便于在应用内回看。
@MainActor
final class MeetingMaterialsModel: ObservableObject {
    @Published private(set) var isGenerating = false
    @Published private(set) var status = ""
    @Published private(set) var outputFolder: URL?
    @Published private(set) var error: String?

    private let fileManager = FileManager.default

    func generate(audio: URL,
                  folders: [String],
                  meetingStart: Date?,
                  transcription: TranscriptionModel) async {
        guard !isGenerating else { return }
        isGenerating = true
        error = nil
        outputFolder = nil
        defer { isGenerating = false }

        do {
            status = "正在转写…"
            let transcript = try await transcript(for: audio, transcription: transcription)
            let desktop = try desktopDirectory()
            let start = meetingStart ?? Self.sessionStart(in: folders.first.map { URL(fileURLWithPath: $0) })
                ?? (try? audio.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            let stamp = Self.fileStamp(start)

            status = "正在写转写文字…"
            let textURL = try writeTranscript(transcript, to: desktop, stamp: stamp)

            status = "正在导出截图…"
            var exported = 0
            for path in folders {
                exported += try exportScreenshots(from: URL(fileURLWithPath: path), to: desktop, stamp: stamp, meetingStart: start)
            }
            outputFolder = desktop
            if exported > 0 {
                status = "已把转写文字和 \(exported) 张截图导出到桌面"
            } else {
                status = "转写文字已放到桌面：\(textURL.lastPathComponent)"
            }
        } catch {
            self.error = error.localizedDescription
            status = "素材整理失败"
        }
    }

    // MARK: - 转写

    private func transcript(for audio: URL, transcription: TranscriptionModel) async throws -> TranscriptDocument {
        if transcription.isRunning {
            guard transcription.runningAudio == audio.standardizedFileURL else {
                throw MaterialsError("已有另一个音频正在转写，请先等待或停止转写。")
            }
            while transcription.isRunning {
                status = "正在转写：\(transcription.status)"
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        } else {
            transcription.open(audio)
            if let existing = transcription.transcript,
               existing.complete,
               !transcription.sourceChanged,
               !existing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            transcription.start(audio: audio, recorderBusy: false)
            guard transcription.isRunning else {
                throw MaterialsError("无法启动转写：\(transcription.error ?? "未知错误")")
            }
            while transcription.isRunning {
                status = "正在转写：\(transcription.status)"
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        guard transcription.shownAudio == audio.standardizedFileURL, let document = transcription.transcript, document.complete, !transcription.sourceChanged,
              !document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MaterialsError("转写未完成：\(transcription.error ?? transcription.status)")
        }
        return document
    }

    // MARK: - 写入桌面

    private func desktopDirectory() throws -> URL {
        guard let desktop = fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first else {
            throw MaterialsError("找不到桌面文件夹。")
        }
        try fileManager.createDirectory(at: desktop, withIntermediateDirectories: true)
        return desktop
    }

    private func writeTranscript(_ document: TranscriptDocument, to folder: URL, stamp: String) throws -> URL {
        let target = Self.uniqueURL(in: folder, base: "转写_\(stamp)", extension: "txt")
        try Self.transcriptText(document).write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    private func exportScreenshots(from directory: URL?, to folder: URL,
                                 stamp: String, meetingStart: Date) throws -> Int {
        guard let directory else { return 0 }
        // screenshots(in:) 返回新到旧，这里反过来按时间顺序编号。
        let shots = Array(MeetingCaptureEngine.screenshots(in: directory).reversed())
        guard !shots.isEmpty else { return 0 }
        var exported = 0
        for (index, shot) in shots.enumerated() {
            let base = String(format: "截图_%@_%03d", stamp, index + 1)
            let target = Self.uniqueURL(in: folder, base: base, extension: "png")
            do {
                try fileManager.copyItem(at: shot.url, to: target)
                exported += 1
                status = "正在导出截图 \(exported)/\(shots.count)…"
            } catch {
                // 单张失败不中断其余截图；会话目录不会删除，方便重试。
            }
        }
        if exported < shots.count { throw MaterialsError("已导出 \(exported)/\(shots.count) 张截图，原图均保留在会议截图中。") }
        return exported
    }

    private static func uniqueURL(in folder: URL, base: String, extension ext: String) -> URL {
        let fm = FileManager.default
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var index = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base)_\(index)").appendingPathExtension(ext)
            index += 1
        }
        return url
    }

    private static func transcriptText(_ document: TranscriptDocument) -> String {
        guard !document.sentences.isEmpty else { return document.text }
        return document.sentences.map { sentence in
            let time = timeText(Double(sentence.start_ms) / 1000)
            let speaker = sentence.speaker.map { " · \($0)" } ?? ""
            return "[\(time)\(speaker)] \(sentence.text)"
        }.joined(separator: "\n")
    }

    private static func sessionStart(in directory: URL?) -> Date? {
        guard let directory else { return nil }
        let url = directory.appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MeetingCaptureSession.self, from: data))?.startedAt
    }

    private static func fileStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

private struct MaterialsError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

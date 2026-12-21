import Foundation
import Combine
import RecorderCore

@MainActor
final class ReviewStore: ObservableObject {
    @Published private(set) var value = ReviewRecord()
    @Published private(set) var audio: URL?
    @Published var error: String?
    private let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LightRecorder/Reviews", isDirectory: true)
    func open(_ url: URL?) {
        guard audio != url else { return }
        audio = nil
        value = ReviewRecord()
        error = nil
        guard let url else { return }
        do {
            value = try ReviewRecord.read(audio: url, root: root)
            audio = url
        } catch { self.error = "无法读取笔记和截图关联：" + error.localizedDescription }
    }
    func saveNew(_ data: ReviewRecord, audio: URL) {
        do { try data.write(audio: audio, root: root) }
        catch { self.error = "无法保存回看信息：" + error.localizedDescription }
    }
    func edit(_ change: (inout ReviewRecord) -> Void) {
        guard let audio else { return }
        change(&value)
        saveNew(value, audio: audio)
    }
    func mark(_ position: Double) {
        edit { record in
            if let i = record.marks.firstIndex(where: { abs($0 - position) < 0.1 }) {
                record.marks.remove(at: i)
            } else {
                record.marks.append(position)
                record.marks.sort()
            }
        }
    }
}

func dateTitle(_ date: Date) -> String {
    date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: .current))
}

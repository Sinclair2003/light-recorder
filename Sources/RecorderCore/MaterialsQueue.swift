import Foundation

/// 录音结束时固定输入。队首的任务执行完毕（包括失败）才出队。
public struct MaterialsJob: Sendable, Equatable {
    public let audio: URL
    public let folders: [String]
    public let meetingStart: Date?
    public let materials: MaterialsSettings
    public let transcription: TranscriptionSettings

    public init(audio: URL, folders: [String], meetingStart: Date?, snapshot: StorageSnapshot) {
        self.audio = audio.standardizedFileURL
        self.folders = folders
        self.meetingStart = meetingStart
        self.materials = snapshot.materials ?? MaterialsSettings(exportDirectory: snapshot.directory)
        self.transcription = snapshot.transcription ?? TranscriptionSettings()
    }
}

public struct MaterialsQueue {
    private var jobs: [MaterialsJob] = []
    public init() {}
    public var current: MaterialsJob? { jobs.first }
    public var waiting: Int { max(0, jobs.count - 1) }

    /// 仅空队列收到首个任务时启动消费者。
    public mutating func enqueue(_ job: MaterialsJob) -> Bool {
        jobs.append(job)
        return jobs.count == 1
    }

    public mutating func finishCurrent() { jobs.removeFirst() }
}

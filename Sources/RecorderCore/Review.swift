import Foundation
import CryptoKit

/// The screenshot date and the audio epoch share a wall clock. Only retained audio
/// intervals contribute to the seek position.
public struct ReviewRecord: Codable, Equatable, Sendable {
    public var began: Date?
    public var folders: [String] = []
    public var pauses: [ClosedRange<Date>] = []
    public var marks: [Double] = []
    public var notes = ""
    public init(began: Date? = nil) { self.began = began }

    public func offset(for date: Date, duration: Double) -> Double? {
        guard let began, date >= began else { return nil }
        var seconds = date.timeIntervalSince(began)
        for pause in pauses where pause.lowerBound <= date {
            if date < pause.upperBound { return nil }
            seconds -= pause.upperBound.timeIntervalSince(pause.lowerBound)
        }
        return seconds >= 0 && seconds < duration ? seconds : nil
    }

    public static func key(_ audio: URL) -> String {
        SHA256.hash(data: Data(audio.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func write(audio: URL, root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: root.appendingPathComponent(Self.key(audio)+".json"), options: .atomic)
    }

    public static func read(audio: URL, root: URL) throws -> Self {
        let file = root.appendingPathComponent(key(audio)+".json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }
}

public struct TranscriptSearch {
    public struct Hit {
        public let row: Int
        public let range: Range<String.Index>
    }
    public let matches: [Hit]
    public let byRow: [Int: [Int]]
    public init(lines: [String], query: String) {
        var hits: [Hit] = []
        var map: [Int: [Int]] = [:]
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            for (i, text) in lines.enumerated() {
                var from = text.startIndex
                while from < text.endIndex,
                      let range = text.range(of: key, options: [.caseInsensitive, .widthInsensitive], range: from..<text.endIndex),
                      range.upperBound > from {
                    map[i, default: []].append(hits.count)
                    hits.append(Hit(row: i, range: range))
                    from = range.upperBound
                }
            }
        }
        matches = hits
        byRow = map
    }
}

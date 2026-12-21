import Foundation
import CryptoKit

/// Downloads pinned release assets into an isolated staging directory.
enum EngineInstaller {
    struct Asset {
        let file: String
        let sha256: String
        let label: String
        let destination: String
    }
    static let version = "v0.7.0"
    static let assets: [Asset] = [
        Asset(file: "runtime.zip", sha256: "1abef38e293e773185bcae999d09425483eb0957e40cb808061a748a60b5c694", label: "转写运行环境", destination: ""),
        Asset(file: "asr.zip", sha256: "cf43ece6ef8f3f7573290f4441cb0bd71692c2a6a209f20f762d1a6de46e2a4f", label: "语音识别模型", destination: "FunASREngine/.cache/modelscope/models"),
        Asset(file: "punc.zip", sha256: "b84b87feca6768c994c92c9bf2ee8e509027418b766b23d696c695000ad0568b", label: "标点模型", destination: "FunASREngine/.cache/modelscope/models")
    ]
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LightRecorder/Engines/\(version)/FunASREngine", isDirectory: true)
    }

    static func install(parent: URL = root.deletingLastPathComponent().deletingLastPathComponent(),
                        baseURL: URL = URL(string: "https://github.com/Sinclair2003/light-recorder/releases/download/")!,
                        assets: [Asset] = assets,
                        progress: @escaping @MainActor @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        for (index, asset) in assets.enumerated() {
            try Task.checkCancellation()
            await progress("正在下载\(asset.label)（\(index + 1)/\(assets.count)）")
            // Reuse the original, checksum-pinned ASR and punctuation archives.
            let release = asset.file == "runtime.zip" ? version : "v0.6.1"
            let url = baseURL.appendingPathComponent(release).appendingPathComponent(asset.file)
            let (temporary, response) = try await URLSession.shared.download(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw InstallError.message("下载\(asset.label)失败，请检查网络后重试。")
            }
            let archive = stage.appendingPathComponent(asset.file)
            try fm.moveItem(at: temporary, to: archive)
            await progress("正在校验\(asset.label)…")
            let actual = try await Task.detached(priority: .utility) { try hash(archive) }.value
            guard actual == asset.sha256 else { throw InstallError.message("\(asset.label)校验失败，请重试。") }
            let destination = stage.appendingPathComponent(asset.destination, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            await progress("正在安装\(asset.label)…")
            try await Task.detached(priority: .utility) { try extract(archive, to: destination) }.value
            try fm.removeItem(at: archive)
        }
        let stagedRoot = stage.appendingPathComponent("FunASREngine", isDirectory: true)
        guard TranscriptionModel.engineIsValid(stagedRoot) else { throw InstallError.message("转写环境不完整，请重试。") }
        let versionDir = parent.appendingPathComponent(version, isDirectory: true)
        if fm.fileExists(atPath: versionDir.path) {
            throw InstallError.message("已存在转写环境，请检查后重试。")
        }
        try fm.moveItem(at: stage, to: versionDir)
        return versionDir.appendingPathComponent("FunASREngine", isDirectory: true)
    }

    private static func hash(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { digest.update(data: data) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func extract(_ archive: URL, to destination: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-x", "-k", archive.path, destination.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw InstallError.message("解压转写环境失败，请检查磁盘空间。") }
    }
    enum InstallError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
    }
}

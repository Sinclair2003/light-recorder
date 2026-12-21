import AppKit
import SwiftUI
import RecorderCore
import UniformTypeIdentifiers

struct RecordingLibraryView: View {
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var playback: PlaybackController
    @ObservedObject var transcription: TranscriptionModel
    @ObservedObject var materials: MeetingMaterialsModel
    let live: Bool
    @State private var pending: RecordingEntry?
    @State private var query = ""
    @State private var hits = Set<URL>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("录音库").font(.headline)
                Spacer()
                Button { recorder.refreshLibrary() } label: { Image(systemName: "arrow.clockwise") }.help("刷新录音库")
                Button { NSWorkspace.shared.open(recorder.destination) } label: { Image(systemName: "folder") }.help("打开录音文件夹")
                Button { importAudio() } label: { Image(systemName: "plus") }.help("导入音频").disabled(blocked)
            }.buttonStyle(.borderless)
            TextField("搜索日期或转写内容", text: $query).textFieldStyle(.roundedBorder)
            if let warning = recorder.libraryWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(recorder.imported, id: \.self) { url in
                        if query.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(query) || hits.contains(url) {
                            row(url, url.deletingPathExtension().lastPathComponent, "导入音频")
                        }
                    }
                    ForEach(recorder.recordings) { item in
                        if query.isEmpty || item.title.localizedCaseInsensitiveContains(query) || dateTitle(item.createdAt).contains(query) || hits.contains(item.url) {
                            row(item.url, item.title.hasPrefix("录音_") ? dateTitle(item.createdAt) : item.title,
                                [item.duration.map(audioTimeText) ?? "时长未知",item.modeTitle,item.interruption == nil ? nil : "中断"].compactMap{$0}.joined(separator:" · "))
                            .contextMenu {
                                Button("在 Finder 中显示") { recorder.reveal(item) }
                                Button("移到废纸篓", role: .destructive) { pending = item }.disabled(blocked || materials.isGenerating)
                            }
                        }
                    }
                    if recorder.recordings.isEmpty && recorder.imported.isEmpty { VStack(spacing: 16) { MilkFrogBadge(size: 78); Text("暂无录音").foregroundStyle(.secondary) }.padding(.top, 48) }
                }
            }
        }.padding(12)
        .task(id: query) {
            hits = []
            guard !query.isEmpty else { return }
            let key = query
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let urls = recorder.imported + recorder.recordings.map(\.url)
            let matches = await transcription.searchLibrary(key, urls: urls)
            if !Task.isCancelled { hits = matches }
        }
        .alert("将录音移到废纸篓？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("移到废纸篓", role: .destructive) { Task { await recorder.trashRecording(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in Text("“\(item.title)”将移到废纸篓，截图、笔记和转写文字会保留。") }
    }

    private var blocked: Bool { live || recorder.deletingRecording || transcription.isRunning }

    private func row(_ url: URL, _ title: String, _ details: String) -> some View {
        let selected = !live && url == playback.url
        return Button {
            if !selected { _ = playback.load(url) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                HStack {
                    Text(details).font(.caption).lineLimit(1)
                    Spacer()
                    if selected { Image(systemName: "waveform") }
                }.foregroundStyle(selected ? Color.accentColor : .secondary)
            }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color(nsColor: .textBackgroundColor).opacity(0.8) : .clear, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(blocked && !selected).help(url.path)
    }

    private func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK, let url = panel.url?.standardizedFileURL {
            if !recorder.recordings.contains(where: { $0.url == url }) && !recorder.imported.contains(url) { recorder.imported.insert(url, at: 0) }
            query = ""
            _ = playback.load(url)
        }
    }
}

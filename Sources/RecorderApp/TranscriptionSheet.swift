import SwiftUI
import RecorderCore

struct TranscriptionPanel: View {
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var transcription: TranscriptionModel
    @ObservedObject var review: ReviewStore
    @ObservedObject var materials: MeetingMaterialsModel
    @State private var tab = 0
    @State private var query = ""
    @State private var cursor = 0
    @State private var search = TranscriptSearch(lines: [], query: "")
    @State private var lines: [TranscriptSentence] = []
    @State private var origins: [[TranscriptSentence]] = []
    @FocusState private var searching: Bool

    private var ready: Bool { !recorder.busy && !recorder.deletingRecording && !transcription.sourceChanged }
    private var selected: RecordingEntry? { recorder.recordings.first { $0.url == review.audio } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = review.error { Text(error).foregroundStyle(.red) }
            if let audio = review.audio {
                HStack {
                    Text(selected.map { $0.title.hasPrefix("录音_") ? dateTitle($0.createdAt) : $0.title } ?? audio.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 19, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer()
                    actions(audio)
                }
                if let entry = selected, entry.interruption != nil || !entry.notices.isEmpty {
                    DisclosureGroup("录音提示") {
                        ScrollView { Text(([entry.interruption].compactMap{$0}+entry.notices).joined(separator:"\n")).textSelection(.enabled) }.frame(maxHeight: 72)
                    }.font(.caption)
                }
                if transcription.installingEngine {
                    HStack { ProgressView().controlSize(.small); Text(transcription.installStatus) }.font(.caption)
                }
                if transcription.isRunning {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(transcription.status).lineLimit(1)
                        Button("停止转写") { transcription.cancel() }.disabled(transcription.cancelling)
                    }.font(.caption)
                }
                if let error = transcription.error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                if transcription.sourceChanged { Text("音频已变化，请重新转写后再定位。").font(.caption).foregroundStyle(.orange) }
                if transcription.transcript?.complete == false { Text("转写未完成，已保留部分文字。").font(.caption).foregroundStyle(.orange) }
                HStack(spacing: 18) {
                    ForEach(0..<3) { i in
                        Button(["转写","重点 \(review.value.marks.count)","笔记"][i]) { tab = i }
                            .buttonStyle(.plain).foregroundStyle(tab == i ? Color.accentColor : .secondary)
                            .fontWeight(tab == i ? .semibold : .regular)
                    }
                    Spacer()
                    Button { tab = 0; searching = true } label: { Image(systemName: "magnifyingglass") }
                        .keyboardShortcut("f", modifiers: .command).buttonStyle(.plain).help("搜索当前转写 ⌘F")
                }.padding(.vertical, 3)
                Divider()
                if tab == 2 {
                    TextEditor(text: Binding(get: { review.value.notes }, set: { text in review.edit { $0.notes = text } }))
                        .font(.body).scrollContentBackground(.hidden)
                } else if tab == 1 {
                    marks
                } else if lines.isEmpty {
                    ContentUnavailableView { Label(materials.queue.current?.audio == audio.standardizedFileURL ? "正在后台整理" : transcription.isRunning ? "正在转写" : (transcription.transcript == nil ? "暂无转写" : "未检测到语音"), systemImage: "text.alignleft") } description: {
                        if !transcription.engineAvailable { Text("首次使用需下载约 2.2 GB 的转写环境和模型，完成后可离线转写。") }
                    } actions: {
                        if !transcription.isRunning && !materials.isGenerating {
                            Button(transcription.engineAvailable ? "开始转写" : "下载转写模型") {
                                if transcription.engineAvailable { transcription.start(audio: audio, recorderBusy: recorder.busy) }
                                else { transcription.downloadEngine() }
                            }.buttonStyle(.borderedProminent).disabled(recorder.busy || materials.isGenerating || transcription.installingEngine)
                        }
                    }
                } else {
                    transcript
                }
            } else {
                ContentUnavailableView(recorder.busy ? "正在录音" : "选择一段录音", systemImage: "waveform", description: Text("录音保存后可在这里转写和回听。"))
            }
        }
        .padding(19).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: review.audio, initial: true) { _, _ in tab = 0; query = ""; reload() }
        .onChange(of: transcription.revision) { _, _ in reload() }

    }

    private func reload() {
        guard let doc = transcription.transcript, doc.audio_file == review.audio?.standardizedFileURL.path else {
            lines = []; origins = []; active = nil; find()
            return
        }
        // VAD sometimes returns a single character. Group for display only.
        var groups: [[TranscriptSentence]] = []
        var current: [TranscriptSentence] = []
        var count = 0
        for sentence in doc.sentences where !sentence.text.isEmpty {
            if let last = current.last, let first = current.first,
               sentence.start_ms - last.end_ms > 1800 || sentence.start_ms - first.start_ms > 12000 ||
               count + sentence.text.count > 58 || (count >= 22 && "。！？!?".contains(last.text.last ?? " ")) {
                groups.append(current)
                current = []
                count = 0
            }
            current.append(sentence)
            count += sentence.text.count
        }
        if !current.isEmpty { groups.append(current) }
        if groups.isEmpty {
            groups = doc.text.split(separator: "\n").map { [TranscriptSentence(start_ms: -1, end_ms: -1, text: String($0))] }
        }
        origins = groups
        lines = groups.map { group in
            TranscriptSentence(start_ms: group[0].start_ms, end_ms: group.last!.end_ms,
                               text: group.map(\.text).joined())
        }
        active = activeRow(recorder.playback.position)
        find()
    }

    private func seekTime(_ row: Int) -> Double {
        let initial = Double(lines[row].start_ms) / 1000
        guard search.matches.indices.contains(cursor), search.matches[cursor].row == row else { return initial }
        let match = search.matches[cursor].range.lowerBound
        var offset = lines[row].text.utf8.distance(from: lines[row].text.startIndex, to: match)
        for part in origins[row] {
            if offset < part.text.utf8.count { return Double(part.start_ms) / 1000 }
            offset -= part.text.utf8.count
        }
        return initial
    }

    private func find() {
        cursor = 0
        search = TranscriptSearch(lines: lines.map(\.text), query: query)
    }

    private func actions(_ audio: URL) -> some View {
        Menu {
            Button("复制文字") { transcription.copyText() }.disabled(lines.isEmpty)
            Button("导出 TXT…") { transcription.exportText() }.disabled(lines.isEmpty)
            Button("导出 JSON…") { transcription.exportJSON() }.disabled(lines.isEmpty)
            Button("转写并导出素材") {
                materials.enqueue(audio: audio, folders: review.value.folders, meetingStart: review.value.began, transcription: transcription)
            }.disabled(recorder.busy || transcription.isRunning || materials.isGenerating)
            Divider()
            if !transcription.engineAvailable {
                Button("下载转写模型") { transcription.downloadEngine() }.disabled(transcription.installingEngine)
            }
            Button("重新转写") { transcription.start(audio: audio, recorderBusy: recorder.busy) }
                .disabled(recorder.busy || transcription.isRunning || materials.isGenerating || !transcription.engineAvailable)
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([audio]) }
        } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
    }

    private var marks: some View {
        ScrollView {
            if review.value.marks.isEmpty { Text("点击星标添加重点").foregroundStyle(.secondary).padding() }
            ForEach(Array(review.value.marks.enumerated()), id: \.offset) { index, time in
                HStack {
                    Button { play(time) } label: {
                        Text(audioTimeText(time)).monospacedDigit()
                        Text(lines.last { $0.start_ms >= 0 && Double($0.start_ms) <= time * 1000 }?.text ?? "录音重点").lineLimit(2)
                    }.buttonStyle(.plain).disabled(recorder.busy)
                    Spacer()
                    Button { review.edit { $0.marks.remove(at: index) } } label: { Image(systemName: "star.fill").foregroundStyle(.orange) }.buttonStyle(.plain)
                }.padding(6)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func play(_ time: Double) {
        guard !recorder.busy, time >= 0, time < recorder.playback.duration else { return }
        recorder.playback.seek(to: time)
        if !recorder.playback.isPlaying { recorder.playback.play() }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 6) {
                TextField("搜索当前转写", text: $query)
                    .textFieldStyle(.roundedBorder).focused($searching)
                    .onSubmit { move(NSEvent.modifierFlags.contains(.shift) ? -1 : 1, proxy) }
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Text(search.matches.isEmpty ? "无匹配" : "\(cursor + 1)/\(search.matches.count)").monospacedDigit().font(.caption)
                    Button { move(-1, proxy) } label: { Image(systemName: "chevron.up") }.disabled(search.matches.isEmpty)
                    Button { move(1, proxy) } label: { Image(systemName: "chevron.down") }.disabled(search.matches.isEmpty)
                    Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                }
            }.buttonStyle(.borderless)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(lines.indices, id: \.self) { i in
                        row(i).id(i)
                    }
                }
            }
            .onChange(of: query) { _, _ in find(); showMatch(proxy) }
            .onReceive(recorder.playback.$position.map { time in activeRow(time) }.removeDuplicates()) { i in
                if i != active { active = i; if query.isEmpty, let i, recorder.playback.isPlaying { proxy.scrollTo(i, anchor: .center) } }
            }
        }
    }

    @State private var active: Int?
    private func activeRow(_ time: Double) -> Int? {
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(lines[mid].start_ms) <= time * 1000 { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 && lines[lo-1].start_ms >= 0 ? lo-1 : nil
    }

    private func move(_ direction: Int, _ proxy: ScrollViewProxy) {
        let n = search.matches.count
        guard n > 0 else { return }
        cursor = (cursor+n+direction)%n
        showMatch(proxy)
    }
    private func showMatch(_ proxy: ScrollViewProxy) {
        guard search.matches.indices.contains(cursor) else { return }
        proxy.scrollTo(search.matches[cursor].row, anchor: .center)
    }

    private func highlighted(_ i: Int) -> AttributedString {
        let text = lines[i].text
        var result = AttributedString(text)
        for id in search.byRow[i] ?? [] {
            if let range = Range(search.matches[id].range, in: result) {
                result[range].backgroundColor = id == cursor ? Color.orange : Color.yellow.opacity(0.65)
                result[range].foregroundColor = Color.black
            }
        }
        return result
    }

    private func row(_ i: Int) -> some View {
        let time = seekTime(i)
        let marked = review.value.marks.contains { abs($0-time) < 0.1 }
        return HStack(alignment: .top, spacing: 6) {
            Button { if ready { play(time) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if time >= 0 {
                        Text(audioTimeText(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                    Text(highlighted(i)).font(.system(size: 14)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .contextMenu { Button("复制这段文字") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lines[i].text, forType: .string) } }
            if time >= 0 {
                Button { review.mark(time) } label: { Image(systemName: marked ? "star.fill" : "star").foregroundStyle(marked ? Color.orange : Color.secondary) }
                    .buttonStyle(.plain).disabled(transcription.sourceChanged)
            }
        }.padding(.vertical, 5).padding(.horizontal, 6)
        .background(active == i ? Color.blue.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

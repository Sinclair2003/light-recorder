import SwiftUI
import RecorderCore
import AVFoundation

struct PlaybackView: View {
    @ObservedObject var playback: PlaybackController
    @ObservedObject var review: ReviewStore
    let disabled: Bool
    @State private var peaks: [CGFloat] = []

    var body: some View {
        VStack(spacing: 4) {
            if let error = playback.error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack(spacing: 12) {
                Text("回放").foregroundStyle(.secondary).font(.caption)
                Button { playback.seek(to: playback.position - 10) } label: { Image(systemName: "gobackward.10").font(.title3) }
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 36)).foregroundStyle(.primary)
                }.accessibilityLabel(playback.isPlaying ? "暂停播放" : "播放")
                Button { playback.seek(to: playback.position + 10) } label: { Image(systemName: "goforward.10").font(.title3) }
                Text(audioTimeText(playback.position)).monospacedDigit().font(.caption)
                timeline
                Text(audioTimeText(playback.duration)).monospacedDigit().font(.caption)
                Picker("倍速", selection: $playback.rate) {
                    ForEach([Float(0.75),1,1.25,1.5,2],id:\.self) { Text("\($0.formatted())×").tag($0) }
                }.labelsHidden().frame(width: 72)
                Button("重点", systemImage: "star") { review.mark(playback.position) }.disabled(review.audio == nil)
                Image(systemName: "speaker.wave.2").foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(playback.volume) }, set: { playback.volume = Float($0) }), in: 0...1)
                    .frame(width: 72).accessibilityLabel("播放音量")
            }.buttonStyle(.borderless).disabled(disabled || playback.duration == 0)
        }.padding(.horizontal, 17).padding(.vertical, 9).frogGlass().padding(.horizontal, 20).padding(.vertical, 12)
        .task(id: playback.url) {
            peaks = []
            guard let url = playback.url else { return }
            let task = Task.detached(priority: .utility) { Self.waveform(url) }
            let values = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled { peaks = values }
        }
    }

    private var timeline: some View {
        GeometryReader { g in
            let duration = max(playback.duration, 0.001)
            Canvas { context, size in
                let count = max(1, Int(size.width / 4))
                for i in 0..<count {
                    let x = Double(i) / Double(count)
                    let h = peaks.isEmpty ? 2 : max(2, peaks[Int(Double(peaks.count)*x)] * 32)
                    let rect = CGRect(x: x * size.width, y: (size.height-h)/2, width: 2.6, height: h)
                    context.fill(Path(roundedRect:rect,cornerRadius:1), with: .color(x*duration < playback.position ? .accentColor : .secondary.opacity(0.38)))
                }
                for mark in review.value.marks {
                    context.fill(Path(ellipseIn: CGRect(x: size.width*mark/duration-3,y:0,width:6,height:6)), with: .color(.orange))
                }
                context.fill(Path(CGRect(x:size.width*playback.position/duration,y:6,width:2,height:36)),with:.color(.accentColor))
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                if !disabled && g.size.width > 0 { playback.seek(to: duration*gesture.location.x/g.size.width) }
            })
            .accessibilityRepresentation {
                Slider(value: Binding(get: { playback.position }, set: { playback.seek(to:$0) }),in:0...duration).accessibilityLabel("播放进度")
            }
        }.frame(height: 46)
    }

    // Bounded sample windows avoid decoding hours of audio before the library is usable.
    nonisolated private static func waveform(_ url: URL) -> [CGFloat] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) else { return [] }
        var values: [CGFloat] = []
        for i in 0..<320 {
            if Task.isCancelled { return [] }
            file.framePosition = file.length * Int64(i) / 320
            guard (try? file.read(into: buffer, frameCount: 2048)) != nil, let data = buffer.floatChannelData else { return [] }
            var peak: Float = 0
            for j in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[0][j])) }
            values.append(CGFloat(peak.squareRoot()))
        }
        let scale = max(values.max() ?? 0, 0.01)
        return values.map { $0 / scale }
    }
}

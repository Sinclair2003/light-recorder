import SwiftUI
import AppKit
import RecorderCore

/// 设置面板：录音保存、素材导出、转写与截图存储、恢复。
struct SettingsPane: View {
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var transcription: TranscriptionModel
    @ObservedObject private var settings = SettingsStore.shared
    @State private var nameTemplateField = ""
    @State private var transcriptTemplateField = ""
    @State private var screenshotTemplateField = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack { MilkFrogBadge(size: 32); Text("设置").font(.headline) }

                recordingSection
                Divider()
                materialsSection
                Divider()
                storageSection
                Divider()
                transcriptionSection
                Divider()
                recoverySection
                Text("关闭窗口后仍会录音。录音时暂停回放，避免重复收音。").font(.caption).foregroundStyle(.secondary)
            }.padding(18).frame(width: 430)
        }.frame(height: 520)
            .onAppear {
                nameTemplateField = settings.settings.recording.nameTemplate
                transcriptTemplateField = settings.settings.materials.transcriptNameTemplate
                screenshotTemplateField = settings.settings.materials.screenshotNameTemplate
            }
            .onChange(of: settings.settings.recording.nameTemplate) { _, value in
                if nameTemplateField != value { nameTemplateField = value }
            }
    }

    // MARK: - 录音保存

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("录音保存").font(.subheadline.weight(.semibold))
            Text(settings.settings.recording.directory).font(.caption).textSelection(.enabled)
            HStack {
                Button("更改保存位置…") { recorder.chooseDestination() }.disabled(recorder.busy)
                Spacer()
                Picker("归档层级", selection: archiveBinding) {
                    ForEach(ArchiveDepth.allCases) { depth in Text(depth.title).tag(depth) }
                }.frame(width: 150)
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("录音命名模板", text: $nameTemplateField)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { applyTemplate() }
                Text("可用变量：{日期时间} {日期} {时间} {年} {月} {日} {时} {分} {秒} {uuid} {来源} {中断}").font(.caption2).foregroundStyle(.secondary)
                Text("示例：" + NameTemplate.render(nameTemplateField, date: Date(), uuid: "A1B2C3", mode: .both) + ".m4a")
                    .font(.caption.monospacedDigit()).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("恢复默认命名") {
                        settings.update { $0.recording.nameTemplate = NameTemplate.defaultRecording }
                        nameTemplateField = NameTemplate.defaultRecording
                    }.buttonStyle(.link).font(.caption)
                    Spacer()
                    Button("应用命名模板") { applyTemplate() }.disabled(nameTemplateField == settings.settings.recording.nameTemplate)
                }
            }
        }
    }

    private func applyTemplate() {
        let trimmed = nameTemplateField.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.update { $0.recording.nameTemplate = trimmed }
        nameTemplateField = trimmed
    }

    private var archiveBinding: Binding<ArchiveDepth> {
        Binding(get: { settings.settings.recording.archiveDepth },
                set: { value in settings.update { $0.recording.archiveDepth = value } })
    }

    // MARK: - 素材导出

    private var materialsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自动转写与素材导出").font(.subheadline.weight(.semibold))
            Toggle("录音结束后自动转写并导出文字和已有截图", isOn: Binding(
                get: { settings.settings.materials.autoGenerate },
                set: { value in settings.update { $0.materials.autoGenerate = value } }))
            Text("导出到：" + settings.settings.materials.exportDirectory).font(.caption).textSelection(.enabled)
            HStack {
                Button("更改导出位置…") { chooseExportDirectory() }
                Spacer()
                Picker("截图处理", selection: Binding(
                    get: { settings.settings.materials.screenshotAction },
                    set: { value in settings.update { $0.materials.screenshotAction = value } })) {
                    ForEach(ScreenshotExportAction.allCases) { action in Text(action.title).tag(action) }
                }.frame(width: 150)
            }
            templateRow("转写命名", field: $transcriptTemplateField, defaultTemplate: NameTemplate.defaultTranscript) { value in
                settings.update { $0.materials.transcriptNameTemplate = value }
            }
            templateRow("截图命名", field: $screenshotTemplateField, defaultTemplate: NameTemplate.defaultScreenshot) { value in
                settings.update { $0.materials.screenshotNameTemplate = value }
            }
        }
    }

    private func templateRow(_ title: String, field: Binding<String>, defaultTemplate: String, commit: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 56, alignment: .leading)
            TextField(title, text: field)
                .textFieldStyle(.roundedBorder).font(.caption)
                .onSubmit { commit(field.wrappedValue) }
            Button("完成") { commit(field.wrappedValue) }.buttonStyle(.link)
            if field.wrappedValue != defaultTemplate {
                Button("默认") {
                    field.wrappedValue = defaultTemplate
                    commit(defaultTemplate)
                }.buttonStyle(.link)
            }
        }
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "导出到这里"; panel.message = "选择转写文字与截图的导出文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            settings.update { $0.materials.exportDirectory = url.path }
        }
    }

    // MARK: - 转写与截图存储

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("存储位置").font(.subheadline.weight(.semibold))
            storageRow(title: "转写结果",
                       path: settings.settings.transcription.storageDirectory,
                       defaultHint: "默认（应用数据目录）",
                       choose: { url in settings.update { $0.transcription.storageDirectory = url.path } },
                       reset: { settings.update { $0.transcription.storageDirectory = nil } })
            storageRow(title: "截图会话",
                       path: settings.settings.screenshots.storageDirectory,
                       defaultHint: "默认（图片/轻录截图）",
                       choose: { url in settings.update { $0.screenshots.storageDirectory = url.path } },
                       reset: { settings.update { $0.screenshots.storageDirectory = nil } })
            Text("更改截图会话目录后需重启应用生效；历史转写结果在原目录仍可回看。").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func storageRow(title: String, path: String?, defaultHint: String,
                           choose: @escaping (URL) -> Void, reset: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 56, alignment: .leading)
            Text(path ?? defaultHint).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(path == nil ? Color.secondary : .primary).textSelection(.enabled)
            Spacer()
            Button("更改…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                if panel.runModal() == .OK, let url = panel.url { choose(url) }
            }
            if path != nil { Button("恢复默认") { reset() }.buttonStyle(.link) }
        }
    }

    // MARK: - 转写环境

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("转写环境").font(.subheadline.weight(.semibold))
            if !transcription.engineAvailable {
                Button(transcription.installingEngine ? transcription.installStatus : "下载转写模型（约 2.2 GB）") { transcription.downloadEngine() }
                    .disabled(transcription.installingEngine)
            }
            HStack {
                Button("选择本地转写环境…") { transcription.selectEngine() }.disabled(transcription.isRunning)
                Button("刷新麦克风") { recorder.refreshDevices() }
            }
        }
    }

    // MARK: - 恢复

    @ViewBuilder private var recoverySection: some View {
        if !recorder.recoveries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("可恢复的录音").font(.subheadline.weight(.semibold))
                ForEach(recorder.recoveries) { item in
                    HStack {
                        Text(dateTitle(item.info.createdAt) + " · " + audioTimeText(item.seconds))
                            .font(.caption).monospacedDigit()
                        Button("恢复保存") { Task { await recorder.recover(item) } }
                            .disabled(recorder.busy || transcription.isRunning)
                    }
                }
            }
        }
    }
}

/// 「仅下次」入口：下一次录音一次性覆盖保存目录与自动转写，开始录音后自动恢复默认。
struct NextTimeOverrideControl: View {
    @ObservedObject private var settings = SettingsStore.shared
    @State private var showing = false

    private var override: NextSessionOverride { settings.settings.nextSessionOverride ?? NextSessionOverride() }

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 37)
                .frogGlass()
                .overlay(alignment: .topTrailing) {
                    if hasOverride {
                        Circle().fill(.orange).frame(width: 7, height: 7).padding(6)
                    }
                }
        }.buttonStyle(.plain)
            .help("仅下次：临时更改下一次录音的保存位置或自动转写")
            .popover(isPresented: $showing) { NextTimePanel() }
    }

    private var hasOverride: Bool { !override.isEmpty }
}

private struct NextTimePanel: View {
    @ObservedObject private var settings = SettingsStore.shared

    private enum AutoChoice: String, CaseIterable, Identifiable {
        case follow, on, off
        var id: String { rawValue }
        var title: String {
            switch self { case .follow: return "跟随默认设置"; case .on: return "本次开启"; case .off: return "本次关闭" }
        }
    }

    private var override: NextSessionOverride { settings.settings.nextSessionOverride ?? NextSessionOverride() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("仅下次生效").font(.headline)
            HStack {
                Text("本次保存到").font(.caption).frame(width: 64, alignment: .leading)
                Text(override.directory ?? "跟随默认设置")
                    .font(.caption).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(override.directory == nil ? Color.secondary : .primary)
                Spacer()
                Button("更改…") { chooseDirectory() }
                if override.directory != nil {
                    Button("清除") { settings.setOverride { $0.directory = nil } }.buttonStyle(.link)
                }
            }
            Picker("自动转写并导出素材", selection: Binding(
                get: { autoChoice(from: override.autoGenerate) },
                set: { value in settings.setOverride { $0.autoGenerate = value == .follow ? nil : value == .on } })) {
                ForEach(AutoChoice.allCases) { choice in Text(choice.title).tag(choice) }
            }.pickerStyle(.segmented)
            Text("启动失败时保留本次设置，成功开始录音后恢复默认。中断恢复仍按本次录音的设置导出。")
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(16).frame(width: 380)
    }

    private func autoChoice(from value: Bool?) -> AutoChoice {
        value == nil ? .follow : value! ? .on : .off
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "保存到这里"; panel.message = "仅这一次录音保存到该文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            settings.setOverride { $0.directory = url.path }
        }
    }
}

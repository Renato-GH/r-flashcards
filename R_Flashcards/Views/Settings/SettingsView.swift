//
//  SettingsView.swift
//  R-Flashcards
//
//  设置：生成（提供方、密钥、默认语言）、语音、同步与数据
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            Form {
                DisplaySettingsSection()
                GenerationSettingsSection()
                VoiceSettingsSection()
                // 不常用的项目默认折叠，标题行右侧显示摘要
                Section(appHeader: "More") {
                    SyncSettingsGroup()
                    HelpGroup()
                    AboutGroup()
                }
            }
            .formStyle(.grouped)
            // iOS：下拉列表即可收起键盘（Form 默认不会）
            .scrollDismissesKeyboard(.interactively)
            // 设置中的信息可选择复制
            .textSelection(.enabled)
            .navigationTitle("Settings")
        }
    }
}

// MARK: - 显示

private struct DisplaySettingsSection: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            LabeledContent("Text Size") {
                HStack {
                    TextField("Text Size", value: $settings.fontSize, format: .number.precision(.fractionLength(0)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: AppConfig.Layout.numberFieldWidth)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Text("pt").foregroundStyle(.secondary)
                    Stepper("Text Size", value: $settings.fontSize, in: AppConfig.Display.fontSizeRange, step: AppConfig.Display.fontSizeStep)
                        .labelsHidden()
                }
            }
            Button("Restore Default Text Size") { settings.resetFontSize() }
                .disabled(settings.fontSize == AppConfig.Display.defaultFontSize)
        } header: {
            Text("Display").sectionHeaderFont()
        } footer: {
            Text(footer).sectionFooterFont()
        }
    }

    private var footer: String {
        let range = "\(Int(AppConfig.Display.minimumFontSize))–\(Int(AppConfig.Display.maximumFontSize)) pt"
        #if os(macOS)
        return String(localized: "Range: \(range). Type a number, or press ⌘+ / ⌘- to adjust it and ⌘0 to reset it.")
        #else
        return String(localized: "Range: \(range). You can type a number.")
        #endif
    }
}

// MARK: - 生成

private struct GenerationSettingsSection: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            AppPicker("Default Language", selection: $settings.defaultLanguage, current: settings.defaultLanguage?.displayName ?? String(localized: "Automatic")) {
                Text("Automatic").tag(Language?.none)
                ForEach(Language.allCases) { Text($0.displayName).tag(Language?.some($0)) }
            }
            ForEach($settings.providers) { $provider in
                ProviderRow(provider: $provider,
                            isPrimary: settings.enabledProviders.first?.id == provider.id,
                            canMoveUp: settings.providers.first?.id != provider.id) {
                    move(provider.id)
                }
            }
        } header: {
            Text("Generation").sectionHeaderFont()
        } footer: {
            Text("Providers are used in order: the first one turned on is the main one, and the next takes over if it fails. Keys are stored only in the keychain.").sectionFooterFont()
        }
    }

    private func move(_ id: String) {
        guard let i = services.settings.providers.firstIndex(where: { $0.id == id }), i > 0 else { return }
        services.settings.providers.swapAt(i, i - 1)
    }
}

private struct ProviderRow: View {
    @Environment(AppServices.self) private var services
    @Binding var provider: LLMProviderConfig
    let isPrimary: Bool
    let canMoveUp: Bool
    let moveUp: () -> Void

    /// 预留的提供方不可启用
    private var isReserved: Bool { AppConfig.LLM.reservedProviderIDs.contains(provider.id) }

    var body: some View {
        AppDisclosureGroup {
            // 提供方必须有 Base URL：清空时保留原值
            TextField("Base URL", text: Binding(url: Binding(get: { provider.baseURL },
                                                              set: { if let url = $0 { provider.baseURL = url } })))
            TextField("Model", text: $provider.model)
            TextField("Reasoning Effort (leave empty to omit)", text: Binding(nonBlank: $provider.reasoningEffort))
            SecretField(title: "API Key", account: provider.keychainAccount)
        } label: {
            HStack {
                Toggle(isOn: $provider.enabled) {
                    VStack(alignment: .leading) {
                        Text(provider.displayName)
                        Text(isReserved ? String(localized: "\(provider.model) (reserved, not available yet)") : provider.model)
                            .appFont(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(isReserved)
                if isPrimary { Text("Main").appFont(.caption).foregroundStyle(.tint) }
                if canMoveUp {
                    Button("Move Up", systemImage: "arrow.up", action: moveUp).labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }
    }
}

/// 写入钥匙串的密钥输入框；只显示「已设置」，不回显密钥
struct SecretField: View {
    @Environment(AppServices.self) private var services
    let title: String
    let account: String
    @State private var value = ""
    @State private var isSet = false
    @State private var message: String?

    var body: some View {
        HStack {
            SecureField(isSet ? String(localized: "\(title) (saved)") : title, text: $value)
                .onSubmit(save)
            Button("Save", action: save).disabled(value.isBlank)
            if isSet {
                Button("Clear", role: .destructive) {
                    do {
                        try services.secrets.delete(account: account)
                        message = nil
                    } catch {
                        message = String(localized: "Couldn’t clear: \(error.localizedDescription)")
                    }
                    refresh()
                }
            }
        }
        .onAppear(perform: refresh)
        if let message { Text(message).appFont(.caption).foregroundStyle(Color.dangerText) }
    }

    private func refresh() {
        do {
            isSet = try services.secrets.read(account: account) != nil
        } catch {
            isSet = false
            message = String(localized: "Couldn’t read the keychain: \(error.localizedDescription)")
        }
    }

    private func save() {
        // 回车提交时「保存」按钮的 disabled 不起作用：空输入不能把已保存的密钥覆盖掉
        guard !value.isBlank else { return }
        do {
            try services.secrets.write(value.trimmingCharacters(in: .whitespacesAndNewlines), account: account)
            value = ""
            message = nil
        } catch {
            message = String(localized: "Save failed: \(error.localizedDescription)")
        }
        refresh()
    }
}

// MARK: - 语音

private struct VoiceSettingsSection: View {
    @Environment(AppServices.self) private var services
    @State private var newCandidate = ""

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            ForEach(Language.allCases) { language in
                VoiceProfileEditor(language: language)
            }
            SecretField(title: "StepFun API Key", account: AppConfig.Speech.StepFun.keychainAccount)
            AppDisclosureGroup("Custom StepFun Voices") {
                // macOS 的 Form 没有滑动删除：每行一个显式删除按钮
                ForEach(settings.stepFunVoiceCandidates, id: \.self) { id in
                    HStack {
                        Text(id).appFont(.callout, design: .monospaced)
                        Spacer()
                        Button("Delete \(id)", systemImage: "minus.circle", role: .destructive) {
                            settings.stepFunVoiceCandidates.removeAll { $0 == id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("New Voice ID", text: $newCandidate)
                    Button("Add") {
                        let id = newCandidate.trimmingCharacters(in: .whitespaces)
                        if !id.isEmpty, !settings.stepFunVoiceCandidates.contains(id) { settings.stepFunVoiceCandidates.append(id) }
                        newCandidate = ""
                    }
                    .disabled(newCandidate.isBlank)
                }
            }
        } header: {
            Text("Voices").sectionHeaderFont()
        } footer: {
            Text("If a cloud voice fails, the system voice is used instead. Personal Voice works in English only.").sectionFooterFont()
        }
    }
}

private struct VoiceProfileEditor: View {
    @Environment(AppServices.self) private var services
    let language: Language
    /// 试听时回退到系统语音的原因（配置是否生效一目了然）
    @State private var previewMessage: String?
    @State private var previewing = false
    /// 代次：只显示最新一次试听的结果（在途结果回来时不覆盖切换后的界面）
    @State private var previewGeneration = 0

    private var profile: Binding<VoiceProfile> {
        Binding(get: { services.settings.voiceProfile(for: language) },
                set: { services.settings.voiceProfiles[language] = $0 })
    }

    var body: some View {
        AppDisclosureGroup {
            AppPicker("Engine", selection: Binding(get: { VoiceVendor(profile.wrappedValue) }, set: { setVendor($0) }), current: VoiceVendor(profile.wrappedValue).title) {
                ForEach(VoiceVendor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            switch VoiceVendor(profile.wrappedValue) {
            case .system:
                SystemVoicePicker(language: language, voiceID: profile.voiceID)
            case .stepFun:
                AppPicker("Available Voices", selection: profile.voiceID, current: profile.wrappedValue.voiceID) {
                    let custom = services.settings.stepFunVoiceCandidates.filter { !AppConfig.Speech.StepFun.presetVoiceIDs.contains($0) }
                    Section("Custom") {
                        ForEach(custom, id: \.self) { Text($0).tag($0) }
                    }
                    Section("Included in Plan") {
                        ForEach(AppConfig.Speech.StepFun.presetVoiceIDs, id: \.self) { Text($0).tag($0) }
                    }
                    if !(custom + AppConfig.Speech.StepFun.presetVoiceIDs).contains(profile.wrappedValue.voiceID) {
                        Text(profile.wrappedValue.voiceID).tag(profile.wrappedValue.voiceID)
                    }
                }
                TextField("Voice ID", text: profile.voiceID)
                httpFields
            case .openAIRealtime:
                AppPicker("Voice", selection: profile.voiceID, current: profile.wrappedValue.voiceID) {
                    ForEach(AppConfig.Speech.Realtime.voiceIDs, id: \.self) { Text($0).tag($0) }
                    if !AppConfig.Speech.Realtime.voiceIDs.contains(profile.wrappedValue.voiceID) {
                        Text(profile.wrappedValue.voiceID).tag(profile.wrappedValue.voiceID)
                    }
                }
                TextField("Voice ID", text: profile.voiceID)
                httpFields
                Text("Uses the OpenAI API key from “Generation”").appFont(.caption).foregroundStyle(.secondary)
            }
            Button(previewing ? "Previewing…" : "Preview", action: startPreview)
                .disabled(previewing)
            if let previewMessage { Text(previewMessage).appFont(.caption).foregroundStyle(Color.warningText) }
        } label: {
            LabeledContent(language.displayName, value: VoiceVendor(profile.wrappedValue) == .system ? String(localized: "System Voice") : "\(VoiceVendor(profile.wrappedValue).title) · \(profile.wrappedValue.voiceID)")
        }
        // 换引擎 / 音色 / 模型后，旧的回退原因对新配置没有意义：清掉提示，并停掉还在进行的试听
        .onChange(of: profile.wrappedValue) { _, _ in cancelPreview() }
    }

    private func startPreview() {
        previewMessage = nil
        previewing = true
        previewGeneration += 1
        let generation = previewGeneration
        Task {
            let reason = await services.speech.play(Self.sample[language] ?? "", language: language, speed: .normal)
            // 期间切换过配置（或又点了一次试听）：这次的结果作废
            guard generation == previewGeneration else { return }
            previewMessage = reason
            previewing = false
        }
    }

    private func cancelPreview() {
        previewGeneration += 1
        previewMessage = nil
        if previewing {
            previewing = false
            services.speech.stop()
        }
    }

    @ViewBuilder private var httpFields: some View {
        TextField("Model", text: Binding(nonBlank: profile.model))
        TextField("Base URL", text: Binding(url: profile.baseURL))
    }

    private func setVendor(_ vendor: VoiceVendor) {
        switch vendor {
        case .system:
            profile.wrappedValue = VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: "", model: nil, baseURL: nil)
        case .stepFun:
            profile.wrappedValue = VoiceProfile(engineID: AppConfig.Speech.httpEngineID, voiceID: AppConfig.Speech.StepFun.defaultVoiceID,
                                                model: AppConfig.Speech.StepFun.model, baseURL: AppConfig.Speech.StepFun.baseURL)
        case .openAIRealtime:
            profile.wrappedValue = AppConfig.Speech.Realtime.profile(for: language)
        }
    }

    static let sample: [Language: String] = [
        .en: "We're still in the early phase of the project.",
        .it: "Lo sviluppo del progetto è ancora in una fase iniziale.",
    ]
}

/// 设置页的语音服务选择（由 VoiceProfile 推导，不单独存储）
enum VoiceVendor: CaseIterable {
    case system, stepFun, openAIRealtime

    init(_ p: VoiceProfile) {
        if p.engineID == AppConfig.Speech.realtimeEngineID { self = .openAIRealtime }
        else if p.engineID != AppConfig.Speech.httpEngineID { self = .system }
        else { self = .stepFun }
    }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .stepFun: "StepFun"
        case .openAIRealtime: "OpenAI Realtime"
        }
    }
}

// MARK: - 同步与数据

private struct SyncSettingsGroup: View {
    @Environment(AppServices.self) private var services
    @State private var pickingFolder = false
    @State private var exporting = false
    @State private var importing = false
    @State private var exportDocument: JSONExportDocument?
    @State private var message: String?
    @State private var syncing = false

    var body: some View {
        AppDisclosureGroup {
            LabeledContent("Folder") {
                switch services.sync.folderStatus {
                case .notConfigured: Text("Not set").foregroundStyle(.secondary)
                case .available(let url): Text(url.lastPathComponent)
                case .unavailable(let reason): Text(reason).foregroundStyle(Color.dangerText)
                }
            }
            if let last = services.sync.lastSyncAt {
                LabeledContent("Last Synced") { Text(last, format: .relative(presentation: .named)) }
            }
            // 每个按钮各挂自己的 fileImporter / fileExporter：同一视图上的多个同类修饰符只有一个会生效
            Button("Choose Sync Folder…") { pickingFolder = true }
                .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case .success(let url):
                        do {
                            try services.sync.chooseFolder(url)
                            Task { await services.sync.syncNow() }
                        } catch { message = String(localized: "Can’t use this folder: \(error.localizedDescription)") }
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            Button(syncing ? "Syncing…" : "Sync Now") {
                syncing = true
                Task { await services.sync.syncNow(); syncing = false }
            }
            .disabled(syncing)
            Button("Export JSON…") {
                do {
                    exportDocument = JSONExportDocument(data: try services.sync.exportJSON())
                    exporting = true
                } catch { message = String(localized: "Export failed: \(error.localizedDescription)") }
            }
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json,
                          defaultFilename: "r-flashcards-\(Date.now.formatted(.iso8601.year().month().day()))") { result in
                if case .failure(let error) = result { message = String(localized: "Export failed: \(error.localizedDescription)") }
            }
            Button("Import JSON…") { importing = true }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                    guard case .success(let url) = result else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let summary = try services.sync.importJSON(try Data(contentsOf: url))
                        message = String(localized: "Import finished. Entries: \(summary.entries). Reviews: \(summary.reviewLogs)")
                    } catch { message = String(localized: "Import failed: \(error.localizedDescription)") }
                }
            if let engine = services.sync as? FolderSyncEngine {
                if let error = engine.lastError {
                    Text(error).appFont(.caption).foregroundStyle(Color.dangerText)
                }
                if engine.lastBlockedFileCount > 0 {
                    Text("\(engine.lastBlockedFileCount) sync files have records written by a newer version of R-Flashcards. Update this device and it will continue from where it stopped.")
                        .appFont(.caption).foregroundStyle(Color.warningText)
                }
            }
            if let message { Text(message).appFont(.caption).foregroundStyle(.secondary) }
            Text("Choose the same iCloud Drive folder on each device. Exported files contain no keys.")
                .sectionFooterFont().foregroundStyle(.secondary)
        } label: {
            MoreGroupLabel(title: "Sync and Data") { summary }
        }
    }

    /// 折叠时显示的同步状态
    @ViewBuilder private var summary: some View {
        switch services.sync.folderStatus {
        case .notConfigured:
            Text("Not set")
        case .unavailable:
            Label("Unavailable", systemImage: "exclamationmark.triangle").foregroundStyle(Color.dangerText)
        case .available:
            HStack(spacing: AppConfig.Layout.inlineSpacing) {
                Circle().fill(Color.appAccent).frame(width: AppConfig.Layout.statusDotSize, height: AppConfig.Layout.statusDotSize)
                if let last = services.sync.lastSyncAt {
                    Text(last, format: .relative(presentation: .named))
                } else {
                    Text("Connected")
                }
            }
        }
    }
}

/// 「更多」中可折叠分组的标题：左侧名称，右侧摘要
private struct MoreGroupLabel<Summary: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let summary: () -> Summary

    var body: some View {
        HStack {
            Text(title).appFont(.headline)
            Spacer()
            summary().foregroundStyle(.secondary)
        }
    }
}

struct JSONExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - 操作说明

/// 不显眼的手势与快捷键，集中列在这里备忘
private struct HelpGroup: View {
    var body: some View {
        AppDisclosureGroup {
            ForEach(Self.items, id: \.0) { action, how in
                LabeledContent(action) { Text(how).multilineTextAlignment(.trailing) }
            }
        } label: {
            MoreGroupLabel(title: "How to Use") { Text("\(Self.items.count) items") }
        }
    }

    #if os(macOS)
    private static let items: [(String, String)] = [
        (String(localized: "Read Aloud"), String(localized: "Speaker: 1×. Tortoise: 0.5×")),
        (String(localized: "Other speeds, such as 0.75×"), String(localized: "Right-click the speaker")),
        (String(localized: "Review: start / flip / hide"), String(localized: "Space (or Return on the start page), Esc to hide")),
        (String(localized: "Review: rate"), String(localized: "1 / 2 / 3 after flipping")),
        (String(localized: "Review: read aloud"), String(localized: "P 1×, ⇧P 0.5×")),
        (String(localized: "Review: undo last rating"), String(localized: "⌘Z or the button at the left of the bottom bar")),
        (String(localized: "Quick Add"), String(localized: "⌘N (new window: ⇧⌘N)")),
        (String(localized: "Text Size"), "⌘+ / ⌘- / ⌘0"),
    ]
    #else
    private static let items: [(String, String)] = [
        (String(localized: "Read Aloud"), String(localized: "Speaker: 1×. Tortoise: 0.5×")),
        (String(localized: "Other speeds, such as 0.75×"), String(localized: "Touch and hold the speaker")),
        (String(localized: "Review: flip / hide"), String(localized: "Tap the card")),
        (String(localized: "Review: undo last rating / hide"), String(localized: "Buttons at the top right")),
        (String(localized: "Hide the keyboard"), String(localized: "Drag the list down")),
    ]
    #endif
}

private struct AboutGroup: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        AppDisclosureGroup {
            LabeledContent("Device", value: services.settings.deviceName)
            LabeledContent("Device ID", value: services.settings.deviceID).textSelection(.enabled)
            LabeledContent("Version", value: Self.appVersion)
        } label: {
            MoreGroupLabel(title: "This Device") { Text(services.settings.deviceName).lineLimit(1) }
        }
    }

    /// 版本与构建号（构建号 = 构建时的 commit 数），运行时读 Bundle，不硬编码
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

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
                Section(appHeader: "更多") {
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
            .navigationTitle("设置")
        }
    }
}

// MARK: - 显示

private struct DisplaySettingsSection: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            LabeledContent("字号") {
                HStack {
                    TextField("字号", value: $settings.fontSize, format: .number.precision(.fractionLength(0)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: AppConfig.Layout.numberFieldWidth)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Text("pt").foregroundStyle(.secondary)
                    Stepper("字号", value: $settings.fontSize, in: AppConfig.Display.fontSizeRange, step: AppConfig.Display.fontSizeStep)
                        .labelsHidden()
                }
            }
            Button("恢复默认字号") { settings.resetFontSize() }
                .disabled(settings.fontSize == AppConfig.Display.defaultFontSize)
        } header: {
            Text("显示").sectionHeaderFont()
        } footer: {
            Text(footer).sectionFooterFont()
        }
    }

    private var footer: String {
        let range = "\(Int(AppConfig.Display.minimumFontSize))–\(Int(AppConfig.Display.maximumFontSize)) pt"
        #if os(macOS)
        return "范围 \(range)，可直接输入数值；也可用 ⌘+ / ⌘- 调整，⌘0 恢复默认。"
        #else
        return "范围 \(range)，可直接输入数值。"
        #endif
    }
}

// MARK: - 生成

private struct GenerationSettingsSection: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            AppPicker("默认语言", selection: $settings.defaultLanguage, current: settings.defaultLanguage?.displayName ?? "自动") {
                Text("自动").tag(Language?.none)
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
            Text("生成").sectionHeaderFont()
        } footer: {
            Text("按顺序使用：第一个启用的为主提供方，失败时依次切换。密钥只保存在钥匙串中。").sectionFooterFont()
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
            TextField("模型", text: $provider.model)
            TextField("推理强度（留空则不发送）", text: Binding(nonBlank: $provider.reasoningEffort))
            SecretField(title: "API Key", account: provider.keychainAccount)
        } label: {
            HStack {
                Toggle(isOn: $provider.enabled) {
                    VStack(alignment: .leading) {
                        Text(provider.displayName)
                        Text(isReserved ? "\(provider.model)（预留，暂未接入）" : provider.model)
                            .appFont(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(isReserved)
                if isPrimary { Text("主").appFont(.caption).foregroundStyle(.tint) }
                if canMoveUp {
                    Button("上移", systemImage: "arrow.up", action: moveUp).labelStyle(.iconOnly).buttonStyle(.borderless)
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
            SecureField(isSet ? "\(title)（已设置）" : title, text: $value)
                .onSubmit(save)
            Button("保存", action: save).disabled(value.isBlank)
            if isSet {
                Button("清除", role: .destructive) {
                    do {
                        try services.secrets.delete(account: account)
                        message = nil
                    } catch {
                        message = "清除失败：\(error.localizedDescription)"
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
            message = "无法读取钥匙串：\(error.localizedDescription)"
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
            message = "保存失败：\(error.localizedDescription)"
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
            AppDisclosureGroup("StepFun 自定义音色") {
                // macOS 的 Form 没有滑动删除：每行一个显式删除按钮
                ForEach(settings.stepFunVoiceCandidates, id: \.self) { id in
                    HStack {
                        Text(id).appFont(.callout, design: .monospaced)
                        Spacer()
                        Button("删除 \(id)", systemImage: "minus.circle", role: .destructive) {
                            settings.stepFunVoiceCandidates.removeAll { $0 == id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("新增音色 ID", text: $newCandidate)
                    Button("添加") {
                        let id = newCandidate.trimmingCharacters(in: .whitespaces)
                        if !id.isEmpty, !settings.stepFunVoiceCandidates.contains(id) { settings.stepFunVoiceCandidates.append(id) }
                        newCandidate = ""
                    }
                    .disabled(newCandidate.isBlank)
                }
            }
        } header: {
            Text("语音").sectionHeaderFont()
        } footer: {
            Text("云端合成失败时自动改用系统语音。Personal Voice 只支持英语。").sectionFooterFont()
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
            AppPicker("引擎", selection: Binding(get: { VoiceVendor(profile.wrappedValue) }, set: { setVendor($0) }), current: VoiceVendor(profile.wrappedValue).title) {
                ForEach(VoiceVendor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            switch VoiceVendor(profile.wrappedValue) {
            case .system:
                SystemVoicePicker(language: language, voiceID: profile.voiceID)
            case .stepFun:
                AppPicker("候选音色", selection: profile.voiceID, current: profile.wrappedValue.voiceID) {
                    let custom = services.settings.stepFunVoiceCandidates.filter { !AppConfig.Speech.StepFun.presetVoiceIDs.contains($0) }
                    Section("自定义") {
                        ForEach(custom, id: \.self) { Text($0).tag($0) }
                    }
                    Section("套餐音色") {
                        ForEach(AppConfig.Speech.StepFun.presetVoiceIDs, id: \.self) { Text($0).tag($0) }
                    }
                    if !(custom + AppConfig.Speech.StepFun.presetVoiceIDs).contains(profile.wrappedValue.voiceID) {
                        Text(profile.wrappedValue.voiceID).tag(profile.wrappedValue.voiceID)
                    }
                }
                TextField("音色 ID", text: profile.voiceID)
                httpFields
            case .openAIRealtime:
                AppPicker("音色", selection: profile.voiceID, current: profile.wrappedValue.voiceID) {
                    ForEach(AppConfig.Speech.Realtime.voiceIDs, id: \.self) { Text($0).tag($0) }
                    if !AppConfig.Speech.Realtime.voiceIDs.contains(profile.wrappedValue.voiceID) {
                        Text(profile.wrappedValue.voiceID).tag(profile.wrappedValue.voiceID)
                    }
                }
                TextField("音色 ID", text: profile.voiceID)
                httpFields
                Text("使用「生成」中 OpenAI 的 API Key").appFont(.caption).foregroundStyle(.secondary)
            }
            Button(previewing ? "试听中…" : "试听", action: startPreview)
                .disabled(previewing)
            if let previewMessage { Text(previewMessage).appFont(.caption).foregroundStyle(Color.warningText) }
        } label: {
            LabeledContent(language.displayName, value: VoiceVendor(profile.wrappedValue) == .system ? "系统语音" : "\(VoiceVendor(profile.wrappedValue).title) · \(profile.wrappedValue.voiceID)")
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
        TextField("模型", text: Binding(nonBlank: profile.model))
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
        case .system: "系统"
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
            LabeledContent("文件夹") {
                switch services.sync.folderStatus {
                case .notConfigured: Text("未设置").foregroundStyle(.secondary)
                case .available(let url): Text(url.lastPathComponent)
                case .unavailable(let reason): Text(reason).foregroundStyle(Color.dangerText)
                }
            }
            if let last = services.sync.lastSyncAt {
                LabeledContent("最后同步") { Text(last, format: .relative(presentation: .named)) }
            }
            // 每个按钮各挂自己的 fileImporter / fileExporter：同一视图上的多个同类修饰符只有一个会生效
            Button("选择同步文件夹…") { pickingFolder = true }
                .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case .success(let url):
                        do {
                            try services.sync.chooseFolder(url)
                            Task { await services.sync.syncNow() }
                        } catch { message = "无法使用该文件夹：\(error.localizedDescription)" }
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            Button(syncing ? "同步中…" : "立即同步") {
                syncing = true
                Task { await services.sync.syncNow(); syncing = false }
            }
            .disabled(syncing)
            Button("导出 JSON…") {
                do {
                    exportDocument = JSONExportDocument(data: try services.sync.exportJSON())
                    exporting = true
                } catch { message = "导出失败：\(error.localizedDescription)" }
            }
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json,
                          defaultFilename: "r-flashcards-\(Date.now.formatted(.iso8601.year().month().day()))") { result in
                if case .failure(let error) = result { message = "导出失败：\(error.localizedDescription)" }
            }
            Button("导入 JSON…") { importing = true }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                    guard case .success(let url) = result else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let summary = try services.sync.importJSON(try Data(contentsOf: url))
                        message = "已导入 \(summary.entries) 个词条、\(summary.reviewLogs) 条复习记录"
                    } catch { message = "导入失败：\(error.localizedDescription)" }
                }
            if let engine = services.sync as? FolderSyncEngine {
                if let error = engine.lastError {
                    Text(error).appFont(.caption).foregroundStyle(Color.dangerText)
                }
                if engine.lastBlockedFileCount > 0 {
                    Text("\(engine.lastBlockedFileCount) 个同步文件含有更新版本 R-Flashcards 写出的记录，升级本机后会从停下的位置继续读取。")
                        .appFont(.caption).foregroundStyle(Color.warningText)
                }
            }
            if let message { Text(message).appFont(.caption).foregroundStyle(.secondary) }
            Text("在每台设备上选择 iCloud Drive 中的同一个文件夹。导出文件不包含任何密钥。")
                .sectionFooterFont().foregroundStyle(.secondary)
        } label: {
            MoreGroupLabel(title: "同步与数据") { summary }
        }
    }

    /// 折叠时显示的同步状态
    @ViewBuilder private var summary: some View {
        switch services.sync.folderStatus {
        case .notConfigured:
            Text("未设置")
        case .unavailable:
            Label("不可用", systemImage: "exclamationmark.triangle").foregroundStyle(Color.dangerText)
        case .available:
            HStack(spacing: AppConfig.Layout.inlineSpacing) {
                Circle().fill(Color.appAccent).frame(width: AppConfig.Layout.statusDotSize, height: AppConfig.Layout.statusDotSize)
                if let last = services.sync.lastSyncAt {
                    Text(last, format: .relative(presentation: .named))
                } else {
                    Text("已连接")
                }
            }
        }
    }
}

/// 「更多」中可折叠分组的标题：左侧名称，右侧摘要
private struct MoreGroupLabel<Summary: View>: View {
    let title: String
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
            MoreGroupLabel(title: "操作说明") { Text("\(Self.items.count) 项") }
        }
    }

    #if os(macOS)
    private static let items: [(String, String)] = [
        ("朗读", "点扬声器 1×；乌龟 0.5×"),
        ("0.75× 等其他倍速", "在扬声器上右键"),
        ("复习：开始 / 翻面 / 收起", "Space（开始页也可按 Return），Esc 收起"),
        ("复习：评分", "翻面后按 1 / 2 / 3"),
        ("复习：朗读", "P 1×，⇧P 0.5×"),
        ("复习：撤销上一次评分", "⌘Z 或底栏左侧按钮"),
        ("快速添加", "⌘N（新建窗口 ⇧⌘N）"),
        ("字号", "⌘+ / ⌘- / ⌘0"),
    ]
    #else
    private static let items: [(String, String)] = [
        ("朗读", "点扬声器 1×；乌龟 0.5×"),
        ("0.75× 等其他倍速", "长按扬声器"),
        ("复习：翻面 / 收起", "点卡片"),
        ("复习：撤销上一次评分 / 收起", "右上角按钮"),
        ("收起键盘", "下拉列表"),
    ]
    #endif
}

private struct AboutGroup: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        AppDisclosureGroup {
            LabeledContent("设备", value: services.settings.deviceName)
            LabeledContent("设备 ID", value: services.settings.deviceID).textSelection(.enabled)
            LabeledContent("版本", value: Self.appVersion)
        } label: {
            MoreGroupLabel(title: "本机") { Text(services.settings.deviceName).lineLimit(1) }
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

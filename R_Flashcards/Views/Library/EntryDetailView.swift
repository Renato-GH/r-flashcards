//
//  EntryDetailView.swift
//  R-Flashcards
//
//  详情：发音 + 播放（含慢速）、释义（目标语言 + 中文）、例句（可播放）、原句、来源、FSRS 状态、重新生成
//

import SwiftUI

struct EntryDetailView: View {
    @Environment(AppServices.self) private var services
    let entry: Entry
    @State private var isEditing = false

    var body: some View {
        // 详情页打开期间词条可能被删除（本机或同步合并）：不再访问已删除的对象
        if entry.isAlive {
            detail
        } else {
            DeletedEntryView()
        }
    }

    private var detail: some View {
        // content 是 JSON 解码出来的：每次渲染只解一次
        let content = entry.content
        // Form（grouped）而不是 List：macOS 的 List 行不继承环境字体
        return Form {
            header(content: content)
            if let content {
                scheduleSection
                pronunciationSection(content)
                Section(appHeader: "释义") {
                    ForEach(content.senses, id: \.id) { sense in
                        VStack(alignment: .leading, spacing: AppConfig.Layout.stackSpacing) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(sense.definition)
                                if sense.matchesCapture {
                                    Image(systemName: "quote.bubble").foregroundStyle(.tint).help("原句中的义项")
                                }
                            }
                            Text(sense.glossZh).foregroundStyle(.secondary)
                            if sense.register != .neutral || sense.frequency != .common {
                                Text([sense.register == .neutral ? nil : sense.register.rawValue,
                                      sense.frequency == .common ? nil : sense.frequency.rawValue]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .appFont(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section(appHeader: "例句") {
                    ForEach(Array(content.examples.enumerated()), id: \.offset) { _, example in
                        VStack(alignment: .leading, spacing: AppConfig.Layout.stackSpacing) {
                            // 朗读按钮紧跟句尾
                            HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.stackSpacing) {
                                Text(example.sentence).italic()
                                SpeakButton(text: example.sentence, language: entry.language, prominent: false)
                            }
                            if let zh = example.translationZh { Text(zh).foregroundStyle(.secondary) }
                        }
                    }
                }
                profileSection(content)
            } else {
                statusSection
            }
            capturesSection
        }
        .formStyle(.grouped)
        // 词条内容可选择复制
        .textSelection(.enabled)
        .navigationTitle(entry.lemma)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if content != nil {
                    Button("编辑", systemImage: "pencil") { isEditing = true }
                        .buttonStyle(.automatic) // 窗口工具栏保持系统样式
                }
                Button("重新生成", systemImage: "arrow.triangle.2.circlepath") { regenerate() }
                    .disabled(entry.generationStatus == .generating || entry.generationStatus == .pending)
                    .help("重新生成（不会覆盖已锁定的字段）")
                    .buttonStyle(.automatic)
            }
        }
        .sheet(isPresented: $isEditing) {
            if let content {
                EntryEditView(entry: entry, content: content).appScreen()
            }
        }
    }

    private func header(content: EntryContent?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: AppConfig.Layout.stackSpacing) {
                // 朗读与慢速紧跟单词
                HStack(alignment: .center, spacing: AppConfig.Layout.groupSpacing) {
                    Text(entry.lemma).appFont(.largeTitle).bold()
                    SpeakButton(text: entry.lemma, language: entry.language, showsSlowButton: true)
                }
                HStack(spacing: AppConfig.Layout.groupSpacing) {
                        Text(entry.language.displayName)
                        if let pos = content?.pos { Text(pos.rawValue) }
                        if entry.inputText.caseInsensitiveCompare(entry.lemma) != .orderedSame {
                            Text("输入：\(entry.inputText)")
                        }
                    }
                .appFont(.subheadline).foregroundStyle(.secondary)
                if content != nil {
                    Text(AppConfig.aiContentNotice).appFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func pronunciationSection(_ content: EntryContent) -> some View {
        let p = content.pronunciation
        return Section {
            if let us = p.ipaUS { LabeledContent("US", value: "/\(us)/") }
            if let uk = p.ipaUK { LabeledContent("UK", value: "/\(uk)/") }
            if let syl = p.syllabification { LabeledContent("音节", value: syl) }
        } header: {
            HStack {
                Text("发音")
                Spacer()
                if p.source == .llm {
                    AppChip(text: "未校验", tone: .warning)
                } else if let name = p.dictionaryName {
                    Text(name).lineLimit(1)
                }
                if entry.lockedFields.contains(.pronunciation) { Image(systemName: "lock.fill") }
            }
            .sectionHeaderFont()
        }
    }

    @ViewBuilder
    private func profileSection(_ content: EntryContent) -> some View {
        let english = content.english
        let italian = content.italian
        let morphology = content.morphology
        if english?.isPhrasalVerb == true || italian != nil || !morphology.variants.isEmpty || !morphology.notes.isBlank {
            Section(appHeader: "词形") {
                if let english, english.isPhrasalVerb {
                    LabeledContent("短语动词", value: "\(english.baseVerb) + \(english.particle)")
                }
                if let italian {
                    if let gender = italian.gender { LabeledContent("阴阳性", value: gender == .masculine ? "阳性 m." : "阴性 f.") }
                    if let number = italian.number { LabeledContent("数", value: number == .singular ? "单数" : "复数") }
                    if let plural = italian.pluralForm { LabeledContent("复数形式", value: plural) }
                    if let notes = italian.verbNotes { Text(notes).appFont(.callout) }
                }
                if !morphology.variants.isEmpty { LabeledContent("变体", value: morphology.variants.joined(separator: ", ")) }
                if !morphology.notes.isBlank { Text(morphology.notes).appFont(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private var statusSection: some View {
        Section(appHeader: "状态") {
            switch entry.generationStatus {
            case .pending, .generating:
                Label("生成中…", systemImage: "hourglass")
            case .failed:
                Label(entry.generationError ?? "生成失败", systemImage: "exclamationmark.triangle").foregroundStyle(Color.dangerText)
                Button("重试") { services.generation.retry(entry.id) }
            case .ready:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var capturesSection: some View {
        let captures = entry.captures.sorted { $0.capturedAt > $1.capturedAt }
        if !captures.isEmpty {
            Section(appHeader: "原句与来源") {
                ForEach(Array(captures.enumerated()), id: \.offset) { _, capture in
                    VStack(alignment: .leading, spacing: AppConfig.Layout.stackSpacing) {
                        if let sentence = capture.sentence, !sentence.isBlank {
                            HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.stackSpacing) {
                                Text(sentence)
                                SpeakButton(text: sentence, language: entry.language, prominent: false)
                            }
                        }
                        HStack(spacing: AppConfig.Layout.inlineSpacing) {
                            Text(capture.sourceType.displayName)
                            if let title = capture.sourceTitle { Text(title) }
                            Text(capture.capturedAt, format: .dateTime.year().month().day())
                        }
                        .appFont(.caption).foregroundStyle(.secondary)
                        if let url = capture.sourceURL.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) {
                            Link(url.host() ?? url.absoluteString, destination: url).appFont(.caption)
                        }
                    }
                }
            }
        }
    }

    /// 复习状态：几张小卡片；下次复习的准确时间放在悬停提示里
    private var scheduleSection: some View {
        let s = entry.schedule
        let days = DueLabel.days(until: s.due, now: .now)
        return Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: AppConfig.Layout.statTileMinWidth),
                                         spacing: AppConfig.Layout.groupSpacing)],
                      alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                statTile("下次复习", days == 0 ? "今天" : "\(days) 天后")
                    .help(s.due.formatted(.dateTime.year().month().day().hour().minute()))
                statTile("已复习", "\(s.reps) 次")
                statTile("遗忘", "\(s.lapses) 次")
                statTile("稳定度", s.stability.formatted(.number.precision(.fractionLength(1))) + " 天")
            }
        }
    }

    private func statTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AppConfig.Layout.lineSpacing) {
            Text(title).appFont(.caption).foregroundStyle(.secondary)
            Text(value).appFont(.headline, monospacedDigit: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppConfig.Layout.groupSpacing + AppConfig.Layout.stackSpacing)
        .padding(.vertical, AppConfig.Layout.groupSpacing)
        .background(Color.appSurfaceMuted, in: .rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
    }

    private func regenerate() {
        if entry.generationStatus == .failed {
            services.generation.retry(entry.id)
        } else {
            services.generation.regenerate(entry.id)
        }
    }
}

/// 词条已被删除时的占位
struct DeletedEntryView: View {
    var body: some View {
        AppEmptyState(title: "词条已删除", systemImage: "trash", description: "这个词条已在本机或另一台设备上删除。")
            .appScreen()
    }
}

extension SourceType {
    var displayName: String {
        switch self {
        case .manual: "手动"
        case .web: "网页"
        case .pdf: "PDF"
        case .shareSheet: "共享"
        case .service: "服务菜单"
        case .intent: "快捷指令"
        case .realtimeInterpreter: "实时翻译"
        }
    }
}

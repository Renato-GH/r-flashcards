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
                Section(appHeader: "Definitions") {
                    ForEach(content.senses, id: \.id) { sense in
                        VStack(alignment: .leading, spacing: AppConfig.Layout.stackSpacing) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(sense.definition)
                                if sense.matchesCapture {
                                    Image(systemName: "quote.bubble").foregroundStyle(.tint).help("The meaning used in your sentence")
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
                Section(appHeader: "Examples") {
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
                    Button("Edit", systemImage: "pencil") { isEditing = true }
                        .buttonStyle(.automatic) // 窗口工具栏保持系统样式
                }
                Button("Regenerate", systemImage: "arrow.triangle.2.circlepath") { regenerate() }
                    .disabled(entry.generationStatus == .generating || entry.generationStatus == .pending)
                    .help("Regenerate (locked fields are kept)")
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
                            Text("Input: \(entry.inputText)")
                        }
                    }
                .appFont(.subheadline).foregroundStyle(.secondary)
                if content != nil, AppConfig.showsAIContentNotice {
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
            if let syl = p.syllabification { LabeledContent("Syllables", value: syl) }
        } header: {
            HStack {
                Text("Pronunciation")
                Spacer()
                if p.source == .llm {
                    AppChip(text: String(localized: "Unverified"), tone: .warning)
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
            Section(appHeader: "Word Forms") {
                if let english, english.isPhrasalVerb {
                    LabeledContent("Phrasal Verb", value: "\(english.baseVerb) + \(english.particle)")
                }
                if let italian {
                    if let gender = italian.gender { LabeledContent("Gender", value: gender == .masculine ? String(localized: "Masculine (m.)") : String(localized: "Feminine (f.)")) }
                    if let number = italian.number { LabeledContent("Number", value: number == .singular ? String(localized: "Singular") : String(localized: "Plural")) }
                    if let plural = italian.pluralForm { LabeledContent("Plural Form", value: plural) }
                    if let notes = italian.verbNotes { Text(notes).appFont(.callout) }
                }
                if !morphology.variants.isEmpty { LabeledContent("Variants", value: morphology.variants.joined(separator: ", ")) }
                if !morphology.notes.isBlank { Text(morphology.notes).appFont(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private var statusSection: some View {
        Section(appHeader: "Status") {
            switch entry.generationStatus {
            case .pending, .generating:
                Label("Generating…", systemImage: "hourglass")
            case .failed:
                Label(entry.generationError ?? String(localized: "Generation failed"), systemImage: "exclamationmark.triangle").foregroundStyle(Color.dangerText)
                Button("Retry") { services.generation.retry(entry.id) }
            case .ready:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var capturesSection: some View {
        let captures = entry.captures.sorted { $0.capturedAt > $1.capturedAt }
        if !captures.isEmpty {
            Section(appHeader: "Sentence and Source") {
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
                statTile("Next Review", days == 0 ? String(localized: "Today") : String(localized: "In \(days) days"))
                    .help(s.due.formatted(.dateTime.year().month().day().hour().minute()))
                statTile("Reviewed", String(localized: "\(s.reps) times"))
                statTile("Forgotten", String(localized: "\(s.lapses) times"))
                statTile("Stability", String(localized: "\(s.stability.formatted(.number.precision(.fractionLength(1)))) days"))
            }
        }
    }

    private func statTile(_ title: LocalizedStringKey, _ value: String) -> some View {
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
        AppEmptyState(title: "Entry Deleted", systemImage: "trash", description: "This entry was deleted on this device or another one.")
            .appScreen()
    }
}

extension SourceType {
    var displayName: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .web: String(localized: "Web")
        case .pdf: "PDF"
        case .shareSheet: String(localized: "Share Sheet")
        case .service: String(localized: "Services Menu")
        case .intent: String(localized: "Shortcuts")
        case .realtimeInterpreter: String(localized: "Live Translation")
        }
    }
}

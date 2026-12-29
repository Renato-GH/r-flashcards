//
//  ReviewCard.swift
//  R-Flashcards
//
//  复习卡片。
//  正面：有原句 → 原句挖空 + 目标语言释义提示；翻面后同一句子填回答案并高亮。无原句 → lemma + 发音按钮。
//  背面：lemma、发音（US / UK / IT、音节、未校验标记）、中文简释、完整释义与例句。
//  朗读按钮紧跟在单词或句子后面，不推到行尾。
//

import SwiftUI

struct ReviewCard: View {
    let entry: Entry
    let isFlipped: Bool
    let speak: (String, Language, PlaybackSpeed) -> Void
    /// 点正面区域切换正反面；翻面后只有这块区域能收起，点详情不会误收起
    let toggleFlip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            front
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(perform: toggleFlip)
            if isFlipped {
                Divider().overlay(Color.appSeparator).padding(.vertical, ReviewConfig.sectionSpacing)
                back
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    // MARK: 正面

    @ViewBuilder private var front: some View {
        switch entry.reviewFront {
        case .cloze(_, let hint):
            VStack(alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                AppChip(text: entry.language.rawValue.uppercased())
                // 挖空卡正面不提供朗读：读出原句等于直接给出答案
                clozeSentence.appFont(.title2)
                if let hint, !hint.isBlank {
                    Text(hint).appFont(.callout).foregroundStyle(.secondary)
                }
            }
        case .lemma:
            HStack(alignment: .center, spacing: AppConfig.Layout.groupSpacing) {
                Text(entry.lemma).appFont(.largeTitle).bold()
                ReviewSpeakButton(text: entry.lemma, language: entry.language, speak: speak)
            }
        }
    }

    /// 未翻面：答案处显示占位符；翻面后：填回答案并用强调色标出
    private var clozeSentence: Text {
        let segments = entry.latestCaptureSentence.flatMap { Cloze.segments($0, forms: entry.clozeForms) } ?? []
        var text = AttributedString()
        for segment in segments {
            guard segment.isAnswer else {
                text += AttributedString(segment.text)
                continue
            }
            var answer = AttributedString(isFlipped ? segment.text : ReviewConfig.clozePlaceholder)
            answer.foregroundColor = Color.appAccent
            if isFlipped { answer.inlinePresentationIntent = .stronglyEmphasized }
            text += answer
        }
        return Text(text)
    }

    // MARK: 背面

    @ViewBuilder private var back: some View {
        let content = entry.content
        VStack(alignment: .leading, spacing: ReviewConfig.sectionSpacing) {
            VStack(alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                // 无原句卡片的正面已经是单词 + 朗读，背面不再重复，只留词性
                HStack(alignment: .center, spacing: AppConfig.Layout.groupSpacing) {
                    if entry.reviewFront != .lemma {
                        Text(entry.lemma).appFont(.title).bold()
                        ReviewSpeakButton(text: entry.lemma, language: entry.language, speak: speak)
                    }
                    if let pos = content?.pos {
                        AppChip(text: pos.rawValue)
                    }
                }
                if let p = content?.pronunciation {
                    ReviewPronunciation(pronunciation: p, language: entry.language)
                }
                if content != nil, AppConfig.showsAIContentNotice {
                    Text(AppConfig.aiContentNotice).appFont(.caption).foregroundStyle(.secondary)
                }
            }

            if let content {
                VStack(alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                    ForEach(Array(content.senses.enumerated()), id: \.element.id) { index, sense in
                        HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.groupSpacing) {
                            SenseNumber(number: index + 1)
                            VStack(alignment: .leading, spacing: AppConfig.Layout.lineSpacing) {
                                Text(sense.glossZh).appFont(.headline)
                                Text(sense.definition).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !content.examples.isEmpty {
                    VStack(alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                        Text("Examples").appFont(.caption).bold().foregroundStyle(.secondary)
                        ForEach(Array(content.examples.enumerated()), id: \.offset) { _, example in
                            VStack(alignment: .leading, spacing: AppConfig.Layout.lineSpacing) {
                                HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.stackSpacing) {
                                    Text(example.sentence).italic()
                                    ReviewSpeakButton(text: example.sentence, language: entry.language, speak: speak, prominent: false)
                                }
                                if let zh = example.translationZh, !zh.isBlank {
                                    Text(zh).appFont(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            // 挖空卡的正面翻开后就是原句，不再重复
            if entry.reviewFront == .lemma, let sentence = entry.latestCaptureSentence {
                HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.groupSpacing) {
                    Image(systemName: "quote.opening").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: AppConfig.Layout.lineSpacing) {
                        Text(sentence)
                        Text("Original Sentence").appFont(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(AppConfig.Layout.groupSpacing + AppConfig.Layout.stackSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appSurfaceMuted, in: .rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
            }
        }
        .textSelection(.enabled)
    }
}

/// 义项编号（实心圆）
struct SenseNumber: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .appFont(.caption, monospacedDigit: true)
            .foregroundStyle(Color.appSurface)
            .padding(.horizontal, AppConfig.Layout.chipHorizontalPadding)
            .background(Color.primary, in: .capsule)
    }
}

// MARK: - 发音

private struct ReviewPronunciation: View {
    let pronunciation: EntryContent.Pronunciation
    let language: Language

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.groupSpacing) {
            if language == .en {
                ipa("US", pronunciation.ipaUS)
                ipa("UK", pronunciation.ipaUK)
            }
            if let syllables = pronunciation.syllabification, !syllables.isBlank {
                Text(syllables).foregroundStyle(.secondary)
            }
            if pronunciation.source == .llm {
                AppChip(text: String(localized: "Unverified"), tone: .warning)
                    .help("This pronunciation was written by AI and hasn’t been checked against a dictionary")
            }
        }
        .appFont(.callout)
    }

    @ViewBuilder private func ipa(_ label: String, _ value: String?) -> some View {
        if let value, !value.isBlank {
            HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.inlineSpacing) {
                Text(label).appFont(.caption).foregroundStyle(.secondary)
                Text("/\(value)/").monospaced()
            }
            .padding(.horizontal, AppConfig.Layout.chipHorizontalPadding)
            .padding(.vertical, AppConfig.Layout.chipVerticalPadding)
            .background(Color.appSurfaceMuted, in: .rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
        }
    }
}

// MARK: - 朗读按钮（本目录私有；不依赖 Components 中的 SpeakButton）

private struct ReviewSpeakButton: View {
    let text: String
    let language: Language
    let speak: (String, Language, PlaybackSpeed) -> Void
    /// 单词用浅强调色圆底；例句用无底色的次要样式
    var prominent = true

    var body: some View {
        Button("Read Aloud", systemImage: "speaker.wave.2") { speak(text, language, ReviewConfig.normalSpeed) }
            .buttonStyle(SpeakIconButtonStyle(prominent: prominent))
            // 图标随设置字号缩放
            .appFont(prominent ? .title3 : .body)
            .contextMenu {
                Button("Read Slowly (\(ReviewConfig.slowSpeed.rawValue.formatted())×)") {
                    speak(text, language, ReviewConfig.slowSpeed)
                }
            }
            .disabled(text.isBlank)
    }
}

//
//  Cloze.swift
//  R-Flashcards
//
//  原句挖空：对 lemma 与 `morphology.variants` 中的形式做
//  不区分大小写的整词替换。纯函数，便于测试。
//

import Foundation

nonisolated enum Cloze {
    /// 返回挖空后的句子；一个形式都没有匹配到时返回 nil（调用方回退为无原句卡片，避免正面直接露出答案）。
    ///
    /// 整词规则：匹配处前后都不能紧挨字母 / 数字 / 组合附加符号。撇号、连字符、标点都算边界，
    /// 所以 `l'uomo` 中的 `uomo`、`dog's` 中的 `dog` 都能被挖空，而 `phases` 不会因为 `phase` 被拆开。
    /// 大小写不敏感，但区分重音（`è` 与 `e` 是不同的词）。两边都先做 NFC 规整，避免重音字母的分解形式漏配。
    static func mask(_ sentence: String, forms: [String], placeholder: String = ReviewConfig.clozePlaceholder) -> String? {
        segments(sentence, forms: forms)?.map { $0.isAnswer ? placeholder : $0.text }.joined()
    }

    /// 句子切成普通片段与答案片段（复习卡片翻面后高亮答案）；规则同 `mask`，没有匹配时返回 nil
    static func segments(_ sentence: String, forms: [String]) -> [Segment]? {
        let text = sentence.precomposedStringWithCanonicalMapping
        let candidates = Set(forms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
            .filter { !$0.isEmpty })
        guard !candidates.isEmpty else { return nil }

        // 长的形式优先，避免 `phase` 抢先匹配 `phases` 的前缀（虽然整词规则也会拒绝它）
        let alternation = candidates
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map { pattern(for: $0) }
            .joined(separator: "|")
        let boundary = "[\\p{L}\\p{N}\\p{M}]"
        guard let regex = try? NSRegularExpression(pattern: "(?<!\(boundary))(?:\(alternation))(?!\(boundary))",
                                                   options: [.caseInsensitive]) else { return nil }

        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return nil }
        var result: [Segment] = []
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if cursor < range.lowerBound { result.append(Segment(text: String(text[cursor..<range.lowerBound]), isAnswer: false)) }
            result.append(Segment(text: String(text[range]), isAnswer: true))
            cursor = range.upperBound
        }
        if cursor < text.endIndex { result.append(Segment(text: String(text[cursor...]), isAnswer: false)) }
        return result
    }

    nonisolated struct Segment: Equatable, Sendable {
        let text: String
        let isAnswer: Bool
    }

    private static let apostrophes: Set<Character> = ["'", "’"]

    /// 词组内部的空白按任意空白匹配；撇号的直 / 弯写法互相匹配
    private static func pattern(for form: String) -> String {
        form.split(whereSeparator: \.isWhitespace)
            .map { word in
                word.map { ch in
                    apostrophes.contains(ch) ? "['’]" : NSRegularExpression.escapedPattern(for: String(ch))
                }.joined()
            }
            .joined(separator: "\\s+")
    }
}

extension Entry {
    /// 挖空时使用的全部形式：lemma + 变体
    var clozeForms: [String] {
        [lemma] + (content?.morphology.variants ?? [])
    }
}

//
//  DictionaryLookupEngine.swift
//  R-Flashcards
//
//  词典查询逻辑。
//  底层「调用系统词典」抽象为 `DictionaryBackend`，跳转跟随、短语拆分、去重、截断都在这里完成，
//  可以用假后端做单元测试。本文件不引用 DictionaryServices，跨平台可编译；真实后端见 SystemDictionaryLookup.swift。
//
//  注意：这里只产出词典原文摘录，不从拼写推导任何语言事实。
//  唯一的确定性解析是词典固定标注格式：跳转箭头 `→ go`，以及条目开头的词目。
//

import Foundation

/// 词典查询内部常量（对外可调的常量在 AppConfig.Dictionary）
nonisolated enum DictionaryConfig {
    #if os(macOS)
    /// DictionaryServices 框架路径（私有 API 通过 dlopen / dlsym 加载）
    static let frameworkPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/DictionaryServices.framework/DictionaryServices"
    #endif
    /// 词典固定标注中的跳转箭头（`went | … → go`、`children | … | → child`）
    static let jumpArrow: Character = "→"
    /// 只在条目开头这么多字符内找跳转箭头：系统词典的文本没有换行，正文深处的 `→` 是交叉引用或例句
    static let jumpScanPrefixLength = 120
    /// 每次查询最多跟随的跳转目标数（只跟随一次，不递归）
    static let maxJumpTargets = 2
    /// 跳转目标最多取几个词（`→ sperm whale`）：词典原文里目标后面紧跟词性、义项编号或语域标签，
    /// 中间只有普通空格，所以从长到短逐个查询，由词典确认
    static let maxJumpTargetWords = 4
    /// 短语拆分：长度不超过此值的组成部分（如 `up`、`di`）不单独查询
    static let splitSkipMaxLength = 2
    /// 短语拆分：最多单独查询的组成部分数
    static let maxSplitComponents = 4
    /// 解析出的词目超过此长度视为解析失败，改用查询词
    static let maxHeadwordLength = 60
    /// 截断时追加的省略号
    static let truncationMark = "…"
}

/// 底层词典访问。真实实现调用 DictionaryServices（仅 macOS），测试用假实现。
nonisolated protocol DictionaryBackend: Sendable {
    /// 私有 API 可用时返回本机全部词典名（DCSDictionaryGetName）；私有 API 不可用时返回 nil
    func availableDictionaryNames() -> [String]?
    /// 以指定词典查询（私有 API）
    func definition(of term: String, inDictionaryNamed name: String) -> String?
    /// 公开 API `DCSCopyTextDefinition(nil, …)`：返回「词典」App 中排在前面且命中的词典内容
    func publicDefinition(of term: String) -> String?
}

/// 短语拆分规则（可配置）
nonisolated struct PhraseSplitRule: Sendable, Equatable {
    var skipMaxLength: Int = DictionaryConfig.splitSkipMaxLength
    var maxComponents: Int = DictionaryConfig.maxSplitComponents

    /// 需要单独查询的组成部分（去重、保持顺序）
    func components(of phrase: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for word in phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        where word.count > skipMaxLength && seen.insert(word.lowercased()).inserted {
            result.append(word)
            if result.count == maxComponents { break }
        }
        return result
    }
}

nonisolated struct DictionaryLookupEngine: Sendable {
    var backend: any DictionaryBackend
    /// 按语言列出的词典名前缀；顺序即优先级
    var dictionaryNames: [Language: [String]] = AppConfig.Dictionary.dictionaryNames
    var maxExcerptLength: Int = AppConfig.Dictionary.maxExcerptLength
    var maxTotalExcerptLength: Int = AppConfig.Dictionary.maxTotalExcerptLength
    var maxJumpTargets: Int = DictionaryConfig.maxJumpTargets
    var splitRule = PhraseSplitRule()

    func lookup(_ rawTerm: String) -> [DictionaryExcerpt] {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        // 输入语言未知：en 与 it 的指定词典都查；匹配结果每次查询共用
        let targets = targetDictionaries()
        var queried: Set<String> = [term.lowercased()]
        // 每次查询的结果单独成组，截断时各组轮流分配预算：整词的几本大词典不会把跳转目标、短语组成部分挤掉
        var groups = [query(term, in: targets)]

        // 短语拆分：整体无结果，或只返回了首词条目（如 `put up with` 只返回 `put`）
        let components = splitRule.components(of: term)
        if term.contains(where: \.isWhitespace), components.count > 0,
           groups[0].allSatisfy({ !Self.text($0.text, startsWith: term) }) {
            for word in components where queried.insert(word.lowercased()).inserted {
                groups.append(query(word, in: targets))
            }
        }

        // 跳转跟随：只扫描已有摘录，跟随结果中的跳转不再跟随
        var jumps: [[String]] = []
        for candidates in groups.joined().flatMap({ Self.jumpTargets(in: $0.text) }) where !jumps.contains(candidates) {
            jumps.append(candidates)
        }
        var followed = 0
        for candidates in jumps where followed < maxJumpTargets {
            guard let (target, excerpts) = resolveJump(candidates, in: targets),
                  queried.insert(target.lowercased()).inserted else { continue }
            followed += 1
            groups.append(excerpts)
        }

        return truncate(deduplicate(Self.interleaved(groups)))
    }

    /// 各组轮流取一条：[[a1, a2, a3], [b1], [c1, c2]] → [a1, b1, c1, a2, c2, a3]
    static func interleaved(_ groups: [[DictionaryExcerpt]]) -> [DictionaryExcerpt] {
        var result: [DictionaryExcerpt] = []
        for i in 0..<(groups.map(\.count).max() ?? 0) {
            result += groups.compactMap { i < $0.count ? $0[i] : nil }
        }
        return result
    }

    /// 多词候选（从长到短）只有在词典条目以整个短语开头时才算命中；单词候选照常查询
    private func resolveJump(_ candidates: [String], in dictionaries: [String]?) -> (String, [DictionaryExcerpt])? {
        for (i, candidate) in candidates.enumerated() {
            let excerpts = query(candidate, in: dictionaries)
            if i == candidates.count - 1 || excerpts.contains(where: { Self.text($0.text, startsWith: candidate) }) {
                return (candidate, excerpts)
            }
        }
        return nil
    }

    // MARK: 查询

    /// nil 表示私有 API 不可用或配置的词典一个都没匹配到 → 走公开 API
    private func targetDictionaries() -> [String]? {
        guard let installed = backend.availableDictionaryNames() else { return nil }
        var result: [String] = []
        for language in Language.allCases {
            for prefix in dictionaryNames[language] ?? [] {
                for name in installed.sorted() where name.lowercased().hasPrefix(prefix.lowercased()) && !result.contains(name) {
                    result.append(name)
                }
            }
        }
        return result.isEmpty ? nil : result
    }

    private func query(_ term: String, in dictionaries: [String]?) -> [DictionaryExcerpt] {
        guard let dictionaries else {
            return Self.nonEmpty(backend.publicDefinition(of: term)).map {
                [DictionaryExcerpt(dictionaryName: nil, headword: Self.headword(in: $0, queried: term), text: $0)]
            } ?? []
        }
        return dictionaries.compactMap { name in
            // 同一词典返回空就跳过
            Self.nonEmpty(backend.definition(of: term, inDictionaryNamed: name)).map {
                DictionaryExcerpt(dictionaryName: name, headword: Self.headword(in: $0, queried: term), text: $0)
            }
        }
    }

    // MARK: 去重 / 截断

    /// 不同词典（或不同查询）返回完全相同的文本时只保留第一条
    private func deduplicate(_ excerpts: [DictionaryExcerpt]) -> [DictionaryExcerpt] {
        var seen = Set<String>()
        return excerpts.filter { seen.insert($0.text).inserted }
    }

    /// 单条截断到 maxExcerptLength，合计截断到 maxTotalExcerptLength（按顺序填充，超出部分丢弃）
    private func truncate(_ excerpts: [DictionaryExcerpt]) -> [DictionaryExcerpt] {
        var remaining = maxTotalExcerptLength
        var result: [DictionaryExcerpt] = []
        for var excerpt in excerpts {
            let limit = min(maxExcerptLength, remaining)
            guard limit > DictionaryConfig.truncationMark.count else { break }
            excerpt.text = Self.clip(excerpt.text, to: limit)
            remaining -= excerpt.text.count
            result.append(excerpt)
        }
        return result
    }

    static func clip(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - DictionaryConfig.truncationMark.count)) + DictionaryConfig.truncationMark
    }

    // MARK: 固定标注格式解析

    /// 摘录开头每个 `→ 目标` 的候选目标，从长到短（`→ sperm whale noun` → [sperm whale noun, sperm whale, sperm]）。
    /// 每个词只取字母、撇号、连字符；词里出现其他字符（同形异义编号 `fare1`、句点、逗号）时取到这个词为止
    static func jumpTargets(in text: String, maxWords: Int = DictionaryConfig.maxJumpTargetWords) -> [[String]] {
        var targets: [[String]] = []
        var rest = text.prefix(DictionaryConfig.jumpScanPrefixLength)
        while let arrow = rest.firstIndex(of: DictionaryConfig.jumpArrow) {
            rest = rest[rest.index(after: arrow)...]
            var words: [String] = []
            for token in rest.split(whereSeparator: \.isWhitespace) {
                guard token.first != DictionaryConfig.jumpArrow, words.count < maxWords else { break }
                let word = token.prefix(while: Self.isWordCharacter)
                if !word.isEmpty { words.append(String(word)) }
                if word.count < token.count { break }
            }
            let candidates = words.indices.reversed().map { words[...$0].joined(separator: " ") }
            if !candidates.isEmpty, !targets.contains(candidates) { targets.append(candidates) }
        }
        return targets
    }

    private static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c == "'" || c == "’" || c == "-"
    }

    /// 条目开头的词目：以查询词开头时就是查询词，否则取第一个 ` |` / ` (` 之前的部分（去掉同形异义编号）
    static func headword(in text: String, queried term: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.text(trimmed, startsWith: term) { return term }
        let end = [" |", " (", "\n"].compactMap { trimmed.range(of: $0)?.lowerBound }.min() ?? trimmed.endIndex
        var words = trimmed[..<end].split(separator: " ")
        if words.count > 1, words.last?.allSatisfy(\.isNumber) == true { words.removeLast() }
        let candidate = words.joined(separator: " ")
        return candidate.isEmpty || candidate.count > DictionaryConfig.maxHeadwordLength ? term : candidate
    }

    /// 摘录是否以整个查询词开头（忽略大小写与变音符号），且后面紧跟词边界
    static func text(_ text: String, startsWith term: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        guard let range = text.range(of: term, options: options) else { return false }
        guard range.upperBound < text.endIndex else { return true }
        let next = text[range.upperBound]
        return !next.isLetter
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

//
//  DefaultCaptureService.swift
//  R-Flashcards
//
//  收词：接收 → 去重 / 入库 → 返回。
//  不做任何耗时操作：生成交给 GenerationQueue，同步交给 SyncEngine。
//

import Foundation
import SwiftData

final class DefaultCaptureService: CaptureService {
    private let context: ModelContext
    private let settings: AppSettings
    // 延迟取用：AppServices 替换 generation / sync 实现后，收词总是调用当前实例
    private let generation: () -> any GenerationQueue
    private let sync: () -> any SyncEngine

    init(context: ModelContext, settings: AppSettings,
         generation: @escaping () -> any GenerationQueue,
         sync: @escaping () -> any SyncEngine) {
        self.context = context
        self.settings = settings
        self.generation = generation
        self.sync = sync
    }

    @discardableResult
    func capture(text: String, context capture: CaptureContext) throws -> CaptureResult {
        let input = CaptureMatching.cleanedInput(text)
        guard !input.isEmpty else { throw CaptureError.emptyInput }
        guard input.count <= AppConfig.Capture.maxInputLength else { throw CaptureError.inputTooLong }
        let capture = CaptureMatching.normalized(capture)
        guard (capture.sentence?.count ?? 0) <= AppConfig.Capture.maxSentenceLength else { throw CaptureError.sentenceTooLong }

        let existing = try context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt)]))
        let key = CaptureMatching.key(input)
        if let entry = existing.first(where: { CaptureMatching.isDuplicate(key: key, language: settings.defaultLanguage, of: $0) }) {
            // 没有新原句时条目不变，不更新 updatedAt、不发事件
            if CaptureMatching.shouldAppend(capture, to: entry.captures) {
                try self.context.commit {
                    entry.captures.append(capture)
                    entry.updatedAt = .now
                    sync().emit(.entryUpsert(entry.snapshot()))
                }
            }
            return .merged(entry.id)
        }

        let entry = Entry(language: settings.defaultLanguage ?? .en, lemma: input, inputText: input,
                          captures: [capture], originDeviceID: settings.deviceID)
        try self.context.commit {
            self.context.insert(entry)
            sync().emit(.entryUpsert(entry.snapshot()))
        }
        generation().enqueue(entry.id)
        return .created(entry.id)
    }
}

/// 去重与原句合并规则（纯逻辑，便于单测）
nonisolated enum CaptureMatching {
    /// 去掉首尾空白与标点（划词常带上逗号、引号、括号），内部连续空白合成一个空格
    static func cleanedInput(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: edgeTrimmed)
    }

    /// 比较键：不区分大小写与全半角，**区分变音符号**（意大利语 dà / da、è / e 是不同的词）；
    /// 弯撇号与直撇号视为相同（`don’t` = `don't`）
    static func key(_ s: String) -> String {
        cleanedInput(s)
            .replacing("’", with: "'").replacing("‘", with: "'")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// 输入文本相同即重复（不限语言）；lemma 相同需同语言。
    /// 入库前语言未知（`language == nil`）时，lemma 匹配不限语言。
    @MainActor static func isDuplicate(key k: String, language: Language?, of entry: Entry) -> Bool {
        if key(entry.inputText) == k { return true }
        guard key(entry.lemma) == k else { return false }
        return language == nil || entry.language == language
    }

    /// 原句去首尾空白；空白原句视为 nil
    static func normalized(_ c: CaptureContext) -> CaptureContext {
        var c = c
        let s = c.sentence?.trimmingCharacters(in: .whitespacesAndNewlines)
        c.sentence = (s?.isEmpty ?? true) ? nil : s
        return c
    }

    /// 原句已存在（按 `key` 比较）则不重复追加；无原句的收词只记录第一次
    static func shouldAppend(_ c: CaptureContext, to captures: [CaptureContext]) -> Bool {
        let k = normalized(c).sentence.map(key)
        return !captures.contains { normalized($0).sentence.map(key) == k }
    }

    /// 首尾要去掉的字符：空白与常见标点（撇号、连字符可能是词的一部分，保留）
    private static let edgeTrimmed = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ".,;:!?¡¿\"“”«»„()[]{}…"))
}

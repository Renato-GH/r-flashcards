//
//  DictionaryEnrichmentService.swift
//  R-Flashcards
//
//  词典补正。
//  Mac 启动时以及每次同步后，扫描发音「未校验」（source == llm）且未锁定 pronunciation 的 ready 条目：
//  查词典 → 以 `.enrichPronunciation` 调用 LLM（主失败换备）→ 只替换发音、词性、意大利语阴阳性 / 单复数 / 复数形式。
//  先构建完整的新内容并通过校验，再一次性写入；任何一步失败都保持原样。iOS 上不做任何事。
//

import Foundation
import SwiftData

final class DictionaryEnrichmentService: EnrichmentService {
    private let context: ModelContext
    private let settings: AppSettings
    private let llm: any LLMClient
    private let dictionary: any DictionaryLookup
    private let sync: () -> any SyncEngine
    private let now: () -> Date
    private let defaults: UserDefaults

    private var isRunning = false
    /// 运行期间又被触发（例如同步带来了新条目）：本轮结束后再扫一遍
    private var needsAnotherPass = false
    /// 已有结论的条目 → 当时的 updatedAt（每轮开始读一次，结束写回一次）
    private var settled: [UUID: Date] = [:]
    /// 暂时性失败（网络 / 提供方）的时间：AppConfig.Dictionary.enrichmentRetryInterval 内不再重试（只在内存里）
    private var failedAt: [UUID: Date] = [:]

    init(context: ModelContext, settings: AppSettings, llm: any LLMClient, dictionary: any DictionaryLookup,
         sync: @escaping () -> any SyncEngine, now: @escaping () -> Date = { .now }, defaults: UserDefaults = .standard) {
        self.context = context
        self.settings = settings
        self.llm = llm
        self.dictionary = dictionary
        self.sync = sync
        self.now = now
        self.defaults = defaults
    }

    convenience init(context: ModelContext, settings: AppSettings, llm: any LLMClient, dictionary: any DictionaryLookup, sync: any SyncEngine) {
        self.init(context: context, settings: settings, llm: llm, dictionary: dictionary, sync: { sync })
    }

    func enrichUnverified() async {
        #if os(macOS)
        guard !isRunning else { needsAnotherPass = true; return }
        isRunning = true
        defer { isRunning = false }
        repeat {
            needsAnotherPass = false
            settled = loadSettled()
            let (ids, existing) = candidateIDs()
            for id in ids {
                await enrich(id)
            }
            saveSettled(keeping: existing)
        } while needsAnotherPass
        #endif
    }

    // MARK: 扫描

    /// 需要补正的条目，以及当前所有 ready 条目的 id（用于清理已删除条目的记录）
    private func candidateIDs() -> (candidates: [UUID], existing: Set<UUID>) {
        let ready = GenerationStatus.ready.rawValue
        let descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.generationStatusRaw == ready },
                                                sortBy: [SortDescriptor(\.createdAt)])
        let entries = (try? context.fetch(descriptor)) ?? []
        let retryAfter = now().addingTimeInterval(-AppConfig.Dictionary.enrichmentRetryInterval)
        let candidates = entries.filter { entry in
            settled[entry.id] != entry.updatedAt && (failedAt[entry.id] ?? .distantPast) < retryAfter && Self.needsEnrichment(entry)
        }
        return (candidates.map(\.id), Set(entries.map(\.id)))
    }

    private static func needsEnrichment(_ entry: Entry) -> Bool {
        entry.generationStatus == .ready
            && !entry.lockedFields.contains(.pronunciation)
            && entry.content?.pronunciation.source == .llm
    }

    private func entry(_ id: UUID) -> Entry? {
        var descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    // MARK: 已有结论的条目（持久化：跨启动不重复调用 LLM）

    /// 词典里查不到，或模型确认词典里没有这份发音：记下当时的 updatedAt，条目被修改之前不再尝试。
    /// 网络 / 提供方失败这类暂时性错误不记录（只在内存里退避），之后再试。
    /// 存 `timeIntervalSinceReferenceDate`（Date 的内部值）：往返完全相等；换成 1970 基准会因加减偏移丢精度，导致每次都重查
    private func loadSettled() -> [UUID: Date] {
        let raw = defaults.dictionary(forKey: AppConfig.Dictionary.enrichmentSettledDefaultsKey) as? [String: Double] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
            UUID(uuidString: key).map { ($0, Date(timeIntervalSinceReferenceDate: value)) }
        })
    }

    /// 写回一次，并去掉已不存在（或不再是 ready）的条目
    private func saveSettled(keeping existing: Set<UUID>) {
        let raw = Dictionary(uniqueKeysWithValues: settled.filter { existing.contains($0.key) }
            .map { ($0.key.uuidString, $0.value.timeIntervalSinceReferenceDate) })
        defaults.set(raw, forKey: AppConfig.Dictionary.enrichmentSettledDefaultsKey)
    }

    private func markSettled(_ id: UUID, at updatedAt: Date) {
        settled[id] = updatedAt
    }

    // MARK: 单条补正

    private func enrich(_ id: UUID) async {
        guard let entry = entry(id), Self.needsEnrichment(entry) else { return }
        let updatedAt = entry.updatedAt

        let term = entry.lemma.isBlank ? entry.inputText : entry.lemma
        let lookup = dictionary
        let excerpts = await Task.detached { lookup.lookup(term) }.value
        // 无摘录：保持 llm
        guard !excerpts.isEmpty else { return markSettled(id, at: updatedAt) }

        let request = GenerationRequest(inputText: term, contextSentence: entry.latestCaptureSentence,
                                        languageHint: entry.language, dictionaryExcerpts: excerpts, mode: .enrichPronunciation)
        // 暂时性失败：不记结论，一段时间内不再重试
        guard let generated = await generate(request) else {
            failedAt[id] = now()
            return
        }
        failedAt[id] = nil

        // 等待 LLM 期间条目可能被编辑 / 锁定 / 删除：以写入时的最新状态为准
        guard let current = self.entry(id), current.updatedAt == updatedAt, Self.needsEnrichment(current),
              let content = current.content else { return }
        guard let updated = EnrichmentMapping.apply(generated, to: content, lemma: current.lemma, language: current.language,
                                                    locked: current.lockedFields, excerpts: excerpts) else {
            return markSettled(id, at: updatedAt)
        }
        do {
            try context.commit {
                current.content = updated
                current.updatedAt = now()
                sync().emit(.entryUpsert(current.snapshot()))
            }
        } catch {
            // 保存失败已回滚：保持原样，下次再试
        }
    }

    /// 按 enabledProviders 顺序调用：主失败换备；全部失败返回 nil
    private func generate(_ request: GenerationRequest) async -> GeneratedEntry? {
        for provider in settings.enabledProviders {
            if let result = try? await llm.generate(request, provider: provider) { return result }
        }
        return nil
    }
}

/// LLM 补正结果 → EntryContent 的最小映射（发音必须在词典摘录原文中找得到）
nonisolated enum EnrichmentMapping {
    /// 返回替换后的新内容；无需写入（模型未声明来自词典、摘录中找不到这份发音、语言或 lemma 不符、无变化）或校验失败时返回 nil
    static func apply(_ generated: GeneratedEntry, to content: EntryContent, lemma: String, language: Language,
                      locked: Set<ContentFieldGroup>, excerpts: [DictionaryExcerpt]) -> EntryContent? {
        // 发音已锁定则补正没有意义；模型未声明来自词典时，新发音仍是模型自己的推测，不替换（保持 llm）
        guard !locked.contains(.pronunciation), generated.pronunciation.fromDictionary, generated.language == language,
              // 同形异义 / 词形跳转时模型可能换成了另一个词：不能把另一个词的发音写进来
              CaptureMatching.key(generated.lemma) == CaptureMatching.key(lemma) else { return nil }

        let p = generated.pronunciation
        var pronunciation = EntryContent.Pronunciation(
            ipaUS: EntryContentBuilder.cleanIPA(p.ipaUS), ipaUK: EntryContentBuilder.cleanIPA(p.ipaUK),
            syllabification: cleanText(p.syllabification), source: .dictionary, dictionaryName: nil)
        guard let evidence = EntryContentBuilder.dictionaryEvidence(for: pronunciation, in: excerpts) else { return nil }
        pronunciation.dictionaryName = evidence.dictionaryName

        var result = content
        result.pronunciation = pronunciation
        result.provenance.dictionaryGrounded = true
        if !locked.contains(.pos) { result.pos = generated.pos }

        if language == .it, !locked.contains(.profile), let italian = generated.italian {
            var profile = result.italian ?? EntryContent.ItalianProfile(gender: nil, number: nil, pluralForm: nil, verbNotes: nil)
            profile.gender = italian.gender
            profile.number = italian.number
            profile.pluralForm = cleanText(italian.pluralForm)
            result.italian = profile
        }

        guard result != content else { return nil }
        do { try result.validate(language: language) } catch { return nil }
        return result
    }

    private static func cleanText(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

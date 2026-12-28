//
//  DefaultGenerationQueue.swift
//  R-Flashcards
//
//  生成队列。MainActor：只在主线程读写 SwiftData；
//  词典查询与 LLM 调用在后台执行。生成过程中不提问、不弹窗、不发通知。
//

import Foundation
import Observation
import OSLog
import SwiftData

@Observable
final class DefaultGenerationQueue: GenerationQueue {
    private enum Job: Equatable { case generate, regenerate }

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let client: any LLMClient
    @ObservationIgnored private let dictionary: any DictionaryLookup
    @ObservationIgnored private let sync: any SyncEngine
    @ObservationIgnored private let speech: any SpeechPlayer
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void

    /// 正在处理的条目（UI 可据此显示「重新生成中」）
    private(set) var inFlight: Set<UUID> = []
    @ObservationIgnored private var waiting: [(id: UUID, job: Job)] = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: AppConfig.bundleID, category: "Generation")

    init(
        context: ModelContext,
        settings: AppSettings,
        client: any LLMClient,
        dictionary: any DictionaryLookup,
        sync: any SyncEngine,
        speech: any SpeechPlayer,
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.context = context
        self.settings = settings
        self.client = client
        self.dictionary = dictionary
        self.sync = sync
        self.speech = speech
        self.now = now
        self.sleep = sleep
    }

    // MARK: - GenerationQueue

    func enqueue(_ entryID: UUID) {
        guard let entry = fetch(entryID), isLocal(entry), entry.generationStatus == .pending else { return }
        schedule(entryID, .generate)
    }

    /// 手动重试：用户明确操作，因此不限本机条目（自动生成与自动重试仍只限本机）
    func retry(_ entryID: UUID) {
        guard let entry = fetch(entryID), entry.generationStatus == .failed else { return }
        retryTasks.removeValue(forKey: entryID)?.cancel()
        schedule(entryID, .generate)
    }

    func regenerate(_ entryID: UUID) {
        guard let entry = fetch(entryID), entry.generationStatus == .ready, entry.content != nil else { return }
        schedule(entryID, .regenerate)
    }

    /// 启动时调用：本进程里还没有任何任务，所以本机的 pending / generating 都是上次中断留下的，全部恢复；
    /// 失败但还有自动重试次数的条目重新排期自动重试（上次可能在等待重试时退出）
    func resumePending() {
        let device = settings.deviceID
        let pending = GenerationStatus.pending.rawValue
        let generating = GenerationStatus.generating.rawValue
        let failed = GenerationStatus.failed.rawValue
        let descriptor = FetchDescriptor<Entry>(
            predicate: #Predicate { $0.originDeviceID == device
                && ($0.generationStatusRaw == pending || $0.generationStatusRaw == generating || $0.generationStatusRaw == failed) },
            sortBy: [SortDescriptor(\.createdAt)])
        for entry in (try? context.fetch(descriptor)) ?? [] where !isScheduled(entry.id) {
            switch entry.generationStatus {
            case .pending, .generating:
                schedule(entry.id, .generate)
            case .failed where entry.generationAttempts <= AppConfig.LLM.autoRetryLimit && retryTasks[entry.id] == nil:
                scheduleAutoRetry(entry.id)
            default:
                break
            }
        }
    }

    /// 测试用：等待所有正在进行和已排期的工作完成（含自动重试）
    func waitUntilIdle() async {
        while let task = tasks.values.first ?? retryTasks.values.first {
            await task.value
        }
    }

    // MARK: - 调度

    private func isScheduled(_ id: UUID) -> Bool {
        inFlight.contains(id) || waiting.contains { $0.id == id }
    }

    private func schedule(_ id: UUID, _ job: Job) {
        guard !isScheduled(id) else { return }
        waiting.append((id, job))
        pump()
    }

    private func pump() {
        while inFlight.count < AppConfig.LLM.maxConcurrentGenerations, !waiting.isEmpty {
            let next = waiting.removeFirst()
            inFlight.insert(next.id)
            tasks[next.id] = Task { [weak self] in
                guard let self else { return }
                switch next.job {
                case .generate: await self.runGenerate(next.id)
                case .regenerate: await self.runRegenerate(next.id)
                }
                self.inFlight.remove(next.id)
                self.tasks.removeValue(forKey: next.id)
                self.pump()
            }
        }
    }

    // MARK: - 生成（第 3–8 步）

    private func runGenerate(_ id: UUID) async {
        guard let entry = fetch(id), entry.generationStatus != .ready else { return }
        guard commit({ entry.generationStatus = .generating }) else { return }

        let request = await makeRequest(for: entry)
        let providers = settings.enabledProviders
        let result: Result<BuiltEntry, GenerationFailure>
        do {
            result = .success(try await GenerationPipeline.run(client: client, request: request, providers: providers, now: now))
        } catch {
            result = .failure(error)
        }

        // 生成期间条目可能已被删除
        guard let entry = fetch(id) else { return }
        switch result {
        case .success(let built):
            if let target = duplicate(of: entry, lemma: built.lemma, language: built.language) {
                if !merge(entry, into: target) { markFailed(entry, String(localized: "Couldn’t merge into the existing entry")) }
            } else if commit({
                // 先在内存里构建并校验完毕，这里一次性写入
                entry.lemma = built.lemma
                entry.language = built.language
                entry.content = built.content
                entry.generationStatus = .ready
                entry.generationError = nil
                entry.updatedAt = now()
                sync.emit(.entryUpsert(entry.snapshot()))
            }) {
                prefetchAudio(for: entry)
            } else {
                // 写入失败已回滚到 generating：按普通失败处理，不让条目停在 generating
                markFailed(entry, String(localized: "Couldn’t save the generated entry"))
            }
        case .failure(let failure):
            markFailed(entry, failure.description)
        }
    }

    /// 标记失败；本机条目还有自动重试次数时排期重试
    private func markFailed(_ entry: Entry, _ message: String) {
        let saved = commit {
            entry.generationStatus = .failed
            entry.generationError = message
            entry.generationAttempts += 1
        }
        if saved, isLocal(entry), entry.generationAttempts <= AppConfig.LLM.autoRetryLimit {
            scheduleAutoRetry(entry.id)
        }
    }

    /// 再生成：合并 lockedFields 后校验，失败时原内容与状态不变。
    /// 语言不变；lemma 可以变，但不能与另一个已有词条重复
    private func runRegenerate(_ id: UUID) async {
        guard let entry = fetch(id), entry.generationStatus == .ready, let existing = entry.content else { return }
        let locked = entry.lockedFields
        let request = await makeRequest(for: entry)
        let providers = settings.enabledProviders
        let result: Result<BuiltEntry, GenerationFailure>
        do {
            result = .success(try await GenerationPipeline.run(client: client, request: request, providers: providers,
                                                               now: now, merging: (existing, locked)))
        } catch {
            result = .failure(error)
        }

        guard let entry = fetch(id), let current = entry.content else { return }
        switch result {
        case .success(let built):
            if let reason = regenerateRejection(entry, built) {
                commit { entry.generationError = reason }
                return
            }
            // 生成期间用户可能又编辑 / 锁定了字段，或补正 / 同步更新了内容：以写入时的内容与 lockedFields 为准再合并一次
            var content = current.replacing(with: built.content, preserving: entry.lockedFields)
            // 新结果没有词典依据（如在 iPhone 上再生成）时，不把已经过词典校验的发音降级；
            // lemma 变了的话旧发音属于另一个词，不能沿用
            if content.pronunciation.source == .llm, current.pronunciation.source == .dictionary,
               CaptureMatching.key(built.lemma) == CaptureMatching.key(entry.lemma) {
                content.pronunciation = current.pronunciation
            }
            guard (try? content.validate(language: entry.language)) != nil else {
                commit { entry.generationError = String(localized: "The new version, combined with your locked fields, didn’t pass the checks") }
                return
            }
            if commit({
                entry.lemma = built.lemma
                entry.content = content
                entry.generationError = nil
                entry.updatedAt = now()
                sync.emit(.entryUpsert(entry.snapshot()))
            }) {
                prefetchAudio(for: entry)
            }
        case .failure(let failure):
            commit { entry.generationError = failure.description }
        }
    }

    /// 再生成结果不能采用的原因：语言变了，或新 lemma 与另一个已有词条重复
    private func regenerateRejection(_ entry: Entry, _ built: BuiltEntry) -> String? {
        if built.language != entry.language {
            return String(localized: "The new version was detected as \(built.language.displayName), not this entry’s language. The original was kept")
        }
        if CaptureMatching.key(built.lemma) != CaptureMatching.key(entry.lemma),
           let other = duplicate(of: entry, lemma: built.lemma, language: entry.language) {
            return String(localized: "The new version’s lemma “\(built.lemma)” is already used by the entry “\(other.lemma)”. The original was kept")
        }
        return nil
    }

    private func makeRequest(for entry: Entry) async -> GenerationRequest {
        let input = entry.inputText
        let dictionary = self.dictionary
        // 词典查询是同步调用，放到后台执行（iOS 上注入的实现返回空）
        let raw = await Task.detached { dictionary.lookup(input) }.value
        return GenerationRequest(inputText: input,
                                 contextSentence: entry.latestCaptureSentence,
                                 languageHint: settings.defaultLanguage,
                                 dictionaryExcerpts: GenerationPipeline.truncate(raw),
                                 mode: .full)
    }

    private func scheduleAutoRetry(_ id: UUID) {
        retryTasks[id]?.cancel()
        let delay = AppConfig.LLM.autoRetryDelay
        retryTasks[id] = Task { [weak self, sleep] in
            await sleep(delay)
            guard let self else { return }
            self.retryTasks.removeValue(forKey: id)
            guard !Task.isCancelled, let entry = self.fetch(id), entry.generationStatus == .failed else { return }
            self.schedule(id, .generate)
        }
    }

    // MARK: - 去重（第 7 步）

    /// 已存在的同 (language, lemma) ready 条目（不区分大小写，区分变音符号）
    private func duplicate(of entry: Entry, lemma: String, language: Language) -> Entry? {
        let languageRaw = language.rawValue
        let ready = GenerationStatus.ready.rawValue
        let id = entry.id
        let descriptor = FetchDescriptor<Entry>(
            predicate: #Predicate { $0.languageRaw == languageRaw && $0.generationStatusRaw == ready && $0.id != id },
            sortBy: [SortDescriptor(\.createdAt)])
        let key = CaptureMatching.key(lemma)
        return ((try? context.fetch(descriptor)) ?? []).first { CaptureMatching.key($0.lemma) == key }
    }

    /// 把本条的原句并入已有条目，再按普通删除处理本条（墓碑 + 删除事件，与界面删除同一路径）。
    /// 原句没能并入时返回 false（本条保持原样）
    private func merge(_ entry: Entry, into target: Entry) -> Bool {
        guard commit({
            var captures = target.captures
            for c in entry.captures where !captures.contains(c) { captures.append(c) }
            target.captures = captures
            target.updatedAt = now()
            sync.emit(.entryUpsert(target.snapshot()))
        }) else { return false }
        do {
            try EntryActions(context: context, sync: sync).delete(entry, at: now())
        } catch {
            logger.error("合并重复条目后删除失败：\(error.localizedDescription, privacy: .public)")
        }
        return true
    }

    // MARK: - 工具

    private func prefetchAudio(for entry: Entry) {
        var texts = [entry.lemma]
        if let first = entry.content?.examples.first?.sentence { texts.append(first) }
        speech.prefetch(texts, language: entry.language)
    }

    private func isLocal(_ entry: Entry) -> Bool { entry.originDeviceID == settings.deviceID }

    private func fetch(_ id: UUID) -> Entry? {
        var descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    /// `context.commit` 加日志：失败时已整体回滚（包括同步事件），返回 false
    @discardableResult
    private func commit(_ changes: () throws -> Void) -> Bool {
        do {
            try context.commit(changes)
            return true
        } catch {
            logger.error("保存失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

//
//  GenerationQueueTests.swift
//  DefaultGenerationQueue 状态机、主备切换、重试、再生成原子性、锁定字段、去重、事件
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

@MainActor
private final class GenHarness {
    let container = AppServices.makeContainer(inMemory: true)
    let settings = AppSettings(defaults: UserDefaults(suiteName: "tests.gen.\(UUID().uuidString)")!)
    let client: GenFakeLLMClient
    let sync = GenFakeSyncEngine()
    let speech = GenFakeSpeechPlayer()
    let sleeper = GenSleepRecorder()
    let queue: DefaultGenerationQueue
    var context: ModelContext { container.mainContext }

    init(excerpts: [DictionaryExcerpt] = [], now: Date = GenSamples.date,
         handler: @escaping GenFakeLLMClient.Handler = { _, _, _ in GenSamples.english() }) {
        client = GenFakeLLMClient(handler)
        settings.providers = Fixtures.deepseekFirstProviders
        queue = DefaultGenerationQueue(context: container.mainContext, settings: settings, client: client,
                                       dictionary: GenFakeDictionary(excerpts: excerpts), sync: sync, speech: speech,
                                       now: { now }, sleep: sleeper.sleep)
    }

    @discardableResult
    func insert(input: String = "phases", sentence: String? = nil, status: GenerationStatus = .pending,
                device: String? = nil) -> Entry {
        let e = Entry(language: .en, lemma: input, inputText: input,
                      captures: [CaptureContext(sentence: sentence, sourceType: .manual, capturedAt: GenSamples.date)],
                      originDeviceID: device ?? settings.deviceID, createdAt: GenSamples.date)
        e.generationStatus = status
        context.insert(e)
        try! context.save()
        return e
    }

    func entry(_ id: UUID) -> Entry? {
        try! context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })).first
    }

    /// 等到假客户端挂起了 `count` 个调用
    func waitForSuspended(_ count: Int) async {
        for _ in 0..<10_000 where client.suspendedCount < count { await Task.yield() }
    }
}

@MainActor
struct GenerationQueueTests {
    // MARK: 状态机

    @Test func pendingBecomesReadyAndEmitsUpsertAndPrefetch() async throws {
        let h = GenHarness()
        let e = h.insert(input: "phases")
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()

        let entry = try #require(h.entry(e.id))
        #expect(entry.generationStatus == .ready)
        #expect(entry.lemma == "phase")
        #expect(entry.generationError == nil)
        #expect(entry.updatedAt == GenSamples.date)
        let content = try #require(entry.content)
        try content.validate(language: .en)
        #expect(content.provenance.provider == "deepseek")
        #expect(content.provenance.promptVersion == AppConfig.LLM.promptVersion)
        #expect(h.sync.events == [.entryUpsert(entry.snapshot())])
        #expect(h.speech.prefetched.count == 1)
        #expect(h.speech.prefetched.first?.texts == ["phase", content.examples[0].sentence])
        #expect(h.speech.prefetched.first?.language == .en)
    }

    @Test func entryIsGeneratingWhileRequestInFlight() async throws {
        let h = GenHarness()
        h.client.suspend = true
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.waitForSuspended(1)
        #expect(e.generationStatus == .generating)
        #expect(h.queue.inFlight == [e.id])
        h.client.resumeAll()
        await h.queue.waitUntilIdle()
        #expect(e.generationStatus == .ready)
        #expect(h.queue.inFlight.isEmpty)
    }

    @Test func atMostTwoConcurrentGenerations() async throws {
        let h = GenHarness()
        h.client.suspend = true
        let ids = (0..<3).map { h.insert(input: "w\($0)").id }
        ids.forEach(h.queue.enqueue)
        await h.waitForSuspended(2)
        for _ in 0..<200 { await Task.yield() }
        #expect(h.client.suspendedCount == AppConfig.LLM.maxConcurrentGenerations)
        #expect(h.client.calls.count == 2)
        h.client.suspend = false
        h.client.resumeAll()
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.count == 3)
    }

    @Test func duplicateEnqueueIsIgnored() async throws {
        let h = GenHarness()
        let e = h.insert()
        h.queue.enqueue(e.id)
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.count == 1)
    }

    @Test func contextSentenceAndDictionaryExcerptsArePassed() async throws {
        let long = String(repeating: "x", count: AppConfig.Dictionary.maxTotalExcerptLength * 2)
        let excerpts = [DictionaryExcerpt(dictionaryName: "Oxford Paravia", headword: "phase", text: "phase | feɪz | sample entry"),
                        DictionaryExcerpt(dictionaryName: "Other", headword: "phase", text: long)]
        let h = GenHarness(excerpts: excerpts)
        let e = h.insert(sentence: "We're entering a new phase.")
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()

        let request = try #require(h.client.calls.first?.request)
        #expect(request.contextSentence == "We're entering a new phase.")
        #expect(request.mode == .full)
        #expect(request.dictionaryExcerpts.count == 2)
        #expect(request.dictionaryExcerpts.map(\.text.count).reduce(0, +) <= AppConfig.Dictionary.maxTotalExcerptLength)
        let content = try #require(e.content)
        #expect(content.pronunciation.source == .dictionary)
        #expect(content.pronunciation.dictionaryName == "Oxford Paravia")
        #expect(content.provenance.dictionaryGrounded)
        #expect(content.examples.first?.source == .capture)
    }

    // MARK: 主备切换

    @Test func fallsBackToBackupOnPrimaryError() async throws {
        let h = GenHarness { _, provider, _ in
            if provider.id == "deepseek" { throw LLMError.http(status: 503, body: "busy") }
            return GenSamples.english()
        }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.map(\.provider) == ["deepseek", "openai"])
        #expect(e.generationStatus == .ready)
        #expect(e.content?.provenance.provider == "openai")
        #expect(e.content?.provenance.model == "gpt-6-luna")
    }

    @Test func fallsBackToBackupOnValidationFailure() async throws {
        let h = GenHarness { _, provider, _ in
            provider.id == "deepseek" ? GenSamples.english(examples: 0) : GenSamples.english()
        }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.map(\.provider) == ["deepseek", "openai"])
        #expect(e.generationStatus == .ready)
        #expect(e.content?.provenance.provider == "openai")
    }

    @Test func disabledProvidersAreSkipped() async throws {
        let h = GenHarness()
        h.settings.providers = h.settings.providers.map { var p = $0; if p.id == "deepseek" { p.enabled = false }; return p }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.map(\.provider) == ["openai"])
    }

    // MARK: 失败与重试

    @Test func allProvidersFailAutoRetriesOnceThenStops() async throws {
        let h = GenHarness { _, _, _ in throw LLMError.timeout }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()

        #expect(e.generationStatus == .failed)
        #expect(e.generationAttempts == 1 + AppConfig.LLM.autoRetryLimit)
        #expect(h.sleeper.delays == [AppConfig.LLM.autoRetryDelay])
        #expect(h.client.calls.count == 2 * (1 + AppConfig.LLM.autoRetryLimit))
        let error = try #require(e.generationError)
        #expect(error.contains("DeepSeek") && error.contains("OpenAI"))
        #expect(e.content == nil)
        #expect(h.sync.events.isEmpty)
        #expect(h.speech.prefetched.isEmpty)

        // 手动重试：仍失败，次数 +1，不再自动重试
        h.queue.retry(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.generationAttempts == 2 + AppConfig.LLM.autoRetryLimit)
        #expect(h.sleeper.delays.count == 1)
    }

    @Test func autoRetrySucceeds() async throws {
        let h = GenHarness { _, _, index in
            if index <= 2 { throw LLMError.network("offline") }
            return GenSamples.english()
        }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.generationStatus == .ready)
        #expect(e.generationAttempts == 1)
        #expect(e.generationError == nil)
        #expect(h.sleeper.delays == [AppConfig.LLM.autoRetryDelay])
    }

    @Test func manualRetryAfterExhaustedAutoRetry() async throws {
        let h = GenHarness { _, _, _ in throw LLMError.invalidResponse("bad") }
        let e = h.insert()
        h.queue.enqueue(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.generationStatus == .failed)

        h.client.handler = { _, _, _ in GenSamples.english() }
        h.queue.retry(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.generationStatus == .ready)
        #expect(e.generationError == nil)
        #expect(h.sync.events.count == 1)
    }

    @Test func retryIgnoresNonFailedEntries() async throws {
        let h = GenHarness()
        let e = h.insert(status: .ready)
        h.queue.retry(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.isEmpty)
    }

    // MARK: 本机限制与恢复

    @Test func entriesFromOtherDevicesAreNotProcessed() async throws {
        let h = GenHarness()
        let e = h.insert(device: "other-device")
        h.queue.enqueue(e.id)
        h.queue.resumePending()
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.isEmpty)
        #expect(e.generationStatus == .pending)
    }

    @Test func resumePendingRecoversInterruptedWorkOnLaunch() async throws {
        let now = GenSamples.date
        // 每个输入生成各自的 lemma，避免被生成去重合并掉
        let h = GenHarness(now: now) { request, _, _ in GenSamples.english(lemma: request.inputText) }
        let pending = h.insert(input: "a")
        let interrupted = h.insert(input: "b", status: .generating)
        let retryable = h.insert(input: "c", status: .failed)
        let exhausted = h.insert(input: "d", status: .failed)
        exhausted.generationAttempts = 1 + AppConfig.LLM.autoRetryLimit
        let foreign = h.insert(input: "e", device: "other-device")
        try h.context.save()
        h.queue.resumePending()
        await h.queue.waitUntilIdle()

        // 启动时进程里没有任务：本机的 generating 一定是上次中断的，立即恢复；失败但还有自动重试次数的重新排期
        #expect(Set(h.client.calls.map(\.request.inputText)) == ["a", "b", "c"])
        #expect(pending.generationStatus == .ready)
        #expect(interrupted.generationStatus == .ready)
        #expect(retryable.generationStatus == .ready)
        #expect(h.sleeper.delays == [AppConfig.LLM.autoRetryDelay])
        #expect(exhausted.generationStatus == .failed)
        #expect(foreign.generationStatus == .pending)
    }

    // MARK: 去重（第 7 步）

    @Test func duplicateLemmaMergesCapturesIntoExistingReadyEntry() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(lemma: "Phase") }
        let existing = h.insert(input: "phase", sentence: "Old sentence.", status: .ready)
        existing.lemma = "phase"
        existing.content = Fixtures.content()
        try h.context.save()
        let newer = h.insert(input: "phases", sentence: "A new phase begins.")
        let newerID = newer.id
        let newerCapture = newer.captures[0]

        h.queue.enqueue(newerID)
        await h.queue.waitUntilIdle()

        #expect(h.entry(newerID) == nil)
        #expect(existing.captures.count == 2)
        #expect(existing.captures.contains(newerCapture))
        #expect(existing.updatedAt == GenSamples.date)
        #expect(existing.content == Fixtures.content())
        #expect(h.sync.events == [.entryUpsert(existing.snapshot()), .entryDelete(entryID: newerID, deletedAt: GenSamples.date)])
        #expect(h.speech.prefetched.isEmpty)
    }

    /// 去重区分变音符号：意大利语 dà / da 是不同的词
    @Test func lemmaDifferingOnlyInAccentIsNotMerged() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(lemma: "phàse") }
        let existing = h.insert(input: "phase", status: .ready)
        existing.content = Fixtures.content()
        try h.context.save()
        let newer = h.insert(input: "phàse")
        h.queue.enqueue(newer.id)
        await h.queue.waitUntilIdle()
        #expect(h.entry(newer.id)?.generationStatus == .ready)
        #expect(existing.captures.count == 1)
    }

    @Test func mergeDeletesDuplicateLikeUserDelete() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(lemma: "phase") }
        let existing = h.insert(input: "phase", status: .ready)
        existing.content = Fixtures.content()
        try h.context.save()
        let newer = h.insert(input: "phases")
        let newerID = newer.id
        h.context.insert(ReviewLog(entryID: newerID, rating: .good, reviewedAt: GenSamples.date, deviceID: "d"))
        try h.context.save()
        h.queue.enqueue(newerID)
        await h.queue.waitUntilIdle()
        #expect(h.entry(newerID) == nil)
        #expect(try h.context.fetch(FetchDescriptor<ReviewLog>()).isEmpty)
        let tomb = try #require(try h.context.fetch(FetchDescriptor<SyncTombstone>()).first)
        #expect(tomb.targetID == newerID && tomb.kind == .entry)
    }

    @Test func sameLemmaInOtherLanguageIsNotMerged() async throws {
        let h = GenHarness { _, _, _ in GenSamples.italian(lemma: "camera") }
        let english = h.insert(input: "camera", status: .ready)
        english.content = Fixtures.content()
        try h.context.save()
        let italian = h.insert(input: "camera", sentence: "Ho prenotato una camera.")
        h.queue.enqueue(italian.id)
        await h.queue.waitUntilIdle()
        #expect(h.entry(italian.id)?.generationStatus == .ready)
        #expect(h.entry(italian.id)?.language == .it)
        #expect(english.captures.count == 1)
    }

    // MARK: 再生成（原子替换 + lockedFields）

    @Test func regenerateFailureKeepsOriginalContent() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(examples: 0) }
        let e = h.insert(input: "phase", status: .ready)
        e.lemma = "phase"
        e.content = Fixtures.content()
        e.updatedAt = Date(timeIntervalSince1970: 1)
        try h.context.save()

        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()

        #expect(h.client.calls.count == 2)
        #expect(e.content == Fixtures.content())
        #expect(e.generationStatus == .ready)
        #expect(e.lemma == "phase")
        #expect(e.updatedAt == Date(timeIntervalSince1970: 1))
        #expect(e.generationError != nil)
        #expect(h.sync.events.isEmpty)
    }

    @Test func regenerateRespectsLockedFields() async throws {
        let h = GenHarness()
        let e = h.insert(input: "phase", status: .ready)
        e.lemma = "phase"
        let old = Fixtures.content()
        e.content = old
        e.lockedFields = [.senses, .pronunciation]
        try h.context.save()

        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()

        let content = try #require(e.content)
        #expect(content.senses == old.senses)
        #expect(content.pronunciation == old.pronunciation)
        #expect(content.examples != old.examples)
        #expect(content.examples.first?.sentence == "Example sentence number 1.")
        #expect(content.provenance.provider == "deepseek")
        #expect(e.lockedFields == [.senses, .pronunciation])
        #expect(e.generationStatus == .ready)
        #expect(h.sync.events == [.entryUpsert(e.snapshot())])
        #expect(h.speech.prefetched.count == 1)
    }

    @Test func regenerateSucceedsWhenLockedFieldsCoverInvalidParts() async throws {
        // 新结果没有例句，但例句已锁定 → 合并后合法，可以写入
        let h = GenHarness { _, _, _ in GenSamples.english(examples: 0) }
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()
        e.lockedFields = [.examples]
        try h.context.save()

        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.count == 1)
        #expect(e.content?.examples == Fixtures.content().examples)
        #expect(e.content?.senses.first?.definition == "a distinct period in a process")
    }

    /// 生成期间用户又编辑了已锁定的释义：写回时以当前内容为准，不用请求前的快照覆盖
    @Test func regenerateKeepsEditsMadeWhileWaiting() async throws {
        let h = GenHarness()
        h.client.suspend = true
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()
        e.lockedFields = [.senses]
        try h.context.save()

        h.queue.regenerate(e.id)
        await h.waitForSuspended(1)
        var edited = try #require(e.content)
        edited.senses[0].glossZh = "生成期间改的"
        e.content = edited
        try h.context.save()
        h.client.resumeAll()
        await h.queue.waitUntilIdle()

        #expect(e.content?.senses == edited.senses)
        #expect(e.content?.examples.first?.sentence == "Example sentence number 1.")
    }

    @Test func regenerateRejectsLanguageChange() async throws {
        let h = GenHarness { _, _, _ in GenSamples.italian(lemma: "phase") }
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()
        try h.context.save()
        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.language == .en)
        #expect(e.content == Fixtures.content())
        #expect(e.generationError?.contains(Language.it.displayName) == true)
        #expect(h.sync.events.isEmpty)
    }

    @Test func regenerateRejectsLemmaThatDuplicatesAnotherEntry() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(lemma: "stage") }
        let other = h.insert(input: "stage", status: .ready)
        other.content = Fixtures.content()
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()
        try h.context.save()
        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.lemma == "phase")
        #expect(e.content == Fixtures.content())
        #expect(e.generationError?.contains("stage") == true)
    }

    @Test func regenerateWithoutDictionaryKeepsVerifiedPronunciation() async throws {
        let h = GenHarness()   // 无词典摘录 → 新发音为 llm
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()   // 发音来自词典
        try h.context.save()
        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.content?.pronunciation == Fixtures.content().pronunciation)
        #expect(e.content?.examples.first?.sentence == "Example sentence number 1.")
    }

    /// lemma 变了（phase → phasing）：旧的词典发音属于另一个词，不沿用
    @Test func regenerateWithNewLemmaDropsOldVerifiedPronunciation() async throws {
        let h = GenHarness { _, _, _ in GenSamples.english(lemma: "phasing") }
        let e = h.insert(input: "phase", status: .ready)
        e.content = Fixtures.content()   // 发音来自词典
        try h.context.save()
        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(e.lemma == "phasing")
        #expect(e.content?.pronunciation.source == .llm)
        #expect(e.content?.pronunciation.dictionaryName == nil)
    }

    @Test func regenerateIgnoresNonReadyEntries() async throws {
        let h = GenHarness()
        let e = h.insert(status: .pending)
        h.queue.regenerate(e.id)
        await h.queue.waitUntilIdle()
        #expect(h.client.calls.isEmpty)
    }

    @Test func deletedDuringGenerationIsDropped() async throws {
        let h = GenHarness()
        h.client.suspend = true
        let e = h.insert()
        let id = e.id
        h.queue.enqueue(id)
        await h.waitForSuspended(1)
        h.context.delete(e)
        try h.context.save()
        h.client.resumeAll()
        await h.queue.waitUntilIdle()
        #expect(h.entry(id) == nil)
        #expect(h.sync.events.isEmpty)
    }
}

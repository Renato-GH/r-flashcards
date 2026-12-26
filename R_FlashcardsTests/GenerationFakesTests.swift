//
//  GenerationFakesTests.swift
//  生成测试辅助：假 LLMClient / SyncEngine / SpeechPlayer / 词典 / HTTP 传输与样例数据
//

import Foundation
@testable import R_Flashcards

enum GenSamples {
    static let date = Date(timeIntervalSince1970: 1_790_000_000)

    static func english(lemma: String = "phase", examples: Int = 2, matchesCapture: Bool = true) -> GeneratedEntry {
        GeneratedEntry(
            language: .en, lemma: lemma, pos: .noun,
            senses: [
                .init(definition: "a distinct period in a process", glossZh: "阶段", register: .neutral, frequency: .common, matchesCapture: matchesCapture),
                .init(definition: "a stage of the moon", glossZh: "月相", register: .neutral, frequency: .uncommon, matchesCapture: false),
            ],
            examples: (0..<examples).map { .init(sentence: "Example sentence number \($0 + 1).", translationZh: "例句 \($0 + 1)") },
            pronunciation: .init(ipaUS: "/feɪz/", ipaUK: " feɪz ", syllabification: nil, fromDictionary: true),
            english: .init(isPhrasalVerb: false, baseVerb: "", particle: ""),
            italian: .init(gender: .masculine, number: nil, pluralForm: nil, verbNotes: nil),
            morphology: .init(variants: ["phases", "phases", " "], notes: ""),
            providerID: "deepseek", model: "deepseek-flash")
    }

    static func italian(lemma: String = "camera") -> GeneratedEntry {
        GeneratedEntry(
            language: .it, lemma: lemma, pos: .noun,
            senses: [.init(definition: "stanza di un'abitazione", glossZh: "房间", register: .neutral, frequency: .common, matchesCapture: true)],
            examples: [.init(sentence: "La camera è grande.", translationZh: "房间很大。")],
            pronunciation: .init(ipaUS: nil, ipaUK: nil, syllabification: "cà·me·ra", fromDictionary: false),
            english: .init(isPhrasalVerb: false, baseVerb: "", particle: ""),
            italian: .init(gender: .feminine, number: .singular, pluralForm: "camere", verbNotes: " "),
            morphology: .init(variants: ["camere"], notes: ""),
            providerID: "deepseek", model: "deepseek-flash")
    }

    static func responsesBody(_ items: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["id": "resp_1", "output": items])
    }

    static func message(_ text: String, phase: String? = "final_answer") -> [String: Any] {
        var m: [String: Any] = ["type": "message", "role": "assistant",
                                "content": [["type": "output_text", "text": text]]]
        if let phase { m["phase"] = phase }
        return m
    }

    static func json(_ entry: GeneratedEntry) -> String {
        String(decoding: try! JSONEncoder().encode(entry), as: UTF8.self)
    }
}

/// 假 LLMClient：按提供方 id 返回结果；可挂起以检查中间状态
nonisolated final class GenFakeLLMClient: LLMClient, @unchecked Sendable {
    typealias Handler = @Sendable (GenerationRequest, LLMProviderConfig, Int) throws -> GeneratedEntry

    private let lock = NSLock()
    private var _handler: Handler
    private var _calls: [(request: GenerationRequest, provider: String)] = []
    private var _suspended: [CheckedContinuation<Void, Never>] = []
    private var _suspend = false

    init(_ handler: @escaping Handler) { _handler = handler }

    var handler: Handler {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }
    var suspend: Bool {
        get { lock.withLock { _suspend } }
        set { lock.withLock { _suspend = newValue } }
    }
    var calls: [(request: GenerationRequest, provider: String)] { lock.withLock { _calls } }
    var suspendedCount: Int { lock.withLock { _suspended.count } }

    func resumeAll() {
        let conts = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { _suspended = [] }
            return _suspended
        }
        conts.forEach { $0.resume() }
    }

    func generate(_ request: GenerationRequest, provider: LLMProviderConfig) async throws -> GeneratedEntry {
        let (index, shouldSuspend) = lock.withLock { () -> (Int, Bool) in
            _calls.append((request, provider.id))
            return (_calls.count, _suspend)
        }
        if shouldSuspend {
            await withCheckedContinuation { c in lock.withLock { _suspended.append(c) } }
        }
        var entry = try handler(request, provider, index)
        entry.providerID = provider.id
        entry.model = provider.model
        return entry
    }
}

@MainActor final class GenFakeSyncEngine: SyncEngine {
    var events: [SyncEvent] = []
    var folderStatus: SyncFolderStatus { .notConfigured }
    var lastSyncAt: Date? { nil }
    func chooseFolder(_ url: URL) throws {}
    func emit(_ event: SyncEvent) { events.append(event) }
    func syncNow() async {}
    func audioDirectory() -> URL? { nil }
    func exportJSON() throws -> Data { Data() }
    func importJSON(_ data: Data) throws -> ImportSummary { ImportSummary(entries: 0, reviewLogs: 0) }
}

@MainActor final class GenFakeSpeechPlayer: SpeechPlayer {
    var prefetched: [(texts: [String], language: Language)] = []
    func play(_ text: String, language: Language, speed: PlaybackSpeed) async -> String? { nil }
    func stop() {}
    func prefetch(_ texts: [String], language: Language) { prefetched.append((texts, language)) }
}

nonisolated struct GenFakeDictionary: DictionaryLookup {
    var excerpts: [DictionaryExcerpt] = []
    func lookup(_ term: String) -> [DictionaryExcerpt] { excerpts }
}

nonisolated struct GenFakeTransport: LLMHTTPTransport {
    var respond: @Sendable (URLRequest) throws -> (Data, URLResponse)
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) { try respond(request) }

    static func ok(_ data: Data, status: Int = 200) -> GenFakeTransport {
        GenFakeTransport { req in
            (data, HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

/// 记录自动重试的延迟调用（立即返回）
nonisolated final class GenSleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _delays: [TimeInterval] = []
    var delays: [TimeInterval] { lock.withLock { _delays } }
    var sleep: @Sendable (TimeInterval) async -> Void {
        { [self] d in lock.withLock { _delays.append(d) } }
    }
}

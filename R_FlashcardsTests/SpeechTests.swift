//
//  SpeechTests.swift
//  缓存键、缓存命中、HTTP 请求构造、括号替换、缺密钥、云端失败回退、预取去重、语速映射、音色排序
//

import Testing
import Foundation
import AVFoundation
@testable import R_Flashcards

// MARK: - 测试替身

/// 记录调用的假引擎；`fileContents` 非 nil 时产出文件，否则按 `error` 失败或返回 .live
private final class FakeEngine: SpeechEngine, @unchecked Sendable {
    let id: String
    private let lock = NSLock()
    private var _requests: [(SpeechRequest, Double)] = []
    var error: Error?
    var fileContents: Data?
    var tempDirectory: URL

    init(id: String, error: Error? = nil, fileContents: Data? = nil, tempDirectory: URL) {
        self.id = id
        self.error = error
        self.fileContents = fileContents
        self.tempDirectory = tempDirectory
    }

    var requests: [(SpeechRequest, Double)] { lock.withLock { _requests } }

    func synthesize(_ request: SpeechRequest, rate: Double) async throws -> SpeechOutput {
        lock.withLock { _requests.append((request, rate)) }
        if let error { throw error }
        guard let fileContents else { return .live }
        let url = tempDirectory.appending(path: "\(UUID().uuidString).mp3")
        try fileContents.write(to: url)
        return .file(url)
    }
}

@MainActor private final class FakeFilePlayer: SpeechFilePlaying {
    var played: [(URL, PlaybackSpeed)] = []
    var stopCount = 0
    func play(fileAt url: URL, speed: PlaybackSpeed) async throws { played.append((url, speed)) }
    func stop() { stopCount += 1 }
}

@MainActor private final class FakeSync: SyncEngine {
    var audioDir: URL?
    init(audioDir: URL? = nil) { self.audioDir = audioDir }
    var folderStatus: SyncFolderStatus { .notConfigured }
    var lastSyncAt: Date? { nil }
    func chooseFolder(_ url: URL) throws {}
    func emit(_ event: SyncEvent) {}
    func syncNow() async {}
    func audioDirectory() -> URL? { audioDir }
    func exportJSON() throws -> Data { Data() }
    func importJSON(_ data: Data) throws -> ImportSummary { ImportSummary(entries: 0, reviewLogs: 0) }
}

private final class FakeTransport: SpeechHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    let status: Int
    let body: Data
    let contentType: String?
    init(status: Int = 200, body: Data = Data([0x49, 0x44, 0x33]), contentType: String? = nil) {
        self.status = status; self.body = body; self.contentType = contentType
    }
    var requests: [URLRequest] { lock.withLock { _requests } }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { _requests.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: contentType.map { ["Content-Type": $0] })!
        return (body, response)
    }
}

private func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "speech-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let httpProfile = VoiceProfile(engineID: AppConfig.Speech.httpEngineID, voiceID: "voice-x",
                                       model: "tts-model", baseURL: URL(string: "https://example.test/v1")!)

@MainActor private struct Harness {
    let dir = makeTempDir()
    let settings: AppSettings
    let http: FakeEngine
    let system: FakeEngine
    let files = FakeFilePlayer()
    let sync: FakeSync
    let cache: SpeechAudioCache
    let player: DefaultSpeechPlayer

    init(httpError: Error? = nil, syncAudio: Bool = false) {
        settings = AppSettings(defaults: UserDefaults(suiteName: "speech.tests.\(UUID().uuidString)")!)
        settings.voiceProfiles[.en] = httpProfile
        // 意大利语固定为系统引擎，不依赖默认值，测试关注的是回退机制本身
        settings.voiceProfiles[.it] = VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: "", model: nil, baseURL: nil)
        http = FakeEngine(id: AppConfig.Speech.httpEngineID, error: httpError, fileContents: Data("audio".utf8), tempDirectory: dir)
        system = FakeEngine(id: AppConfig.Speech.systemEngineID, tempDirectory: dir)
        sync = FakeSync(audioDir: syncAudio ? dir.appending(path: "sync-audio") : nil)
        cache = SpeechAudioCache(localDirectory: dir.appending(path: "local-cache"))
        let sync = sync
        player = DefaultSpeechPlayer(settings: settings, engines: [http, system], cache: cache,
                                     sync: { sync }, filePlayer: files)
    }
}

// MARK: - 缓存

struct SpeechCacheKeyTests {
    private let base = (engine: "http", model: "m", voice: "v", lang: Language.en, text: "phase")

    private func key(engine: String? = nil, model: String?? = nil, voice: String? = nil, lang: Language? = nil, text: String? = nil) -> String {
        SpeechAudioCache.key(engineID: engine ?? base.engine, model: model ?? base.model, voiceID: voice ?? base.voice,
                             language: lang ?? base.lang, text: text ?? base.text)
    }

    @Test func stableAndHex() {
        #expect(key() == key())
        #expect(key().count == 64)
        let isHex = key().allSatisfy { $0.isHexDigit }
        #expect(isHex)
    }

    @Test func sensitiveToEveryComponent() {
        let k = key()
        #expect(key(engine: "system") != k)
        #expect(key(model: "m2") != k)
        #expect(key(model: .some(nil)) != k)
        #expect(key(voice: "v2") != k)
        #expect(key(lang: .it) != k)
        #expect(key(text: "Phase") != k)
    }

    @Test func requestKeyMatchesComponents() {
        let request = SpeechRequest(text: "phase", language: .en, profile: httpProfile)
        #expect(SpeechAudioCache.key(for: request) == SpeechAudioCache.key(engineID: "http", model: "tts-model", voiceID: "voice-x", language: .en, text: "phase"))
    }

    @Test func storeThenHitLocalAndSync() throws {
        let dir = makeTempDir()
        let cache = SpeechAudioCache(localDirectory: dir.appending(path: "local"))
        for syncDir in [nil, dir.appending(path: "sync")] as [URL?] {
            let temp = dir.appending(path: "\(UUID().uuidString).mp3")
            try Data("x".utf8).write(to: temp)
            #expect(cache.cachedFile(forKey: "k", syncDirectory: syncDir) == nil)
            let stored = try cache.store(temp, forKey: "k", syncDirectory: syncDir)
            #expect(stored.deletingLastPathComponent().standardizedFileURL == cache.directory(syncDirectory: syncDir).standardizedFileURL)
            #expect(stored.pathExtension == AppConfig.Speech.audioFileExtension)
            #expect(cache.cachedFile(forKey: "k", syncDirectory: syncDir) == stored)
        }
    }

    /// 一段可播放的短音频（m4a）
    private func audioFile(_ dir: URL, _ name: String) throws -> URL {
        let url = dir.appending(path: "\(name).m4a")
        let pcm = Data((0..<2_400).flatMap { i -> [UInt8] in
            let v = Int16(Double(Int16.max) * 0.2 * sin(Double(i) / 10))
            return [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]
        })
        try RealtimeSpeechEngine.writeAAC(pcm: pcm, sampleRate: AppConfig.Speech.Realtime.sampleRate, to: url)
        return url
    }

    @Test func storeDoesNotOverwriteReadableExisting() throws {
        let dir = makeTempDir()
        let cache = SpeechAudioCache(localDirectory: dir)
        let first = try audioFile(dir, "a")
        let firstData = try Data(contentsOf: first)
        let second = try audioFile(dir, "b")
        let url = try cache.store(first, forKey: "k", syncDirectory: nil)
        try cache.store(second, forKey: "k", syncDirectory: nil)
        #expect(try Data(contentsOf: url) == firstData)
        #expect(!FileManager.default.fileExists(atPath: second.path(percentEncoded: false)))
    }

    /// 已有的缓存文件损坏（同步到一半、非音频内容）：新合成的文件替换它；remove 删除各扩展名的文件
    @Test func storeReplacesCorruptExistingAndRemoveDeletes() throws {
        let dir = makeTempDir()
        let cache = SpeechAudioCache(localDirectory: dir)
        let corrupt = cache.fileURL(forKey: "k", syncDirectory: nil, fileExtension: AppConfig.Speech.realtimeAudioFileExtension)
        try Data("{\"error\":\"bad\"}".utf8).write(to: corrupt)
        #expect(!SpeechAudioCache.isReadableAudio(corrupt))
        let fresh = try audioFile(dir, "fresh")
        let url = try cache.store(fresh, forKey: "k", syncDirectory: nil)
        #expect(SpeechAudioCache.isReadableAudio(url))
        cache.remove(forKey: "k", syncDirectory: nil)
        #expect(cache.cachedFile(forKey: "k", syncDirectory: nil) == nil)
    }
}

// MARK: - HTTP 引擎

struct HTTPSpeechEngineTests {
    @Test func buildsRequest() async throws {
        let transport = FakeTransport()
        let dir = makeTempDir()
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore([AppConfig.Speech.StepFun.keychainAccount: "sk-test"]),
                                      transport: transport, temporaryDirectory: dir)
        let output = try await engine.synthesize(SpeechRequest(text: "put (sth) up（口语）", language: .en, profile: httpProfile), rate: 0.5)

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://example.test/v1/audio/speech")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.timeoutInterval == AppConfig.Speech.requestTimeout)
        let httpBody = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: httpBody) as? [String: String])
        #expect(body == ["model": "tts-model", "input": "put sth up 口语", "voice": "voice-x",
                         "response_format": AppConfig.Speech.audioFileExtension])

        guard case .file(let url) = output else { Issue.record("应返回文件"); return }
        let contents = try Data(contentsOf: url)
        #expect(contents == transport.body)
    }

    /// 兼容服务用 200 返回 JSON 错误：不能当成 mp3 写进缓存
    @Test func nonAudioSuccessResponseIsRejected() async throws {
        let transport = FakeTransport(body: Data("{\"error\":\"quota\"}".utf8), contentType: "application/json; charset=utf-8")
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore([AppConfig.Speech.StepFun.keychainAccount: "sk-test"]),
                                      transport: transport, temporaryDirectory: makeTempDir())
        await #expect(throws: SpeechError.self) {
            _ = try await engine.synthesize(SpeechRequest(text: "phase", language: .en, profile: httpProfile), rate: 1)
        }
    }

    /// profile 指定了密钥账号和朗读指令时，用该账号的密钥并发送 instructions
    @Test func profileAccountAndInstructionsAreUsed() async throws {
        let transport = FakeTransport()
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore(["tts.custom": "sk-custom"]),
                                      transport: transport, temporaryDirectory: makeTempDir())
        var profile = httpProfile
        profile.keychainAccount = "tts.custom"
        profile.instructions = "Speak clearly."
        _ = try await engine.synthesize(SpeechRequest(text: "camera", language: .it, profile: profile), rate: 1)

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-custom")
        let httpBody = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: httpBody) as? [String: String])
        #expect(body["instructions"] == "Speak clearly.")
    }

    @Test func voiceProfileDecodesWithoutNewFields() throws {
        let json = #"{"engineID":"http","voiceID":"v","model":"m","baseURL":"https://example.test"}"#
        let profile = try JSONDecoder().decode(VoiceProfile.self, from: Data(json.utf8))
        #expect(profile.keychainAccount == nil && profile.instructions == nil)
    }

    @Test func sanitizeRemovesBrackets() {
        #expect(HTTPSpeechEngine.sanitize("a (b) c") == "a b c")
        #expect(HTTPSpeechEngine.sanitize("（全角）文字") == "全角 文字")
        #expect(HTTPSpeechEngine.sanitize("no brackets") == "no brackets")
    }

    @Test func missingKeyThrows() async {
        let transport = FakeTransport()
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore(), transport: transport)
        await #expect(throws: SpeechError.missingAPIKey) {
            _ = try await engine.synthesize(SpeechRequest(text: "x", language: .en, profile: httpProfile), rate: 1)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func httpErrorThrows() async {
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore([AppConfig.Speech.StepFun.keychainAccount: "k"]),
                                      transport: FakeTransport(status: 401, body: Data("unauthorized".utf8)))
        await #expect(throws: SpeechError.httpStatus(401, "unauthorized")) {
            _ = try await engine.synthesize(SpeechRequest(text: "x", language: .en, profile: httpProfile), rate: 1)
        }
    }

    @Test func missingBaseURLThrows() async {
        var profile = httpProfile; profile.baseURL = nil
        let engine = HTTPSpeechEngine(secrets: InMemorySecretStore([AppConfig.Speech.StepFun.keychainAccount: "k"]), transport: FakeTransport())
        await #expect(throws: SpeechError.missingConfiguration("baseURL")) {
            _ = try await engine.synthesize(SpeechRequest(text: "x", language: .en, profile: profile), rate: 1)
        }
    }
}

// MARK: - 默认值

@MainActor struct SpeechDefaultsTests {
    /// 新安装时不预设任何自定义音色，两种语言都用系统语音
    @Test func freshInstallUsesSystemVoices() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "speech.defaults.\(UUID().uuidString)")!, local: LocalDefaults())
        #expect(settings.stepFunVoiceCandidates.isEmpty)
        for language in Language.allCases {
            #expect(settings.voiceProfile(for: language).engineID == AppConfig.Speech.systemEngineID)
        }
    }

    /// 旧版保存的「OpenAI TTS」：改用 OpenAI Realtime 并保存；Realtime 没有的音色换成默认音色
    @Test func localDefaultsApplyUntilChanged() throws {
        let json = Data(#"""
        {"voices": {"en": {"engineID": "http", "voiceID": "local-voice"}, "it": {"engineID": "realtime", "voiceID": "cedar"}},
         "stepFunVoiceCandidates": ["local-voice"], "stepFunDefaultVoiceID": "local-voice", "hidesAIContentNotice": true}
        """#.utf8)
        let local = try JSONDecoder().decode(LocalDefaults.self, from: json)
        let defaults = UserDefaults(suiteName: "speech.local.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults, local: local)
        #expect(settings.voiceProfile(for: .en) == VoiceProfile(engineID: AppConfig.Speech.httpEngineID, voiceID: "local-voice",
                                                                model: AppConfig.Speech.StepFun.model, baseURL: AppConfig.Speech.StepFun.baseURL))
        #expect(settings.voiceProfile(for: .it) == AppConfig.Speech.Realtime.profile(for: .it, voiceID: "cedar"))
        #expect(settings.stepFunVoiceCandidates == ["local-voice"])
        #expect(settings.defaultStepFunVoiceID == "local-voice")
        // 用户改过之后以用户的为准
        settings.voiceProfiles[.it] = VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: "", model: nil, baseURL: nil)
        settings.stepFunVoiceCandidates = []
        let reloaded = AppSettings(defaults: defaults, local: local)
        #expect(reloaded.voiceProfile(for: .it).engineID == AppConfig.Speech.systemEngineID)
        #expect(reloaded.stepFunVoiceCandidates.isEmpty)
    }

    @Test func storedOpenAITTSMigratesToRealtime() throws {
        let defaults = UserDefaults(suiteName: "speech.migration.\(UUID().uuidString)")!
        let old: (String) -> VoiceProfile = {
            VoiceProfile(engineID: AppConfig.Speech.httpEngineID, voiceID: $0, model: "gpt-4o-mini-tts",
                         baseURL: URL(string: "https://api.openai.com/v1"), keychainAccount: "llm.openai", instructions: "x")
        }
        defaults.set(try JSONEncoder().encode([Language.en: old("cedar"), .it: old("coral")]), forKey: "speech.voiceProfiles")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.voiceProfile(for: .en) == AppConfig.Speech.Realtime.profile(for: .en, voiceID: "cedar"))
        #expect(settings.voiceProfile(for: .it) == AppConfig.Speech.Realtime.profile(for: .it))

        let data = try #require(defaults.data(forKey: "speech.voiceProfiles"))
        #expect(try JSONDecoder().decode([Language: VoiceProfile].self, from: data) == settings.voiceProfiles)
    }

    @Test func mistypedClaudeModelIsCorrected() throws {
        let defaults = UserDefaults(suiteName: "speech.migration.\(UUID().uuidString)")!
        var stored = AppConfig.LLM.presets
        let index = try #require(stored.firstIndex { $0.id == "anthropic" })
        stored[index].model = "claude-haiku-5.5"
        defaults.set(try JSONEncoder().encode(stored), forKey: "llm.providers")

        #expect(AppSettings(defaults: defaults).providers == AppConfig.LLM.presets)
        let data = try #require(defaults.data(forKey: "llm.providers"))
        #expect(try JSONDecoder().decode([LLMProviderConfig].self, from: data) == AppConfig.LLM.presets)
    }

    /// StepFun 与系统语音的配置原样保留
    @Test func otherStoredProfilesAreUntouched() throws {
        let defaults = UserDefaults(suiteName: "speech.migration.\(UUID().uuidString)")!
        let stored: [Language: VoiceProfile] = [
            .en: VoiceProfile(engineID: AppConfig.Speech.httpEngineID, voiceID: "lively-girl",
                              model: AppConfig.Speech.StepFun.model, baseURL: AppConfig.Speech.StepFun.baseURL),
            .it: VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: "", model: nil, baseURL: nil),
        ]
        defaults.set(try JSONEncoder().encode(stored), forKey: "speech.voiceProfiles")
        #expect(AppSettings(defaults: defaults).voiceProfiles == stored)
    }
}

// MARK: - 播放器

@MainActor struct DefaultSpeechPlayerTests {
    @Test func cloudPlaysFileAndCaches() async throws {
        let h = Harness()
        let reason = await h.player.play("phase", language: .en, speed: .threeQuarters)
        #expect(h.http.requests.count == 1)
        #expect(h.http.requests.first?.1 == 1.0, "云端始终合成 1× 音频")
        #expect(h.system.requests.isEmpty)
        #expect(h.files.played.count == 1)
        #expect(h.files.played.first?.1 == .threeQuarters)
        #expect(reason == nil)
        let key = SpeechAudioCache.key(for: SpeechRequest(text: "phase", language: .en, profile: httpProfile))
        #expect(h.cache.cachedFile(forKey: key, syncDirectory: nil) == h.files.played.first?.0)
    }

    @Test func cacheHitSkipsEngine() async throws {
        let h = Harness(syncAudio: true)
        let key = SpeechAudioCache.key(for: SpeechRequest(text: "phase", language: .en, profile: httpProfile))
        let temp = h.dir.appending(path: "pre.mp3"); try Data("cached".utf8).write(to: temp)
        let cached = try h.cache.store(temp, forKey: key, syncDirectory: h.sync.audioDir)

        await h.player.play("  phase \n", language: .en, speed: .normal)
        #expect(h.http.requests.isEmpty)
        #expect(h.files.played.first?.0 == cached)
    }

    @Test func cloudFailureFallsBackToSystem() async {
        let h = Harness(httpError: SpeechError.missingAPIKey)
        let reason = await h.player.play("phase", language: .en, speed: .half)
        #expect(h.http.requests.count == 1)
        #expect(h.files.played.isEmpty)
        let fallback = h.system.requests.first
        #expect(fallback?.0.profile.engineID == AppConfig.Speech.systemEngineID)
        #expect(fallback?.0.profile.voiceID == "")
        #expect(fallback?.0.text == "phase")
        #expect(fallback?.1 == 0.5)
        #expect(reason?.isEmpty == false)

        // 云端恢复后：这次播放没有回退
        h.http.error = nil
        #expect(await h.player.play("phase", language: .en, speed: .normal) == nil)
    }

    @Test func systemProfilePlaysLive() async {
        let h = Harness()
        let reason = await h.player.play("sviluppo", language: .it, speed: .normal)
        #expect(h.http.requests.isEmpty)
        #expect(h.system.requests.first?.0.language == .it)
        #expect(reason == nil)
    }

    @Test func prefetchDeduplicatesAndSkipsSystem() async {
        let h = Harness()
        h.player.prefetch(["phase", "phase", " "], language: .en)
        await h.player.waitForPendingSynthesis()
        h.player.prefetch(["phase"], language: .en)
        await h.player.waitForPendingSynthesis()
        #expect(h.http.requests.count == 1)

        h.player.prefetch(["sviluppo"], language: .it)
        await h.player.waitForPendingSynthesis()
        #expect(h.system.requests.isEmpty)
        #expect(h.files.played.isEmpty, "预取不播放")
    }

    @Test func prefetchFailureIsSilent() async {
        let h = Harness(httpError: SpeechError.emptyAudio)
        h.player.prefetch(["phase"], language: .en)
        await h.player.waitForPendingSynthesis()
        #expect(h.system.requests.isEmpty)
    }
}

// MARK: - 系统引擎（纯函数）

struct SystemSpeechEngineTests {
    @Test func rateMapping() {
        let normal = SystemSpeechEngine.utteranceRate(for: 1.0)
        #expect(normal == AVSpeechUtteranceDefaultSpeechRate)
        // 实测对照（AppConfig.Speech.systemRateCalibration）：0.75× ≈ 0.22；0.5× 达不到，取最慢
        #expect(abs(SystemSpeechEngine.utteranceRate(for: 0.75) - 0.22) < 0.001)
        #expect(SystemSpeechEngine.utteranceRate(for: 0.5) == AVSpeechUtteranceMinimumSpeechRate)
        #expect(SystemSpeechEngine.utteranceRate(for: 0.5) < SystemSpeechEngine.utteranceRate(for: 0.75))
        #expect(SystemSpeechEngine.utteranceRate(for: 100) == AVSpeechUtteranceMaximumSpeechRate)
        #expect(SystemSpeechEngine.utteranceRate(for: -1) == AVSpeechUtteranceMinimumSpeechRate)
    }

    @Test func voiceSortingAndBestVoice() {
        let voices = [
            SystemVoiceInfo(id: "d", name: "Default", language: "en-US", quality: .default, isPersonalVoice: false),
            SystemVoiceInfo(id: "gb", name: "Enhanced GB", language: "en-GB", quality: .enhanced, isPersonalVoice: false),
            SystemVoiceInfo(id: "us", name: "Enhanced US", language: "en-US", quality: .enhanced, isPersonalVoice: false),
            SystemVoiceInfo(id: "pv", name: "Me", language: "en-US", quality: .premium, isPersonalVoice: true),
            SystemVoiceInfo(id: "p", name: "Ava", language: "en-US", quality: .premium, isPersonalVoice: false),
            SystemVoiceInfo(id: "it", name: "Alice", language: "it-IT", quality: .premium, isPersonalVoice: false),
        ]
        let sorted = SystemSpeechEngine.sortedVoices(voices, for: .en).map(\.id)
        #expect(sorted == ["p", "pv", "us", "gb", "d"])
        #expect(SystemSpeechEngine.bestVoiceID(in: voices, for: .en) == "p")
        #expect(SystemSpeechEngine.bestVoiceID(in: voices, for: .it) == "it")
    }

    @Test func noveltyVoicesAndNonEnglishPersonalVoicesAreExcluded() {
        let voices = [
            SystemVoiceInfo(id: "bells", name: "Bells", language: "en-US", quality: .default, isPersonalVoice: false, isNovelty: true),
            SystemVoiceInfo(id: "albert", name: "Albert", language: "en-US", quality: .default, isPersonalVoice: false, isNovelty: true),
            SystemVoiceInfo(id: "samantha", name: "Samantha", language: "en-US", quality: .default, isPersonalVoice: false),
            SystemVoiceInfo(id: "pv-it", name: "Me", language: "it-IT", quality: .premium, isPersonalVoice: true),
            SystemVoiceInfo(id: "alice", name: "Alice", language: "it-IT", quality: .default, isPersonalVoice: false),
        ]
        #expect(SystemSpeechEngine.bestVoiceID(in: voices, for: .en) == "samantha")
        #expect(SystemSpeechEngine.sortedVoices(voices, for: .en).map(\.id) == ["samantha"])
        #expect(SystemSpeechEngine.sortedVoices(voices, for: .it).map(\.id) == ["alice"])
    }
}

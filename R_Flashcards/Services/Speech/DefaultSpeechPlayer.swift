//
//  DefaultSpeechPlayer.swift
//  R-Flashcards
//
//  播放入口：按语言取 VoiceProfile → 引擎；云端音频先查缓存，未命中再合成并写入缓存；
//  云端失败时本次回退到系统引擎并记录原因。
//

import AVFoundation
import Foundation

final class DefaultSpeechPlayer: SpeechPlayer {
    private let settings: AppSettings
    private let engines: [String: any SpeechEngine]
    private let cache: SpeechAudioCache
    private let sync: () -> any SyncEngine
    private let filePlayer: any SpeechFilePlaying
    /// 当前播放任务；stop() 取消它
    private var currentTask: Task<String?, Never>?
    /// 按缓存键去重的合成任务（播放与预取共用，同一文本不重复请求）
    private var inFlight: [String: Task<URL, Error>] = [:]
    /// 排队等待的预取（最多 AppConfig.Speech.maxConcurrentPrefetches 个同时进行）
    private var prefetchQueue: [(request: SpeechRequest, engine: any SpeechEngine, syncDirectory: URL?)] = []
    private var activePrefetches = 0
    /// 延迟释放音频会话：连续朗读（词 → 例句）时不反复恢复 / 压低其他 App 的音乐
    private var deactivateTask: Task<Void, Never>?

    /// - Parameter sync: 延迟取用，保证 AppServices 替换同步实现后总是用当前的
    init(settings: AppSettings, engines: [any SpeechEngine], cache: SpeechAudioCache = SpeechAudioCache(),
         sync: @escaping () -> any SyncEngine, filePlayer: any SpeechFilePlaying) {
        self.settings = settings
        self.engines = Dictionary(engines.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        self.cache = cache
        self.sync = sync
        self.filePlayer = filePlayer
    }

    /// App 使用的标准组合：系统引擎 + HTTP 引擎 + AVAudioEngine 文件播放
    static func makeDefault(settings: AppSettings, secrets: any SecretStore, sync: @escaping () -> any SyncEngine) -> DefaultSpeechPlayer {
        DefaultSpeechPlayer(settings: settings,
                            engines: [SystemSpeechEngine(), HTTPSpeechEngine(secrets: secrets), RealtimeSpeechEngine(secrets: secrets)],
                            sync: sync, filePlayer: AudioEngineFilePlayer())
    }

    // MARK: SpeechPlayer

    @discardableResult
    func play(_ text: String, language: Language, speed: PlaybackSpeed) async -> String? {
        // 换一段播放：不释放音频会话（马上又要用）
        cancelCurrent()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let request = SpeechRequest(text: trimmed, language: language, profile: settings.voiceProfile(for: language))
        let task = Task { await self.perform(request, speed: speed) }
        currentTask = task
        return await task.value
    }

    func stop() {
        cancelCurrent()
        // 用户停止：释放会话，其他 App 的音乐恢复原音量
        scheduleDeactivation()
    }

    private func scheduleDeactivation() {
        deactivateTask?.cancel()
        deactivateTask = Task {
            try? await Task.sleep(for: .seconds(AppConfig.Speech.sessionReleaseDelay))
            guard !Task.isCancelled else { return }
            SpeechAudioSession.deactivate()
        }
    }

    private func cancelCurrent() {
        currentTask?.cancel()
        currentTask = nil
        filePlayer.stop()
    }

    func prefetch(_ texts: [String], language: Language) {
        let profile = settings.voiceProfile(for: language)
        guard Self.isCacheable(profile), let engine = engines[profile.engineID] else { return }
        let syncDirectory = sync().audioDirectory()
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            prefetchQueue.append((SpeechRequest(text: trimmed, language: language, profile: profile), engine, syncDirectory))
        }
        pumpPrefetches()
    }

    /// 限制并发：批量收词时不同时打开大量连接（避免 429）；失败静默，不记录、不提示
    private func pumpPrefetches() {
        while activePrefetches < AppConfig.Speech.maxConcurrentPrefetches, !prefetchQueue.isEmpty {
            let next = prefetchQueue.removeFirst()
            let task = audioTask(for: next.request, engine: next.engine, syncDirectory: next.syncDirectory)
            activePrefetches += 1
            Task {
                _ = try? await task.value
                self.activePrefetches -= 1
                self.pumpPrefetches()
            }
        }
    }

    // MARK: 播放流程

    /// 返回本次回退到系统语音的原因（没有回退或被取消时为 nil）
    private func perform(_ request: SpeechRequest, speed: PlaybackSpeed) async -> String? {
        deactivateTask?.cancel()
        SpeechAudioSession.activate()
        defer { if !Task.isCancelled { scheduleDeactivation() } }
        guard Self.isCacheable(request.profile) else {
            // 系统引擎直接实时播放；这不是回退
            try? await playLive(request, speed: speed)
            return nil
        }
        do {
            guard let engine = engines[request.profile.engineID] else {
                throw SpeechError.unknownEngine(request.profile.engineID)
            }
            let syncDirectory = sync().audioDirectory()
            let url = try await audioTask(for: request, engine: engine, syncDirectory: syncDirectory).value
            try Task.checkCancellation()
            do {
                try await filePlayer.play(fileAt: url, speed: speed)
            } catch {
                // 取消不等于文件损坏：原样抛出，走下面的回退
                if error is CancellationError { throw error }
                // 文件能正常打开说明播放失败另有原因，也原样抛出；检查放后台线程（文件操作不占主线程）
                if await Self.isReadableAudio(url) { throw error }
                // 缓存里的文件已损坏（写到一半的同步文件、非音频内容）：删掉，重新合成一次
                await Self.removeCache(cache, key: SpeechAudioCache.key(for: request), syncDirectory: syncDirectory)
                let fresh = try await audioTask(for: request, engine: engine, syncDirectory: syncDirectory).value
                try Task.checkCancellation()
                try await filePlayer.play(fileAt: fresh, speed: speed)
            }
            return nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            let reason = Self.fallbackReason(for: error)
            let fallback = SpeechRequest(text: request.text, language: request.language, profile: Self.systemProfile)
            try? await playLive(fallback, speed: speed)
            return reason
        }
    }

    private func playLive(_ request: SpeechRequest, speed: PlaybackSpeed) async throws {
        guard let engine = engines[AppConfig.Speech.systemEngineID] else {
            throw SpeechError.unknownEngine(AppConfig.Speech.systemEngineID)
        }
        _ = try await engine.synthesize(request, rate: speed.rawValue)
    }

    /// 取已有的合成任务，或新建一个：先查缓存，未命中再调引擎并写入缓存
    private func audioTask(for request: SpeechRequest, engine: any SpeechEngine, syncDirectory: URL?) -> Task<URL, Error> {
        let key = SpeechAudioCache.key(for: request)
        if let existing = inFlight[key] { return existing }
        let cache = cache
        let task = Task {
            defer { self.inFlight[key] = nil }
            return try await Self.fetchAudio(request, key: key, engine: engine, cache: cache, syncDirectory: syncDirectory)
        }
        inFlight[key] = task
        return task
    }

    /// 文件读写与网络都不放在主线程
    @concurrent
    nonisolated private static func fetchAudio(_ request: SpeechRequest, key: String, engine: any SpeechEngine,
                                               cache: SpeechAudioCache, syncDirectory: URL?) async throws -> URL {
        if let hit = cache.cachedFile(forKey: key, syncDirectory: syncDirectory) { return hit }
        guard case .file(let temporary) = try await engine.synthesize(request, rate: PlaybackSpeed.normal.rawValue) else {
            throw SpeechError.unexpectedOutput
        }
        // 缓存写入失败不影响本次播放
        return (try? cache.store(temporary, forKey: key, syncDirectory: syncDirectory)) ?? temporary
    }

    /// 同上：同步文件夹在网络故障时文件操作可能长时间不返回，不能占用主线程
    @concurrent
    nonisolated private static func isReadableAudio(_ url: URL) async -> Bool {
        SpeechAudioCache.isReadableAudio(url)
    }

    @concurrent
    nonisolated private static func removeCache(_ cache: SpeechAudioCache, key: String, syncDirectory: URL?) async {
        cache.remove(forKey: key, syncDirectory: syncDirectory)
    }

    // MARK: 工具

    /// 只有产出文件的引擎（目前即 HTTP 引擎）才走缓存
    nonisolated static func isCacheable(_ profile: VoiceProfile) -> Bool {
        profile.engineID != AppConfig.Speech.systemEngineID
    }

    /// 回退时使用该语言的默认系统音色
    nonisolated static let systemProfile = VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: "", model: nil, baseURL: nil)

    nonisolated static func fallbackReason(for error: Error) -> String {
        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return String(localized: "Using the system voice because the cloud voice failed: \(detail)")
    }

    /// 测试用：等待所有进行中的合成 / 预取完成
    func waitForPendingSynthesis() async {
        for task in inFlight.values { _ = try? await task.value }
    }
}

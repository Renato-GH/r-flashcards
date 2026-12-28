//
//  SpeechRealtimeTests.swift
//  OpenAI Realtime 朗读引擎与按扩展名缓存
//

import Testing
import Foundation
import AVFoundation
@testable import R_Flashcards

private final class RTFakeTransport: RealtimeSpeechTransport, @unchecked Sendable {
    var events: [String]
    private(set) var requests: [URLRequest] = []
    private(set) var outgoing: [String] = []
    init(events: [String]) { self.events = events }

    func exchange(_ request: URLRequest, outgoing: [String], timeout: TimeInterval,
                  isFinal: @escaping @Sendable (String) -> Bool) async throws -> [String] {
        requests.append(request)
        self.outgoing = outgoing
        return events
    }
}

private func rtTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "rt-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// 0.2 秒 440 Hz 正弦波的 PCM16
private func rtTone() -> Data {
    let count = Int(AppConfig.Speech.Realtime.sampleRate * 0.2)
    var data = Data(capacity: count * 2)
    for i in 0..<count {
        let v = Int16(sin(Double(i) * 2 * .pi * 440 / AppConfig.Speech.Realtime.sampleRate) * 8_000)
        withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

private func rtEvent(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

struct RealtimeSpeechEngineTests {
    private let secrets = InMemorySecretStore([AppConfig.Speech.Realtime.keychainAccount: "sk-rt"])

    @Test func synthesizesAACFromAudioDeltas() async throws {
        let pcm = rtTone()
        let half = pcm.count / 2
        let transport = RTFakeTransport(events: [
            rtEvent(["type": "session.updated"]),
            rtEvent(["type": "response.output_audio.delta", "delta": pcm.prefix(half).base64EncodedString()]),
            rtEvent(["type": "response.output_audio.delta", "delta": pcm.suffix(from: half).base64EncodedString()]),
            rtEvent(["type": "response.done", "response": ["status": "completed"]]),
        ])
        let engine = RealtimeSpeechEngine(secrets: secrets, transport: transport, temporaryDirectory: rtTempDir())
        let output = try await engine.synthesize(SpeechRequest(text: "camera", language: .it, profile: AppConfig.Speech.Realtime.profile(for: .it)), rate: 0.5)

        guard case .file(let url) = output else { Issue.record("应返回文件"); return }
        #expect(url.pathExtension == AppConfig.Speech.realtimeAudioFileExtension)
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        #expect(abs(seconds - 0.2) < 0.06)

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-rt")
    }

    @Test func messagesCarryVoiceInstructionsAndText() throws {
        let profile = AppConfig.Speech.Realtime.profile(for: .it, voiceID: "cedar")
        let messages = try RealtimeSpeechEngine.messages(for: SpeechRequest(text: "Ho prenotato una camera.", language: .it, profile: profile))
        #expect(messages.count == 3)
        let session = try #require(try JSONSerialization.jsonObject(with: Data(messages[0].utf8)) as? [String: Any])
        let config = try #require(session["session"] as? [String: Any])
        #expect(config["output_modalities"] as? [String] == ["audio"])
        #expect(config["instructions"] as? String == AppConfig.Speech.Realtime.instructions[.it])
        let output = (config["audio"] as? [String: Any])?["output"] as? [String: Any]
        #expect(output?["voice"] as? String == "cedar")
        #expect(messages[1].contains("Ho prenotato una camera."))
        #expect(messages[2].contains("response.create"))
    }

    @Test func serviceErrorThrows() {
        let events = [rtEvent(["type": "error", "error": ["message": "bad voice"]])]
        #expect(throws: SpeechError.service("bad voice")) { try RealtimeSpeechEngine.collectAudio(from: events) }
        let failed = [rtEvent(["type": "response.done", "response": ["status": "failed"]])]
        #expect(throws: SpeechError.service(String(localized: "response status \("failed")"))) { try RealtimeSpeechEngine.collectAudio(from: failed) }
    }

    @Test func noAudioThrowsEmpty() async {
        let transport = RTFakeTransport(events: [rtEvent(["type": "response.done", "response": ["status": "completed"]])])
        let engine = RealtimeSpeechEngine(secrets: secrets, transport: transport, temporaryDirectory: rtTempDir())
        await #expect(throws: SpeechError.emptyAudio) {
            _ = try await engine.synthesize(SpeechRequest(text: "x", language: .it, profile: AppConfig.Speech.Realtime.profile(for: .it)), rate: 1)
        }
    }

    @Test func missingKeyThrowsBeforeConnecting() async {
        let transport = RTFakeTransport(events: [])
        let engine = RealtimeSpeechEngine(secrets: InMemorySecretStore(), transport: transport)
        await #expect(throws: SpeechError.missingAPIKey) {
            _ = try await engine.synthesize(SpeechRequest(text: "x", language: .it, profile: AppConfig.Speech.Realtime.profile(for: .it)), rate: 1)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func finalEventDetection() {
        #expect(RealtimeSpeechEngine.isFinal(rtEvent(["type": "response.done"])))
        #expect(RealtimeSpeechEngine.isFinal(rtEvent(["type": "error"])))
        #expect(!RealtimeSpeechEngine.isFinal(rtEvent(["type": "response.output_audio.delta"])))
    }
}

struct SpeechCacheExtensionTests {
    @Test func storesAndFindsM4A() throws {
        let cache = SpeechAudioCache(localDirectory: rtTempDir())
        let temp = rtTempDir().appending(path: "clip.\(AppConfig.Speech.realtimeAudioFileExtension)")
        try Data([1, 2, 3]).write(to: temp)
        let stored = try cache.store(temp, forKey: "abc", syncDirectory: nil)
        #expect(stored.pathExtension == AppConfig.Speech.realtimeAudioFileExtension)
        #expect(cache.cachedFile(forKey: "abc", syncDirectory: nil) == stored)
        #expect(cache.cachedFile(forKey: "missing", syncDirectory: nil) == nil)
    }
}

/// 真实 Realtime 合成（只在 RFC_LIVE_EVAL=1 时运行）
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RFC_LIVE_EVAL"] == "1"))
struct RealtimeSpeechLiveTests {
    @Test func synthesizesItalianWord() async throws {
        let key = try #require(ProcessInfo.processInfo.environment["FLASHCARDS_OPENAI_API_KEY"])
        let engine = RealtimeSpeechEngine(secrets: InMemorySecretStore([AppConfig.Speech.Realtime.keychainAccount: key]), temporaryDirectory: rtTempDir())
        let output = try await engine.synthesize(SpeechRequest(text: "sviluppo", language: .it, profile: AppConfig.Speech.Realtime.profile(for: .it)), rate: 1)
        guard case .file(let url) = output else { Issue.record("应返回文件"); return }
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        #expect(seconds > 0.3 && seconds < 5)
    }
}

struct RealtimeTranscriptTests {
    /// 对话模型没有逐字朗读（回答或翻译）：不算成功
    @Test func transcriptMustMatchInputText() {
        let done = #"{"type":"response.output_audio_transcript.done","transcript":"Ciao! Come posso aiutarti?"}"#
        #expect(RealtimeSpeechEngine.transcript(from: [done]) == "Ciao! Come posso aiutarti?")
        #expect(!RealtimeSpeechEngine.matches("Ciao! Come posso aiutarti?", "sviluppo"))
        // 标点、大小写、重音的差异不算错
        #expect(RealtimeSpeechEngine.matches("Lo sviluppo è lento.", "lo sviluppo e lento"))
        let deltas = [#"{"type":"response.output_audio_transcript.delta","delta":"svi"}"#,
                      #"{"type":"response.output_audio_transcript.delta","delta":"luppo"}"#]
        #expect(RealtimeSpeechEngine.transcript(from: deltas) == "sviluppo")
        #expect(RealtimeSpeechEngine.transcript(from: [#"{"type":"response.done"}"#]) == nil)
    }
}

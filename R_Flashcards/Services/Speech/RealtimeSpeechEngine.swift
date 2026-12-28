//
//  RealtimeSpeechEngine.swift
//  R-Flashcards
//
//  OpenAI Realtime 朗读引擎：WebSocket 发送文本，收集 PCM16 24 kHz 音频增量，编码为 AAC（m4a）后交给缓存。
//  `gpt-realtime-2.1-mini` 不支持 `/audio/speech`，所以单独实现。
//

import Foundation
import AVFoundation

/// WebSocket 传输层（可注入，测试不走网络）
nonisolated protocol RealtimeSpeechTransport: Sendable {
    /// 建立连接，依次发送 `outgoing`，收集服务端事件，直到 `isFinal` 对某条事件返回 true
    func exchange(_ request: URLRequest, outgoing: [String], timeout: TimeInterval,
                  isFinal: @escaping @Sendable (String) -> Bool) async throws -> [String]
}

nonisolated struct URLSessionRealtimeTransport: RealtimeSpeechTransport {
    var session: URLSession = .shared

    func exchange(_ request: URLRequest, outgoing: [String], timeout: TimeInterval,
                  isFinal: @escaping @Sendable (String) -> Bool) async throws -> [String] {
        let task = session.webSocketTask(with: request)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        // 超时或外部取消时先关闭 WebSocket：`receive()` 不响应协作式取消，只有关掉连接它才会返回，任务组才能结束
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: [String].self) { group in
                group.addTask {
                    for message in outgoing { try await task.send(.string(message)) }
                    var events: [String] = []
                    while true {
                        let text: String
                        switch try await task.receive() {
                        case .string(let s): text = s
                        case .data(let d): text = String(decoding: d, as: UTF8.self)
                        @unknown default: continue
                        }
                        events.append(text)
                        if isFinal(text) { return events }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    task.cancel(with: .goingAway, reason: nil)
                    throw SpeechError.timeout
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw SpeechError.invalidResponse }
                return result
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }
}

nonisolated struct RealtimeSpeechEngine: SpeechEngine {
    let id = AppConfig.Speech.realtimeEngineID
    var secrets: any SecretStore
    var transport: any RealtimeSpeechTransport = URLSessionRealtimeTransport()
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory

    /// `rate` 不发给服务端：缓存 1× 音频，慢放在本地变速不变调完成
    func synthesize(_ request: SpeechRequest, rate: Double) async throws -> SpeechOutput {
        let urlRequest = try makeURLRequest(request)
        let events = try await transport.exchange(urlRequest, outgoing: try Self.messages(for: request),
                                                  timeout: AppConfig.Speech.requestTimeout, isFinal: Self.isFinal)
        let pcm = try Self.collectAudio(from: events)
        guard !pcm.isEmpty else { throw SpeechError.emptyAudio }
        // 对话模型偶尔会回答或翻译而不是逐字朗读（单词输入尤其如此）：读出的内容必须与原文一致才缓存
        if let transcript = Self.transcript(from: events), !Self.matches(transcript, request.text) {
            throw SpeechError.transcriptMismatch
        }
        let url = temporaryDirectory.appending(path: "\(UUID().uuidString).\(AppConfig.Speech.realtimeAudioFileExtension)")
        try Self.writeAAC(pcm: pcm, sampleRate: AppConfig.Speech.Realtime.sampleRate, to: url)
        return .file(url)
    }

    func makeURLRequest(_ request: SpeechRequest) throws -> URLRequest {
        guard let baseURL = request.profile.baseURL else { throw SpeechError.missingConfiguration("baseURL") }
        guard let model = request.profile.model, !model.isEmpty else { throw SpeechError.missingConfiguration("model") }
        guard !request.profile.voiceID.isEmpty else { throw SpeechError.missingConfiguration("voice") }
        let account = request.profile.keychainAccount ?? AppConfig.Speech.Realtime.keychainAccount
        guard let key = try secrets.read(account: account), !key.isEmpty else { throw SpeechError.missingAPIKey }

        var urlRequest = URLRequest(url: baseURL.appending(queryItems: [URLQueryItem(name: "model", value: model)]))
        urlRequest.timeoutInterval = AppConfig.Speech.requestTimeout
        urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return urlRequest
    }

    /// 会话配置 → 用户文本 → 请求回应（只要音频）
    static func messages(for request: SpeechRequest) throws -> [String] {
        let instructions = request.profile.instructions ?? AppConfig.Speech.Realtime.instructions[request.language] ?? ""
        let events: [[String: Any]] = [
            ["type": "session.update",
             "session": ["type": "realtime",
                         "output_modalities": ["audio"],
                         "instructions": instructions,
                         "audio": ["output": ["voice": request.profile.voiceID,
                                              "format": ["type": "audio/pcm", "rate": Int(AppConfig.Speech.Realtime.sampleRate)]]]]],
            ["type": "conversation.item.create",
             "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": request.text]]]],
            ["type": "response.create"],
        ]
        return try events.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }
    }

    static func isFinal(_ event: String) -> Bool {
        let type = eventType(event)
        return type == "response.done" || type == "error"
    }

    /// 拼接音频增量；服务端报错或回应失败时抛错
    static func collectAudio(from events: [String]) throws -> Data {
        var pcm = Data()
        for event in events {
            guard let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            if type.hasSuffix("audio.delta"), let delta = object["delta"] as? String, let chunk = Data(base64Encoded: delta) {
                pcm.append(chunk)
            } else if type == "error" {
                let message = (object["error"] as? [String: Any])?["message"] as? String ?? String(localized: "unknown error")
                throw SpeechError.service(message)
            } else if type == "response.done",
                      let status = (object["response"] as? [String: Any])?["status"] as? String, status != "completed" {
                throw SpeechError.service(String(localized: "response status \(status)"))
            }
        }
        return pcm
    }

    /// 服务端给出的朗读文字（`…audio_transcript.done` 的 transcript，或拼接 `…audio_transcript.delta`）；没有时为 nil
    static func transcript(from events: [String]) -> String? {
        var deltas = ""
        // 先按子串跳过音频增量（含大段 base64），只解析转写事件
        for event in events where event.contains("audio_transcript") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            if type.hasSuffix("audio_transcript.done"), let text = object["transcript"] as? String { return text }
            if type.hasSuffix("audio_transcript.delta"), let delta = object["delta"] as? String { deltas += delta }
        }
        return deltas.isEmpty ? nil : deltas
    }

    /// 只比较字母与数字（忽略大小写、变音符号、标点与空白）：朗读文字的标点、大小写与原文不同不算错
    static func matches(_ transcript: String, _ text: String) -> Bool {
        func letters(_ s: String) -> String {
            String(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
        }
        return letters(transcript) == letters(text)
    }

    /// PCM16 小端单声道 → AAC（m4a）
    static func writeAAC(pcm: Data, sampleRate: Double, to url: URL) throws {
        let frameCount = pcm.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channel = buffer.floatChannelData?[0] else { throw SpeechError.emptyAudio }
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<frameCount { channel[i] = Float(Int16(littleEndian: samples[i])) / Float(Int16.max) }
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: SpeechConfig.realtimeAACBitRate]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    private static func eventType(_ event: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any])?["type"] as? String
    }
}

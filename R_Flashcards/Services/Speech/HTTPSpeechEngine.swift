//
//  HTTPSpeechEngine.swift
//  R-Flashcards
//
//  OpenAI 兼容 `/audio/speech` 引擎（默认预设 StepFun）。
//  只负责合成并写入临时文件；缓存由 DefaultSpeechPlayer 统一处理。
//

import Foundation

/// HTTP 层，测试时注入假实现
nonisolated protocol SpeechHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

nonisolated struct URLSessionSpeechTransport: SpeechHTTPTransport {
    var session: URLSession = .shared
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

nonisolated struct HTTPSpeechEngine: SpeechEngine {
    let id = AppConfig.Speech.httpEngineID
    var secrets: any SecretStore
    var transport: any SpeechHTTPTransport = URLSessionSpeechTransport()
    var keychainAccount: String = AppConfig.Speech.StepFun.keychainAccount
    /// 合成结果的临时目录（之后由缓存移走）
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory

    private struct Body: Encodable {
        var model: String
        var input: String
        var voice: String
        var response_format: String
        var instructions: String?
    }

    /// `rate` 不发给服务端：缓存的是 1× 音频，慢放在本地变速不变调完成
    func synthesize(_ request: SpeechRequest, rate: Double) async throws -> SpeechOutput {
        let urlRequest = try makeURLRequest(request)
        let (data, response) = try await transport.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw SpeechError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let preview = String(decoding: data.prefix(SpeechConfig.errorBodyPreviewLength), as: UTF8.self)
            throw SpeechError.httpStatus(http.statusCode, preview)
        }
        guard !data.isEmpty else { throw SpeechError.emptyAudio }
        // 不把非音频响应当成 mp3 写进缓存（否则坏文件会被永久缓存并同步到其他设备）
        if let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           SpeechConfig.nonAudioContentTypes.contains(where: type.hasPrefix) {
            let preview = String(decoding: data.prefix(SpeechConfig.errorBodyPreviewLength), as: UTF8.self)
            throw SpeechError.service(String(localized: "received \(type) instead of audio: \(preview)"))
        }
        let url = temporaryDirectory.appending(path: "\(UUID().uuidString).\(AppConfig.Speech.audioFileExtension)")
        try data.write(to: url, options: .atomic)
        return .file(url)
    }

    func makeURLRequest(_ request: SpeechRequest) throws -> URLRequest {
        guard let baseURL = request.profile.baseURL else { throw SpeechError.missingConfiguration("baseURL") }
        guard let model = request.profile.model, !model.isEmpty else { throw SpeechError.missingConfiguration("model") }
        guard !request.profile.voiceID.isEmpty else { throw SpeechError.missingConfiguration("voice") }
        let account = request.profile.keychainAccount ?? keychainAccount
        guard let key = try secrets.read(account: account), !key.isEmpty else { throw SpeechError.missingAPIKey }

        var urlRequest = URLRequest(url: baseURL.appending(path: "audio/speech"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = AppConfig.Speech.requestTimeout
        urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = Body(model: model, input: Self.sanitize(request.text),
                        voice: request.profile.voiceID, response_format: AppConfig.Speech.audioFileExtension,
                        instructions: request.profile.instructions.flatMap { $0.isBlank ? nil : $0 })
        urlRequest.httpBody = try JSONEncoder().encode(body)
        return urlRequest
    }

    /// 括号（半角 / 全角）替换为空格并合并多余空白，保证括号内的文字被朗读
    static func sanitize(_ text: String) -> String {
        let replaced = String(text.map { SpeechConfig.instructionBrackets.contains($0) ? " " : $0 })
        return replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

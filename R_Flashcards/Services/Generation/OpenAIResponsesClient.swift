//
//  OpenAIResponsesClient.swift
//  R-Flashcards
//
//  OpenAI Responses API 协议 + json_schema 严格模式。
//  deepseek 与 openai 共用同一实现，差异只在 LLMProviderConfig。
//

import Foundation

/// HTTP 传输层（可注入，单元测试不走网络）
nonisolated protocol LLMHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

nonisolated struct URLSessionLLMTransport: LLMHTTPTransport {
    var session: URLSession = .shared
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

nonisolated struct OpenAIResponsesClient: LLMClient {
    var secrets: any SecretStore
    var transport: any LLMHTTPTransport = URLSessionLLMTransport()
    var timeout: TimeInterval = AppConfig.LLM.requestTimeout

    func generate(_ request: GenerationRequest, provider: LLMProviderConfig) async throws -> GeneratedEntry {
        let stored: String?
        do {
            stored = try secrets.read(account: provider.keychainAccount)
        } catch {
            throw LLMError.keychainUnavailable(error.localizedDescription)
        }
        guard let key = stored, !key.isBlank else { throw LLMError.missingAPIKey(provider: provider.id) }
        let urlRequest = try makeURLRequest(request, provider: provider, apiKey: key)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.send(urlRequest)
        } catch let error as URLError where error.code == .timedOut {
            throw LLMError.timeout
        } catch let error as LLMError {
            throw error
        } catch {
            throw LLMError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse(String(localized: "not an HTTP response")) }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.http(status: http.statusCode, body: Self.errorBody(data, status: http.statusCode))
        }

        var entry = try Self.decodeEntry(from: data)
        entry.providerID = provider.id
        entry.model = provider.model
        return entry
    }

    // MARK: - 请求

    func makeURLRequest(_ request: GenerationRequest, provider: LLMProviderConfig, apiKey: String) throws -> URLRequest {
        var r = URLRequest(url: provider.baseURL.appending(path: GenerationConfig.responsesPath))
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: Self.body(for: request, provider: provider))
        return r
    }

    static func body(for request: GenerationRequest, provider: LLMProviderConfig) throws -> [String: Any] {
        var body: [String: Any] = [
            "model": provider.model,
            // 不在服务端保存响应（OpenAI 默认保存；DeepSeek 本身无状态，会忽略此参数）
            "store": false,
            "max_output_tokens": AppConfig.LLM.maxOutputTokens,
            "input": [
                ["role": "system", "content": GenerationPrompt.system(for: request.mode)],
                ["role": "user", "content": GenerationPrompt.user(for: request)],
            ],
            "text": ["format": [
                "type": "json_schema",
                "name": GenerationConfig.schemaName,
                "strict": true,
                "schema": try LexicalEntrySchema.object(),
            ] as [String: Any]],
        ]
        if let effort = provider.reasoningEffort {
            body["reasoning"] = ["effort": effort]
        }
        return body
    }

    /// 写入 generationError 的上游错误体：401 / 403 不记录；其余截断并去掉形似密钥的片段
    static func errorBody(_ data: Data, status: Int) -> String {
        guard !GenerationConfig.bodylessErrorStatuses.contains(status) else { return "" }
        let body = String(decoding: data.prefix(GenerationConfig.maxErrorBodyLength), as: UTF8.self)
        return body.replacingOccurrences(of: GenerationConfig.secretPattern, with: String(localized: "[redacted]"), options: .regularExpression)
    }

    // MARK: - 解析

    /// 只取需要的字段，且对单个 output 项宽容：reasoning 等其他项的 content 形状不同也不影响整体解码
    private struct Envelope: Decodable {
        struct Item: Decodable {
            var type: String
            var phase: String?
            var content: [Content]?

            private enum CodingKeys: String, CodingKey { case type, phase, content }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                type = (try? c.decode(String.self, forKey: .type)) ?? ""
                phase = try? c.decode(String.self, forKey: .phase)
                content = try? c.decode([Content].self, forKey: .content)
            }
        }
        struct Content: Decodable {
            var type: String?
            var text: String?
            var refusal: String?
        }
        struct IncompleteDetails: Decodable { var reason: String? }

        var status: String?
        var incompleteDetails: IncompleteDetails?
        var output: [Item]?

        private enum CodingKeys: String, CodingKey {
            case status, output
            case incompleteDetails = "incomplete_details"
        }
    }

    /// 遍历 `output` 中 `type == "message"` 的项（优先 `phase == final_answer`），逐个尝试解码 output_text，第一个合法的胜出。
    static func decodeEntry(from data: Data) throws -> GeneratedEntry {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw LLMError.invalidResponse(String(localized: "not valid Responses JSON"))
        }
        let messages = (envelope.output ?? []).filter { $0.type == "message" }
        let ordered = messages.filter { $0.phase == GenerationConfig.preferredPhase }
            + messages.filter { $0.phase != GenerationConfig.preferredPhase }
        let contents = ordered.flatMap { $0.content ?? [] }
        let texts = contents.filter { $0.type == "output_text" }.compactMap(\.text)
        if texts.isEmpty, let refusal = contents.compactMap(\.refusal).first {
            throw LLMError.invalidResponse(String(localized: "the model refused to answer: \(String(refusal.prefix(GenerationConfig.maxErrorBodyLength)))"))
        }
        if texts.isEmpty, envelope.status == "incomplete" {
            throw LLMError.invalidResponse(String(localized: "the response is incomplete (\(envelope.incompleteDetails?.reason ?? String(localized: "unknown reason")))"))
        }
        let decoder = JSONDecoder()
        var firstError: String?
        for text in texts {
            do {
                return try decoder.decode(GeneratedEntry.self, from: Data(unfenced(text).utf8))
            } catch {
                firstError = firstError ?? describe(error)
            }
        }
        let types = (envelope.output ?? []).map(\.type).joined(separator: ",")
        throw LLMError.invalidResponse(String(localized: "no readable output_text (\(texts.count) candidates; output: \(types))\(firstError.map { String(localized: ": \($0)") } ?? "")"))
    }

    /// 去掉 Markdown 代码围栏（live eval：deepseek-flash 在 strict 模式下仍有约七成输出包在 ```json … ``` 里）。
    /// 只剥外层包装，不改动 JSON 内容；解码与 schema 校验照常进行。
    static func unfenced(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("```") else { return t }
        var lines = t.components(separatedBy: "\n")
        lines.removeFirst()                                   // ``` 或 ```json
        if lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// 解码错误的简短描述（字段路径 + 原因），写入 generationError 便于排查
    private static func describe(_ error: any Error) -> String {
        func path(_ p: [any CodingKey]) -> String { p.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".") }
        switch error {
        case DecodingError.keyNotFound(let key, let c): return String(localized: "missing field \(path(c.codingPath + [key]))")
        case DecodingError.valueNotFound(_, let c): return String(localized: "null field: \(path(c.codingPath))")
        case DecodingError.typeMismatch(_, let c): return String(localized: "wrong type: \(path(c.codingPath))")
        case DecodingError.dataCorrupted(let c):
            return c.codingPath.isEmpty ? String(localized: "output_text is not valid JSON") : String(localized: "invalid value: \(path(c.codingPath)) (\(c.debugDescription))")
        default: return error.localizedDescription
        }
    }
}

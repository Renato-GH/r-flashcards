//
//  GenerationClientTests.swift
//  OpenAIResponsesClient 请求构造与 Responses 解码；schema 常量与脚本一致
//

import Testing
import Foundation
@testable import R_Flashcards

struct GenerationClientTests {
    private let deepseek = AppConfig.LLM.presets.first { $0.id == "deepseek" }!
    private let openai = AppConfig.LLM.presets.first { $0.id == "openai" }!
    private let request = GenerationRequest(inputText: "phase", contextSentence: nil, languageHint: nil, dictionaryExcerpts: [], mode: .full)

    private func client(_ transport: GenFakeTransport, key: String? = "test-key") -> OpenAIResponsesClient {
        var values: [String: String] = [:]
        if let key { values[deepseek.keychainAccount] = key; values[openai.keychainAccount] = key }
        return OpenAIResponsesClient(secrets: InMemorySecretStore(values), transport: transport)
    }

    // MARK: 解码

    @Test func decodesSingleMessage() async throws {
        let body = GenSamples.responsesBody([GenSamples.message(GenSamples.json(GenSamples.english()))])
        let entry = try await client(.ok(body)).generate(request, provider: deepseek)
        #expect(entry.lemma == "phase")
        #expect(entry.language == .en)
        #expect(entry.providerID == "deepseek")
        #expect(entry.model == "deepseek-flash")
    }

    @Test func firstValidMessageWins() async throws {
        let body = GenSamples.responsesBody([
            ["type": "reasoning", "summary": []],
            GenSamples.message("{\"language\": \"en\", \"lem"),
            GenSamples.message(GenSamples.json(GenSamples.english(lemma: "second"))),
            GenSamples.message(GenSamples.json(GenSamples.english(lemma: "third"))),
        ])
        let entry = try await client(.ok(body)).generate(request, provider: openai)
        #expect(entry.lemma == "second")
        #expect(entry.providerID == "openai")
    }

    @Test func markdownFencedJSONIsAccepted() throws {
        let json = GenSamples.json(GenSamples.english(lemma: "fenced"))
        let body = GenSamples.responsesBody([GenSamples.message("```json\n\(json)\n```\n")])
        #expect(try OpenAIResponsesClient.decodeEntry(from: body).lemma == "fenced")
        #expect(OpenAIResponsesClient.unfenced("```\n{}\n```") == "{}")
        #expect(OpenAIResponsesClient.unfenced(" {\"a\":1} ") == "{\"a\":1}")
    }

    @Test func finalAnswerPhaseIsPreferred() throws {
        let body = GenSamples.responsesBody([
            GenSamples.message(GenSamples.json(GenSamples.english(lemma: "commentary")), phase: "commentary"),
            GenSamples.message(GenSamples.json(GenSamples.english(lemma: "final"))),
        ])
        #expect(try OpenAIResponsesClient.decodeEntry(from: body).lemma == "final")
    }

    @Test func schemaViolationIsInvalid() {
        // pos 不在枚举中 → 不可解码
        let bad = GenSamples.json(GenSamples.english()).replacingOccurrences(of: "\"pos\":\"noun\"", with: "\"pos\":\"article\"")
        let body = GenSamples.responsesBody([GenSamples.message(bad), GenSamples.message("not json")])
        #expect {
            try OpenAIResponsesClient.decodeEntry(from: body)
        } throws: { error in
            if case LLMError.invalidResponse = error { return true }
            return false
        }
    }

    @Test func noMessageItemsIsInvalid() async {
        let body = GenSamples.responsesBody([["type": "reasoning"]])
        await #expect {
            try await client(.ok(body)).generate(request, provider: deepseek)
        } throws: { error in
            if case LLMError.invalidResponse = error { return true }
            return false
        }
    }

    @Test func nonJSONBodyIsInvalid() async {
        await #expect {
            try await client(.ok(Data("<html>".utf8))).generate(request, provider: deepseek)
        } throws: { error in
            if case LLMError.invalidResponse = error { return true }
            return false
        }
    }

    @Test func httpErrorIsReported() async {
        let transport = GenFakeTransport.ok(Data("{\"error\":\"overloaded\"}".utf8), status: 503)
        await #expect(throws: LLMError.http(status: 503, body: "{\"error\":\"overloaded\"}")) {
            try await client(transport).generate(request, provider: deepseek)
        }
    }

    @Test func timeoutIsMapped() async {
        let transport = GenFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: LLMError.timeout) {
            try await client(transport).generate(request, provider: deepseek)
        }
    }

    @Test func networkErrorIsMapped() async {
        let transport = GenFakeTransport { _ in throw URLError(.notConnectedToInternet) }
        await #expect {
            try await client(transport).generate(request, provider: deepseek)
        } throws: { error in
            if case LLMError.network = error { return true }
            return false
        }
    }

    @Test func missingKeyFailsWithoutNetwork() async {
        let transport = GenFakeTransport { _ in Issue.record("不应发出请求"); throw URLError(.badURL) }
        await #expect(throws: LLMError.missingAPIKey(provider: "deepseek")) {
            try await client(transport, key: nil).generate(request, provider: deepseek)
        }
    }

    // MARK: 请求

    @Test func requestShape() throws {
        let c = client(.ok(Data()))
        let r = try c.makeURLRequest(request, provider: deepseek, apiKey: "k")
        #expect(r.url?.absoluteString == "https://api.deepseek.com/responses")
        #expect(r.httpMethod == "POST")
        #expect(r.timeoutInterval == AppConfig.LLM.requestTimeout)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")

        let body = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any])
        #expect(body["model"] as? String == "deepseek-flash")
        #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "none")
        #expect(body["store"] as? Bool == false)
        #expect(body["max_output_tokens"] as? Int == AppConfig.LLM.maxOutputTokens)
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.map { $0["role"] as? String } == ["system", "user"])
        let format = try #require((body["text"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["name"] as? String == "lexical_entry")
        #expect(format["strict"] as? Bool == true)
        #expect(format["schema"] is [String: Any])

        let o = try c.makeURLRequest(request, provider: openai, apiKey: "k")
        #expect(o.url?.absoluteString == "https://api.openai.com/v1/responses")
    }

    @Test func reasoningOmittedWhenEffortIsNil() throws {
        var p = deepseek; p.reasoningEffort = nil
        let body = try OpenAIResponsesClient.body(for: request, provider: p)
        #expect(body["reasoning"] == nil)
    }

    @Test func userPromptCarriesContextHintAndExcerpts() {
        let r = GenerationRequest(inputText: "pesca", contextSentence: "Vado a pesca.", languageHint: .it,
                                  dictionaryExcerpts: [.init(dictionaryName: "Dizionario italiano", headword: "pesca", text: "pesca (pé·sca) voce di prova")],
                                  mode: .full)
        let user = GenerationPrompt.user(for: r)
        #expect(user.contains("Input: pesca"))
        #expect(user.contains("Context sentence: Vado a pesca."))
        #expect(user.contains("Language hint: it"))
        #expect(user.contains("dictionary: Dizionario italiano"))
        #expect(user.contains("pesca (pé·sca) voce di prova"))
        #expect(GenerationPrompt.system(for: .enrichPronunciation) != GenerationPrompt.system(for: .full))
    }

    @Test func schemaConstantMatchesScriptFile() throws {
        // 仓库根目录 = 本文件所在目录的上一级
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = try Data(contentsOf: root.appending(path: "Scripts/lexical_entry.schema.json"))
        let fromFile = try JSONSerialization.jsonObject(with: file) as? NSDictionary
        let constant = try LexicalEntrySchema.object() as? NSDictionary
        #expect(fromFile != nil)
        #expect(fromFile == constant)
    }

    /// schema 中的枚举取值必须与 Swift 枚举完全一致：否则模型的合法输出会解码失败，或 Swift 新增的取值模型永远给不出
    @Test func schemaEnumsMatchSwiftEnums() throws {
        let root = try #require(try LexicalEntrySchema.object() as? [String: Any])
        func property(_ path: [String]) throws -> [String: Any] {
            var node = root
            for key in path {
                if let next = (node["properties"] as? [String: Any])?[key] as? [String: Any] { node = next }
                else if let next = (node["items"] as? [String: Any])?["properties"] as? [String: Any], let value = next[key] as? [String: Any] { node = value }
                else if let object = (node["anyOf"] as? [[String: Any]])?.first(where: { $0["properties"] != nil }),
                        let value = (object["properties"] as? [String: Any])?[key] as? [String: Any] { node = value }
                else { Issue.record("schema 中找不到 \(path)"); return [:] }
            }
            return node
        }
        func values(_ path: [String]) throws -> Set<String> {
            Set(((try property(path))["enum"] as? [Any] ?? []).compactMap { $0 as? String })
        }
        #expect(try values(["language"]) == Set(Language.allCases.map(\.rawValue)))
        #expect(try values(["pos"]) == Set(PartOfSpeech.allCases.map(\.rawValue)))
        #expect(try values(["senses", "register"]) == Set(SenseRegister.allCases.map(\.rawValue)))
        #expect(try values(["senses", "frequency"]) == Set(SenseFrequency.allCases.map(\.rawValue)))
        #expect(try values(["italian", "gender"]) == Set(GrammaticalGender.allCases.map(\.rawValue)))
        #expect(try values(["italian", "number"]) == Set(GrammaticalNumber.allCases.map(\.rawValue)))
    }

    @Test func authErrorBodiesAreDroppedAndSecretsRedacted() {
        #expect(OpenAIResponsesClient.errorBody(Data("Incorrect API key provided: sk-abc***xyz".utf8), status: 401).isEmpty)
        let body = OpenAIResponsesClient.errorBody(Data("upstream said Bearer sk-live-123 and key sk-proj_ABC.def".utf8), status: 500)
        #expect(!body.contains("sk-live") && !body.contains("sk-proj"))
        #expect(body.contains("upstream said"))
    }

    /// reasoning 等项的 content 形状不同（不是对象数组）也不影响取 message 的 output_text
    @Test func toleratesUnusualOutputItems() throws {
        let data = GenSamples.responsesBody([
            ["type": "reasoning", "content": "thinking as a plain string"],
            GenSamples.message(GenSamples.json(GenSamples.english())),
        ])
        #expect(try OpenAIResponsesClient.decodeEntry(from: data).lemma == "phase")
    }

    @Test func refusalAndIncompleteGiveClearErrors() throws {
        let refusal = try JSONSerialization.data(withJSONObject: ["output": [["type": "message", "content": [["type": "refusal", "refusal": "no"]]]]])
        #expect(throws: LLMError.invalidResponse(String(localized: "the model refused to answer: \("no")"))) { try OpenAIResponsesClient.decodeEntry(from: refusal) }
        let incomplete = try JSONSerialization.data(withJSONObject: ["status": "incomplete", "incomplete_details": ["reason": "max_output_tokens"], "output": []])
        #expect(throws: LLMError.invalidResponse(String(localized: "the response is incomplete (\("max_output_tokens"))"))) { try OpenAIResponsesClient.decodeEntry(from: incomplete) }
    }
}

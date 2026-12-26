//
//  GenerationLiveEvalTests.swift
//  golden set 结构检查（总是运行）+ live eval（仅 RFC_LIVE_EVAL=1）
//
//  live eval 用法：EVAL_ONLY=R_FlashcardsTests/GenerationLiveEvalTests ./build.sh eval
//  报告以附件 live-eval-report.txt 存在 xcresult 中（xcodebuild 不显示测试宿主的 stdout）。
//  密钥只按环境变量名读取，放入 InMemorySecretStore，不输出其值。
//

import Testing
import Foundation
@testable import R_Flashcards

nonisolated struct GenGoldenCase: Decodable, Sendable {
    var id: String
    var input: String
    var context: String?
    var language: Language
    var lemma: String
    var pos: PartOfSpeech?
    var gender: GrammaticalGender?
    var syllabification: String?
    var phrasal: Bool?
}

nonisolated enum GenGoldenSet {
    private struct File: Decodable { var cases: [GenGoldenCase] }

    /// 测试 bundle 之外：由 #filePath 推导仓库根目录
    static func load(filePath: String = #filePath) throws -> [GenGoldenCase] {
        let root = URL(filePath: filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Evaluation/golden-set.json"))
        return try JSONDecoder().decode(File.self, from: data).cases
    }

    static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// 音节标注比较：去掉组合下点（ṣ → s）与空白，保留重音
    static func syllableKey(_ s: String) -> String {
        let scalars = s.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0 != "\u{0323}" && !CharacterSet.whitespaces.contains($0) }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }
}

struct GenerationGoldenSetTests {
    @Test func goldenSetIsWellFormed() throws {
        let cases = try GenGoldenSet.load()
        #expect(cases.count >= 40)
        #expect(cases.filter { $0.language == .en }.count >= 20)
        #expect(cases.filter { $0.language == .it }.count >= 20)
        #expect(Set(cases.map(\.id)).count == cases.count)
        // 意大利语名词都给出阴阳性
        #expect(cases.filter { $0.language == .it && $0.pos == .noun }.allSatisfy { $0.gender != nil })
        #expect(cases.contains { $0.phrasal == true })
    }

    @Test func syllableKeyIgnoresDotBelowButKeepsStress() {
        #expect(GenGoldenSet.syllableKey("ṣvi·lùp·po") == GenGoldenSet.syllableKey("svi·lùp·po"))
        #expect(GenGoldenSet.syllableKey("pé·sca") != GenGoldenSet.syllableKey("pè·sca"))
    }
}

// MARK: - live eval

private let liveEvalEnabled = ProcessInfo.processInfo.environment["RFC_LIVE_EVAL"] == "1"

/// eval 的词典来源：默认用真实系统词典；TEST_RUNNER_RFC_EVAL_NO_DICTIONARY=1 时不带摘录（对照组）
private let evalDictionary: any DictionaryLookup = ProcessInfo.processInfo.environment["RFC_EVAL_NO_DICTIONARY"] == "1" ? StubDictionaryLookup() : SystemDictionaryLookup()

private let evalKeyVariables: [String: String] = [
    "deepseek": "FLASHCARDS_DEEPSEEK_API_KEY",
    "openai": "FLASHCARDS_OPENAI_API_KEY",
]

private nonisolated struct GenEvalResult: Sendable {
    var golden: GenGoldenCase
    var latency: TimeInterval
    var built: BuiltEntry?
    var error: String?
}

@Suite(.enabled(if: liveEvalEnabled, "需要 RFC_LIVE_EVAL=1"), .serialized)
struct GenerationLiveEvalTests {
    @Test(.timeLimit(.minutes(15)))
    func goldenSetAccuracyReport() async throws {
        let cases = try GenGoldenSet.load()
        let env = ProcessInfo.processInfo.environment
        var secretValues: [String: String] = [:]
        var providers: [LLMProviderConfig] = []
        for p in AppConfig.LLM.presets where p.enabled {
            guard let variable = evalKeyVariables[p.id], let key = env[variable], !key.isEmpty else {
                print("[live eval] 跳过 \(p.id)：环境变量 \(evalKeyVariables[p.id] ?? "?") 未设置")
                continue
            }
            secretValues[p.keychainAccount] = key
            providers.append(p)
        }
        try #require(!providers.isEmpty, "没有可用的提供方密钥")
        let usage = GenUsageRecorder()
        let client = OpenAIResponsesClient(secrets: InMemorySecretStore(secretValues),
                                           transport: GenUsageRecordingTransport(recorder: usage))

        var report = ["", "===== R-Flashcards live eval（golden set \(cases.count) 条，prompt v\(AppConfig.LLM.promptVersion)）====="]
        for provider in providers {
            let results = await Self.run(cases, provider: provider, client: client)
            report += Self.summarize(results, provider: provider)
            report += await usage.summary(model: provider.model)
        }
        let text = report.joined(separator: "\n")
        print(text)
        // xcodebuild 不转发测试宿主的 stdout（沙盒宿主也写不了仓库目录）：报告同时附到测试结果，用
        // `xcrun xcresulttool export attachments --path <xcresult> --output-path <dir>` 取出
        Attachment.record(text, named: "live-eval-report.txt")
    }

    private static func run(_ cases: [GenGoldenCase], provider: LLMProviderConfig, client: OpenAIResponsesClient) async -> [GenEvalResult] {
        let concurrency = 4
        return await withTaskGroup(of: (Int, GenEvalResult).self) { group in
            var results = [GenEvalResult?](repeating: nil, count: cases.count)
            var next = 0
            func add(_ i: Int) {
                let golden = cases[i]
                group.addTask {
                    let request = GenerationRequest(
                        inputText: golden.input, contextSentence: golden.context, languageHint: nil,
                        dictionaryExcerpts: GenerationPipeline.truncate(evalDictionary.lookup(golden.input)), mode: .full)
                    let start = Date()
                    do {
                        let built = try await GenerationPipeline.attempt(client: client, request: request, provider: provider, now: .now)
                        return (i, GenEvalResult(golden: golden, latency: Date().timeIntervalSince(start), built: built))
                    } catch {
                        return (i, GenEvalResult(golden: golden, latency: Date().timeIntervalSince(start),
                                                 error: GenerationPipeline.describe(error)))
                    }
                }
            }
            while next < min(concurrency, cases.count) { add(next); next += 1 }
            for await (i, r) in group {
                results[i] = r
                if next < cases.count { add(next); next += 1 }
            }
            return results.compactMap { $0 }
        }
    }

    private static func summarize(_ results: [GenEvalResult], provider: LLMProviderConfig) -> [String] {
        func rate(_ hits: Int, _ total: Int) -> String {
            total == 0 ? "—" : String(format: "%d/%d (%.0f%%)", hits, total, Double(hits) / Double(total) * 100)
        }
        var lines = ["", "--- \(provider.id) · \(provider.model) · effort \(provider.reasoningEffort ?? "—") ---"]
        var lang = 0, lemma = 0, posHit = 0, posTotal = 0, gender = 0, genderTotal = 0
        var syl = 0, sylTotal = 0, phrasal = 0, phrasalTotal = 0
        let valid = results.filter { $0.built != nil }.count

        for r in results {
            let g = r.golden
            guard let b = r.built else {
                lines.append("  ✗ \(g.id.padding(toLength: 22, withPad: " ", startingAt: 0)) \(String(format: "%5.1fs", r.latency)) \(r.error ?? "")")
                if g.pos != nil { posTotal += 1 }
                if g.gender != nil { genderTotal += 1 }
                if g.syllabification != nil { sylTotal += 1 }
                if g.phrasal == true { phrasalTotal += 1 }
                continue
            }
            var misses: [String] = []
            if b.language == g.language { lang += 1 } else { misses.append("language=\(b.language.rawValue)") }
            if GenGoldenSet.fold(b.lemma) == GenGoldenSet.fold(g.lemma) { lemma += 1 } else { misses.append("lemma=\(b.lemma)") }
            if let p = g.pos {
                posTotal += 1
                if b.content.pos == p { posHit += 1 } else { misses.append("pos=\(b.content.pos.rawValue)") }
            }
            if let ge = g.gender {
                genderTotal += 1
                if b.content.italian?.gender == ge { gender += 1 } else { misses.append("gender=\(b.content.italian?.gender?.rawValue ?? "nil")") }
            }
            if let s = g.syllabification {
                sylTotal += 1
                let got = b.content.pronunciation.syllabification ?? ""
                if GenGoldenSet.syllableKey(got) == GenGoldenSet.syllableKey(s) { syl += 1 } else { misses.append("syl=\(got)≠\(s)") }
            }
            if g.phrasal == true {
                phrasalTotal += 1
                if b.content.english?.isPhrasalVerb == true { phrasal += 1 } else { misses.append("isPhrasalVerb=false") }
            }
            let mark = misses.isEmpty ? "✓" : "!"
            lines.append("  \(mark) \(g.id.padding(toLength: 22, withPad: " ", startingAt: 0)) \(String(format: "%5.1fs", r.latency)) \(misses.joined(separator: " "))")
        }

        let latencies = results.map(\.latency).sorted()
        let median = latencies.isEmpty ? 0 : latencies[latencies.count / 2]
        lines += [
            "  校验通过率   \(rate(valid, results.count))",
            "  language     \(rate(lang, results.count))",
            "  lemma        \(rate(lemma, results.count))",
            "  pos          \(rate(posHit, posTotal))",
            "  gender (it)  \(rate(gender, genderTotal))",
            "  音节/重音    \(rate(syl, sylTotal))",
            "  短语动词     \(rate(phrasal, phrasalTotal))",
            String(format: "  延迟中位数   %.1fs（最大 %.1fs）", median, latencies.last ?? 0),
        ]
        return lines
    }
}

// MARK: - token 用量（定 AppConfig.LLM.maxOutputTokens 的依据）

private actor GenUsageRecorder {
    private var outputTokens: [String: [Int]] = [:]
    private var reasoningTokens: [String: [Int]] = [:]

    func record(_ data: Data) {
        struct Envelope: Decodable {
            struct Usage: Decodable {
                struct Details: Decodable { var reasoning_tokens: Int? }
                var output_tokens: Int?
                var output_tokens_details: Details?
            }
            var model: String?
            var usage: Usage?
        }
        guard let e = try? JSONDecoder().decode(Envelope.self, from: data), let output = e.usage?.output_tokens else { return }
        let model = e.model ?? "?"
        outputTokens[model, default: []].append(output)
        reasoningTokens[model, default: []].append(e.usage?.output_tokens_details?.reasoning_tokens ?? 0)
    }

    /// 响应里的 model 可能带版本后缀：按前缀匹配
    func summary(model: String) -> [String] {
        guard let key = outputTokens.keys.first(where: { $0.hasPrefix(model) }), let out = outputTokens[key]?.sorted(),
              let reasoning = reasoningTokens[key]?.sorted(), !out.isEmpty else { return ["  output tokens —"] }
        func p(_ a: [Int], _ q: Double) -> Int { a[min(a.count - 1, Int(Double(a.count) * q))] }
        return [
            "  output tokens 中位数 \(p(out, 0.5)) · p95 \(p(out, 0.95)) · 最大 \(out.last!)（\(out.count) 次）",
            "  其中推理     中位数 \(p(reasoning, 0.5)) · 最大 \(reasoning.last!)",
        ]
    }
}

private nonisolated struct GenUsageRecordingTransport: LLMHTTPTransport {
    let recorder: GenUsageRecorder
    var base: any LLMHTTPTransport = URLSessionLLMTransport()

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (data, response) = try await base.send(request)
        await recorder.record(data)
        return (data, response)
    }
}

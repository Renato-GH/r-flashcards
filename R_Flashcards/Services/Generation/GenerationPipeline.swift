//
//  GenerationPipeline.swift
//  R-Flashcards
//
//  与 SwiftData 无关的生成步骤：词典摘录截断、单个提供方的「生成 → 构建 → 校验」、主备切换。
//  DefaultGenerationQueue 与 live eval 共用，保证评估的就是线上路径。
//

import Foundation

nonisolated enum GenerationPipeline {
    /// 把摘录总长截断到 `AppConfig.Dictionary.maxTotalExcerptLength`（单条先截到 maxExcerptLength）
    static func truncate(_ excerpts: [DictionaryExcerpt],
                         perExcerpt: Int = AppConfig.Dictionary.maxExcerptLength,
                         total: Int = AppConfig.Dictionary.maxTotalExcerptLength) -> [DictionaryExcerpt] {
        var remaining = total
        var result: [DictionaryExcerpt] = []
        for var e in excerpts where remaining > 0 {
            let limit = min(perExcerpt, remaining)
            if e.text.count > limit { e.text = String(e.text.prefix(limit)) }
            guard !e.text.isBlank else { continue }
            remaining -= e.text.count
            result.append(e)
        }
        return result
    }

    /// 单个提供方：生成 → 构建 → （可选合并锁定字段）→ 校验。任何一步失败都抛错。
    static func attempt(
        client: any LLMClient,
        request: GenerationRequest,
        provider: LLMProviderConfig,
        now: Date,
        merging existing: (content: EntryContent, locked: Set<ContentFieldGroup>)? = nil
    ) async throws -> BuiltEntry {
        let generated = try await client.generate(request, provider: provider)
        var built = try EntryContentBuilder.build(from: generated, contextSentence: request.contextSentence,
                                                  excerpts: request.dictionaryExcerpts, generatedAt: now)
        if let existing {
            built.content = existing.content.replacing(with: built.content, preserving: existing.locked)
        }
        try built.content.validate(language: built.language)
        return built
    }

    /// 按顺序尝试各提供方（主 → 备），第一个成功的胜出；全部失败时抛出汇总错误
    static func run(
        client: any LLMClient,
        request: GenerationRequest,
        providers: [LLMProviderConfig],
        now: @Sendable () -> Date,
        merging existing: (content: EntryContent, locked: Set<ContentFieldGroup>)? = nil
    ) async throws(GenerationFailure) -> BuiltEntry {
        guard !providers.isEmpty else { throw GenerationFailure(messages: [describe(LLMError.noProviderAvailable)]) }
        var messages: [String] = []
        for provider in providers {
            do {
                return try await attempt(client: client, request: request, provider: provider, now: now(), merging: existing)
            } catch {
                messages.append(String(localized: "\(provider.displayName): \(describe(error))"))
            }
        }
        throw GenerationFailure(messages: messages)
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let e as LLMError:
            switch e {
            case .missingAPIKey: String(localized: "API key not set")
            case .keychainUnavailable(let m): String(localized: "Couldn’t read the API key (\(m))")
            case .network(let m): String(localized: "Network error (\(m))")
            case .http(let status, let body): "HTTP \(status)\(body.isBlank ? "" : String(localized: ": \(body)"))"
            case .timeout: String(localized: "The request timed out")
            case .invalidResponse(let m): String(localized: "Invalid response (\(m))")
            case .noProviderAvailable: String(localized: "No provider available")
            }
        case let e as ContentValidationError: String(localized: "Checks failed: \(e.description)")
        case let e as GenerationBuildError: e.description
        default: error.localizedDescription
        }
    }
}

/// 所有提供方都失败
nonisolated struct GenerationFailure: Error, Sendable, Equatable, CustomStringConvertible {
    var messages: [String]
    var description: String { messages.joined(separator: String(localized: "; ")) }
}

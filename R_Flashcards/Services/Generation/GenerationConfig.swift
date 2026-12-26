//
//  GenerationConfig.swift
//  R-Flashcards
//
//  生成模块内部常量。超时、并发、重试、截断等可调常量在 AppConfig.LLM。
//

import Foundation

nonisolated enum GenerationConfig {
    /// Responses API 路径（拼在 provider.baseURL 之后）
    static let responsesPath = "responses"
    /// `text.format.name`
    static let schemaName = "lexical_entry"
    /// Responses 输出中优先采用的 message phase（两家都带 `phase: "final_answer"`）
    static let preferredPhase = "final_answer"
    /// 写入 generationError 的上游响应体最大长度
    static let maxErrorBodyLength = 300
    /// 这些状态码的响应体可能回显（脱敏后的）密钥：不记录响应体
    static let bodylessErrorStatuses: Set<Int> = [401, 403]
    /// 响应体中形似密钥的片段（`sk-…`、`Bearer …`）一律替换掉，再写入 generationError（它会随同步事件写进同步文件夹）
    static let secretPattern = #"(?i)(sk-[A-Za-z0-9*._\-]+|bearer\s+[A-Za-z0-9*._\-]+)"#
}

//
//  DictionaryInterfaces.swift
//  R-Flashcards
//
//  系统词典服务接口。
//  接口本身跨平台；DictionaryServices 的实现包在 `#if os(macOS)` 中。
//

import Foundation

nonisolated struct DictionaryExcerpt: Codable, Sendable, Equatable {
    var dictionaryName: String?
    var headword: String
    var text: String
}

nonisolated protocol DictionaryLookup: Sendable {
    /// 查询系统词典（包括跳转跟随与短语拆分）。iOS 上返回空数组。
    func lookup(_ term: String) -> [DictionaryExcerpt]
}

@MainActor protocol EnrichmentService: AnyObject {
    /// 扫描 `pronunciation.source == llm` 且未锁定 pronunciation 的 ready 条目，用词典补正
    func enrichUnverified() async
}

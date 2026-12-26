//
//  DictionaryTests.swift
//  R-Flashcards
//
//  词典查询逻辑（假后端）+ 少量真实系统词典测试（本机词典不可用时跳过）
//

import Foundation
import Testing
@testable import R_Flashcards

/// 假后端：`dictionaries == nil` 模拟私有 API 不可用
nonisolated private struct FakeBackend: DictionaryBackend {
    var dictionaries: [String: [String: String]]?
    var publicTexts: [String: String] = [:]

    func availableDictionaryNames() -> [String]? { dictionaries.map { Array($0.keys) } }
    func definition(of term: String, inDictionaryNamed name: String) -> String? { dictionaries?[name]?[term] }
    func publicDefinition(of term: String) -> String? { publicTexts[term] }
}

private let paravia = "Oxford Paravia Il Dizionario inglese - italiano/italiano - inglese"
private let italiano = "Dizionario italiano da un affiliato di Oxford University Press"
private let unrelated = "Wikipedia"

private func engine(_ backend: FakeBackend, configure: (inout DictionaryLookupEngine) -> Void = { _ in }) -> DictionaryLookupEngine {
    var e = DictionaryLookupEngine(backend: backend)
    configure(&e)
    return e
}

struct DictionaryLookupEngineTests {
    @Test func queriesConfiguredDictionariesForBothLanguages() {
        let backend = FakeBackend(dictionaries: [
            paravia: ["pesca": "pesca | sample entry A"],
            italiano: ["pesca": "pesca | sample entry B"],
            unrelated: ["pesca": "should not be used"],
        ])
        let result = engine(backend).lookup("pesca")
        #expect(result.map(\.dictionaryName) == [paravia, italiano])
        #expect(result.allSatisfy { $0.headword == "pesca" })
    }

    @Test func emptyDictionaryIsSkipped() {
        let backend = FakeBackend(dictionaries: [paravia: ["phase": "phase | sample entry"], italiano: ["phase": "  "]])
        let result = engine(backend).lookup("phase")
        #expect(result.count == 1)
        #expect(result[0].dictionaryName == paravia)
    }

    @Test func identicalTextFromDifferentDictionariesIsDeduplicated() {
        let text = "sviluppo | same sample text"
        let backend = FakeBackend(dictionaries: [paravia: ["sviluppo": text], italiano: ["sviluppo": text]])
        #expect(engine(backend).lookup("sviluppo").count == 1)
    }

    @Test func fallsBackToPublicAPIWhenPrivateUnavailable() {
        let backend = FakeBackend(dictionaries: nil, publicTexts: ["phase": "phase | sample entry"])
        let result = engine(backend).lookup("phase")
        #expect(result == [DictionaryExcerpt(dictionaryName: nil, headword: "phase", text: "phase | sample entry")])
    }

    @Test func fallsBackToPublicAPIWhenNoConfiguredDictionaryMatches() {
        let backend = FakeBackend(dictionaries: [unrelated: ["phase": "wiki"]], publicTexts: ["phase": "phase | public"])
        #expect(engine(backend).lookup("phase").map(\.text) == ["phase | public"])
    }

    @Test func noPublicFallbackWhenConfiguredDictionariesAreEmpty() {
        let backend = FakeBackend(dictionaries: [paravia: [:]], publicTexts: ["camera": "camera | wrong dictionary"])
        #expect(engine(backend).lookup("camera").isEmpty)
    }

    @Test func followsJumpOnlyOnce() {
        let backend = FakeBackend(dictionaries: [paravia: [
            "went": "went | sample form → go",
            "go": "go | sample entry → walk",
            "walk": "walk | sample entry",
        ]])
        let result = engine(backend).lookup("went")
        #expect(result.map(\.headword) == ["went", "go"])
        #expect(!result.contains { $0.text.hasPrefix("walk") })
    }

    @Test func jumpTargetParsing() {
        #expect(DictionaryLookupEngine.jumpTargets(in: "children | sample form | → child ") == [["child"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "went | sample form →go") == [["go"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "x → a → b → a → ") == [["a"], ["b"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "no jump here").isEmpty)
    }

    /// 目标后面紧跟义项编号、词性或语域标签，只有普通空格分隔（词条为自编，只模拟这种格式）
    @Test func jumpTargetCandidatesFromRealFormats() {
        #expect(DictionaryLookupEngine.jumpTargets(in: "blenato 1 | I sample form → blenare1 II sample") == [["blenare"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "zu | → a. ") == [["a"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "florpet | → blue florp ") == [["blue florp", "blue"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "x | → florp up SAMPLE LABEL florp up")
                == [["florp up SAMPLE LABEL", "florp up SAMPLE", "florp up", "florp"]])
        #expect(DictionaryLookupEngine.jumpTargets(in: "x | → blenare1I sample label") == [["blenare"]])
    }

    @Test func multiWordJumpIsConfirmedByDictionary() {
        let backend = FakeBackend(dictionaries: [paravia: [
            "florpet": "florpet | sample form | → blue florp noun",
            "blue florp": "blue florp | sample entry",
            "blue": "blue | sample entry",
        ]])
        let result = engine(backend).lookup("florpet")
        #expect(result.map(\.headword) == ["florpet", "blue florp"])
    }

    /// 语域标签被当作候选词时查不到以整个短语开头的条目，退回单词
    @Test func multiWordJumpFallsBackToSingleWord() {
        let backend = FakeBackend(dictionaries: [paravia: [
            "blenk": "blenk | → florp label",
            "florp label": "florp | sample entry",   // 词典按前缀返回了 florp 的条目
            "florp": "florp | sample entry",
        ]])
        let result = engine(backend).lookup("blenk")
        #expect(result.map(\.text) == ["blenk | → florp label", "florp | sample entry"])
    }

    @Test func arrowsDeepInTheBodyAreNotJumps() {
        let body = String(repeating: "x ", count: DictionaryConfig.jumpScanPrefixLength) + "see also → walk"
        #expect(DictionaryLookupEngine.jumpTargets(in: "go | sample entry " + body).isEmpty)
    }

    /// 整词在多本词典里都很长时，跳转目标仍然分得到预算（went → go）
    @Test func jumpTargetGetsBudgetBeforeLongWholeTermExcerpts() {
        let long = String(repeating: "y", count: 100)
        let backend = FakeBackend(dictionaries: [
            paravia: ["went": "went | sample form → go", "go": "go | sample entry"],
            italiano: ["went": "went " + long],
            "New Oxford American Dictionary": ["went": "went third " + long],
        ])
        let result = engine(backend) { $0.maxExcerptLength = 100; $0.maxTotalExcerptLength = 160 }.lookup("went")
        #expect(result.map(\.headword).contains("go"))
    }

    @Test func jumpTargetsAreCapped() {
        let backend = FakeBackend(dictionaries: [paravia: [
            "x": "x | → a → b → c", "a": "a entry", "b": "b entry", "c": "c entry",
        ]])
        let result = engine(backend) { $0.maxJumpTargets = 2 }.lookup("x")
        #expect(result.map(\.text) == ["x | → a → b → c", "a entry", "b entry"])
    }

    @Test func phraseIsSplitWhenWholeLookupIsEmpty() {
        let backend = FakeBackend(dictionaries: [paravia: ["put": "put | sample entry A", "with": "with | sample entry B", "up": "up | sample entry C"]])
        let result = engine(backend).lookup("put up with")
        // `up`（≤ 2 个字母）按默认规则跳过
        #expect(result.map(\.headword) == ["put", "with"])
    }

    @Test func phraseIsSplitWhenOnlyFirstWordEntryReturned() {
        let backend = FakeBackend(dictionaries: nil, publicTexts: [
            "put up with": "put | sample entry A", "put": "put | sample entry A", "with": "with | sample entry B",
        ])
        let result = engine(backend).lookup("put up with")
        #expect(result.map(\.headword) == ["put", "with"])   // `put` 重复文本已去重
    }

    @Test func phraseNotSplitWhenWholePhraseFound() {
        let backend = FakeBackend(dictionaries: [paravia: ["get over": "get over | sample entry", "get": "get | sample entry", "over": "over | sample entry"]])
        #expect(engine(backend).lookup("get over").map(\.headword) == ["get over"])
    }

    @Test func splitRuleIsConfigurable() {
        #expect(PhraseSplitRule().components(of: "put up with") == ["put", "with"])
        #expect(PhraseSplitRule(skipMaxLength: 0, maxComponents: 10).components(of: "put up with") == ["put", "up", "with"])
        #expect(PhraseSplitRule(skipMaxLength: 0, maxComponents: 2).components(of: "a b c") == ["a", "b"])
    }

    @Test func excerptsAreTruncated() {
        let long = String(repeating: "a", count: 50)
        let backend = FakeBackend(dictionaries: [paravia: ["w": "w " + long], italiano: ["w": "w " + long + "b"]])
        let result = engine(backend) { $0.maxExcerptLength = 20; $0.maxTotalExcerptLength = 30 }.lookup("w")
        #expect(result.count == 2)
        #expect(result[0].text.count == 20)
        #expect(result[0].text.hasSuffix(DictionaryConfig.truncationMark))
        #expect(result[1].text.count == 10)
        #expect(result.map(\.text.count).reduce(0, +) <= 30)
    }

    @Test func excerptsBeyondTotalBudgetAreDropped() {
        let backend = FakeBackend(dictionaries: [paravia: ["w": String(repeating: "x", count: 30)], italiano: ["w": "w other"]])
        let result = engine(backend) { $0.maxExcerptLength = 100; $0.maxTotalExcerptLength = 30 }.lookup("w")
        #expect(result.count == 1)
    }

    @Test func headwordParsing() {
        #expect(DictionaryLookupEngine.headword(in: "put | sample entry", queried: "put up with") == "put")
        #expect(DictionaryLookupEngine.headword(in: "better 1 | sample entry", queried: "meglio") == "better")
        #expect(DictionaryLookupEngine.headword(in: "Città | sample entry", queried: "citta") == "citta")
        #expect(DictionaryLookupEngine.headword(in: "come (có·me) sample entry", queried: "comes") == "come")
    }

    @Test func blankInputReturnsNothing() {
        #expect(engine(FakeBackend(dictionaries: [paravia: ["": "x"]])).lookup("   ").isEmpty)
    }
}

#if os(macOS)
/// 直接调用真实系统词典；本机没有任何可用词典时跳过
@Suite(.enabled(if: SystemDictionaryBackend.shared.publicDefinition(of: "phase") != nil, "本机系统词典不可用"))
struct SystemDictionaryLiveTests {
    private let lookup = SystemDictionaryLookup()

    @Test func phase() {
        let result = lookup.lookup("phase")
        #expect(!result.isEmpty)
        #expect(result.contains { $0.text.localizedCaseInsensitiveContains("phase") })
        #expect(result.map(\.text.count).reduce(0, +) <= AppConfig.Dictionary.maxTotalExcerptLength)
    }

    @Test func wentFollowsJumpToGo() {
        let result = lookup.lookup("went")
        #expect(!result.isEmpty)
        // 词典给出 `→ go` 时，应附加 go 的条目
        if result.contains(where: { $0.text.contains("→ go") }) {
            #expect(result.contains { $0.headword == "go" })
        }
    }

    @Test func sviluppo() {
        let result = lookup.lookup("sviluppo")
        #expect(!result.isEmpty)
        #expect(result.allSatisfy { $0.text.count <= AppConfig.Dictionary.maxExcerptLength })
    }
}
#endif

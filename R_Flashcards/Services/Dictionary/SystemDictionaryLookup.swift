//
//  SystemDictionaryLookup.swift
//  R-Flashcards
//
//  系统词典（DictionaryServices）。
//  DictionaryServices 相关代码全部包在 `#if os(macOS)` 中；
//  iOS 上 `SystemDictionaryLookup` 直接返回空数组，调用方无需条件编译。
//

import Foundation
#if os(macOS)
import CoreServices
#endif

nonisolated struct SystemDictionaryLookup: DictionaryLookup {
    #if os(macOS)
    private let engine: DictionaryLookupEngine

    init(backend: any DictionaryBackend = SystemDictionaryBackend.shared) {
        engine = DictionaryLookupEngine(backend: backend)
    }

    func lookup(_ term: String) -> [DictionaryExcerpt] { engine.lookup(term) }
    #else
    init() {}

    func lookup(_ term: String) -> [DictionaryExcerpt] { [] }
    #endif
}

#if os(macOS)

/// 真实后端。私有 API 通过 dlopen / dlsym 加载（沙盒内可用，但不符合 App Store 上架要求）。
/// 词典句柄在首次使用时枚举一次并缓存；持有 CFSet 以保证句柄有效。创建后只读，因此可跨线程使用。
nonisolated final class SystemDictionaryBackend: DictionaryBackend, @unchecked Sendable {
    static let shared = SystemDictionaryBackend()

    private typealias CopyAvailableFn = @convention(c) () -> Unmanaged<CFSet>?
    private typealias GetNameFn = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFString>?
    private typealias CopyTextFn = @convention(c) (UnsafeRawPointer?, CFString, CFRange) -> Unmanaged<CFString>?

    private let copyText: CopyTextFn?
    /// 持有枚举结果，保证下面的句柄指针有效
    private let dictionarySet: CFSet?
    private let dictionaries: [String: UnsafeRawPointer]

    init() {
        let handle = dlopen(DictionaryConfig.frameworkPath, RTLD_NOW)
        func symbol<T>(_ name: String, as _: T.Type) -> T? {
            guard let handle, let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        let copyAvailable = symbol("DCSCopyAvailableDictionaries", as: CopyAvailableFn.self)
        let getName = symbol("DCSDictionaryGetName", as: GetNameFn.self)
        copyText = symbol("DCSCopyTextDefinition", as: CopyTextFn.self)

        var found: [String: UnsafeRawPointer] = [:]
        var set: CFSet?
        if let copyAvailable, let getName, copyText != nil, let available = copyAvailable()?.takeRetainedValue() {
            set = available
            let count = CFSetGetCount(available)
            var values = [UnsafeRawPointer?](repeating: nil, count: count)
            CFSetGetValues(available, &values)
            for ref in values.compactMap({ $0 }) {
                if let name = getName(ref)?.takeUnretainedValue() as String?, found[name] == nil {
                    found[name] = ref
                }
            }
        }
        dictionarySet = set
        dictionaries = found
    }

    func availableDictionaryNames() -> [String]? {
        guard copyText != nil, dictionarySet != nil else { return nil }
        return Array(dictionaries.keys)
    }

    func definition(of term: String, inDictionaryNamed name: String) -> String? {
        guard let copyText, let ref = dictionaries[name] else { return nil }
        return copyText(ref, term as CFString, Self.range(of: term))?.takeRetainedValue() as String?
    }

    func publicDefinition(of term: String) -> String? {
        DCSCopyTextDefinition(nil, term as CFString, Self.range(of: term))?.takeRetainedValue() as String?
    }

    private static func range(of term: String) -> CFRange {
        CFRange(location: 0, length: (term as NSString).length)
    }
}

#endif

//
//  KeychainStore.swift
//  R-Flashcards
//
//  API Key 只存 Keychain，按提供方区分 account。
//

import Foundation
import LocalAuthentication
import Security

nonisolated protocol SecretStore: Sendable {
    /// 没有这一项时返回 nil；钥匙串不可用（被锁定、需要授权等）时抛错，不与「未设置」混淆
    func read(account: String) throws -> String?
    /// 不接受空值（清除用 `delete`）
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
}

nonisolated struct KeychainError: LocalizedError, Equatable, Sendable {
    var status: OSStatus
    /// 不接受写入空值
    static let emptyValue = KeychainError(status: errSecParam)

    var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? ""
        return String(localized: "Keychain error \(String(status))\(message.isEmpty ? "" : String(localized: ": \(message)"))")
    }
}

nonisolated struct KeychainStore: SecretStore {
    var service: String = AppConfig.Keychain.service

    private func baseQuery(_ account: String) -> [String: Any] {
        // 不用 kSecUseDataProtectionKeychain：免费账号签名的 Mac App 没有 keychain-access-groups，会报 -34018；
        // iOS 始终使用数据保护钥匙串，无需该开关
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read(account: String) throws -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // 后台生成 / 朗读时读取：需要用户交互（授权框）时直接失败，不弹窗
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    func write(_ value: String, account: String) throws {
        guard !value.isBlank else { throw KeychainError.emptyValue }
        let data = Data(value.utf8)
        // 仅本机、首次解锁后可读；不随备份 / 迁移带到其他设备
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(baseQuery(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let add = baseQuery(account).merging(attributes) { $1 }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// 测试用的内存实现
nonisolated final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()
    init(_ values: [String: String] = [:]) { self.values = values }
    func read(account: String) throws -> String? { lock.withLock { values[account] } }
    func write(_ value: String, account: String) throws {
        guard !value.isBlank else { throw KeychainError.emptyValue }
        lock.withLock { values[account] = value }
    }
    func delete(account: String) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
}

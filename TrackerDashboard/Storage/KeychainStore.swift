import Foundation
import Security
#if os(iOS) || os(macOS)
import LocalAuthentication
#endif

final class KeychainStore {
    static let shared = KeychainStore()
    private let service = "com.chriskremer.TrackerDashboard"
    private let sharedAccessGroup: () -> String?
    private let copyItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let updateItem: (CFDictionary, CFDictionary) -> OSStatus
    private let addItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

    init(sharedAccessGroup: (() -> String?)? = nil,
         copyItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching,
         updateItem: @escaping (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
         addItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemAdd) {
        self.sharedAccessGroup = sharedAccessGroup ?? Self.entitledSharedAccessGroup
        self.copyItem = copyItem
        self.updateItem = updateItem
        self.addItem = addItem
    }

    func token(allowInteraction: Bool = true) -> String? {
#if os(macOS)
        if let sharedQuery = sharedQuery(account: "apiToken") {
            if let value = read(query: sharedQuery, allowInteraction: allowInteraction) { return value }
            // Earlier local builds used the login Keychain. Keep that credential
            // intact for rollback; migrate only after an authorized app read.
            guard let legacy = read(query: baseQuery(account: "apiToken"), allowInteraction: allowInteraction) else { return nil }
            if allowInteraction { try? save(legacy, query: sharedQuery) }
            return legacy
        }
#endif
        return read(query: baseQuery(account: "apiToken"), allowInteraction: allowInteraction)
    }

    func saveToken(_ token: String) throws {
#if os(macOS)
        try save(token, query: sharedQuery(account: "apiToken") ?? baseQuery(account: "apiToken"))
#else
        try save(token, query: baseQuery(account: "apiToken"))
#endif
    }

    private func read(query base: [String: Any], allowInteraction: Bool) -> String? {
        var query = base
        if !allowInteraction {
#if os(iOS) || os(macOS)
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
#if os(macOS)
            // LAContext controls the data-protection Keychain. The legacy login
            // Keychain needs its explicit no-UI flag as well.
            if base[kSecUseDataProtectionKeychain as String] as? Bool != true {
                query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            }
#endif
#else
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
#endif
        }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = copyItem(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func save(_ value: String, query base: [String: Any]) throws {
        let data = Data(value.utf8)
        var query = base
        let status = updateItem(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = addItem(query as CFDictionary, nil)
            if addStatus == errSecSuccess { return }
            throw KeychainError.unhandledStatus(addStatus)
        }
        throw KeychainError.unhandledStatus(status)
    }

    private func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account]
#if !os(macOS)
        if let accessGroup = Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String,
           !accessGroup.isEmpty, !accessGroup.contains("$(") {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
#endif
        return query
    }

#if os(macOS)
    private func sharedQuery(account: String) -> [String: Any]? {
        guard let group = sharedAccessGroup() else { return nil }
        var query = baseQuery(account: account)
        query[kSecAttrAccessGroup as String] = group
        query[kSecUseDataProtectionKeychain as String] = true
        return query
    }
#endif

    private static func entitledSharedAccessGroup() -> String? {
#if os(macOS)
        guard let accessGroup = Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String,
              !accessGroup.isEmpty, !accessGroup.contains("$("),
              let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String],
              groups.contains(accessGroup) else { return nil }
        return accessGroup
#else
        return nil
#endif
    }
}

enum KeychainError: LocalizedError {
    case unhandledStatus(OSStatus)
    var errorDescription: String? {
        switch self { case .unhandledStatus(let status): "Keychain operation failed with status \(status)." }
    }
}

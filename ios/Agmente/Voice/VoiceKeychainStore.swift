import Foundation
import Security

public enum VoiceKeychainError: Error, Equatable, LocalizedError, Sendable {
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            return "Keychain error (OSStatus \(status))"
        }
    }
}

public protocol VoiceKeychainStoring: Sendable {
    func readKey(for engine: VoiceASREngine) throws -> String?
    func saveKey(_ rawKey: String?, for engine: VoiceASREngine) throws
    func deleteKey(for engine: VoiceASREngine) throws
    func allStoredKeys() -> [String]
}

public struct VoiceSecItemOperations: @unchecked Sendable {
    public var copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    public var add: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    public var update: (CFDictionary, CFDictionary) -> OSStatus
    public var delete: (CFDictionary) -> OSStatus

    public init(
        copyMatching: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        add: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        update: @escaping (CFDictionary, CFDictionary) -> OSStatus,
        delete: @escaping (CFDictionary) -> OSStatus
    ) {
        self.copyMatching = copyMatching
        self.add = add
        self.update = update
        self.delete = delete
    }

    public static let system = VoiceSecItemOperations(
        copyMatching: { query, result in SecItemCopyMatching(query, result) },
        add: { attributes, result in SecItemAdd(attributes, result) },
        update: { query, attributes in SecItemUpdate(query, attributes) },
        delete: { query in SecItemDelete(query) }
    )
}

public final class SystemVoiceKeychainStore: VoiceKeychainStoring, @unchecked Sendable {
    public static let service = "com.nonlocal.voice.asr"

    private let operations: VoiceSecItemOperations

    /// Lazy initializer: performs zero SecItem calls during construction.
    public init(operations: VoiceSecItemOperations = .system) {
        self.operations = operations
    }

    public func readKey(for engine: VoiceASREngine) throws -> String? {
        guard let account = engine.keychainAccount else { return nil }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = operations.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw VoiceKeychainError.osStatus(status)
        }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func saveKey(_ rawKey: String?, for engine: VoiceASREngine) throws {
        guard let account = engine.keychainAccount else { return }
        let trimmed = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try deleteKey(for: engine)
            return
        }

        let data = Data(trimmed.utf8)
        let addQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: data,
        ]
        let addStatus = operations.add(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        if addStatus == errSecDuplicateItem {
            let matchQuery: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: Self.service,
                kSecAttrAccount: account,
            ]
            let updateAttributes: [CFString: Any] = [
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData: data,
            ]
            let updateStatus = operations.update(matchQuery as CFDictionary, updateAttributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw VoiceKeychainError.osStatus(updateStatus)
            }
            return
        }
        throw VoiceKeychainError.osStatus(addStatus)
    }

    public func deleteKey(for engine: VoiceASREngine) throws {
        guard let account = engine.keychainAccount else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: account,
        ]
        let status = operations.delete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VoiceKeychainError.osStatus(status)
        }
    }

    public func allStoredKeys() -> [String] {
        var keys: [String] = []
        for engine in VoiceASREngine.allCases where engine.isNetworkEngine {
            if let key = try? readKey(for: engine), !key.isEmpty {
                keys.append(key)
            }
        }
        return keys
    }
}

public final class InMemoryVoiceKeychainStore: VoiceKeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init(initialKeys: [VoiceASREngine: String] = [:]) {
        for (engine, value) in initialKeys {
            if let account = engine.keychainAccount {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    storage[account] = trimmed
                }
            }
        }
    }

    public func readKey(for engine: VoiceASREngine) throws -> String? {
        guard let account = engine.keychainAccount else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func saveKey(_ rawKey: String?, for engine: VoiceASREngine) throws {
        guard let account = engine.keychainAccount else { return }
        let trimmed = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.lock()
        defer { lock.unlock() }
        if trimmed.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = trimmed
        }
    }

    public func deleteKey(for engine: VoiceASREngine) throws {
        guard let account = engine.keychainAccount else { return }
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }

    public func allStoredKeys() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.values)
    }
}

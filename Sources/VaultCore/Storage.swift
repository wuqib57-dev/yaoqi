import Foundation
import Security

public struct MetadataStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appending(path: "vault.json") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> VaultState {
        do {
            return try JSONDecoder().decode(VaultState.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return VaultState()
        }
    }

    public func save(_ state: VaultState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: file, options: [.atomic])
    }
}

public struct KeychainStore: Sendable {
    public static let legacyService = "com.opc.keyvault.local-test.v1"
    public static let protectedService = "com.opc.keyvault.credentials.v1"
    public static let accessGroupInfoKey = "KeyVaultKeychainAccessGroup"

    public let service: String
    public let accessGroup: String?

    public init(service: String = Self.legacyService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public static func application(bundle: Bundle = .main) -> Self {
        if let group = bundle.object(forInfoDictionaryKey: accessGroupInfoKey) as? String, !group.isEmpty {
            return Self(service: protectedService, accessGroup: group)
        }
        return Self()
    }

    private func query(_ id: UUID) -> [String: Any] {
        var attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
        if let accessGroup {
            attributes[kSecUseDataProtectionKeychain as String] = true
            attributes[kSecAttrAccessGroup as String] = accessGroup
        }
        return attributes
    }

    public func add(_ secret: String, for id: UUID) throws {
        var attributes = query(id)
        if accessGroup != nil {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        } else {
            // Ad hoc builds and legacy test fixtures use a file-based login keychain entry.
            guard let executable = Bundle.main.executableURL else { throw VaultError.protocolError }
            var trustedApplication: SecTrustedApplication?
            let trustStatus = SecTrustedApplicationCreateFromPath(executable.path, &trustedApplication)
            guard trustStatus == errSecSuccess, let trustedApplication else { throw VaultError.keychain(trustStatus) }
            var access: SecAccess?
            let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "钥契"
            let aclStatus = SecAccessCreate(appName as CFString, [trustedApplication] as CFArray, &access)
            guard aclStatus == errSecSuccess, let access else { throw VaultError.keychain(aclStatus) }
            attributes[kSecAttrAccess as String] = access
        }
        attributes[kSecValueData as String] = Data(secret.utf8)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func read(_ id: UUID) throws -> String {
        try read(id, allowsPrompt: false)
    }

    func readForMigration(_ id: UUID, allowsPrompt: Bool) throws -> String {
        try read(id, allowsPrompt: allowsPrompt)
    }

    private func read(_ id: UUID, allowsPrompt: Bool) throws -> String {
        var attributes = query(id)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowsPrompt {
            attributes[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw VaultError.invalidSecret
        }
        return value
    }

    public func contains(_ id: UUID) throws -> Bool {
        var attributes = query(id)
        attributes[kSecReturnAttributes as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        attributes[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        return true
    }

    public func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }
}

public enum MigrationOutcome: Equatable, Sendable {
    case transferred, alreadyPresent
}

public struct CredentialMigration: Sendable {
    private let source: KeychainStore
    private let destination: KeychainStore

    public init(source: KeychainStore, destination: KeychainStore) {
        self.source = source
        self.destination = destination
    }

    public func transfer(_ id: UUID, allowsSystemPrompt: Bool) throws -> MigrationOutcome {
        guard source.service != destination.service || source.accessGroup != destination.accessGroup else {
            throw VaultError.protocolError
        }
        if try destination.contains(id) {
            // A readable destination takes precedence over the retained legacy copy.
            _ = try destination.read(id)
            return .alreadyPresent
        }
        let value = try source.readForMigration(id, allowsPrompt: allowsSystemPrompt)
        try destination.add(value, for: id)
        do {
            guard try destination.read(id) == value else { throw VaultError.protocolError }
        } catch {
            // The destination was created by this transaction. Keep the original intact.
            try destination.remove(id)
            throw error
        }
        return .transferred
    }
}

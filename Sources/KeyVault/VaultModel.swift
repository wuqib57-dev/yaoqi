import Foundation
import LocalAuthentication
import SwiftUI
import VaultCore

@MainActor
final class VaultModel: ObservableObject {
    @Published private(set) var state = VaultState()
    @Published private(set) var canWrite = false
    @Published var message: String?
    private let store: MetadataStore
    private let keychain: KeychainStore
    private let legacyMigration: LegacyVaultMigration?
    var isPreview: Bool { keychain.accessGroup == nil }
    var displayName: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "钥契" }
    var windowTitle: String { isPreview ? displayName + " · 预览" : displayName }
    @Published private(set) var calling: Credential.ID?
    @Published private(set) var legacyItems = Set<Credential.ID>()
    @Published private(set) var legacyDetectionFailed = false
    @Published private(set) var isMigratingLegacy = false
    private let broker = DemoBroker()

    convenience init() {
        let applicationKeychain = KeychainStore.application()
        let keychain = applicationKeychain.accessGroup == nil
            ? KeychainStore(service: "com.opc.keyvault.yaoqi-preview.v1") : applicationKeychain
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = keychain.accessGroup == nil ? "OPC Yaoqi Preview" : "OPC KeyVault Test"
        let oldStore = MetadataStore(directory: base.appending(path: "OPC KeyVault Test"))
        let migration = LegacyVaultMigration(directory: oldStore, source: KeychainStore(), destination: keychain)
        self.init(store: MetadataStore(directory: base.appending(path: directory)), keychain: keychain, legacyMigration: migration)
    }

    init(store: MetadataStore, keychain: KeychainStore, legacyMigration: LegacyVaultMigration? = nil) {
        self.store = store
        self.keychain = keychain
        self.legacyMigration = legacyMigration
        do {
            state = try store.load()
            canWrite = true
            refreshLegacyItems()
        } catch {
            message = "无法打开本机凭证目录。为保护已有数据，本次会话仅可查看。"
        }
    }

    var templates: [CredentialTemplate] { CredentialTemplate.builtIn + (state.customTemplates ?? []) }

    func addStructured(title: String, project: String, category: CredentialCategory, service: String,
                       templateName: String, inputs: [CredentialFieldInput], saveTemplateAs: String?) -> Credential? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let customName = saveTemplateAs?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canWrite, !title.isEmpty, !project.isEmpty, !service.isEmpty, (1...12).contains(inputs.count),
              customName.map({ !$0.isEmpty && $0.count <= 45 }) ?? true else {
            message = VaultError.invalidEntry.localizedDescription
            return nil
        }

        var stored: [UUID] = []
        do {
            let fields = try inputs.map { try $0.metadata() }
            guard Set(fields.map { $0.label.lowercased() }).count == fields.count else {
                message = "请为每个字段使用不同的名称。"
                return nil
            }
            if let customName, templates.contains(where: { $0.name.caseInsensitiveCompare(customName) == .orderedSame }) {
                message = "此名称已用于其他模板。"
                return nil
            }
            for input in inputs where input.type == .secret {
                try keychain.add(input.value, for: input.id)
                stored.append(input.id)
            }

            let entry = Credential(title: title, project: project, category: category, kind: .structured,
                                   service: service, templateName: customName ?? templateName, fields: fields)
            var updated = state
            updated.credentials.insert(entry, at: 0)
            if let customName {
                let template = CredentialTemplate(name: customName, fields: fields.map { TemplateField($0.label, $0.type) })
                updated.customTemplates = (updated.customTemplates ?? []) + [template]
            }
            try save(updated)
            return entry
        } catch {
            var cleaned = true
            for id in stored {
                do { try keychain.remove(id) } catch { cleaned = false }
            }
            message = cleaned ? error.localizedDescription : "保存失败，部分测试密钥未能从钥匙串清理。"
            return nil
        }
    }

    func saveConnection(_ connection: APIConnection, for entry: Credential) -> Bool {
        do {
            try connection.validate(for: entry)
            guard let index = state.credentials.firstIndex(where: { $0.id == entry.id }) else { return false }
            var updated = state
            updated.credentials[index].connection = connection
            let now = Date.now
            for index in updated.grants.indices where updated.grants[index].credentialID == entry.id &&
                updated.grants[index].status(at: now) == "有效" {
                updated.grants[index].revokedAt = now
            }
            try save(updated)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func readSecret(_ entry: Credential, field: UUID? = nil) async -> String? {
        let id = field ?? entry.id
        guard entry.secretIDs.contains(id) else { return nil }
        do {
            try await verifyOwner(reason: "查看\(displayName)中的凭证")
            return try keychain.read(id)
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func migrateLegacy(_ entryID: Credential.ID? = nil) async {
        guard let legacyMigration, !isMigratingLegacy, canWrite, calling == nil, !legacyItems.isEmpty else { return }
        isMigratingLegacy = true
        defer {
            refreshLegacyItems()
            isMigratingLegacy = false
        }
        var completed = 0
        do {
            try await verifyOwner(reason: "允许\(displayName)将旧版凭证迁移到当前版本")
            let original = try legacyMigration.directory.load()
            let pending = try legacyMigration.pending(in: state, from: original).filter { entryID == nil || $0.id == entryID }
            for entry in pending {
                try await Task.detached(priority: .userInitiated) {
                    try legacyMigration.copySecrets(for: entry, allowsSystemPrompt: true)
                }.value
                if legacyMigration.directory.directory != store.directory {
                    let current = try store.load()
                    try save(legacyMigration.merging(entry, from: original, into: current))
                }
                completed += 1
            }
            if completed > 0 { message = "已迁移 \(completed) 条凭证。旧库仍可在旧版中打开。" }
        } catch {
            message = "已迁移 \(completed) 条。剩余凭证可再次迁移。 " + error.localizedDescription
        }
    }

    private func verifyOwner(reason: String) async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw VaultError.verification
        }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
            throw VaultError.verification
        }
    }

    func refreshLegacyItems() {
        guard let legacyMigration else { return }
        do {
            let original = try legacyMigration.directory.load()
            legacyItems = Set(try legacyMigration.pending(in: state, from: original).map(\.id))
            legacyDetectionFailed = false
        } catch {
            legacyDetectionFailed = true
        }
    }

    func grantAccess(to entry: Credential, minutes: Int) {
        guard let entry = state.credentials.first(where: { $0.id == entry.id }),
              entry.category != .daily, entry.supportsDemo || entry.connection != nil,
              !legacyItems.contains(entry.id), [10, 30, 60].contains(minutes) else { return }
        let now = Date.now
        var updated = state
        for index in updated.grants.indices where updated.grants[index].credentialID == entry.id &&
            updated.grants[index].revokedAt == nil && updated.grants[index].expiresAt > now {
            updated.grants[index].revokedAt = now
        }
        updated.grants.insert(Grant(credentialID: entry.id, client: DemoService.client, operation: entry.connection?.operation ?? DemoService.operation,
                                    destination: entry.connection?.destination ?? entry.service, expiresAt: now.addingTimeInterval(Double(minutes * 60)),
                                    connectionID: entry.connection?.id), at: 0)
        change(updated)
    }

    func revoke(_ id: Grant.ID) {
        var updated = state
        guard let index = updated.grants.firstIndex(where: { $0.id == id }), updated.grants[index].revokedAt == nil else { return }
        updated.grants[index].revokedAt = .now
        change(updated)
    }

    func currentGrant(for entry: Credential, connection: APIConnection, at date: Date = .now) -> Grant? {
        guard state.credentials.first(where: { $0.id == entry.id })?.connection?.id == connection.id else { return nil }
        return state.grants.first {
            $0.credentialID == entry.id && $0.client == DemoService.client && $0.connectionID == connection.id &&
                $0.operation == connection.operation && $0.destination == connection.destination &&
                $0.revokedAt == nil && $0.expiresAt > date
        }
    }

    func call(_ entry: Credential, operation: String? = nil) {
        guard calling == nil, !isMigratingLegacy, !legacyItems.contains(entry.id) else { return }
        if let connection = entry.connection {
            let grantID = currentGrant(for: entry, connection: connection)?.id
            calling = entry.id
            Task {
                defer { calling = nil }
                do {
                    let reply = try await broker.runConfigured(credential: entry, connection: connection, keychain: keychain,
                                                               operation: operation ?? connection.operation,
                                                               authorize: { [self] in
                        guard let grantID else { return false }
                        return currentGrant(for: entry, connection: connection)?.id == grantID
                    })
                    try record(reply, for: entry)
                } catch {
                    message = VaultError.invalidResponse.localizedDescription
                }
            }
            return
        }
        do {
            let reply = try broker.run(credential: entry, grants: state.grants, keychain: keychain, operation: operation ?? DemoService.operation)
            try record(reply, for: entry)
        } catch {
            message = error.localizedDescription
        }
    }

    private func record(_ reply: AgentReply, for entry: Credential) throws {
        var updated = state
        updated.calls.insert(CallRecord(credentialID: entry.id, date: .now, allowed: reply.allowed, summary: reply.summary), at: 0)
        try save(updated)
    }

    private func save(_ updated: VaultState) throws {
        guard canWrite else { throw CocoaError(.fileWriteNoPermission) }
        try store.save(updated)
        state = updated
    }

    private func change(_ updated: VaultState) {
        do { try save(updated) }
        catch { message = error.localizedDescription }
    }
}

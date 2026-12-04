import Foundation
import VaultCore

struct LegacyVaultMigration: Sendable {
    let directory: MetadataStore
    let source: KeychainStore
    let destination: KeychainStore

    func pending(in current: VaultState, from original: VaultState) throws -> [Credential] {
        let currentIDs = Set(current.credentials.map(\.id))
        return try original.credentials.filter { entry in
            if !currentIDs.contains(entry.id) { return true }
            return try entry.secretIDs.contains { try !destination.contains($0) && source.contains($0) }
        }
    }

    func copySecrets(for entry: Credential, allowsSystemPrompt: Bool) throws {
        let transfer = CredentialMigration(source: source, destination: destination)
        for id in entry.secretIDs {
            _ = try transfer.transfer(id, allowsSystemPrompt: allowsSystemPrompt)
        }
    }

    // Keep the current copy of any existing record, including a grant that has since been revoked.
    func merging(_ entry: Credential, from original: VaultState, into current: VaultState) -> VaultState {
        var updated = current
        if !current.credentials.contains(where: { $0.id == entry.id }) {
            updated.credentials.append(entry)
        }
        let grantIDs = Set(current.grants.map(\.id))
        updated.grants += original.grants.filter { $0.credentialID == entry.id && !grantIDs.contains($0.id) }
        let callIDs = Set(current.calls.map(\.id))
        updated.calls += original.calls.filter { $0.credentialID == entry.id && !callIDs.contains($0.id) }
        updated.calls.sort { $0.date > $1.date }
        return updated
    }
}

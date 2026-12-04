import Foundation
import Security
import VaultCore

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--probe-file" {
    do {
        let readable = (try? FileHandle(forReadingFrom: URL(fileURLWithPath: arguments[2]))) != nil
        try Wire.write(readable, to: .standardOutput)
        exit(0)
    } catch {
        exit(3)
    }
}
if arguments.count == 5, arguments[1] == "--probe-keychain", let id = UUID(uuidString: arguments[4]) {
    do {
        _ = SecKeychainSetUserInteractionAllowed(false)
        let store = KeychainStore(service: arguments[2], accessGroup: arguments[3].isEmpty ? nil : arguments[3])
        let status: OSStatus
        do {
            _ = try store.read(id)
            status = errSecSuccess
        } catch VaultError.keychain(let code) {
            status = code
        }
        try Wire.write(status, to: .standardOutput)
        exit(0)
    } catch {
        exit(3)
    }
}

guard [3, 4].contains(arguments.count), let id = UUID(uuidString: arguments[1]) else { exit(2) }

do {
    try Wire.write(AgentRequest(credentialID: id, operation: arguments[2], videoID: arguments.count == 4 ? arguments[3] : nil), to: .standardOutput)
    let reply = try Wire.read(AgentReply.self, from: .standardInput, timeout: 24)
    try Wire.write(reply, to: .standardOutput)
} catch {
    exit(3)
}

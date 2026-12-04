import CryptoKit
import Foundation
import VaultCore

struct DemoBroker {
    private let testAgent: URL
    private let testService: URL
    private let diagnostics: Bool

    init(bundle: Bundle = .main, diagnostics: Bool = false) {
        let helpers = bundle.bundleURL.appending(path: "Contents/Helpers")
        testAgent = helpers.appending(path: "TestAgent")
        testService = helpers.appending(path: "TestService")
        self.diagnostics = diagnostics
    }

    func run(credential: Credential, grants: [Grant], keychain: KeychainStore, operation: String = DemoService.operation,
             videoID: String = DemoService.sampleVideo, date: Date = .now,
             validateReceipt: ((String) throws -> Void)? = nil) throws -> AgentReply {
        let agent = try launchAgent([credential.id.uuidString, operation, videoID])
        defer { agent.finish() }
        let request = try Wire.read(AgentRequest.self, from: agent.output)
        let reply = try authorize(request, credential: credential, grants: grants, keychain: keychain, date: date,
                                  validateReceipt: validateReceipt)
        try Wire.write(reply, to: agent.input)
        let observed = try Wire.read(AgentReply.self, from: agent.output)
        guard reply.allowed == observed.allowed, reply.summary == observed.summary else { throw VaultError.protocolError }
        return observed
    }

    private func authorize(_ request: AgentRequest, credential: Credential, grants: [Grant], keychain: KeychainStore,
                           date: Date, validateReceipt: ((String) throws -> Void)?) throws -> AgentReply {
        guard credential.supportsDemo, request.credentialID == credential.id, request.operation == DemoService.operation,
              let videoID = request.videoID, DemoService.validVideoID(videoID) else {
            return AgentReply(allowed: false, summary: "请求超出授权操作或目标。")
        }

        // The app launches the bundled client with private pipes. Its identity comes from
        // that launch, not from a name that a client can put in the request.
        let matchingGrants = grants.filter {
            $0.credentialID == credential.id && $0.client == DemoService.client &&
                $0.operation == request.operation && $0.destination == credential.service
        }
        guard matchingGrants.contains(where: { $0.revokedAt == nil && $0.expiresAt > date }) else {
            let reason = matchingGrants.first?.status(at: date) ?? "未授权"
            return AgentReply(allowed: false, summary: "授权状态为\(reason)。")
        }

        let key = try keychain.read(credential.id)
        guard !key.isEmpty, key.utf8.count <= 256, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw VaultError.invalidSecret
        }
        let service = try Child(testService)
        defer { service.finish() }
        try Wire.write(ServiceRequest(key: key, videoID: videoID), to: service.input)
        let result = try Wire.read(ServiceReply.self, from: service.output)
        let keyDigest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        guard result.videoID == videoID, result.status == "已完成", result.receivedKeyDigest == keyDigest else {
            throw VaultError.protocolError
        }
        try validateReceipt?(result.receivedKeyDigest)
        return AgentReply(allowed: true, summary: "视频 \(videoID) 已完成。")
    }

    @MainActor
    func runConfigured(credential: Credential, connection: APIConnection, keychain: KeychainStore,
                       operation: String, authorize: () -> Bool,
                       send: ConfiguredAPI.Transport = LocalAPITransport.send) async throws -> AgentReply {
        let agent = try launchAgent([credential.id.uuidString, operation])
        defer { agent.finish() }
        let request = try Wire.read(AgentRequest.self, from: agent.output)
        guard request.credentialID == credential.id else { throw VaultError.protocolError }
        let reply = try await ConfiguredAPI.run(connection, credential: credential, keychain: keychain,
                                                operation: request.operation, authorize: authorize, send: send)
        try Wire.write(reply, to: agent.input)
        let observed = try Wire.read(AgentReply.self, from: agent.output)
        guard reply.allowed == observed.allowed, reply.summary == observed.summary else { throw VaultError.protocolError }
        return observed
    }

    func keychainProbeStatus(id: UUID, keychain: KeychainStore) throws -> Int32 {
        let agent = try launchAgent(["--probe-keychain", keychain.service, keychain.accessGroup ?? "", id.uuidString])
        defer { agent.finish() }
        return try Wire.read(Int32.self, from: agent.output)
    }

    func canReadFile(_ file: URL) throws -> Bool {
        let agent = try launchAgent(["--probe-file", file.path])
        defer { agent.finish() }
        return try Wire.read(Bool.self, from: agent.output)
    }

    private func launchAgent(_ arguments: [String]) throws -> Child {
        // Local validation only. The allowlist gives the fixed executable its
        // system libraries and standard pipes, with no host vault or network access.
        let dyldRules = FileManager.default.fileExists(atPath: "/System/Library/Sandbox/Profiles/dyld-support.sb")
            ? #"(import "dyld-support.sb")"# : ""
        let profile = """
        (version 1)
        (deny default)
        \(dyldRules)
        (allow process-exec (literal (param "TEST_AGENT")))
        (allow process-info* (target self))
        (allow sysctl-read)
        (allow file-read*
            (literal (param "TEST_AGENT"))
            (literal "/dev/null")
            (subpath "/System/Library")
            (subpath "/System/Cryptexes")
            (subpath "/System/Volumes/Preboot/Cryptexes")
            (subpath "/usr/lib")
            (subpath "/Library/Apple/System/Library")
            (subpath "/private/preboot/Cryptexes"))
        """
        let binary = testAgent.resolvingSymlinksInPath().path
        return try Child(URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
                         arguments: ["-D", "TEST_AGENT=" + binary, "-p", profile, binary] + arguments,
                         diagnostics: diagnostics)
    }
}

private final class Child {
    let process = Process()
    let input: FileHandle
    let output: FileHandle

    init(_ executable: URL, arguments: [String] = [], diagnostics: Bool = false) throws {
        let request = Pipe()
        let response = Pipe()
        input = request.fileHandleForWriting
        output = response.fileHandleForReading

        process.executableURL = executable
        process.arguments = arguments
        process.environment = [:]
        process.standardInput = request
        process.standardOutput = response
        process.standardError = diagnostics ? FileHandle.standardError : FileHandle.nullDevice
        try process.run()
        // The parent never uses the ends inherited by the child.
        try request.fileHandleForReading.close()
        try response.fileHandleForWriting.close()
    }

    func finish() {
        try? input.close()
        try? output.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}

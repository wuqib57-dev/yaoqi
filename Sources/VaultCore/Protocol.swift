import Darwin
import Foundation

public struct AgentRequest: Codable {
    public let credentialID: UUID
    public let operation: String
    public let videoID: String?

    public init(credentialID: UUID, operation: String, videoID: String? = nil) {
        self.credentialID = credentialID
        self.operation = operation
        self.videoID = videoID
    }
}

public struct AgentReply: Codable, Sendable {
    public let allowed: Bool
    public let summary: String
    public init(allowed: Bool, summary: String) {
        self.allowed = allowed
        self.summary = summary
    }
}

public struct ServiceRequest: Codable {
    public let destination: String
    public let path: String
    public let authorization: String
    public let videoID: String

    private enum CodingKeys: String, CodingKey { case destination, path, authorization, videoID }

    public init(key: String, videoID: String) {
        destination = DemoService.host
        path = DemoService.path
        authorization = "Bearer " + key
        self.videoID = videoID
    }
}

public struct ServiceReply: Codable {
    public let videoID: String
    public let status: String
    public let receivedKeyDigest: String
    public init(videoID: String, status: String, receivedKeyDigest: String) {
        self.videoID = videoID
        self.status = status
        self.receivedKeyDigest = receivedKeyDigest
    }
}

public enum Wire {
    public static func read<T: Decodable>(_ type: T.Type, from handle: FileHandle, timeout: TimeInterval = 4) throws -> T {
        var frame = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            let milliseconds = Int32(max(0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, milliseconds) > 0,
                  let byte = try handle.read(upToCount: 1), !byte.isEmpty else { throw VaultError.protocolError }
            if byte.first == 10 { break }
            guard frame.count < 8192 else { throw VaultError.protocolError }
            frame.append(byte)
        }
        guard !frame.isEmpty else { throw VaultError.protocolError }
        return try JSONDecoder().decode(type, from: frame)
    }

    public static func write<T: Encodable>(_ value: T, to handle: FileHandle) throws {
        var frame = try JSONEncoder().encode(value)
        guard frame.count <= 8192 else { throw VaultError.protocolError }
        frame.append(10)
        try handle.write(contentsOf: frame)
    }
}

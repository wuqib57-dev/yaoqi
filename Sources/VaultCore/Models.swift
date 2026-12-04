import Foundation

public enum CredentialKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case login = "网站登录"
    case apiKey = "API Key"
    case structured = "通用凭证"
    public var id: Self { self }
    public var secretLabel: String { self == .login ? "密码" : "API Key" }
}

public enum CredentialCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily = "日常"
    case api = "API"
    case agent = "Agent"
    public var id: Self { self }
}

public struct Credential: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let project: String
    public let category: CredentialCategory
    public let kind: CredentialKind
    public let service: String
    public let account: String
    public let templateName: String?
    public let fields: [CredentialField]?
    public var connection: APIConnection?

    public init(id: UUID = UUID(), title: String, project: String, category: CredentialCategory, kind: CredentialKind, service: String, account: String = "", templateName: String? = nil, fields: [CredentialField]? = nil) {
        self.id = id
        self.title = title
        self.project = project
        self.category = category
        self.kind = kind
        self.service = service
        self.account = account
        self.templateName = templateName
        self.fields = fields
    }

    public var displayKind: String { templateName ?? kind.rawValue }
    public var secretIDs: [UUID] { fields?.filter { $0.type == .secret }.map(\.id) ?? [id] }
    public var supportsDemo: Bool { kind == .apiKey && service == DemoService.host }
}

public enum DemoService {
    public static let host = "video.example.test"
    public static let operation = "video.status"
    public static let operationLabel = "查询视频状态"
    public static let path = "/v1/videos/status"
    public static let client = "内置测试客户端"
    public static let sampleVideo = "demo-042"

    public static func validVideoID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 50 &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
}

public struct Grant: Codable, Identifiable {
    public var id = UUID()
    public let credentialID: UUID
    public let client: String
    public let operation: String
    public let destination: String
    public let expiresAt: Date
    public let connectionID: UUID?
    public var revokedAt: Date?

    public init(credentialID: UUID, client: String, operation: String, destination: String, expiresAt: Date, connectionID: UUID? = nil) {
        self.credentialID = credentialID
        self.client = client
        self.operation = operation
        self.destination = destination
        self.expiresAt = expiresAt
        self.connectionID = connectionID
    }

    public func status(at date: Date = .now) -> String {
        if revokedAt != nil { return "已撤销" }
        return expiresAt > date ? "有效" : "已到期"
    }
}

public struct CallRecord: Codable, Identifiable {
    public var id = UUID()
    public let credentialID: UUID
    public let date: Date
    public let allowed: Bool
    public let summary: String
    public init(credentialID: UUID, date: Date, allowed: Bool, summary: String) {
        self.credentialID = credentialID
        self.date = date
        self.allowed = allowed
        self.summary = summary
    }
}

public struct VaultState: Codable {
    public var credentials: [Credential] = []
    public var grants: [Grant] = []
    public var calls: [CallRecord] = []
    public var customTemplates: [CredentialTemplate]?
    public init() {}
}

public enum VaultError: LocalizedError {
    case invalidEntry, unavailable, protocolError, keychain(Int32), invalidSecret, verification, invalidConnection, invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEntry: "请填写名称、项目、关联服务及对应的测试凭证。"
        case .unavailable: "此条目尚未接入本机测试服务。"
        case .protocolError: "测试组件未能完成请求。"
        case .keychain(let code): "macOS 钥匙串操作失败（\(code)）。"
        case .invalidSecret: "测试 Key 需要为 1–256 个可打印 ASCII 字符，带空格的值无法用于此操作。"
        case .verification: "未完成系统身份验证。"
        case .invalidConnection: "请检查 HTTPS 地址、操作名称和凭证字段映射。"
        case .invalidResponse: "服务未返回指定的业务字段，或响应无法安全返回。"
        }
    }
}

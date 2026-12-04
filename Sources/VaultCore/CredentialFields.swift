import Foundation

public enum CredentialFieldType: String, CaseIterable, Codable, Identifiable, Sendable {
    case text = "文字"
    case secret = "密钥"
    case date = "日期"
    case fileReference = "文件引用"
    public var id: Self { self }
}

public struct TemplateField: Codable, Equatable, Sendable {
    public let label: String
    public let type: CredentialFieldType
    public init(_ label: String, _ type: CredentialFieldType) {
        self.label = label
        self.type = type
    }
}

public struct CredentialTemplate: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let fields: [TemplateField]

    public init(id: String = UUID().uuidString, name: String, fields: [TemplateField]) {
        self.id = id
        self.name = name
        self.fields = fields
    }

    public static let builtIn = [
        Self(id: "login", name: "账号与密码", fields: [.init("账号", .text), .init("密码", .secret)]),
        Self(id: "single", name: "单值密钥", fields: [.init("密钥", .secret)]),
        Self(id: "pair", name: "应用标识与密钥", fields: [.init("应用标识", .text), .init("密钥", .secret)]),
        Self(id: "custom", name: "自定义凭证", fields: [.init("密钥", .secret)])
    ]
}

public struct CredentialField: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let label: String
    public let type: CredentialFieldType
    public let value: String?

    public init(id: UUID = UUID(), label: String, type: CredentialFieldType, value: String?) {
        self.id = id
        self.label = label
        self.type = type
        self.value = type == .secret ? nil : value
    }
}

public struct CredentialFieldInput: Identifiable, Sendable {
    public let id: UUID
    public var label: String
    public var type: CredentialFieldType
    public var value: String

    public init(id: UUID = UUID(), label: String = "", type: CredentialFieldType = .text, value: String = "") {
        self.id = id
        self.label = label
        self.type = type
        self.value = value
    }

    public func metadata() throws -> CredentialField {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty, trimmedLabel.count <= 40, !trimmedValue.isEmpty, value.utf8.count <= 16_384 else {
            throw VaultError.invalidEntry
        }
        switch type {
        case .date:
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            let date = formatter.date(from: trimmedValue)
            guard date.map({ formatter.string(from: $0) }) == trimmedValue else { throw VaultError.invalidEntry }
        case .fileReference:
            guard trimmedValue.hasPrefix("/") else { throw VaultError.invalidEntry }
        default:
            break
        }
        return CredentialField(id: id, label: trimmedLabel, type: type, value: trimmedValue)
    }
}

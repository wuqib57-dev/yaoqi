import Foundation

public enum APIAuthentication: Codable, Equatable, Sendable {
    case header(secret: UUID, name: String, prefix: String)
    case clientCredentials(clientID: UUID, secret: UUID, exchange: TokenExchange)
}

public struct TokenExchange: Codable, Equatable, Sendable {
    public enum Encoding: String, CaseIterable, Codable, Identifiable, Sendable {
        case form = "表单"
        case json = "JSON"
        public var id: Self { self }
    }

    public let url: URL
    public let encoding: Encoding
    public let identifierParameter: String
    public let secretParameter: String
    public let tokenField: String
    public let includeGrantType: Bool

    public init(url: URL, encoding: Encoding = .form, identifierParameter: String = "client_id",
                secretParameter: String = "client_secret", tokenField: String = "access_token", includeGrantType: Bool = true) {
        self.url = url
        self.encoding = encoding
        self.identifierParameter = identifierParameter
        self.secretParameter = secretParameter
        self.tokenField = tokenField
        self.includeGrantType = includeGrantType
    }

    fileprivate var hasValidMapping: Bool {
        func validName(_ name: String) -> Bool {
            !name.isEmpty && name.utf8.count <= 64 && name.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }
        return [identifierParameter, secretParameter, tokenField].allSatisfy(validName) &&
            identifierParameter != secretParameter && ![identifierParameter, secretParameter].contains("grant_type")
    }
}

public struct APIConnection: Codable, Equatable, Sendable {
    public var id = UUID()
    public let operation: String
    public let endpoint: URL
    public let resultField: String
    public let authentication: APIAuthentication

    public init(operation: String, endpoint: URL, resultField: String, authentication: APIAuthentication) {
        self.operation = operation
        self.endpoint = endpoint
        self.resultField = resultField
        self.authentication = authentication
    }

    public var destination: String { endpoint.host ?? "" }
    public var tokenEndpoint: URL? {
        if case .clientCredentials(_, _, let exchange) = authentication { return exchange.url }
        return nil
    }

    public func validate(for credential: Credential) throws {
        let fields = credential.fields ?? []
        guard Self.https(endpoint), !operation.isEmpty, operation.count <= 60, !resultField.isEmpty,
              resultField.count <= 80, resultField.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty })
        else { throw VaultError.invalidConnection }

        switch authentication {
        case .header(let secret, let name, let prefix):
            let reserved = ["host", "cookie", "connection", "content-length", "transfer-encoding", "proxy-authorization", "referer"]
            guard fields.contains(where: { $0.id == secret && $0.type == .secret }),
                  !name.isEmpty, name.utf8.count <= 64,
                  name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  !reserved.contains(name.lowercased()),
                  prefix.utf8.count <= 32, prefix.utf8.allSatisfy({ (32...126).contains($0) })
            else { throw VaultError.invalidConnection }
        case .clientCredentials(let clientID, let secret, let exchange):
            guard fields.contains(where: { $0.id == secret && $0.type == .secret }),
                  fields.contains(where: { $0.id == clientID && $0.type == .text }),
                  Self.https(exchange.url), exchange.url.query == nil, exchange.hasValidMapping
            else { throw VaultError.invalidConnection }
        }
    }

    private static func https(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.contains(".") == true &&
            url.user == nil && url.password == nil && url.fragment == nil && (url.port == nil || url.port == 443)
    }
}

public enum ConfiguredAPI {
    public typealias Transport = @MainActor (URLRequest) async throws -> Data

    @MainActor
    public static func run(
        _ connection: APIConnection, credential: Credential, keychain: KeychainStore,
        operation: String, authorize: () -> Bool, send: Transport
    ) async throws -> AgentReply {
        try connection.validate(for: credential)
        guard requestIsAllowed(operation, connection, authorize) else { return denied }

        var request = URLRequest(url: connection.endpoint, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let secret: String
        var sensitiveValues: [String]
        switch connection.authentication {
        case .header(let field, let name, let prefix):
            secret = try keychain.read(field)
            guard isHeaderValue(secret) else { throw VaultError.invalidSecret }
            sensitiveValues = [secret]
            request.setValue(prefix + secret, forHTTPHeaderField: name)
        case .clientCredentials(let idField, let secretField, let tokenExchange):
            secret = try keychain.read(secretField)
            guard let clientID = credential.fields?.first(where: { $0.id == idField })?.value else { throw VaultError.invalidConnection }
            var exchange = URLRequest(url: tokenExchange.url, timeoutInterval: 8)
            exchange.httpMethod = "POST"
            exchange.setValue("application/json", forHTTPHeaderField: "Accept")
            var parameters = [(tokenExchange.identifierParameter, clientID), (tokenExchange.secretParameter, secret)]
            if tokenExchange.includeGrantType { parameters.append(("grant_type", "client_credentials")) }
            switch tokenExchange.encoding {
            case .json:
                exchange.setValue("application/json", forHTTPHeaderField: "Content-Type")
                exchange.httpBody = try JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: parameters))
            case .form:
                exchange.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                exchange.httpBody = formBody(parameters)
            }
            guard requestIsAllowed(operation, connection, authorize) else { return denied }
            let tokenData = try await send(exchange)
            guard let tokenPayload = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
                  let token = tokenPayload[tokenExchange.tokenField] as? String, isHeaderValue(token)
            else { throw VaultError.invalidResponse }
            sensitiveValues = [secret, token]
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }

        guard requestIsAllowed(operation, connection, authorize) else { return denied }
        let data = try await send(request)
        guard requestIsAllowed(operation, connection, authorize) else { return denied }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw VaultError.invalidResponse }

        let value: String
        let result = connection.resultField.split(separator: ".").reduce(payload as Any?) { element, key in
            (element as? [String: Any])?[String(key)]
        }
        switch result {
        case let item as String: value = item
        case let item as NSNumber: value = item.stringValue
        default: throw VaultError.invalidResponse
        }
        guard !value.isEmpty, value.count <= 160,
              !sensitiveValues.contains(where: { appearsInResult($0, result: value) })
        else { throw VaultError.invalidResponse }
        return AgentReply(allowed: true, summary: value)
    }

    private static func requestIsAllowed(_ requested: String, _ connection: APIConnection, _ authorize: () -> Bool) -> Bool {
        requested == connection.operation && authorize()
    }

    private static let denied = AgentReply(allowed: false, summary: "请求未获授权，或授权已到期或撤销。")

    private static func isHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 16_384 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func formBody(_ fields: [(String, String)]) -> Data {
        Data(fields.map { key, value in key + "=" + formEncode(value) }.joined(separator: "&").utf8)
    }

    private static func formEncode(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }

    private static func appearsInResult(_ value: String, result: String) -> Bool {
        let base64 = Data(value.utf8).base64EncodedString()
        return result.contains(value) || result.contains(formEncode(value)) || result.contains(base64)
    }
}

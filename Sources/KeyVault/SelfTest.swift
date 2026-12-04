import CryptoKit
import Foundation
import Security
import VaultCore

private struct CheckError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum SelfTest {
    @MainActor
    static func run(_ stage: String, directory: URL) throws {
        let store = MetadataStore(directory: directory)
        let namespace = "com.opc.keyvault.self-test." + directory.lastPathComponent
        let keychain = KeychainStore(service: namespace, accessGroup: KeychainStore.application().accessGroup)
        let legacy = KeychainStore(service: namespace + ".legacy")
        let converted = KeychainStore(service: namespace + ".converted", accessGroup: keychain.accessGroup)
        switch stage {
        case "migration-preview":
            try migrationPreview(directory: directory, legacy: legacy, destination: converted)
        case "migration":
            let states = [UUID(), UUID()]
            defer {
                for id in states {
                    try? keychain.remove(id)
                    try? legacy.remove(id)
                }
            }
            let loginID = states[0]
            let apiID = states[1]
            try legacy.add(testValue(loginID), for: loginID)
            try legacy.add(testValue(apiID), for: apiID)
            let migration = CredentialMigration(source: legacy, destination: keychain)
            let transferred = try migration.transfer(loginID, allowsSystemPrompt: false)
            let copied = try keychain.read(loginID)
            let original = try legacy.read(loginID)
            try check(transferred == .transferred && copied == original, "原条目保留，新条目成功读回")
            let existing = try migration.transfer(loginID, allowsSystemPrompt: false)
            try check(existing == .alreadyPresent, "重复迁移已完成条目不会覆盖")
            let later = try migration.transfer(apiID, allowsSystemPrompt: false)
            try check(later == .transferred, "部分迁移后仍可继续")
            let originalGroup = keychain.accessGroup
            print(originalGroup == nil ? "INFO 使用合成登录钥匙串命名空间" : "INFO 使用正式钥匙串访问组")
        case "convert-legacy":
            let migration = CredentialMigration(source: KeychainStore(service: namespace), destination: converted)
            let entries = try store.load().credentials
            guard entries.count == 2 else { throw CheckError("旧版合成目录不完整") }
            for entry in entries {
                _ = try migration.transfer(entry.id, allowsSystemPrompt: true)
                let value = try converted.read(entry.id)
                try check(value == testValue(entry.id), "系统确认后转存旧版合成凭证")
            }
        case "verify-converted":
            let entries = try store.load().credentials
            guard entries.count == 2 else { throw CheckError("合成目录不完整") }
            for entry in entries {
                let value = try converted.read(entry.id)
                try check(value == testValue(entry.id), "重开后可读取已迁移的合成凭证")
            }
        case "cleanup-converted":
            for entry in try store.load().credentials { try converted.remove(entry.id) }
        case "prepare":
            let login = Credential(title: "测试登录", project: "个人", category: .daily, kind: .login, service: "login.example.test", account: "tester")
            let api = Credential(title: "测试视频 API", project: "工作", category: .api, kind: .apiKey, service: DemoService.host)
            var state = VaultState()
            state.credentials = [login, api]
            if keychain.accessGroup != nil {
                state.grants = [Grant(credentialID: api.id, client: DemoService.client, operation: DemoService.operation,
                                      destination: api.service, expiresAt: .now.addingTimeInterval(1800))]
                state.calls = [CallRecord(credentialID: api.id, date: .now, allowed: true, summary: "测试调用已完成。")]
            }
            try store.save(state)
            do {
                try keychain.add(testValue(login.id), for: login.id)
                try keychain.add(testValue(api.id), for: api.id)
            } catch {
                try? keychain.remove(login.id)
                try? keychain.remove(api.id)
                throw error
            }
            print("PASS 写入独立测试条目与系统钥匙串")
        case "verify":
            let interactionStatus = SecKeychainSetUserInteractionAllowed(false)
            guard interactionStatus == errSecSuccess else { throw VaultError.keychain(interactionStatus) }
            let state = try store.load()
            guard let login = state.credentials.first(where: { $0.kind == .login }),
                  let api = state.credentials.first(where: { $0.kind == .apiKey }) else {
                throw CheckError("重新加载时缺少测试条目")
            }

            let loginValue = try keychain.read(login.id)
            let apiValue = try keychain.read(api.id)
            try check(loginValue == testValue(login.id) && apiValue == testValue(api.id), "独立进程重新打开并读取两种测试凭证")
            let disk = try Data(contentsOf: directory.appending(path: "vault.json"))
            try check(disk.range(of: Data(loginValue.utf8)) == nil && disk.range(of: Data(apiValue.utf8)) == nil, "元数据不含测试凭证原值")

            let broker = DemoBroker(diagnostics: true)
            let date = Date.now
            var grant: Grant
            if keychain.accessGroup != nil {
                guard state.grants.count == 1, let savedGrant = state.grants.first,
                      savedGrant.credentialID == api.id, savedGrant.client == DemoService.client,
                      savedGrant.operation == DemoService.operation, savedGrant.destination == api.service,
                      savedGrant.status(at: date) == "有效", state.calls.count == 1,
                      state.calls.first?.credentialID == api.id else {
                    throw CheckError("重新加载时旧授权范围或使用记录不匹配")
                }
                grant = savedGrant
                print("PASS 继承原条目的授权范围和使用记录")
            } else {
                grant = Grant(credentialID: api.id, client: DemoService.client, operation: DemoService.operation,
                              destination: api.service, expiresAt: date.addingTimeInterval(600))
            }
            let digest = SHA256.hash(data: Data(apiValue.utf8)).map { String(format: "%02x", $0) }.joined()
            let metadataReadable = try broker.canReadFile(directory.appending(path: "vault.json"))
            try check(!metadataReadable, "独立测试客户端无法直接打开 App 元数据")
            let probeStatus = try broker.keychainProbeStatus(id: api.id, keychain: keychain)
            try check([errSecAuthFailed, errSecInteractionNotAllowed, errSecItemNotFound, errSecNoAccessForItem,
                       errSecNotAvailable, errSecParam, errSecMissingEntitlement].contains(probeStatus),
                      "独立测试客户端直接读取测试 Key 被钥匙串拒绝（\(probeStatus)）")

            let allowed = try broker.run(credential: api, grants: [grant], keychain: keychain, date: date) { receipt in
                guard receipt == digest else { throw CheckError("测试服务没有收到正确的 Key") }
            }
            try check(allowed.allowed && !allowed.summary.contains(apiValue) && !allowed.summary.contains(digest),
                      "授权后测试服务收到正确的 Key，客户端只收到业务结果")

            let unexpectedCall: (String) throws -> Void = { _ in throw CheckError("不应调用测试服务") }
            let wrongOperation = try broker.run(credential: api, grants: [grant], keychain: keychain, operation: "video.delete",
                                                date: date, validateReceipt: unexpectedCall)
            try check(!wrongOperation.allowed, "越权操作被拦截")
            let wrongClient = Grant(credentialID: api.id, client: "其他连接", operation: DemoService.operation,
                                    destination: api.service, expiresAt: grant.expiresAt)
            let other = try broker.run(credential: api, grants: [wrongClient], keychain: keychain, date: date,
                                       validateReceipt: unexpectedCall)
            try check(!other.allowed, "其他连接的授权无法使用")
            let expired = try broker.run(credential: api, grants: [grant], keychain: keychain, date: grant.expiresAt,
                                         validateReceipt: unexpectedCall)
            try check(!expired.allowed && expired.summary.contains("已到期"), "到期被拦截")
            grant.revokedAt = date
            let revoked = try broker.run(credential: api, grants: [grant], keychain: keychain, date: date,
                                         validateReceipt: unexpectedCall)
            try check(!revoked.allowed && revoked.summary.contains("已撤销"), "撤销后的下一次调用被拦截")
        case "cleanup":
            for entry in try store.load().credentials {
                try keychain.remove(entry.id)
            }
            print("PASS 清理本次测试创建的钥匙串条目")
        default:
            throw CheckError("未知的自检阶段")
        }
    }

    private static func testValue(_ id: UUID) -> String { "demo-" + id.uuidString }

    @MainActor
    private static func migrationPreview(directory: URL, legacy: KeychainStore, destination: KeychainStore) throws {
        let oldStore = MetadataStore(directory: directory.appending(path: "old"))
        let newStore = MetadataStore(directory: directory.appending(path: "preview"))
        let migration = LegacyVaultMigration(directory: oldStore, source: legacy, destination: destination)
        let login = Credential(title: "旧版账号", project: "日常项目", category: .daily, kind: .login, service: "login.example.test", account: "tester")
        let api = Credential(title: "旧版 API", project: "API 项目", category: .api, kind: .apiKey, service: DemoService.host)
        let current = Credential(title: "预览版条目", project: "预览", category: .daily, kind: .login, service: "preview.example.test")
        let grant = Grant(credentialID: api.id, client: DemoService.client, operation: DemoService.operation,
                          destination: api.service, expiresAt: .now.addingTimeInterval(1200))
        let call = CallRecord(credentialID: api.id, date: .now, allowed: true, summary: "合成调用记录")

        do {
            defer {
                for entry in [login, api] {
                    try? legacy.remove(entry.id)
                    try? destination.remove(entry.id)
                }
            }
            var sourceState = VaultState()
            sourceState.credentials = [login, api]
            sourceState.grants = [grant]
            sourceState.calls = [call]
            try oldStore.save(sourceState)
            let originalBytes = try Data(contentsOf: oldStore.directory.appending(path: "vault.json"))
            var destinationState = VaultState()
            destinationState.credentials = [current]
            try newStore.save(destinationState)
            try legacy.add(testValue(login.id), for: login.id)
            try legacy.add(testValue(api.id), for: api.id)

            let model = VaultModel(store: newStore, keychain: destination, legacyMigration: migration)
            try check(model.legacyItems == Set([login.id, api.id]) && model.state.credentials == [current],
                      "独立预览库启动时检测旧凭证且保留已有条目")

            try migration.copySecrets(for: login, allowsSystemPrompt: false)
            let interrupted = VaultModel(store: newStore, keychain: destination, legacyMigration: migration)
            try check(interrupted.legacyItems.contains(login.id), "写入钥匙串后中断仍会提示迁移")
            try migration.copySecrets(for: login, allowsSystemPrompt: false)
            try newStore.save(migration.merging(login, from: sourceState, into: newStore.load()))
            let resumed = VaultModel(store: newStore, keychain: destination, legacyMigration: migration)
            try check(resumed.legacyItems == Set([api.id]), "重开后只提示还未完成的条目")
            try migration.copySecrets(for: api, allowsSystemPrompt: false)
            try newStore.save(migration.merging(api, from: sourceState, into: newStore.load()))

            let finished = VaultModel(store: newStore, keychain: destination, legacyMigration: migration)
            try check(finished.legacyItems.isEmpty && finished.state.credentials == [current, login, api],
                      "重开后可在新版看到两条旧凭证和原项目")
            let savedGrant = finished.state.grants.first
            try check(savedGrant?.id == grant.id && savedGrant?.operation == grant.operation &&
                      savedGrant?.expiresAt == grant.expiresAt && finished.state.calls.first?.id == call.id,
                      "授权范围和使用记录随原条目保留")
            finished.revoke(grant.id)
            let merged = migration.merging(api, from: sourceState, into: finished.state)
            try check(merged.grants.count == 1 && merged.grants.first?.revokedAt != nil && merged.calls.count == 1,
                      "重复迁移不会产生重复记录或恢复已撤销授权")
            for entry in [login, api] {
                let oldValue = try legacy.read(entry.id)
                let newValue = try destination.read(entry.id)
                try check(oldValue == testValue(entry.id) && oldValue == newValue, "两套钥匙串均可读回该合成条目")
            }
            let oldBytes = try Data(contentsOf: oldStore.directory.appending(path: "vault.json"))
            try check(oldBytes == originalBytes, "旧元数据文件保持原样")
            for entry in [login, api] {
                try legacy.remove(entry.id)
                try destination.remove(entry.id)
            }
        }
        print("PASS 清理迁移测试创建的钥匙串条目")
    }

    @MainActor
    static func generic(directory: URL) async throws {
        let store = MetadataStore(directory: directory.appending(path: "generic"))
        let keychain = KeychainStore(service: "com.opc.keyvault.self-test.generic." + UUID().uuidString,
                                     accessGroup: KeychainStore.application().accessGroup)
        let model = VaultModel(store: store, keychain: keychain)
        let broker = DemoBroker(diagnostics: true)
        var savedSecretIDs: [UUID] = []
        defer {
            for id in savedSecretIDs { try? keychain.remove(id) }
        }
        let certificate = CredentialFieldInput(label: "证书内容", type: .secret, value: testValue(UUID()))
        let date = CredentialFieldInput(label: "到期时间", type: .date, value: "2036-12-01")
        let file = CredentialFieldInput(label: "本机文件", type: .fileReference, value: "/tmp/sample.pem")
        guard let certificateEntry = model.addStructured(title: "合成证书", project: "测试", category: .api, service: "cert.example.test",
                                                         templateName: "自定义凭证", inputs: [certificate, date, file],
                                                         saveTemplateAs: "开发者凭证") else {
            throw CheckError(model.message ?? "无法保存自定义凭证")
        }
        savedSecretIDs += certificateEntry.secretIDs
        let template = try store.load().customTemplates?.first
        let structure = try JSONEncoder().encode(template)
        let disk = try Data(contentsOf: store.directory.appending(path: "vault.json"))
        let certificateValue = try keychain.read(certificate.id)
        try check(template?.fields.map(\.type) == [.secret, .date, .fileReference] &&
                  structure.range(of: Data(date.value.utf8)) == nil && structure.range(of: Data(file.value.utf8)) == nil &&
                  disk.range(of: Data(certificate.value.utf8)) == nil && certificateValue == certificate.value,
                  "自定义证书字段可保存并重开，模板仅保存字段结构")

        let token = testValue(UUID())
        for encoding in TokenExchange.Encoding.allCases {
            let isJSON = encoding == .json
            let host = isJSON ? "service-b.example.test" : "service-a.example.test"
            let identifier = CredentialFieldInput(label: isJSON ? "App ID" : "Client ID", value: "id-" + UUID().uuidString)
            let secret = CredentialFieldInput(label: isJSON ? "App Secret" : "Client Secret", type: .secret, value: testValue(UUID()))
            guard let entry = model.addStructured(title: host, project: "测试", category: .api, service: host,
                                                  templateName: "应用标识与密钥", inputs: [identifier, secret],
                                                  saveTemplateAs: nil) else {
                throw CheckError(model.message ?? "无法保存组合凭证")
            }
            savedSecretIDs += entry.secretIDs
            let baseURL = URL(string: "https://" + host)!
            let exchange = TokenExchange(url: baseURL.appending(path: "token"), encoding: encoding,
                                         identifierParameter: isJSON ? "app_id" : "client_id",
                                         secretParameter: isJSON ? "app_secret" : "client_secret",
                                         tokenField: isJSON ? "tenant_access_token" : "access_token", includeGrantType: !isJSON)
            let connection = APIConnection(operation: "查询状态", endpoint: baseURL.appending(path: "status"), resultField: "data.state",
                                           authentication: .clientCredentials(clientID: identifier.id, secret: secret.id, exchange: exchange))
            try check(model.saveConnection(connection, for: entry), "保存服务配置 " + host)
            let reopened = VaultModel(store: store, keychain: keychain)
            guard let saved = reopened.state.credentials.first(where: { $0.id == entry.id }), saved.connection == connection else {
                throw CheckError("重开后调用方式未恢复")
            }
            reopened.grantAccess(to: saved, minutes: 10)
            guard let grant = reopened.currentGrant(for: saved, connection: connection) else { throw CheckError("授权未保存") }
            func authorized() -> Bool {
                reopened.currentGrant(for: saved, connection: connection)?.id == grant.id
            }

            var requests = 0
            var responseValue = "正常"
            var revokeOnExchange = false
            let send: ConfiguredAPI.Transport = { request in
                requests += 1
                if request.httpMethod == "POST" {
                    guard request.url == exchange.url, let body = request.httpBody else { throw CheckError("令牌请求地址错误") }
                    if isJSON {
                        let data = try JSONDecoder().decode([String: String].self, from: body)
                        guard request.value(forHTTPHeaderField: "Content-Type") == "application/json",
                              data == ["app_id": identifier.value, "app_secret": secret.value] else {
                            throw CheckError("JSON 请求字段映射不匹配")
                        }
                    } else {
                        let data = Set(String(decoding: body, as: UTF8.self).split(separator: "&").map(String.init))
                        guard request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
                              data == ["grant_type=client_credentials", "client_id=" + identifier.value, "client_secret=" + secret.value] else {
                            throw CheckError("表单请求字段映射不匹配")
                        }
                    }
                    if revokeOnExchange { reopened.revoke(grant.id) }
                    return try JSONEncoder().encode([exchange.tokenField: token])
                }
                guard request.url == connection.endpoint, request.httpMethod == "GET",
                      request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else {
                    throw CheckError("查询请求地址或授权头错误")
                }
                return try JSONEncoder().encode(["data": ["state": responseValue, "excluded": secret.value]])
            }

            let probe = try broker.keychainProbeStatus(id: secret.id, keychain: keychain)
            try check(probe != errSecSuccess, "独立测试客户端无法直接读取组合凭证密钥")
            let result = try await broker.runConfigured(credential: saved, connection: connection, keychain: keychain,
                                                        operation: connection.operation, authorize: authorized, send: send)
            try check(result.allowed && result.summary == "正常" && requests == 2,
                      "应用完成令牌交换与查询，客户端只收到选定字段 " + host)
            let wrong = try await broker.runConfigured(credential: saved, connection: connection, keychain: keychain,
                                                       operation: "不同操作", authorize: authorized, send: send)
            let expired = try await broker.runConfigured(credential: saved, connection: connection, keychain: keychain,
                                                         operation: connection.operation, authorize: {
                reopened.currentGrant(for: saved, connection: connection, at: grant.expiresAt) != nil
            }, send: send)
            try check(!wrong.allowed && !expired.allowed && requests == 2, "越权或到期时没有发出请求")

            for blockedValue in [secret.value, token] {
                responseValue = blockedValue
                do {
                    _ = try await broker.runConfigured(credential: saved, connection: connection, keychain: keychain,
                                                       operation: connection.operation, authorize: authorized, send: send)
                    throw CheckError("敏感字段通过了响应检查")
                } catch VaultError.invalidResponse {
                    print("PASS 拦截回显的密钥或临时令牌")
                }
            }
            revokeOnExchange = true
            let requestCount = requests
            let revoked = try await broker.runConfigured(credential: saved, connection: connection, keychain: keychain,
                                                         operation: connection.operation, authorize: authorized, send: send)
            try check(!revoked.allowed && requests == requestCount + 1, "取令牌期间撤权后未发出查询")
        }

        let connection = APIConnection(operation: "查询状态", endpoint: URL(string: "https://cert.example.test/status")!,
                                       resultField: "status", authentication: .header(secret: certificate.id, name: "X-API-Key", prefix: ""))
        let reopened = VaultModel(store: store, keychain: keychain)
        try check(reopened.saveConnection(connection, for: certificateEntry), "保存通用请求头认证")
        let headerResult = try await broker.runConfigured(credential: certificateEntry, connection: connection, keychain: keychain,
                                                          operation: connection.operation, authorize: { true }) { request in
            guard request.value(forHTTPHeaderField: "X-API-Key") == certificate.value else { throw CheckError("请求头密钥错误") }
            return try JSONEncoder().encode(["status": "正常"])
        }
        try check(headerResult.allowed && headerResult.summary == "正常", "通用请求头认证返回业务字段")
        for id in savedSecretIDs { try keychain.remove(id) }
        savedSecretIDs.removeAll()
        print("PASS 清理通用测试创建的钥匙串条目")
    }

    private static func check(_ success: Bool, _ message: String) throws {
        guard success else { throw CheckError(message) }
        print("PASS " + message)
    }
}

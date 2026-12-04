import SwiftUI
import VaultCore

struct NewCredentialSheet: View {
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var project = "个人"
    @State private var category: CredentialCategory = .daily
    @State private var templateID = "login"
    @State private var service = ""
    @State private var fields = CredentialTemplate.builtIn[0].fields.map { CredentialFieldInput(label: $0.label, type: $0.type) }
    @State private var saveAsTemplate = false
    @State private var newTemplateName = ""
    let example: CredentialKind?
    let onSave: (Credential) -> Void

    private var templateName: String {
        model.templates.first(where: { $0.id == templateID })?.name ?? "自定义凭证"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("新建凭证").font(.title2.bold())
            Text("模板提供字段，服务可自行填写。请使用测试值。")
                .font(.subheadline).foregroundStyle(.secondary)
            Form {
                TextField("条目名称", text: $title)
                TextField("项目", text: $project)
                Picker("类别", selection: $category) {
                    ForEach(CredentialCategory.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("录入模板", selection: Binding<String>(get: { templateID }, set: { id in selectTemplate(id) })) {
                    ForEach(model.templates) { Text($0.name).tag($0.id) }
                }
                TextField("关联服务", text: $service)
            }
            Divider()
            ScrollView {
                VStack(spacing: 11) {
                    ForEach($fields) { $field in
                        VStack(spacing: 7) {
                            HStack(spacing: 8) {
                                TextField("字段名称", text: $field.label)
                                Picker("字段类型", selection: $field.type) {
                                    ForEach(CredentialFieldType.allCases) { Text($0.rawValue).tag($0) }
                                }
                                .labelsHidden()
                                Button("移除字段", systemImage: "minus.circle") {
                                    fields.removeAll { $0.id == field.id }
                                }
                                .labelStyle(.iconOnly)
                                .disabled(fields.count == 1)
                            }
                            .onChange(of: field.type) { _, _ in field.value = "" }
                            if field.type == .secret {
                                SecureField(field.label.isEmpty ? "密钥" : field.label, text: $field.value)
                            } else {
                                TextField(placeholder(for: field.type), text: $field.value)
                            }
                        }
                    }
                    HStack {
                        Button("添加字段", systemImage: "plus") { fields.append(CredentialFieldInput()) }
                            .disabled(fields.count >= 12)
                        Spacer()
                    }
                }
                .padding(3)
            }
            .frame(minHeight: 94, idealHeight: max(94, min(CGFloat(fields.count) * 57 + 29, 205)), maxHeight: 205)
            Toggle("将字段结构保存为模板", isOn: $saveAsTemplate)
            if saveAsTemplate { TextField("模板名称", text: $newTemplateName) }

            HStack {
                Menu("填入示例") {
                    Button("日常密码") { fillExample(.login) }
                    Button("应用标识与密钥 · 示例 A") { fillCombination("a") }
                    Button("应用标识与密钥 · 示例 B") { fillCombination("b") }
                    Button("开发者凭证字段") { fillCertificate() }
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存条目") {
                    if let entry = model.addStructured(title: title, project: project, category: category,
                                                       service: service, templateName: templateName, inputs: fields,
                                                       saveTemplateAs: saveAsTemplate ? newTemplateName : nil) {
                        fields.removeAll()
                        onSave(entry)
                        dismiss()
                    }
                }
                .buttonStyle(VaultPrimaryStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(title.isEmpty || project.isEmpty || service.isEmpty || fields.isEmpty)
            }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.red) }
        }
        .padding(22)
        .frame(width: 530)
        .onAppear { if let example { fillExample(example) } }
    }

    private func selectTemplate(_ id: String) {
        guard let template = model.templates.first(where: { $0.id == id }) else { return }
        templateID = id
        fields = template.fields.map { CredentialFieldInput(label: $0.label, type: $0.type) }
    }

    private func fillExample(_ kind: CredentialKind) {
        if kind != .login { fillCombination("a"); return }
        selectTemplate("login")
        title = "示例网站登录"
        project = "个人"
        category = .daily
        service = "login.example.test"
        fields[0].value = "tester"
        fields[1].value = "demo-" + UUID().uuidString
    }

    private func fillCombination(_ suffix: String) {
        selectTemplate("pair")
        title = "测试服务 " + suffix.uppercased()
        project = "API 测试"
        category = .api
        service = "service-" + suffix + ".example.test"
        fields[0].label = suffix == "a" ? "App ID" : "Client ID"
        fields[0].value = "example-" + suffix
        fields[1].label = suffix == "a" ? "App Secret" : "Client Secret"
        fields[1].value = "demo-" + UUID().uuidString
    }

    private func fillCertificate() {
        templateID = "custom"
        title = "示例开发者凭证"
        project = "API 测试"
        category = .api
        service = "developer.example.test"
        fields = [
            CredentialFieldInput(label: "API Name", type: .text, value: "sample-id"),
            CredentialFieldInput(label: "到期时间", type: .date, value: "2030-12-31"),
            CredentialFieldInput(label: "证书内容", type: .secret, value: "demo-" + UUID().uuidString)
        ]
    }

    private func placeholder(for type: CredentialFieldType) -> String {
        switch type {
        case .date: "YYYY-MM-DD"
        case .fileReference: "文件的本机绝对路径"
        default: "字段内容"
        }
    }
}

struct ConnectionSheet: View {
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    let entry: Credential
    @State private var mode = Mode.header
    @State private var operation = ""
    @State private var endpoint = ""
    @State private var resultField = ""
    @State private var tokenEndpoint = ""
    @State private var exchangeEncoding = TokenExchange.Encoding.form
    @State private var identifierParameter = "client_id"
    @State private var secretParameter = "client_secret"
    @State private var tokenField = "access_token"
    @State private var includeGrantType = true
    @State private var headerName = "Authorization"
    @State private var prefix = "Bearer "
    @State private var clientID: UUID?
    @State private var secretID: UUID?
    @State private var error: String?

    private enum Mode: String, CaseIterable, Identifiable {
        case header = "请求头密钥"
        case token = "应用标识换令牌"
        var id: Self { self }
    }

    private var secrets: [CredentialField] { entry.fields?.filter { $0.type == .secret } ?? [] }
    private var identifiers: [CredentialField] { entry.fields?.filter { $0.type == .text } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("配置调用方式").font(.title2.bold())
            Text("配置一个固定 HTTPS 查询。授权时会显示目标和操作名称。")
                .font(.subheadline).foregroundStyle(.secondary)
            Form {
                TextField("操作名称", text: $operation)
                TextField("查询地址（GET）", text: $endpoint)
                TextField("返回的 JSON 字段，如 data.name", text: $resultField)
                Picker("认证方式", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("密钥字段", selection: $secretID) {
                    Text("选择密钥字段").tag(nil as UUID?)
                    ForEach(secrets) { Text($0.label).tag(Optional($0.id)) }
                }
                if mode == .header {
                    TextField("请求头名称", text: $headerName)
                    TextField("请求头值前缀，可留空", text: $prefix)
                } else {
                    Picker("应用标识字段", selection: $clientID) {
                        Text("选择文字字段").tag(nil as UUID?)
                        ForEach(identifiers) { Text($0.label).tag(Optional($0.id)) }
                    }
                    TextField("令牌端点（HTTPS）", text: $tokenEndpoint)
                    Picker("令牌请求格式", selection: $exchangeEncoding) {
                        ForEach(TokenExchange.Encoding.allCases) { Text($0.rawValue).tag($0) }
                    }
                    DisclosureGroup("令牌字段映射") {
                        TextField("标识参数名", text: $identifierParameter)
                        TextField("密钥参数名", text: $secretParameter)
                        TextField("响应令牌字段", text: $tokenField)
                        Toggle("发送 grant_type=client_credentials", isOn: $includeGrantType)
                    }
                }
            }

            if entry.connection != nil {
                Text("保存新的调用配置会撤销此条目的现有授权。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(VaultPalette.red) }
            HStack {
                if entry.service.hasSuffix(".example.test") {
                    Button("填入模拟查询") {
                        operation = "查询服务状态"
                        endpoint = "https://" + entry.service + "/status"
                        tokenEndpoint = "https://" + entry.service + "/token"
                        resultField = "status"
                    }
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存配置") { save() }
                    .buttonStyle(VaultPrimaryStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 515)
        .onAppear { load() }
    }

    private func load() {
        secretID = secrets.first?.id
        clientID = identifiers.first?.id
        guard let connection = entry.connection else {
            if clientID != nil { mode = .token }
            return
        }
        operation = connection.operation
        endpoint = connection.endpoint.absoluteString
        resultField = connection.resultField
        switch connection.authentication {
        case .header(let secret, let name, let valuePrefix):
            mode = .header
            secretID = secret
            headerName = name
            prefix = valuePrefix
        case .clientCredentials(let id, let secret, let exchange):
            mode = .token
            clientID = id
            secretID = secret
            tokenEndpoint = exchange.url.absoluteString
            exchangeEncoding = exchange.encoding
            identifierParameter = exchange.identifierParameter
            secretParameter = exchange.secretParameter
            tokenField = exchange.tokenField
            includeGrantType = exchange.includeGrantType
        }
    }

    private func save() {
        let clean = CharacterSet.whitespacesAndNewlines
        guard let endpointURL = URL(string: endpoint.trimmingCharacters(in: clean)), let secretID else {
            error = VaultError.invalidConnection.localizedDescription
            return
        }

        let authentication: APIAuthentication
        switch mode {
        case .header:
            authentication = .header(secret: secretID, name: headerName.trimmingCharacters(in: clean), prefix: prefix)
        case .token:
            guard let clientID, let tokenURL = URL(string: tokenEndpoint.trimmingCharacters(in: clean)) else {
                error = VaultError.invalidConnection.localizedDescription
                return
            }
            let exchange = TokenExchange(url: tokenURL, encoding: exchangeEncoding,
                                         identifierParameter: identifierParameter.trimmingCharacters(in: clean),
                                         secretParameter: secretParameter.trimmingCharacters(in: clean),
                                         tokenField: tokenField.trimmingCharacters(in: clean), includeGrantType: includeGrantType)
            authentication = .clientCredentials(clientID: clientID, secret: secretID, exchange: exchange)
        }

        let connection = APIConnection(operation: operation.trimmingCharacters(in: clean), endpoint: endpointURL,
                                       resultField: resultField.trimmingCharacters(in: clean), authentication: authentication)
        if model.saveConnection(connection, for: entry) {
            dismiss()
        } else {
            error = model.message
            model.message = nil
        }
    }
}

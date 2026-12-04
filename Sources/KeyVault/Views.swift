import AppKit
import SwiftUI
import VaultCore

struct VaultWindow: View {
    @ObservedObject var model: VaultModel
    @State private var destination = VaultDestination.all
    @State private var selection: UUID?
    @State private var search = ""
    @State private var newEntry: NewEntryRequest?
    @State private var confirmingMigration = false
    @FocusState private var searchFocused: Bool

    private var projects: [String] {
        Set(model.state.credentials.map(\.project)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var rows: [VaultRow] {
        let entries = model.state.credentials
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        switch destination {
        case .grants:
            return model.state.grants.compactMap { grant in
                entries.first(where: { $0.id == grant.credentialID }).map { .grant($0, grant) }
            }
        case .calls:
            return model.state.calls.compactMap { call in
                entries.first(where: { $0.id == call.credentialID }).map { .call($0, call) }
            }
        case .all, .project, .category:
            return entries.filter { entry in
                let inScope = switch destination {
                case .project(let project): project == entry.project
                case .category(let category): category == entry.category
                default: true
                }
                return inScope && (term.isEmpty || [entry.title, entry.project, entry.service, entry.account, entry.category.rawValue, entry.displayKind]
                    .contains { $0.localizedCaseInsensitiveContains(term) })
            }.map(VaultRow.credential)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            VaultRule()
            if !model.legacyItems.isEmpty || model.legacyDetectionFailed {
                migrationBanner
                VaultRule()
            }
            TimelineView(.everyMinute) { context in
                HStack(spacing: 0) {
                    sidebar(at: context.date)
                        .frame(width: 195)
                        .background(VaultPalette.sidebar)
                    verticalRule
                    list(at: context.date)
                        .frame(minWidth: 244, idealWidth: 301, maxWidth: 328)
                        .background(VaultPalette.tray)
                    verticalRule
                    details(at: context.date)
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        .background(VaultPalette.surface)
                }
            }
            VaultRule()
            statusBar
        }
        .background(VaultPalette.tray)
        .foregroundStyle(VaultPalette.ink)
        .tint(VaultPalette.action)
        .frame(minWidth: 880, minHeight: 565)
        .sheet(item: $newEntry) { request in
            NewCredentialSheet(model: model, example: request.example, onSave: openEntry)
        }
        .confirmationDialog("迁移旧版凭证", isPresented: $confirmingMigration, titleVisibility: .visible) {
            Button("验证并迁移") { Task { await model.migrateLegacy() } }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("macOS 可能逐条询问。请选择「允许」以完成本次迁移。旧条目会保留。")
        }
        .alert(model.displayName, isPresented: Binding(
            get: { model.message != nil && newEntry == nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button("好") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
        .onChange(of: rows.map(\.id), initial: true) { _, ids in
            if let selection, ids.contains(selection) { return }
            selection = ids.first
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 35, height: 35)
                    .accessibilityHidden(true)
                Text(model.windowTitle).font(.system(size: 16, weight: .semibold))
            }
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(VaultPalette.muted).accessibilityHidden(true)
                TextField("搜索凭证", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("搜索凭证")
                    .onChange(of: searchFocused) { _, focused in
                        if focused && destination.showsRecords { navigate(to: .all) }
                    }
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(VaultPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
                Button("⌘ K") { searchFocused = true }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(VaultPalette.muted)
                    .buttonStyle(.plain)
                    .keyboardShortcut("k", modifiers: .command)
                    .accessibilityLabel("聚焦搜索")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(width: 260, height: 35)
            .background(VaultPalette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(searchFocused ? VaultPalette.action : VaultPalette.line).allowsHitTesting(false) }
            Button("新建凭证", systemImage: "plus") { openCreate() }
                .buttonStyle(VaultPrimaryStyle(height: 35))
                .disabled(!model.canWrite)
        }
        .padding(.leading, 78)
        .padding(.trailing, 19)
        .frame(height: 58)
    }

    private var migrationBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.horizontal")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.legacyDetectionFailed ? "无法检查旧版凭证" : "发现 \(model.legacyItems.count) 条旧版凭证")
                    .font(.system(size: 13, weight: .semibold))
                Text(model.legacyDetectionFailed ? "旧库仍可用原版打开。" : "验证后可以直接迁移，旧库将保留。")
                    .font(.system(size: 12))
                    .foregroundStyle(VaultPalette.muted)
            }
            Spacer()
            if model.legacyDetectionFailed {
                Button("重新检查") { model.refreshLegacyItems() }
            } else {
                Button(model.isMigratingLegacy ? "正在迁移" : "迁移旧版凭证") { confirmingMigration = true }
                    .buttonStyle(VaultPrimaryStyle(height: 32))
                    .disabled(model.isMigratingLegacy || !model.canWrite || model.calling != nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(VaultPalette.surface)
    }

    private var statusBar: some View {
        HStack(spacing: 7) {
            Circle().fill(VaultPalette.green).frame(width: 7, height: 7).accessibilityHidden(true)
            Text("本机测试版")
            Spacer()
            Text("仅使用示例凭证")
        }
        .font(.system(size: 11))
        .foregroundStyle(VaultPalette.muted)
        .padding(.horizontal, 18)
        .frame(height: 33)
    }

    private var verticalRule: some View {
        Rectangle().fill(VaultPalette.line).frame(width: 1).accessibilityHidden(true)
    }

    private func sidebar(at date: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                navRow(.all, count: model.state.credentials.count)
                navGroup("项目") {
                    if projects.isEmpty {
                        Text("暂无项目").font(.system(size: 12)).foregroundStyle(VaultPalette.muted).padding(.horizontal, 8)
                    }
                    ForEach(projects, id: \.self) { project in
                        navRow(.project(project), count: model.state.credentials.filter { $0.project == project }.count)
                    }
                }
                navGroup("类别") {
                    ForEach(CredentialCategory.allCases) { category in
                        navRow(.category(category), count: model.state.credentials.filter { $0.category == category }.count)
                    }
                }
                navGroup("权限") {
                    navRow(.grants, count: model.state.grants.filter { $0.status(at: date) == "有效" }.count)
                    navRow(.calls, count: model.state.calls.count)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 20)
        }
        .accessibilityLabel("凭证导航")
    }

    private func navGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(VaultPalette.muted)
                .padding(.horizontal, 8)
                .padding(.bottom, 3)
            content()
        }
    }

    private func navRow(_ target: VaultDestination, count: Int) -> some View {
        let selected = destination == target
        return Button { navigate(to: target) } label: {
            HStack(spacing: 8) {
                Image(systemName: target.systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? VaultPalette.actionText : VaultPalette.muted)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(target.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 5)
                Text(count, format: .number)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(VaultPalette.muted)
                    .accessibilityLabel(target == .grants ? "\(count) 条有效授权" : "\(count) 项")
            }
            .foregroundStyle(selected ? VaultPalette.actionText : VaultPalette.ink)
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
        }
        .buttonStyle(VaultSelectionStyle(selected: selected, showOutline: false))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func list(at date: Date) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(!search.isEmpty && destination == .all ? "搜索结果" : destination.title)
                    .font(.system(size: 21, weight: .bold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Text("\(rows.count) \(destination.showsRecords ? "条记录" : "个条目")")
                    .font(.system(size: 11)).foregroundStyle(VaultPalette.muted)
            }
            .padding(.horizontal, 19)
            .padding(.top, 21)
            .padding(.bottom, 15)
            ScrollViewReader { reader in
                ScrollView {
                    if rows.isEmpty {
                        Text(emptyListMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(VaultPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 19)
                            .padding(.top, 8)
                    }
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { row in
                            listRow(row, date: date).id(row.id)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.bottom, 14)
                }
                .onChange(of: selection) { _, id in
                    if let id { reader.scrollTo(id) }
                }
                .onMoveCommand(perform: moveSelection)
            }
        }
    }

    private func listRow(_ row: VaultRow, date: Date) -> some View {
        let selected = row.id == selection
        return Button { selection = row.id } label: {
            HStack(spacing: 9) {
                CredentialTile(entry: row.entry)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(row.subtitle).font(.system(size: 11)).foregroundStyle(VaultPalette.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                row.badge(at: date, selected: selected)
            }
            .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
            .padding(8)
        }
        .buttonStyle(VaultSelectionStyle(selected: selected))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func details(at date: Date) -> some View {
        if let record = rows.first(where: { $0.id == selection }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch record {
                    case .credential(let entry):
                        EntryDetail(model: model, entry: entry, now: date, showGrants: openGrants)
                            .id(entry.id)
                    case .grant(let entry, let grant):
                        VaultDetailHeading(entry: entry, breadcrumb: "权限 / 授权记录") { openEntry(entry) }
                        GrantCard(model: model, entry: entry, grant: grant, now: date)
                    case .call(let entry, let call):
                        VaultDetailHeading(entry: entry, breadcrumb: "权限 / 使用记录") { openEntry(entry) }
                        VaultPanel {
                            VaultField(label: "时间", value: call.date.formatted(date: .abbreviated, time: .shortened))
                            VaultRule()
                            VaultField(label: "结果", value: call.allowed ? "通过" : "拦截")
                            VaultRule()
                            VaultField(label: "响应", value: call.summary)
                        }
                    }
                }
                .frame(maxWidth: 770, alignment: .leading)
                .padding(.horizontal, 27)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(selection)
        } else {
            VStack(alignment: .leading, spacing: 11) {
                Image(systemName: destination.systemImage)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(VaultPalette.actionText)
                    .frame(width: 48, height: 48)
                    .background(VaultPalette.selected, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                Text(model.state.credentials.isEmpty && destination == .all ? "添加第一条凭证" : destination.title)
                    .font(.system(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(emptyDetailMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(VaultPalette.muted)
                if model.state.credentials.isEmpty && destination == .all && search.isEmpty && model.canWrite {
                    Button("用示例开始") { openCreate(example: .login) }
                        .buttonStyle(VaultPrimaryStyle(height: 35))
                }
            }
            .padding(27)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var emptyListMessage: String {
        switch destination {
        case .grants: "暂无授权记录。"
        case .calls: "暂无使用记录。"
        default: search.isEmpty ? "这个列表还没有凭证。" : "没有匹配的凭证。"
        }
    }

    private var emptyDetailMessage: String {
        switch destination {
        case .grants: "在凭证详情配置调用方式后发起授权。"
        case .calls: "运行一次测试调用后，这里可以查看结果。"
        default: model.state.credentials.isEmpty ? "保存网站登录或 API Key，按项目和类别找回。" : "选择一个条目查看详情。"
        }
    }

    private func navigate(to target: VaultDestination, selected id: UUID? = nil) {
        if destination != target { search = "" }
        destination = target
        selection = id ?? rows.first?.id
    }

    private func openCreate(example: CredentialKind? = nil) {
        model.message = nil
        newEntry = NewEntryRequest(example: example)
    }

    private func openEntry(_ entry: Credential) {
        search = ""
        navigate(to: .all, selected: entry.id)
    }

    private func openGrants(_ entry: Credential) {
        navigate(to: .grants, selected: model.state.grants.first(where: { $0.credentialID == entry.id })?.id)
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        guard direction == .up || direction == .down, !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? 0
        let next = min(rows.count - 1, max(0, index + (direction == .up ? -1 : 1)))
        selection = rows[next].id
    }
}

private struct NewEntryRequest: Identifiable {
    let id = UUID()
    let example: CredentialKind?
}

private struct EntryDetail: View {
    @ObservedObject var model: VaultModel
    let entry: Credential
    let now: Date
    let showGrants: (Credential) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var revealed: String?
    @State private var hideTask: Task<Void, Never>?
    @State private var duration = 30
    @State private var approving = false
    @State private var configuring = false
    @State private var revealedField: UUID?

    private var grants: [Grant] { model.state.grants.filter { $0.credentialID == entry.id } }
    private var calls: [CallRecord] { model.state.calls.filter { $0.credentialID == entry.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VaultDetailHeading(entry: entry, breadcrumb: entry.project + " / " + entry.category.rawValue)
            VaultPanel {
                VaultField(label: "项目", value: entry.project)
                VaultRule()
                VaultField(label: "类别", value: entry.category.rawValue)
                VaultRule()
                VaultField(label: "凭证类型", value: entry.displayKind)
                VaultRule()
                VaultField(label: "关联服务", value: entry.service)
                if let fields = entry.fields {
                    ForEach(fields) { field in
                        VaultRule()
                        if field.type == .secret {
                            VaultField(label: field.label) { secretActions(field: field.id) }
                        } else {
                            VaultField(label: field.label, value: field.value ?? "")
                        }
                    }
                } else {
                    if entry.kind == .login {
                        VaultRule()
                        VaultField(label: "账号", value: entry.account)
                    }
                    VaultRule()
                    VaultField(label: entry.kind.secretLabel) { secretActions() }
                }
            }
            if model.legacyItems.contains(entry.id) {
                Text("这条凭证保存在旧版钥匙串中。迁移时，macOS 可能要求你允许读取一次。")
                    .font(.system(size: 13))
                    .foregroundStyle(VaultPalette.muted)
            }
            if !model.legacyItems.contains(entry.id) {
                if entry.supportsDemo || entry.connection != nil { authorization }
                if entry.fields?.contains(where: { $0.type == .secret }) == true, entry.category != .daily {
                    Button(entry.connection == nil ? "配置调用方式" : "编辑调用方式") { configuring = true }
                        .disabled(!model.canWrite)
                }
            }
        }
        .onChange(of: phase) { _, value in if value != .active { mask() } }
        .onDisappear { mask() }
        .sheet(isPresented: $approving) { authorizationSheet }
        .sheet(isPresented: $configuring) { ConnectionSheet(model: model, entry: entry) }
    }

    private func secretActions(field: UUID? = nil) -> some View {
        let visible = revealedField == (field ?? entry.id) ? revealed : nil
        return HStack {
            Text(visible ?? "••••••••••••").font(.system(size: 13, design: .monospaced)).lineLimit(1)
            Spacer(minLength: 6)
            if model.legacyItems.contains(entry.id) {
                Button(model.isMigratingLegacy ? "正在迁移" : "迁移旧版凭证") {
                    Task { await model.migrateLegacy(entry.id) }
                }
                .disabled(model.isMigratingLegacy || model.calling != nil || !model.canWrite)
                .controlSize(.small)
                .fixedSize()
            } else {
                Button(visible == nil ? "验证后查看" : "隐藏") {
                    if visible == nil { reveal(field: field) } else { mask() }
                }
                .controlSize(.small)
                .fixedSize()
            }
        }
    }

    private var authorization: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent 授权").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("授权给测试客户端", systemImage: "plus") { approving = true }
                    .buttonStyle(VaultPrimaryStyle())
                    .disabled(!model.canWrite)
            }
            if let grant = grants.first {
                GrantCard(model: model, entry: entry, grant: grant, now: now)
                if grants.count > 1 {
                    Button("查看全部授权") { showGrants(entry) }
                        .buttonStyle(.link)
                }
            } else {
                Text("暂无授权。可为测试客户端开放一个限时操作。")
                    .font(.system(size: 13))
                    .foregroundStyle(VaultPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(VaultPalette.tray, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(VaultPalette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            }
            if !calls.isEmpty {
                Text("最近调用").font(.system(size: 15, weight: .semibold)).padding(.top, 4).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(calls.prefix(2)) { call in
                        UsageRow(call: call)
                        VaultRule()
                    }
                }
            }
        }
    }

    private var authorizationSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("授权给测试客户端").font(.title2.bold())
            VaultPanel {
                VaultField(label: "凭证", value: entry.title)
                VaultRule()
                VaultField(label: "连接", value: DemoService.client)
                VaultRule()
                VaultField(label: "目标服务", value: entry.connection?.endpoint.absoluteString ?? entry.service)
                if let tokenEndpoint = entry.connection?.tokenEndpoint {
                    VaultRule()
                    VaultField(label: "令牌端点", value: tokenEndpoint.absoluteString)
                }
                VaultRule()
                VaultField(label: "允许操作", value: entry.connection?.operation ?? DemoService.operationLabel)
                VaultRule()
                VaultField(label: "有效期") {
                    Picker("有效期", selection: $duration) {
                        ForEach([10, 30, 60], id: \.self) { Text("\($0) 分钟").tag($0) }
                    }
                    .labelsHidden()
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { approving = false }.keyboardShortcut(.cancelAction)
                Button("确认授权") { model.grantAccess(to: entry, minutes: duration); approving = false }
                    .buttonStyle(VaultPrimaryStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 445)
    }

    private func reveal(field: UUID?) {
        Task { @MainActor in
            if let value = await model.readSecret(entry, field: field), phase == .active {
                mask()
                revealed = value
                revealedField = field ?? entry.id
                hideTask = Task {
                    try? await Task.sleep(for: .seconds(12))
                    if !Task.isCancelled { mask() }
                }
            }
        }
    }

    private func mask() {
        hideTask?.cancel()
        hideTask = nil
        revealed = nil
        revealedField = nil
    }
}

private struct KeyVaultApp: App {
    @StateObject private var model = VaultModel()

    var body: some Scene {
        WindowGroup(model.windowTitle) { VaultWindow(model: model) }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1100, height: 705)
    }
}

@main
enum EntryPoint {
    @MainActor
    static func main() async {
        let arguments = CommandLine.arguments
        if arguments.count == 4, arguments[1] == "--self-test" {
            do {
                let directory = URL(fileURLWithPath: arguments[3], isDirectory: true)
                if arguments[2] == "generic" {
                    try await SelfTest.generic(directory: directory)
                } else {
                    try SelfTest.run(arguments[2], directory: directory)
                }
            } catch {
                print("FAIL " + error.localizedDescription)
                exit(1)
            }
            return
        }
        KeyVaultApp.main()
    }
}

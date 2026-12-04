import SwiftUI
import VaultCore

enum VaultDestination: Hashable {
    case all, project(String), category(CredentialCategory), grants, calls

    var title: String {
        switch self {
        case .all: "全部条目"
        case .project(let project): project
        case .category(let category): category.rawValue
        case .grants: "授权记录"
        case .calls: "使用记录"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .project: "folder"
        case .category: "tag"
        case .grants: "key.horizontal"
        case .calls: "clock.arrow.circlepath"
        }
    }

    var showsRecords: Bool { self == .grants || self == .calls }
}

enum VaultRow: Identifiable {
    case credential(Credential)
    case grant(Credential, Grant)
    case call(Credential, CallRecord)

    var id: UUID {
        switch self {
        case .credential(let entry): entry.id
        case .grant(_, let grant): grant.id
        case .call(_, let record): record.id
        }
    }

    var entry: Credential {
        switch self {
        case .credential(let entry), .grant(let entry, _), .call(let entry, _): entry
        }
    }

    var subtitle: String {
        switch self {
        case .credential(let entry): entry.project + " · " + entry.displayKind
        case .grant(_, let grant): grant.client
        case .call(_, let record): record.date.formatted(date: .abbreviated, time: .shortened)
        }
    }

    func badge(at date: Date, selected: Bool) -> VaultBadge {
        switch self {
        case .credential(let entry):
            VaultBadge(title: entry.category.rawValue, tone: selected ? .selection : .neutral)
        case .grant(_, let grant):
            VaultBadge(title: grant.status(at: date), tone: grant.status(at: date) == "有效" ? .positive : .neutral)
        case .call(_, let record):
            VaultBadge(title: record.allowed ? "通过" : "拦截", tone: record.allowed ? .positive : .negative)
        }
    }
}

struct VaultDetailHeading: View {
    let entry: Credential
    let breadcrumb: String
    var openEntry: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(breadcrumb).font(.system(size: 12)).foregroundStyle(VaultPalette.muted)
                Spacer()
                if let openEntry { Button("打开凭证", action: openEntry).controlSize(.small) }
            }
            HStack(spacing: 13) {
                CredentialTile(entry: entry, size: 53)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(VaultPalette.ink)
                        .textSelection(.enabled)
                    Text(entry.service)
                        .font(.system(size: 12))
                        .foregroundStyle(VaultPalette.muted)
                }
            }
        }
    }
}

struct GrantCard: View {
    @ObservedObject var model: VaultModel
    let entry: Credential
    let grant: Grant
    let now: Date

    private var isCurrentGrant: Bool {
        model.state.grants.first(where: { $0.credentialID == entry.id })?.id == grant.id
    }

    var body: some View {
        let status = grant.status(at: now)
        VaultPanel {
            HStack {
                Label(grant.client, systemImage: "arrow.turn.down.right")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                VaultBadge(title: status, tone: status == "有效" ? .positive : .neutral)
            }
            .padding(12)
            .background(VaultPalette.tray)
            VaultRule()
            HStack(alignment: .top, spacing: 12) {
                fact("允许操作", grant.operation == DemoService.operation ? DemoService.operationLabel : grant.operation)
                fact("到期时间", grant.expiresAt.formatted(date: .abbreviated, time: .shortened))
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            fact("目标服务", grant.destination)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            if status == "有效" || isCurrentGrant {
                VaultRule()
                HStack {
                    Spacer()
                    if isCurrentGrant && grant.connectionID == entry.connection?.id && (entry.supportsDemo || entry.connection != nil) {
                        Menu {
                            Button("请求未授权操作") { model.call(entry, operation: grant.operation + " [未授权]") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .accessibilityLabel("其他测试")
                        }
                        .menuStyle(.borderlessButton)
                        .help("其他测试")
                        .fixedSize()
                        Button(model.calling == entry.id ? "正在调用" : (entry.connection == nil ? "运行测试调用" : "执行授权调用")) { model.call(entry) }
                            .disabled(model.calling != nil)
                    }
                    if status == "有效" {
                        Button("撤销授权", role: .destructive) { model.revoke(grant.id) }
                            .foregroundStyle(VaultPalette.red)
                    }
                }
                .controlSize(.small)
                .padding(9)
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(VaultPalette.muted)
            Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(VaultPalette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UsageRow: View {
    let call: CallRecord

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(call.summary).font(.system(size: 13, weight: .medium))
                Text(call.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11)).foregroundStyle(VaultPalette.muted)
            }
            Spacer()
            VaultBadge(title: call.allowed ? "通过" : "拦截", tone: call.allowed ? .positive : .negative)
        }
        .padding(.vertical, 9)
    }
}

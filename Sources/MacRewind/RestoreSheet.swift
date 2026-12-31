import SwiftUI
import DiffEngine
import RewindCore
import RestoreEngine

struct BackupList: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Backup.ID?
    @State private var preview: Backup?

    var body: some View {
        let active = session.backups.first { $0.id == selection } ?? session.backups.first
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("恢复备份").font(.title2.weight(.semibold))
                Spacer()
                Text("保留 30 天").foregroundStyle(.secondary)
            }
            if let active {
                Picker("选择备份", selection: Binding(get: { active.id }, set: { selection = $0 })) {
                    ForEach(session.backups) { backup in
                        Text(backup.date, format: .dateTime.year().month().day().hour().minute().second())
                            .tag(backup.id)
                    }
                }.labelsHidden()
                Text(active.service).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(proxyRows(active.before), id: \.0) { row in
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.0).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                                Text(row.1).textSelection(.enabled)
                                Spacer()
                            }.padding(.vertical, 8)
                            Divider().opacity(0.5)
                        }
                    }
                }
                if active.observed == nil {
                    Text("无法核验操作结果，仅可查看原配置。").foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView("暂无备份", systemImage: "clock.arrow.circlepath")
            }
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let active, active.observed != nil {
                    Button("预览回滚…") { preview = active }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 500, height: 440)
        .sheet(item: $preview) { RestoreSheet(session: session, source: .backup($0)) }
    }
}

private func proxyRows(_ proxy: Proxy) -> [(String, String)] {
    Array(Diff.fields(.proxy(proxy)).prefix(6))
}

struct RestoreSheet: View {
    enum Source: Identifiable {
        case snapshot(Item, at: Date)
        case beforeChange(Item, at: Date)
        case repair(Item)
        case backup(Backup)

        var id: String {
            switch self {
            case .snapshot(let item, _), .beforeChange(let item, _), .repair(let item): return item.id
            case .backup(let backup): return backup.id.uuidString
            }
        }
    }
    let session: Session
    let source: Source
    @Environment(\.dismiss) private var dismiss
    @State private var plan: Plan?
    @State private var checked: CheckedPlan?
    @State private var report: Report?
    @State private var fault: String?
    @State private var confirmation = false
    @State private var rollbackDate: Date?

    private var action: String {
        if rollbackDate != nil { return "回滚" }
        if case .repair = source { return "修复" }
        return "恢复"
    }

    private var destination: String {
        func stamp(_ date: Date) -> String {
            date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)
                .hour(.twoDigits(amPM: .omitted)).minute().second().locale(Locale(identifier: "zh_CN")))
        }
        if let rollbackDate { return "回到 \(stamp(rollbackDate)) 操作前的代理设置" }
        switch source {
        case let .snapshot(item, date): return "\(item.name) · 恢复到 \(stamp(date)) 的代理设置"
        case let .beforeChange(item, date): return "\(item.name) · 恢复变更前的代理设置（\(stamp(date)) 检测）"
        case let .repair(item):
            guard let plan else { return "\(item.name) · 关闭故障代理" }
            let protocols = [plan.expected.http != plan.target.http ? "HTTP" : nil,
                             plan.expected.https != plan.target.https ? "HTTPS" : nil]
            return "\(item.name) · 关闭 \(protocols.compactMap { $0 }.joined(separator: " / ")) 代理，保留地址和端口。流量可能改为直连。"
        case let .backup(backup): return "回到 \(stamp(backup.date)) 操作前的代理设置"
        }
    }
    private var resultTitle: String {
        switch report?.status {
        case .verified: return "已完成，回读与目标一致"
        case .partial: return "未能完整应用配置。请核对回读值，必要时回滚。"
        case .unchanged: return "写入未生效，回读仍是原配置。"
        case .unverified: return "无法核验结果。请对照恢复备份与系统设置手动检查。"
        case nil: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(action + (report == nil ? "代理设置" : "结果")).font(.title2.weight(.semibold))
                Spacer()
                if session.demo { Text("模拟操作").foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(destination).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                if let plan {
                    Text("服务 ID  \(plan.service)").font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }.textSelection(.enabled)
            if let plan {
                comparison(plan)
            }
            if let fault {
                Label(fault, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if let report {
                Label(resultTitle, systemImage: report.status == .verified ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .foregroundStyle(report.status == .verified ? Color.secondary : .orange)
            } else if checked != nil {
                Label("已核对当前配置，尚未写入", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let report, report.backup.observed != nil, fault == nil {
                    Button("预览回滚…") { prepare(.backup(report.backup)) }
                } else if plan != nil && fault == nil && report == nil {
                    if checked == nil {
                        Button("检查当前状态") { validate() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("继续" + action + "…") { confirmation = true }.buttonStyle(.borderedProminent)
                            .disabled(session.busy)
                    }
                }
            }
        }
        .padding(24).frame(width: 620)
            .onAppear { if plan == nil && fault == nil { prepare(source) } }
            .alert("确认" + action + "此网络服务的代理？", isPresented: $confirmation) {
                Button("取消", role: .cancel) {}
                Button(session.demo ? "确认模拟" + action : "确认" + action, role: .destructive) { execute() }
            } message: {
                Text(destination + "\n\n" + (session.demo ? "只会修改内存中的示例配置。" : "将保存本地备份并请求系统授权。此操作可能中断网络连接。"))
            }
    }

    private func comparison(_ plan: Plan) -> some View {
        let from = proxyRows(plan.expected)
        let to = proxyRows(plan.target)
        let now = report?.observed.map(proxyRows)
        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("配置项")
                    Text(report == nil ? "当前值" : "操作前")
                    Text("目标值")
                    if report != nil { Text("回读值") }
                }.font(.callout).foregroundStyle(.secondary)
                Divider()
                ForEach(from.indices, id: \.self) { index in
                    GridRow {
                        Text(from[index].0)
                        Text(from[index].1).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Text(to[index].1).fontWeight(from[index].1 == to[index].1 ? .regular : .medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if report != nil {
                            Text(now?[index].1 ?? "未取得")
                                .foregroundStyle(now?[index].1 == to[index].1 ? Color.primary : .orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if index != from.count - 1 { Divider().opacity(0.5) }
                }
            }.monospacedDigit().textSelection(.enabled)
        }.frame(height: 258)
    }

    private func prepare(_ source: Source) {
        guard let engine = session.engine else { fault = "恢复服务不可用"; return }
        fault = nil
        plan = nil
        report = nil
        checked = nil
        do {
            switch source {
            case .snapshot(let item, _), .beforeChange(let item, _), .repair(let item):
                guard case .proxy(let target) = item.value else { throw RestoreError.unsupported }
                let candidate = try engine.preview(service: item.key, target: target)
                if case .repair = source {
                    // 诊断后代理可能被其他程序改动，修复预览只能关闭故障协议。
                    let current = candidate.expected
                    for (before, after) in [(current.http, target.http), (current.https, target.https)] where before != after {
                        guard before.enabled, after == Endpoint(false, before.host, before.port) else {
                            throw RestoreError.conflict
                        }
                    }
                }
                plan = candidate
            case .backup(let backup):
                rollbackDate = backup.date
                plan = try engine.rollback(backup)
            }
        } catch { fault = reason(error) }
    }

    private func validate() {
        guard let engine = session.engine, let plan else { return }
        do { checked = try engine.check(plan) }
        catch { fault = reason(error) }
    }

    private func execute() {
        guard let engine = session.engine, let checked, !session.busy else { return }
        self.checked = nil
        defer { session.refresh() }
        do { report = try engine.execute(checked, confirmed: true) }
        catch { fault = reason(error) }
    }

    private func reason(_ error: Error) -> String {
        switch error as? RestoreError {
        case .noChange: return "当前配置已与目标一致。"
        case .unsupported: return "仅支持已启用服务上的非认证手动代理。未知、自动或不完整的配置只能查看。"
        case .conflict: return "状态已变化或配置正被占用，未执行写入。请重新预览。"
        case .denied: return "系统授权被拒绝或取消，未执行写入。"
        case .backupFailed: return "备份或备份核验失败，未执行写入。"
        default: return "无法读取指定服务或验证备份，已停止操作。"
        }
    }
}

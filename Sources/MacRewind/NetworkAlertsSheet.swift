import SwiftUI
import RewindCore
import DiffEngine

struct NetworkAlertLabel: View {
    let alerts: NetworkAlerts

    var body: some View {
        let unread = alerts.unread
        Label(unread > 0 ? "变更提醒 (\(unread))" : "变更提醒",
              systemImage: unread > 0 ? "bell.badge.fill" : alerts.watching.isEmpty ? "bell" : "bell.fill")
            .labelStyle(.titleAndIcon).lineLimit(1)
    }
}

@MainActor
struct NetworkAlertsSheet: View {
    let network: NetworkMenu
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var preview: RestoreSheet.Source?
    private var alerts: NetworkAlerts { network.alerts }
    private var current: NetworkAlert? { alerts.recent.first { $0.id == selected } ?? alerts.recent.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Text("网络配置变更提醒").font(.title2.weight(.semibold))
                if network.demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                subscription("系统代理", .proxy)
                subscription("DNS", .dns)
            }.padding(.horizontal, 22).frame(height: 60)
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("监控 HTTP、HTTPS、SOCKS、自动代理开关和手动 DNS。开启和检测到所选变化时会采集完整快照，SOCKS 地址和端口仅在本次运行中显示。关闭主窗口后仍可提醒。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Label(alerts.notifications.status, systemImage: "bell")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if alerts.notifications.canRequest {
                        Button("允许系统通知…") { Task { await alerts.notifications.request() } }
                            .disabled(alerts.watching.isEmpty)
                    }
                }.frame(minHeight: 24)
                if let problem = alerts.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }.padding(.horizontal, 22).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.04))
            Divider()
            if let current {
                HStack {
                    Text("最近提醒").font(.headline)
                    Picker("最近提醒", selection: Binding(get: { current.id }, set: { selected = $0 })) {
                        ForEach(alerts.recent) { event in
                            Text(event.date.formatted(date: .abbreviated, time: .standard) + "   " + event.summary)
                                .tag(event.id)
                        }
                    }.labelsHidden().frame(maxWidth: 355)
                    Spacer()
                    if network.session.history.contains(where: { $0.id == current.id }) {
                        Button("查看快照") {
                            dismiss()
                            network.showSnapshot(current.id)
                        }
                    }
                }.padding(.horizontal, 22).padding(.top, 16)
                details(current).id(current.id)
            } else {
                ContentUnavailableView(alerts.watching.isEmpty ? "尚未开启变更提醒" : "暂无网络配置变化",
                    systemImage: alerts.watching.isEmpty ? "bell.slash" : "bell",
                    description: Text(alerts.watching.isEmpty ? "打开上方开关，选择要关注的网络设置。" :
                        "首次读取不会提醒。这里会保留本次运行最近 20 条变化。"))
            }
            Divider()
            HStack(spacing: 12) {
                if alerts.watching.isEmpty {
                    Text("监控已关闭").foregroundStyle(.secondary)
                } else if let date = alerts.lastChecked {
                    Label("监控中", systemImage: "waveform.path.ecg").foregroundStyle(.green)
                    Text("上次检查 \(date.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
                } else {
                    Text("正在读取当前配置…").foregroundStyle(.secondary)
                }
                Spacer()
                if alerts.unread > 0 {
                    Button("查看最新 (\(alerts.unread))") {
                        selected = nil
                        alerts.markRead()
                    }
                }
                if network.demo {
                    Button("模拟变更") { alerts.simulate() }.disabled(alerts.watching.isEmpty || alerts.lastChecked == nil)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 22).frame(height: 54)
        }
        .frame(width: 700, height: 528)
        .task {
            alerts.markRead()
            await alerts.notifications.refresh()
        }
        .onChange(of: network.requestedAlert, initial: true) { _, id in
            guard let id else { return }
            selected = id == alerts.recent.first?.id ? nil : id
            network.requestedAlert = nil
            alerts.markRead()
        }
        .onChange(of: alerts.recent.first?.id) { _, _ in
            if selected == nil && preview == nil { alerts.markRead() }
        }
        .sheet(item: $preview) { RestoreSheet(session: network.session, source: $0) }
    }

    private func subscription(_ title: String, _ category: RewindCore.Category) -> some View {
        Toggle(title, isOn: Binding(get: { alerts.watching.contains(category) },
                                    set: { alerts.set(category, enabled: $0) }))
            .toggleStyle(.switch).controlSize(.small)
    }

    private func details(_ event: NetworkAlert) -> some View {
        let groups = Dictionary(grouping: event.changes, by: { $0.item.key })
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups.keys.sorted(), id: \.self) { key in
                    if let changes = groups[key], let item = changes.first?.item {
                        HStack {
                            Label(item.name, systemImage: "network").font(.headline)
                            Spacer()
                            if let prior = event.previousProxy(service: key),
                               case .proxy(let value) = prior.value, value.restorable {
                                Button("预览恢复变更前的代理…") { preview = .beforeChange(prior, at: event.date) }
                                    .controlSize(.small).disabled(network.session.engine == nil)
                            }
                        }.padding(.top, 16)
                        line("配置项", "原值", "新值").foregroundStyle(.secondary).font(.callout)
                        ForEach(changes) { change in
                            Divider()
                            line(change.label, change.old, change.new)
                        }
                    }
                }
            }.padding(.horizontal, 22).padding(.bottom, 14).textSelection(.enabled)
        }
    }

    private func line(_ label: String, _ before: String, _ after: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).frame(width: 140, alignment: .leading)
            Text(before).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Text(after).frame(maxWidth: .infinity, alignment: .leading)
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 9)
    }
}

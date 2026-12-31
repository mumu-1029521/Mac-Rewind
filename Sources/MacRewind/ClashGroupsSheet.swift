import SwiftUI
import ClashControl

struct ClashGroupsButton: View {
    let demo: Bool
    @State private var presented = false

    var body: some View {
        Button("Clash 分组") { presented = true }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .help("查看 Clash Verge 当前分组并切换节点")
            .sheet(isPresented: $presented) { ClashGroupsSheet(demo: demo) }
    }
}

@MainActor
private struct ClashGroupsSheet: View {
    private struct Change: Identifiable {
        let id = UUID()
        let group: ClashGroup
        let destination: String
    }

    let demo: Bool
    @State private var controller: ClashController
    @Environment(\.dismiss) private var dismiss
    @State private var groups = [ClashGroup]()
    @State private var selected: String?
    @State private var choice: String?
    @State private var groupSearch = ""
    @State private var memberSearch = ""
    @State private var timestamp: Date?
    @State private var automatic = true
    @State private var reading = false
    @State private var applying = false
    @State private var failure: String?
    @State private var message = ""
    @State private var pending: Change?

    init(demo: Bool) {
        self.demo = demo
        _controller = State(initialValue: ClashController(demo: demo))
    }

    var body: some View {
        let visible = groups.filter { groupSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(groupSearch) }
        let active = visible.first { $0.name == selected } ?? visible.first
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Clash 分组").font(.title2.weight(.semibold))
                if demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                if let timestamp {
                    Text(timestamp, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Toggle("每 3 秒刷新", isOn: $automatic).toggleStyle(.switch).controlSize(.small)
                Button { Task { await refresh() } } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(reading || applying)
            }.padding(.horizontal, 20).frame(height: 58)
            Divider()
            if let failure {
                ContentUnavailableView("未能读取 Clash 分组", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else if timestamp == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                ContentUnavailableView("当前配置没有策略组", systemImage: "square.stack")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TextField("搜索分组", text: $groupSearch).textFieldStyle(.roundedBorder).padding(14)
                        List(visible, selection: $selected) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.name).fontWeight(.medium).lineLimit(1)
                                Text(group.current ?? kind(group)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }.padding(.vertical, 5).help(group.name).tag(group.name)
                        }.listStyle(.sidebar).scrollContentBackground(.hidden)
                    }.frame(width: 240).background(Color.primary.opacity(0.045))
                    Divider()
                    if let active {
                        members(active).id(active.name)
                    } else {
                        ContentUnavailableView("没有匹配的分组", systemImage: "magnifyingglass")
                    }
                }.disabled(applying)
            }
            Divider()
            HStack(spacing: 12) {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(applying)
                if applying { ProgressView().controlSize(.small) }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                if let active, failure == nil, active.selectable {
                    if let undo = active.undo {
                        Button("撤销切换…") { pending = Change(group: active, destination: undo) }
                            .disabled(applying)
                    }
                    Button(demo ? "模拟切换…" : "切换节点…") {
                        if let choice { pending = Change(group: active, destination: choice) }
                    }.buttonStyle(.borderedProminent)
                        .disabled(applying || choice == nil || choice == active.current || !active.options.contains(choice ?? ""))
                }
            }.frame(height: 56).padding(.horizontal, 20)
        }
        .frame(width: 780, height: 510)
        .interactiveDismissDisabled(applying)
        .onChange(of: visible.map(\.name)) { _, keys in
            if !keys.contains(where: { $0 == selected }) { selected = keys.first }
        }
        .onChange(of: selected) { _, _ in
            memberSearch = ""
            choice = nil
            message = ""
        }
        .onChange(of: active?.current) { _, _ in choice = nil }
        .onChange(of: memberSearch) { _, _ in choice = nil }
        .task { await refresh() }
        .task(id: automatic) {
            while automatic && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if pending == nil { await refresh() }
            }
        }
        .alert(item: $pending) { change in
            let detail = (change.group.current ?? "未知") + " → " + change.destination
            let effect = demo ? "仅修改模拟分组。" : "所有使用该组的应用都会受影响。不会主动断开已有连接。"
            return Alert(title: Text("切换「\(change.group.name)」？"), message: Text(detail + "\n" + effect),
                         primaryButton: .default(Text(demo ? "确认模拟" : "确认切换")) {
                             Task { await apply(change) }
                         }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func kind(_ group: ClashGroup) -> String {
        switch group.type {
        case "Selector": return group.selectable ? "手动选择" : "只读"
        case "URLTest": return "自动测速 · 只读"
        case "Fallback": return "故障转移 · 只读"
        case "LoadBalance": return "负载均衡 · 只读"
        default: return "只读"
        }
    }

    private func members(_ group: ClashGroup) -> some View {
        let options = group.options.filter { memberSearch.isEmpty || $0.localizedCaseInsensitiveContains(memberSearch) }
        let children = Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0) })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(group.name).font(.title3.weight(.semibold)).lineLimit(1).help(group.name)
                Spacer()
                Text(kind(group)).foregroundStyle(.secondary)
            }
            TextField("搜索节点或子分组", text: $memberSearch).textFieldStyle(.roundedBorder)
            List(options, id: \.self, selection: $choice) { member in
                HStack {
                    Text(member).lineLimit(1).help(member)
                    Spacer()
                    if let child = children[member], let now = child.current {
                        Text(now).foregroundStyle(.secondary).lineLimit(1).help(now)
                    }
                    if member == group.current {
                        Image(systemName: "checkmark").fontWeight(.semibold).accessibilityLabel("当前节点")
                    }
                }.tag(member).padding(.vertical, 5)
            }.overlay {
                if options.isEmpty { Text("没有匹配的节点").foregroundStyle(.secondary) }
            }
        }.padding(16)
    }

    private func refresh() async {
        guard !reading, !applying else { return }
        reading = true
        defer { reading = false }
        do {
            let updated = try await controller.groups()
            guard !Task.isCancelled, !applying else { return }
            if updated != groups { groups = updated }
            timestamp = Date()
            failure = nil
        } catch {
            failure = reason(error)
            timestamp = nil
            message = ""
        }
    }

    private func apply(_ change: Change) async {
        applying = true
        defer { applying = false }
        do {
            groups = try await controller.switchGroup(change.group, to: change.destination, confirmed: true)
            timestamp = Date()
            choice = nil
            memberSearch = ""
            failure = nil
            message = demo ? "模拟切换成功" : "已切换，Clash 回读一致。"
        } catch {
            choice = nil
            message = reason(error)
            if error as? ClashError == .unverified || error as? ClashError == .conflict {
                groups = []
                failure = message
                message = ""
            }
        }
    }

    private func reason(_ error: Error) -> String {
        switch error as? ClashError {
        case .denied: return "Clash 拒绝访问，请检查本地控制接口。"
        case .unavailable: return "请确认 Clash Verge 已启动，且本机 Mihomo 控制接口可用。"
        case .conflict: return "分组或当前节点已变化，未执行切换。请刷新后重试。"
        case .unverified: return "无法确认切换结果。请刷新并核对当前节点。"
        default: return "无法完成操作，请检查 Clash Verge 的运行状态。"
        }
    }
}

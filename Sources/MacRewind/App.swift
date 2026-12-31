import SwiftUI
import RewindCore
import DiffEngine

@main
struct RewindApp: App {
    @NSApplicationDelegateAdaptor(NetworkMenu.self) private var network

    var body: some Scene {
        Window("Mac Rewind", id: "main") {
            Dashboard(network: network)
                .frame(minWidth: 880, minHeight: 560)
                .preferredColorScheme(CommandLine.arguments.contains("--demo") &&
                                      CommandLine.arguments.contains("--dark") ? .dark : nil)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1040, height: 680)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("菜单栏快捷操作") { network.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }
    }
}

extension RewindCore.Category {
    var icon: String {
        switch self {
        case .proxy: return "network"
        case .dns: return "server.rack"
        case .startup: return "power"
        case .app: return "square.grid.2x2"
        }
    }
}

extension Change {
    func matches(_ term: String) -> Bool {
        term.isEmpty || [item.name, label, old, new, item.value.category.rawValue]
            .contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

@MainActor
struct Dashboard: View {
    @Bindable var network: NetworkMenu
    @Environment(\.openWindow) private var openWindow
    private var session: Session { network.session }
    @State private var selection = Set<Entry.ID>()
    @State private var anchor: Entry.ID?
    @State private var category: RewindCore.Category?
    @State private var pinnedOnly = false
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var showSnapshot = false
    @State private var clearing = false
    @State private var showBackups = false
    @State private var columns: NavigationSplitViewVisibility = .all

    private var results: [Entry] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return session.history.compactMap { event -> Entry? in
            if pinnedOnly && !event.snapshot.pinned { return nil }
            if event.changes.isEmpty {
                return category == nil && (term.isEmpty || "基线快照".contains(term)) ? event : nil
            }
            let rows = event.changes.filter { row in
                if let category, row.item.value.category != category { return false }
                return row.matches(term)
            }
            return rows.isEmpty ? nil : Entry(event.snapshot, rows)
        }
    }

    var body: some View {
        let entries = results
        browser(entries)
        .onChange(of: entries.map(\.id), initial: true) { _, keys in
            let visible = selection.intersection(keys)
            selection = visible.isEmpty ? Set(keys.prefix(1)) : visible
        }
        .onChange(of: selection) { previous, ids in
            if ids.count < 2 {
                anchor = ids.first
            } else if ids.count > 2 {
                let added = ids.subtracting(previous)
                if let anchor, ids.contains(anchor), added.count == 1, let next = added.first {
                    selection = [anchor, next]
                } else if let first = entries.first(where: { ids.contains($0.id) }),
                          let last = entries.last(where: { ids.contains($0.id) }) {
                    if anchor != last.id { anchor = first.id }
                    selection = [first.id, last.id]
                }
            }
        }
        .onChange(of: session.history.first?.id) { previous, latest in
            if selection.count == 1, selection.first == previous, let latest, latest == entries.first?.id {
                selection = [latest]
            }
        }
        .onChange(of: network.requestedSnapshot, initial: true) { _, id in
            guard let id else { return }
            network.requestedSnapshot = nil
            network.presented = false
            guard session.history.contains(where: { $0.id == id }) else {
                session.message = "提醒对应的快照未保存或已过期。"
                return
            }
            resetFilters()
            selection = [id]
            anchor = id
        }
        .onChange(of: session.backups.first?.id) { _, _ in
            if session.demo { network.alerts.schedule() }
        }
        .onChange(of: search) { _, _ in showSnapshot = false; network.presented = false }
        .onChange(of: category) { _, _ in showSnapshot = false; network.presented = false }
        .onChange(of: pinnedOnly) { _, _ in network.presented = false }
        .background {
            if !network.presented && selection.count < 2 {
                Button("搜索时间线") {
                    columns = .all
                    searching = true
                }.keyboardShortcut("f").hidden()
            }
        }
        .task(id: session.timed) {
            guard session.timed else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                if session.timed { await session.capture() }
            }
        }
        .alert(session.demo ? "清空演示数据？" : "清空所有本地历史？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                guard session.clear() else { return }
                network.recorder.didClear()
                network.alerts.clear()
                session.message = "本地历史已清空，定时采集、变更提醒和流量记录已关闭。"
                resetFilters()
            }
        } message: {
            Text(session.demo ? "演示流量也会清空。重新打开演示模式即可恢复示例数据。" : "将删除全部快照、恢复备份、网络提醒和流量历史，并关闭定时采集、变更提醒和流量记录。此操作无法撤销。")
        }
        .sheet(isPresented: $showBackups) { BackupList(session: session) }
        .onAppear { network.install(openWindow) }
        .sheet(item: $network.tool) { tool in
            switch tool {
            case .diagnostics: DiagnosticsSheet(session: session, controller: network.controller)
            case .scenes(let id): ScenesSheet(network: network, selected: id)
            case .alerts: NetworkAlertsSheet(network: network)
            case .traffic: TrafficHistorySheet(recorder: network.recorder)
            }
        }
    }

    private func browser(_ entries: [Entry]) -> some View {
        // History is newest first, independent of the order of the two clicks.
        let selected = entries.filter { selection.contains($0.id) }
        let current = selected.first ?? entries.first
        let earlier = selected.count > 1 ? selected.last?.snapshot : nil
        return NavigationSplitView(columnVisibility: $columns) {
            VStack(spacing: 0) {
                navigation
                Divider().padding(.horizontal, 16)
                if session.history.isEmpty {
                    Text("创建基线后，快照会按时间排列在这里。")
                        .font(.callout).foregroundStyle(.secondary).padding(18)
                    Spacer()
                } else {
                    filters
                    Timeline(entries: entries, selection: timelineSelection, pin: session.pin)
                }
                sidebarFooter
            }
            .disabled(network.centerBusy)
            .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 360)
        } detail: {
            VStack(spacing: 0) {
                if network.presented {
                    ConnectionsSheet(network: network)
                } else if session.history.isEmpty {
                    WelcomeView(canCapture: session.store != nil && !session.busy, capture: capture)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                } else if let earlier, let current {
                    let changes = Diff.compare(earlier.items, current.snapshot.items)
                    SnapshotDetail(event: Entry(current.snapshot, changes), full: false, session: session, earlier: earlier)
                        .id([earlier.id, current.id])
                } else if let current {
                    SnapshotDetail(event: current, full: showSnapshot || current.changes.isEmpty,
                                   session: session)
                        .id(current.id)
                } else {
                    ContentUnavailableView {
                        Label(pinnedOnly && search.isEmpty && category == nil ? "还没有重要快照" : "未找到匹配的记录",
                              systemImage: pinnedOnly ? "star" : "magnifyingglass")
                    } actions: {
                        Button("显示全部快照", action: resetFilters)
                    }
                }
                statusBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Mac Rewind")
            .navigationSubtitle(session.demo ? "演示模式" : "")
            .toolbar {
                if !network.presented, let current, !current.changes.isEmpty, earlier == nil {
                    ToolbarItem(placement: .principal) {
                        Picker("查看方式", selection: $showSnapshot) {
                            Text("本次变化").tag(false)
                            Text("完整快照").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 172)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !network.presented && !session.history.isEmpty {
                        Button(action: capture) {
                            Label("检测变化", systemImage: "camera").labelStyle(.titleAndIcon)
                        }.keyboardShortcut("r").disabled(session.busy || session.store == nil)
                    }
                    ClashGroupsButton(demo: session.demo).disabled(network.centerBusy)
                    if !network.presented { backupsButton }
                    if network.presented {
                        Button("返回快照") { network.presented = false }
                            .disabled(network.centerBusy)
                    } else if earlier != nil, let current {
                        Button("结束对比") { selection = [anchor ?? current.id] }
                    } else if let current, let first = entries.first, let last = entries.last, first.id != last.id {
                        let target = current.id == last.id ? first : last
                        let title = target.id == first.id ? "与最新对比" : (target.changes.isEmpty ? "与基线对比" : "与最早对比")
                        Button(title) { selection = [current.id, target.id] }
                            .help("对比当前列表中的快照，也可以按住 ⌘ 选择两条记录")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var timelineSelection: Binding<Set<Entry.ID>> {
        Binding(get: { network.presented ? [] : selection }, set: { ids in
            if network.presented && ids.isEmpty { return }
            network.presented = false
            selection = ids
        })
    }

    @ViewBuilder private var statusBar: some View {
        if session.busy || !session.message.isEmpty {
            Divider()
            HStack {
                if session.busy { ProgressView().controlSize(.small) }
                Text(session.busy ? "正在读取配置…" : session.message)
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if !session.busy {
                    Button { session.message = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("关闭提示")
                }
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }
    }

    private var filters: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索快照变化", text: $search).textFieldStyle(.plain).focused($searching)
                    .onExitCommand { search = ""; searching = false }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("清除搜索")
                }
            }.padding(.horizontal, 8).frame(height: 28)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(searching ? Color.accentColor : .clear, lineWidth: 2))
            HStack {
                Menu {
                    Picker("配置类型", selection: $category) {
                        Text("全部类型").tag(nil as RewindCore.Category?)
                        ForEach(RewindCore.Category.allCases, id: \.self) { kind in
                            Label(kind.rawValue, systemImage: kind.icon).tag(Optional(kind))
                        }
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack(spacing: 5) {
                        Text(category?.rawValue ?? "全部类型").fontWeight(.medium)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Spacer()
                Button { pinnedOnly.toggle() } label: {
                    Label("重要快照", systemImage: pinnedOnly ? "star.fill" : "star")
                        .foregroundStyle(pinnedOnly ? Color.accentColor : .secondary)
                }.buttonStyle(.plain).help(pinnedOnly ? "显示所有快照" : "仅显示重要快照")
            }.font(.callout)
        }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
    }

    private var timerSwitch: some View {
        @Bindable var session = network.session
        return Toggle("每 5 分钟采集", isOn: $session.timed)
            .toggleStyle(.switch).controlSize(.small)
            .disabled(session.store == nil).help("仅在本次运行的主窗口打开时采集")
    }

    private var backupsButton: some View {
        Button { showBackups = true } label: {
            Label("恢复备份", systemImage: "clock.arrow.circlepath")
        }.disabled(session.backups.isEmpty).help("恢复备份")
    }

    private var navigation: some View {
        VStack(spacing: 2) {
            navigationButton("快照历史", icon: "clock.arrow.circlepath", key: "1", selected: !network.presented) {
                network.presented = false
            }
            navigationButton("规则中心", icon: "network", key: "n", selected: network.presented) {
                searching = false
                network.presented = true
            }
            navigationButton("流量历史", icon: "chart.bar", key: "t") { network.tool = .traffic }
            navigationButton("网络诊断", icon: "waveform.path.ecg", key: "d") { network.tool = .diagnostics }
            navigationButton("网络场景", icon: "square.stack.3d.up", key: "s") { network.tool = .scenes(nil) }
            let alerts = network.alerts
            navigationButton("变更提醒", icon: alerts.unread > 0 ? "bell.badge.fill" : alerts.watching.isEmpty ? "bell" : "bell.fill",
                             key: "a", count: alerts.unread) { network.tool = .alerts }
        }.padding(.horizontal, 10).padding(.vertical, 10)
    }

    private func navigationButton(_ title: String, icon: String, key: KeyEquivalent, selected: Bool = false,
                                  count: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).frame(width: 20)
                    .foregroundStyle(Color.accentColor)
                Text(title).fontWeight(selected ? .semibold : .regular)
                Spacer()
                if count > 0 {
                    Text("\(count)").font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Color.accentColor, in: Capsule())
                }
                Text((key == "1" ? "⌘" : "⇧⌘") + key.character.uppercased())
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                .background(selected ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .keyboardShortcut(key, modifiers: key == "1" ? [.command] : [.command, .shift])
    }

    private var historyMenu: some View {
        Menu {
            Text("普通快照与备份保留 30 天")
            Text("重要快照会一直保留")
            Divider()
            Button("清空历史…", role: .destructive) { clearing = true }
                .disabled(session.busy || session.store == nil)
        } label: {
            Image(systemName: "gearshape").font(.system(size: 15))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("管理历史")
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                timerSwitch
                Spacer(minLength: 0)
                historyMenu
            }.padding(.horizontal, 16).frame(height: 46)
        }
    }

    private func resetFilters() {
        category = nil
        pinnedOnly = false
        search = ""
    }

    private func capture() {
        Task { await session.capture() }
    }
}

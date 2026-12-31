import SwiftUI
import UniformTypeIdentifiers
import AppNetwork
import ClashControl

@MainActor
struct ConnectionsSheet: View {
    let network: NetworkMenu
    var compact = false
    private var demo: Bool { network.demo }
    private var clash: ClashController { network.controller }
    @State private var report: ConnectionReport?
    @State private var selection: Int32?
    @State private var includeProcesses = false
    @State private var order = Order.activity
    @State private var ascending = false
    @State private var search = ""
    @State private var scope = Scope.all
    @State private var automatic = false
    @State private var traffic = TrafficMeter()
    @State private var refreshID = 0
    @State private var reading = false
    @State private var failed = false
    @State private var showProxies = false
    @State private var routing: RouteEditor?
    @State private var diagnosing: DiagnosisSubject?
    @State private var historyFocus: TrafficSubject?
    @State private var routes: ApplicationRoutes?
    @State private var matches = [SocketRow: ClashRoute]()
    @State private var targets = [Int32: ClashTarget]()
    @State private var pending: Confirmation?
    @State private var duration: TemporaryDuration?
    @State private var switching = false
    @State private var notice = ""
    @FocusState private var searching: Bool

    private struct RouteEditor: Identifiable {
        let target: ClashTarget
        let group: String?
        var domains = false
        var temporary = false
        var id: String { target.id }
    }

    private struct RouteChange: Identifiable {
        let id = UUID()
        let selection: ClashSelection
        let group: String
        var restoresOriginal: Bool { selection.temporary?.original == group }
    }

    private enum Confirmation: Identifiable {
        case policy(RouteChange)
        case reconnect(ReconnectPlan)

        var id: UUID {
            switch self {
            case .policy(let change): return change.id
            case .reconnect(let plan): return plan.id
            }
        }
    }

    private enum Scope: String, CaseIterable {
        case all = "全部", clash = "Clash", proxy = "系统代理", tunnel = "隧道", local = "本机"

        func accepts(_ connection: AppConnection, matched: Bool) -> Bool {
            switch self {
            case .all: return true
            case .clash: return matched
            case .proxy: return !connection.proxies.isEmpty
            case .tunnel: return connection.tunnel
            case .local: return connection.socket.interface == "lo0"
            }
        }
    }

    private enum Order { case activity, app, count, speed }
    private var refreshNeeded: Bool {
        automatic || routes?.verification.values.contains(.waiting) == true
    }

    private struct Result: Identifiable {
        let app: ApplicationConnections
        let rows: [AppConnection]
        let paths: [ClashRoute]
        let appOnly: [ClashRoute]
        var id: Int32 { app.id }
    }

    private var results: [Result] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = (report?.apps ?? []).compactMap { app -> Result? in
            guard app.isApplication || includeProcesses else { return nil }
            let policyMatch = targets[app.id].flatMap { routes?.selections[$0] }.map {
                policy($0.current).localizedCaseInsensitiveContains(term)
            } ?? false
            let byName = policyMatch || term.isEmpty || app.name.localizedCaseInsensitiveContains(term) || String(app.id) == term
            let rows = app.connections.filter { row in
                let route = matches[row.socket]
                return scope.accepts(row, matched: route != nil) &&
                    (byName || row.contains(term) || route?.description.localizedCaseInsensitiveContains(term) == true)
            }
            var paths = Set(rows.compactMap { matches[$0.socket] })
            var appOnly = [ClashRoute]()
            if scope == .all || scope == .clash, let target = targets[app.id], let traffic = routes?.traffic,
               !targets.contains(where: { $0.key != app.id && $0.value.path == target.path }) {
                let known = Set(app.connections.compactMap { matches[$0.socket] })
                appOnly = traffic.routes(for: target.path).subtracting(known)
                    .filter { byName || $0.description.localizedCaseInsensitiveContains(term) }
                    .sorted { $0.description < $1.description }
                paths.formUnion(appOnly)
            }
            if rows.isEmpty && appOnly.isEmpty && !(scope == .all && byName && app.connections.isEmpty) { return nil }
            return Result(app: app, rows: rows, paths: paths.sorted { $0.description < $1.description }, appOnly: appOnly)
        }
        guard order != .activity else { return visible }
        return visible.sorted { left, right in
            if order == .speed {
                let lhs = traffic[left.id]?.speed ?? 0, rhs = traffic[right.id]?.speed ?? 0
                if lhs != rhs { return ascending ? lhs < rhs : lhs > rhs }
            }
            if order == .count && left.rows.count != right.rows.count {
                return ascending ? left.rows.count < right.rows.count : left.rows.count > right.rows.count
            }
            let comparison = left.app.name.localizedStandardCompare(right.app.name)
            if comparison == .orderedSame { return left.id < right.id }
            return order == .app && !ascending ? comparison == .orderedDescending : comparison == .orderedAscending
        }
    }

    var body: some View {
        let visible = results
        Group {
            if compact { quickPanel(visible) }
            else { center(visible) }
        }
        .environment(network.temporary)
        .onChange(of: network.temporary.routes) { before, current in
            if !switching && !reading { refreshID += 1 }
            if current.values.contains(where: { $0.failure != nil }) {
                notice = "临时分流待核对，请打开「管理临时分流」。"
            } else if before.count > current.count && !switching {
                notice = "临时分流已结束，请核对当前策略。"
            }
        }
        .onChange(of: network.revision) { _, _ in
            if !compact { refreshID += 1 }
        }
        .task(id: refreshID) {
            reading = true
            let result = await Task.detached(priority: .userInitiated) { [demo] in
                try? ConnectionReader.read(demo: demo)
            }.value
            guard !Task.isCancelled else { return }
            let sampledAt = ProcessInfo.processInfo.systemUptime
            var apps = [Int32: ClashTarget]()
            for app in result?.apps ?? [] { apps[app.id] = network.target(app) }
            let snapshot = await clash.applicationRoutes(for: Array(apps.values))
            guard !Task.isCancelled else { return }
            var mapped = [SocketRow: ClashRoute]()
            if let traffic = snapshot.traffic {
                for app in result?.apps ?? [] {
                    for row in app.connections {
                        let s = row.socket
                        mapped[s] = traffic.route(transport: s.transport, localIP: s.localIP, localPort: s.localPort,
                                                  peerIP: s.peerIP, peerPort: s.peerPort, bundlePath: apps[app.id]?.path)
                    }
                }
            }
            if !compact, let focus = network.focus {
                network.focus = nil
                let temporary = network.temporaryFocus
                network.temporaryFocus = false
                scope = .all
                if let pid = apps.first(where: { $0.value == focus })?.key {
                    search = result?.apps.first { $0.id == pid }?.name ?? ""
                    selection = pid
                    if temporary || snapshot.selections[focus] == nil {
                        routing = RouteEditor(target: focus, group: nil, temporary: temporary)
                    }
                }
            }
            if !compact { traffic.record(result?.apps ?? [], at: sampledAt) }
            targets = apps
            routes = snapshot
            matches = mapped
            report = result
            failed = result == nil
            reading = false
        }
        .task(id: refreshNeeded) {
            while refreshNeeded && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if !reading && !switching && routing == nil && diagnosing == nil && historyFocus == nil && pending == nil && !network.manageTemporary {
                    refreshID += 1
                }
            }
        }
    }

    private func center(_ visible: [Result]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("规则中心").font(.title2.weight(.semibold))
                Spacer()
                if routes != nil && routes?.traffic == nil {
                    Label("Clash 连接不可用", systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
                if reading {
                    ProgressView().controlSize(.small)
                } else if let report {
                    Text(report.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Toggle("实时流量", isOn: $automatic).toggleStyle(.switch).controlSize(.small)
                    .help("每 2 秒刷新连接和流量，仅在本窗口打开时运行")
                Button("流量历史", systemImage: "chart.bar") { historyFocus = .all }
                    .disabled(switching)
                Button { refreshID += 1 } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(reading || switching)
            }.padding(.horizontal, 20).frame(height: 58)
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索应用、分组、节点或地址", text: $search)
                        .textFieldStyle(.plain).focused($searching)
                        .onExitCommand { search = ""; searching = false }
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("清除搜索")
                    }
                }.padding(.horizontal, 8).frame(minWidth: 126, maxWidth: 300, minHeight: 26)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(searching ? Color.accentColor : .clear, lineWidth: 2))
                Picker("连接类型", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                Toggle("其他进程", isOn: $includeProcesses).toggleStyle(.checkbox).fixedSize()
                    .help("同时显示非应用进程")
            }.padding(.horizontal, 20).frame(height: 48)
            if failed {
                ContentUnavailableView("无法读取应用连接", systemImage: "exclamationmark.triangle",
                                       description: Text("请检查系统是否允许使用 nettop，然后重试。"))
            } else if report == nil {
                Spacer()
            } else if visible.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的应用", systemImage: "magnifyingglass")
                } actions: {
                    Button("显示全部应用") { search = ""; scope = .all }
                }
            } else {
                ruleTable(visible)
            }
            Divider()
            HStack(spacing: 12) {
                if !notice.isEmpty {
                    Text(notice).lineLimit(2)
                    Button { notice = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help("关闭提示")
                } else if let report {
                    Button { showProxies.toggle() } label: {
                        Label("系统代理", systemImage: "info.circle")
                    }.buttonStyle(.borderless)
                        .popover(isPresented: $showProxies) { proxyInfo(report.proxies) }
                    Text(proxySummary(report.proxies)).foregroundStyle(.secondary).lineLimit(1)
                        .textSelection(.enabled)
                }
                Spacer()
                Menu {
                    Button("管理临时分流…") { network.manageTemporary = true }
                    Divider()
                    ForEach(registeredApps, id: \.self) { app in
                        Button(app.name) { routing = RouteEditor(target: app, group: nil, temporary: true) }
                    }
                    if registeredApps.isEmpty { Text("请先为应用接入独立分流") }
                } label: {
                    temporaryLabel
                }.fixedSize().disabled(switching)
                Menu {
                    ForEach(Array(Set(targets.values)).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                            id: \.self) { app in
                        Button(app.name) { routing = RouteEditor(target: app, group: nil, domains: true) }
                    }
                    if !demo {
                        Divider()
                        Button("选择其他应用…", action: chooseDomainApp)
                    }
                } label: {
                    Label("域名分流", systemImage: "globe")
                }.fixedSize().disabled(switching)
            }.padding(.horizontal, 20).frame(height: 52)
        }
        .frame(minWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: switching) { _, value in network.centerBusy = value }
        .onDisappear { network.centerBusy = false }
        .sheet(item: $historyFocus) { subject in
            TrafficHistorySheet(recorder: network.recorder, focus: subject)
        }
        .sheet(isPresented: Binding(get: { network.manageTemporary }, set: { network.manageTemporary = $0 }),
               onDismiss: { refreshID += 1 }) {
            TemporaryRoutesSheet(network: network)
        }
        .sheet(item: $diagnosing, onDismiss: { refreshID += 1 }) { app in
            ApplicationDiagnosisSheet(network: network, app: app)
        }
        .sheet(item: $routing, onDismiss: { refreshID += 1 }) { editor in
            if editor.domains {
                DomainSheet(target: editor.target, demo: demo, controller: clash)
            } else {
                ClashSheet(target: editor.target, demo: demo, controller: clash,
                           applications: editor.group == nil ? Array(targets.values) : [editor.target],
                           requestedGroup: editor.group, initialTemporary: editor.temporary)
            }
        }
        .alert(item: $pending) { action in
            switch action {
            case .reconnect(let plan):
                let count = visible.filter { targets[$0.id] == plan.target }.reduce(0) { $0 + $1.rows.count }
                let scope = "列表中该应用共显示 \(count) 条本机连接。将断开该应用所有可核实的 Clash 连接，不受搜索或筛选限制。"
                let detail = scope + "\n\n" + (demo ? "仅模拟断开，不影响本机连接。" :
                            "下载或通话可能中断，无法撤销。是否自动重连由目标应用决定。")
                let label = (demo ? "模拟断开" : "断开") + " \(plan.count) 条连接"
                return Alert(title: Text("断开「\(plan.target.name)」的 \(plan.count) 条 Clash 连接？"),
                             message: Text(detail),
                             primaryButton: .destructive(Text(label)) {
                                 Task { await reconnect(plan) }
                             }, secondaryButton: .cancel(Text("取消")))
            case .policy(let change):
                let state = change.selection
                let detail = policy(state.current) + " → " + policy(change.group)
                let effect = state.temporary != nil ? "将结束临时分流并持续使用所选策略，已有连接保持原路径。" :
                    (demo ? "仅模拟此应用的新连接。" : "仅更改此应用的独立策略。已有连接保持原路径，其他应用和共享组不变。")
                let title = change.restoresOriginal ? "提前恢复「\(state.target.name)」的原策略？" : "仅切换「\(state.target.name)」？"
                return Alert(title: Text(title), message: Text(detail + "\n" + effect),
                             primaryButton: .default(Text(demo ? "确认模拟" : change.restoresOriginal ? "确认恢复" : "确认切换")) {
                                 Task { await apply(change) }
                             }, secondaryButton: .cancel(Text("取消")))
            }
        }
        .onChange(of: visible.map(\.id)) { _, keys in
            if let selection, !keys.contains(selection) { self.selection = nil }
        }
        .background {
            Button("搜索连接") { searching = true }.keyboardShortcut("f").hidden()
        }
    }

    private func chooseDomainApp() {
        guard !demo else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "选择应用"
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier, let target = ClashTarget(id: id, path: url.path) else {
            notice = "无法为此应用设置分流，请检查应用标识和安装路径。"
            return
        }
        routing = RouteEditor(target: target, group: nil, domains: true)
    }

    private var registeredApps: [ClashTarget] {
        (routes?.selections.keys.map { $0 } ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var temporaryLabel: some View {
        let active = network.temporary.routes
        let failed = active.values.contains { $0.failure != nil }
        return Label(active.isEmpty ? "临时分流" : "临时分流 (\(active.count))",
                     systemImage: failed ? "exclamationmark.triangle" : "timer")
            .labelStyle(.titleAndIcon)
    }

    private func quickPanel(_ visible: [Result]) -> some View {
        let canOpenTool = network.canOpenTool
        let apps = visible.filter { targets[$0.id] != nil }.sorted {
            let lhs = targets[$0.id].map(network.pinned.contains) == true
            let rhs = targets[$1.id].map(network.pinned.contains) == true
            if lhs != rhs { return lhs }
            return $0.rows.count > $1.rows.count
        }
        let interfaces = Set(visible.flatMap { $0.rows.map { $0.socket.interface } }.filter { !$0.isEmpty })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(demo ? "Mac Rewind · 演示" : "Mac Rewind").font(.headline)
                Spacer()
                if reading || switching { ProgressView().controlSize(.small) }
                Button("流量历史", systemImage: "chart.bar") { network.openTool(.traffic) }
                    .disabled(switching || pending != nil || !canOpenTool)
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新").disabled(reading || switching)
            }
            if let report {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        let connected = routes?.traffic != nil
                        Image(systemName: connected ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(connected ? Color.green : .secondary)
                        Text(connected ? "Clash 已连接" : "Clash 连接不可用").fontWeight(.medium)
                        Spacer()
                        Text(interfaces.sorted().joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(proxySummary(report.proxies)).lineLimit(1).font(.callout)
                        .foregroundStyle(.secondary).help(proxySummary(report.proxies))
                }
            }
            Divider()
            HStack {
                Button { network.openTool(.diagnostics) } label: {
                    Label("网络诊断", systemImage: "waveform.path.ecg")
                }
                Menu {
                    if !network.library.readFailed {
                        ForEach(network.library.scenes) { scene in
                            Button(scene.name) { network.openTool(.scenes(scene.id)) }
                        }
                        Divider()
                    }
                    Button("管理场景…") { network.openTool(.scenes(nil)) }
                } label: {
                    Label("网络场景", systemImage: "square.stack.3d.up")
                }.fixedSize()
                Spacer()
                Button { network.openTool(.alerts) } label: {
                    NetworkAlertLabel(alerts: network.alerts)
                }
            }.disabled(switching || pending != nil || !canOpenTool)
            if case let .policy(change) = pending {
                Text(change.restoresOriginal ? "提前恢复「\(change.selection.target.name)」的原策略？" :
                     "仅切换「\(change.selection.target.name)」？").font(.headline)
                Text(policy(change.selection.current) + " → " + policy(change.group))
                if !change.restoresOriginal {
                    RouteDurationPicker(target: change.selection.target, demo: demo, routing: network.temporary, duration: $duration)
                }
                if duration != nil {
                    Text("结束或退出 Mac Rewind 时尝试恢复「\(policy(change.selection.temporary?.original ?? change.selection.current))」。")
                        .foregroundStyle(.secondary)
                } else {
                    Text(change.selection.temporary == nil ? "仅影响此应用的新连接。" : "确认后将结束临时分流。")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("取消") { pending = nil }
                    Spacer()
                    Button(demo ? "确认模拟" : change.restoresOriginal ? "确认恢复" : "确认切换") {
                        pending = nil
                        let selected = duration
                        Task { await apply(change, duration: selected) }
                    }.buttonStyle(.borderedProminent)
                }
                Spacer()
            } else {
                HStack {
                    Text("应用与实际节点")
                    Spacer()
                    Text("新连接策略").frame(width: 160, alignment: .leading)
                }.font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(apps) { item in
                            if let app = targets[item.id] {
                                HStack(spacing: 8) {
                                    Button { network.togglePin(app) } label: {
                                        Image(systemName: network.pinned.contains(app) ? "star.fill" : "star")
                                            .foregroundStyle(network.pinned.contains(app) ? Color.orange : .secondary)
                                    }.buttonStyle(.plain).help("置顶或取消置顶")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.app.name).fontWeight(.medium).lineLimit(1)
                                        Text(item.paths.isEmpty ? (item.rows.isEmpty ? "暂无连接" : "未确认") :
                                             Set(item.paths.map(\.nodeLabel)).sorted().joined(separator: "、"))
                                            .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                                    }.help(item.paths.map(\.description).joined(separator: "\n"))
                                    Spacer(minLength: 0)
                                    if routes?.selections[app] != nil {
                                        routeControl(app)
                                    } else {
                                        Button("设置分流…") { network.openCenter(app) }.controlSize(.small)
                                    }
                                }.frame(minHeight: 32).disabled(!canOpenTool)
                            }
                        }
                    }
                }.overlay {
                    if failed { Text("无法读取连接，请刷新重试。") }
                    else if apps.isEmpty && !reading { Text("没有可设置分流的运行中应用") }
                }
                if !notice.isEmpty { Text(notice).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Divider()
            HStack(spacing: 10) {
                Button("打开主窗口") { network.openMainWindow() }
                Button("规则中心") { network.openCenter() }
                    .disabled(!canOpenTool)
                if !network.temporary.routes.isEmpty {
                    Button {
                        network.manageTemporary = true
                        network.openCenter()
                    } label: { temporaryLabel }.disabled(!canOpenTool)
                }
                Spacer()
                Menu {
                    Button("退出 Mac Rewind") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
            }.disabled(switching || pending != nil)
        }.padding(16).frame(width: 400, height: 466)
    }

    private func sortButton(_ title: String, by column: Order) -> some View {
        Button {
            if order == column { ascending.toggle() }
            else { order = column; ascending = column == .app }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: order == column ? (ascending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .medium))
            }
        }.buttonStyle(.plain).help("按" + title + "排序")
    }

    private func ruleTable(_ visible: [Result]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(visible) { item in
                        ruleRow(item)
                        if selection == item.id { details(item) }
                        Divider().padding(.horizontal, 20).opacity(0.65)
                    }
                } header: {
                    HStack(spacing: 10) {
                        sortButton("应用", by: .app).frame(width: 180, alignment: .leading)
                        Text("实际节点").frame(maxWidth: .infinity, alignment: .leading)
                        sortButton("连接", by: .count).frame(width: 44, alignment: .trailing)
                        sortButton("收发速率", by: .speed).frame(width: 90, alignment: .trailing)
                        Text("新连接策略").frame(width: 136, alignment: .leading)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).frame(height: 34)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
        }
    }

    private func ruleRow(_ item: Result) -> some View {
        let open = selection == item.id
        let app = item.app
        return HStack(spacing: 10) {
            Button {
                selection = open ? nil : item.id
            } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                        if !demo, let icon = NSRunningApplication(processIdentifier: item.id)?.icon {
                            Image(nsImage: icon).resizable().frame(width: 26, height: 26)
                        } else {
                            Image(systemName: app.isApplication ? "macwindow" : "terminal")
                                .font(.system(size: 17)).frame(width: 26)
                        }
                        Text(app.name).fontWeight(.medium).lineLimit(1)
                        if let target = targets[item.id], network.pinned.contains(target) {
                            Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption2)
                        }
                    }.frame(width: 180, alignment: .leading)
                    pathCells(item)
                    Text(String(item.rows.count)).monospacedDigit().frame(width: 44, alignment: .trailing)
                    speedCell(traffic[item.id])
                }.frame(minHeight: 50).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help((["\(app.name) · PID \(item.id)"] + item.paths.map(\.description)).joined(separator: "\n"))
            if let app = targets[item.id] {
                routeControl(app, application: item.app)
            } else {
                Text("只读").foregroundStyle(.secondary).frame(width: 136, alignment: .leading)
            }
        }.padding(.horizontal, 20).padding(.vertical, 3)
            .background(open ? Color.accentColor.opacity(0.075) : Color.clear)
            .contextMenu {
                if app.isApplication {
                    diagnosisButton(app)
                    Button("查看流量历史", systemImage: "chart.bar") {
                        if let id = targets[app.id]?.id ?? NSRunningApplication(processIdentifier: app.id)?.bundleIdentifier {
                            historyFocus = TrafficSubject(id: id, name: app.name)
                        } else {
                            notice = "无法识别应用包标识，请刷新后重试。"
                        }
                    }
                }
            }
    }

    private func diagnosisButton(_ app: ApplicationConnections) -> some View {
        Button {
            diagnosing = DiagnosisSubject(id: app.id, name: app.name, target: targets[app.id])
        } label: {
            Label("诊断此应用", systemImage: "waveform.path.ecg")
        }.disabled(switching)
            .help("检查该应用的全部连接和分流策略，包括被筛选隐藏的连接。")
    }

    private func pathCells(_ item: Result) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if item.paths.isEmpty {
                Text(item.rows.isEmpty ? "暂无连接" : (routes?.traffic == nil ? "Clash 不可用" : "未确认"))
                    .foregroundStyle(.secondary)
            } else {
                let nodes = Set(item.paths.map(\.nodeLabel)).sorted()
                ForEach(Array(nodes.prefix(2)), id: \.self) { node in
                    Text(node).lineLimit(1).truncationMode(.middle)
                }
                if nodes.count > 2 {
                    Text("另有 \(nodes.count - 2) 个节点").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ item: Result) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let stats = traffic[item.id] {
                HStack(spacing: 16) {
                    Text("PID \(String(item.id))")
                    Text("本次累计接收 \(bytes(stats.received))")
                    Text("发送 \(bytes(stats.sent))")
                    if item.rows.count < item.app.connections.count {
                        Text("显示 \(item.rows.count) / \(item.app.connections.count) 条本机连接")
                    }
                }.font(.callout).monospacedDigit().foregroundStyle(.secondary).padding(.top, 10)
                HStack(spacing: 10) {
                    if item.app.isApplication {
                        diagnosisButton(item.app).controlSize(.small)
                    }
                    if let app = targets[item.id] {
                        let pinned = network.pinned.contains(app)
                        Button {
                            network.togglePin(app)
                        } label: {
                            Label(pinned ? "取消置顶" : "置顶到菜单栏", systemImage: pinned ? "star.fill" : "star")
                        }.controlSize(.small)
                        Button("域名分流…") { routing = RouteEditor(target: app, group: nil, domains: true) }
                            .disabled(switching).controlSize(.small)
                        Spacer(minLength: 0)
                        Button("断开此应用的 Clash 连接…") { Task { await previewReconnect(app) } }
                            .disabled(switching || reading).controlSize(.small)
                            .help("预览该应用可核实的全部 Clash 连接，不受搜索或筛选限制")
                    }
                }.padding(.vertical, 10)
            }
            if item.rows.isEmpty && item.appOnly.isEmpty {
                Text("暂未观察到连接。使用该应用后刷新即可查看。").foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            } else {
                HStack(spacing: 10) {
                    Text("接口 / 协议").frame(width: 108, alignment: .leading)
                    Text("对端地址").frame(width: 200, alignment: .leading)
                    Text("Clash 分组").frame(maxWidth: .infinity, alignment: .leading)
                    Text("实际节点").frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.leading, 24).font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
                Divider()
                ForEach(item.rows) { connection in
                    ConnectionLine(connection: connection, route: matches[connection.socket])
                    Divider().opacity(0.5)
                }
                ForEach(item.appOnly, id: \.self) { path in
                    ConnectionLine(connection: nil, route: path)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 42).padding(.trailing, 20)
            .background(Color.primary.opacity(0.025))
    }

    private func speedCell(_ stats: AppTraffic?) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let down = stats?.download, let up = stats?.upload {
                Text("↓ \(bytes(down))/s")
                Text("↑ \(bytes(up))/s").foregroundStyle(.secondary)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }.font(.callout).monospacedDigit().frame(width: 90, alignment: .trailing)
    }

    private func bytes(_ amount: Double) -> String {
        var value = amount
        var unit = "B"
        for next in ["KB", "MB", "GB", "TB"] where value >= 1000 {
            value /= 1000
            unit = next
        }
        return String(format: value < 10 && unit != "B" ? "%.1f %@" : "%.0f %@", value, unit)
    }

    private func policy(_ name: String) -> String {
        switch name {
        case "PASS": return "跟随规则"
        case "DIRECT": return "直连"
        default: return name
        }
    }

    private func routeControl(_ app: ClashTarget, application: ApplicationConnections? = nil) -> some View {
        let state = routes?.selections[app]
        let choices = (routes?.groups ?? []).filter {
            $0.name != "GLOBAL" && (state?.options.contains($0.name) ?? true)
        }
        return VStack(alignment: .leading, spacing: 3) {
            routeMenu(app, state: state, choices: choices)
            if let route = network.temporary.routes[app] {
                HStack(spacing: 6) {
                    TemporaryCountdown(route: route)
                    if let state, state.temporary == route, state.options.contains(route.original), route.failure == nil {
                        Button("提前恢复…") {
                            duration = nil
                            pending = .policy(RouteChange(selection: state, group: route.original))
                        }.buttonStyle(.link).disabled(reading || switching)
                            .help("结束临时分流，恢复「\(policy(route.original))」")
                    }
                }.font(.caption)
            }
            if let check = routes?.verification[app] {
                if let application, check == .mixed || check == .mismatched {
                    Button {
                        diagnosing = DiagnosisSubject(id: application.id, name: application.name, target: app)
                    } label: {
                        HStack(spacing: 3) {
                            verificationLabel(check)
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }.buttonStyle(.plain).disabled(switching).help("诊断此应用的全部连接")
                } else {
                    verificationLabel(check)
                }
            }
        }.frame(width: compact ? 160 : 136, alignment: .leading)
    }

    private func verificationLabel(_ check: RouteVerification) -> some View {
        let status: (String, String, Color)
        switch check {
        case .waiting: status = ("等待新连接", "clock", .secondary)
        case .matched: status = (demo ? "模拟已匹配" : "新连接已匹配", "checkmark.circle", .green)
        case .mixed: status = ("部分新连接不符", "exclamationmark.triangle", .orange)
        case .mismatched: status = ("新连接不符", "exclamationmark.triangle", .orange)
        case .unobserved: status = ("未观察到新连接", "questionmark.circle", .secondary)
        }
        return Label(status.0, systemImage: status.1).font(.caption).foregroundStyle(status.2)
            .help("仅核对切换后能归属到此应用的新连接。可在应用中发起请求后刷新。")
    }

    private func routeMenu(_ app: ClashTarget, state: ClashSelection?, choices: [ClashGroup]) -> some View {
        Menu {
            Button("临时分流…") {
                if compact { network.openCenter(app, temporaryFocus: true) }
                else { routing = RouteEditor(target: app, group: nil, temporary: true) }
            }
            Divider()
            if let state {
                routeChoice("PASS", state: state)
                routeChoice("DIRECT", state: state)
            } else if !choices.isEmpty {
                Button("直连…") { routing = RouteEditor(target: app, group: "DIRECT") }
            }
            if !choices.isEmpty {
                Section(state == nil ? "选择后需接入此应用" : "仅切换此应用") {
                    ForEach(choices) { group in
                        if let state {
                            routeChoice(group.name, state: state)
                        } else {
                            Button(group.name) { routing = RouteEditor(target: app, group: group.name) }
                        }
                    }
                }
            }
            Divider()
            if let state, let undo = state.undo {
                Button("撤销至「\(policy(undo))」…") {
                    duration = nil
                    pending = .policy(RouteChange(selection: state, group: undo))
                }
            }
            if compact {
                Button("在规则中心查看…") { network.openCenter(app) }
            } else {
                Button("域名分流…") { routing = RouteEditor(target: app, group: nil, domains: true) }
                Button("断开此应用的 Clash 连接…") { Task { await previewReconnect(app) } }
                Button(state == nil ? "设置独立分流…" : "更多节点与设置…") {
                    routing = RouteEditor(target: app, group: nil)
                }
            }
        } label: {
            Text(state.map { policy($0.current) } ?? "选择分组…").lineLimit(1)
        }.frame(width: compact ? 160 : 136).disabled(switching || reading)
            .help("设置应用默认策略或域名分流。域名规则优先，已有连接保留原路径。")
    }

    private func routeChoice(_ name: String, state: ClashSelection) -> some View {
        Button {
            duration = nil
            pending = .policy(RouteChange(selection: state, group: name))
        } label: {
            if state.current == name {
                Label(policy(name), systemImage: "checkmark")
            } else {
                Text(policy(name))
            }
        }.disabled(state.current == name)
    }

    private func apply(_ change: RouteChange, duration: TemporaryDuration? = nil) async {
        switching = true
        defer { switching = false; refreshID += 1 }
        let app = change.selection.target
        do {
            let result: ClashSelection
            if let duration {
                result = try await network.temporary.change(change.selection, to: change.group, duration: duration)
            } else {
                result = try await clash.change(change.selection, to: change.group, confirmed: true)
            }
            if compact { network.revision += 1 }
            notice = "\(app.name) · " + (demo ? "已模拟切换" : "已确认新连接策略") + " · " + policy(result.current)
        } catch ClashError.unverified {
            notice = "无法确认切换结果，请核对 Clash 当前选择。"
        } catch {
            notice = "未切换，请检查 Clash 状态及此应用的独立分流设置。"
        }
    }

    private func previewReconnect(_ app: ClashTarget) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        do {
            let plan = try await clash.prepareReconnect(app)
            if plan.count == 0 { notice = "\(app.name) · 没有可核实归属的 Clash 连接。" }
            else { pending = .reconnect(plan) }
        } catch { notice = "无法读取 Clash 连接，未执行断开。" }
    }

    private func reconnect(_ plan: ReconnectPlan) async {
        switching = true
        defer { switching = false; refreshID += 1 }
        do {
            let result = try await clash.reconnect(plan, confirmed: true)
            let outcome = demo ? "模拟断开" : "已确认结束"
            notice = "\(plan.target.name) · \(outcome) \(result.closed) 条，跳过 \(result.skipped) 条，仍在连接 \(result.remaining) 条。"
        } catch ClashError.unverified {
            notice = "无法核验断开结果，请刷新检查。"
        } catch {
            notice = "复核连接失败，未执行断开。"
        }
    }

    private func proxySummary(_ proxies: SystemProxies) -> String {
        var parts = [String]()
        for setting in proxies.settings {
            let same = proxies.settings.filter { $0.endpoint == setting.endpoint }
            if same.first?.kind == setting.kind {
                parts.append(same.map(\.kind).joined(separator: " / ") + "  " + setting.endpoint)
            }
        }
        if proxies.automatic { parts.append("自动配置") }
        if proxies.incomplete { parts.append("配置不完整或不可用") }
        return parts.isEmpty ? "未启用手动代理" : parts.joined(separator: "   ·   ")
    }

    private func proxyInfo(_ proxies: SystemProxies) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系统代理").font(.headline)
            ForEach(proxies.settings, id: \.kind) { setting in
                LabeledContent(setting.kind, value: setting.endpoint).textSelection(.enabled)
            }
            if proxies.automatic { Text("自动配置或自动发现已启用，未执行自动配置脚本。") }
            Text("只核对 TCP 对端的 IP 和端口。匹配仅说明地址一致，未确认的连接仍可能使用应用内代理或自动分流。")
            Text("本机连接会尽量显示对端进程名。隧道接口只代表本机路径，无法判断最终出口。")
            Text("连接仅供本次查看，不写入历史。").foregroundStyle(.secondary)
        }.frame(width: 320).padding(18)
    }
}

private extension ClashRoute {
    var nodeLabel: String { node == "DIRECT" ? "直连" : node }
    var description: String { (groups + [nodeLabel]).joined(separator: " → ") }
}

struct ConnectionLine: View {
    let connection: AppConnection?
    let route: ClashRoute?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if connection != nil {
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.medium)).frame(width: 14, height: 16)
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(expanded ? "收起详情" : "查看本机地址、进程和完整分组路径")
                } else {
                    Color.clear.frame(width: 14, height: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(connection.map(interface) ?? "应用匹配")
                    if let connection {
                        Text(connection.socket.transport).font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(width: 108, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(connection?.peer ?? "—").monospacedDigit().textSelection(.enabled)
                    if let connection {
                        let extra = [connection.localPeer, connection.proxies.isEmpty ? nil : connection.proxies.joined(separator: " / ")]
                            .compactMap { $0 }.joined(separator: " · ")
                        if !extra.isEmpty {
                            Text(extra).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }.frame(width: 200, alignment: .leading)
                Text(route?.groups.first ?? "—")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(route?.nodeLabel ?? "未确认")
                    .foregroundStyle(route == nil ? Color.secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout)
                .help(route?.description ?? "未确认不代表直连")
            if expanded, let connection {
                Text("\(connection.socket.process) · PID \(String(connection.socket.pid))    本机 \(connection.local)")
                    .textSelection(.enabled).font(.callout).foregroundStyle(.secondary).padding(.leading, 24)
                if let route {
                    Text(route.description).textSelection(.enabled).font(.callout).padding(.leading, 24)
                }
            }
        }.padding(.vertical, 8)
    }

    private func interface(_ connection: AppConnection) -> String {
        if connection.socket.interface.isEmpty { return "未知" }
        if connection.interfaceType.isEmpty { return connection.socket.interface }
        return connection.interfaceType + " · " + connection.socket.interface
    }
}

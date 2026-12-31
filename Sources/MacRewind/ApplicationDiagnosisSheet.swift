import SwiftUI
import AppNetwork
import ClashControl

struct DiagnosisSubject: Identifiable {
    let id: Int32
    let name: String
    let target: ClashTarget?
}

@MainActor
struct ApplicationDiagnosisSheet: View {
    let network: NetworkMenu
    let app: DiagnosisSubject
    @Environment(\.dismiss) private var dismiss
    @State private var local: [AppConnection]?
    @State private var running = true
    @State private var report: ApplicationDiagnosis?
    @State private var sampled: Date?
    @State private var busy = false
    @State private var switching = false
    @State private var preview: ApplicationDiagnosis?
    @State private var showSystem = false
    @State private var showDomains = false
    @State private var simulateOld = false
    @State private var message = ""
    @State private var revision = 0
    @State private var observing = false
    @State private var since: Date?
    @State private var tab = Tab.policy

    private enum Tab { case policy, differences, local }
    private var differences: [DiagnosedConnection] { report?.differences ?? [] }
    private var disabled: Bool { busy || switching || preview != nil || observing }
    private var policy: String {
        if let name = report?.status?.selection?.current { return scenePolicy(name) }
        return report?.status == nil ? "未核实" : "未独立分流"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(app.name) · 网络诊断").font(.title2.weight(.semibold)).lineLimit(1)
                    Text(app.target?.path ?? "PID \(String(app.id))").font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if network.demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                if busy || switching { ProgressView().controlSize(.small) }
                if let sampled {
                    Text(sampled, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                }
                if let report, report.traffic != nil {
                    Button(observing ? "停止观察" : "观察新连接") {
                        busy = true
                        if observing {
                            observing = false
                            revision += 1
                        } else {
                            since = Date()
                            observing = true
                            tab = .policy
                            message = ""
                            revision += 1
                        }
                    }.disabled(preview != nil || switching || (busy && !observing))
                        .help("约 15 秒内每 2 秒复测一次，请在目标应用中发起请求。")
                }
                Button { restart() } label: {
                    Label("重新诊断", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(disabled)
            }.padding(.horizontal, 20).frame(height: 68)
            Divider()
            if let preview {
                reconnectPreview(preview)
            } else if sampled != nil {
                overview
                Divider()
                HStack(spacing: 12) {
                    Picker("查看内容", selection: $tab) {
                        Text("策略核验 (\(report?.connections.count ?? 0))").tag(Tab.policy)
                        Text("策略不同 (\(differences.count))").tag(Tab.differences)
                        Text("本机连接 (\(local?.count ?? 0))").tag(Tab.local)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 372)
                    Spacer()
                    if network.demo && report?.connections.contains(where: { $0.rule == nil }) == true {
                        Toggle("模拟旧连接", isOn: Binding(get: { simulateOld }, set: { enabled in
                            simulateOld = enabled
                            restart()
                        })).toggleStyle(.checkbox).disabled(disabled)
                    }
                    if let target = app.target {
                        Button("域名分流…") { showDomains = true }.disabled(disabled)
                            .help("核对 \(target.name) 的域名例外")
                    }
                    Button("系统诊断…") { showSystem = true }.disabled(disabled)
                }.padding(.horizontal, 20).frame(height: 48)
                if tab == .local { localDetails }
                else { policyDetails(tab == .differences ? differences : report?.connections ?? []) }
            } else {
                ProgressView("正在读取应用连接与策略…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 844, height: 568)
        .task(id: revision) { await run() }
        .interactiveDismissDisabled(switching)
        .sheet(isPresented: $showSystem, onDismiss: { restart() }) {
            DiagnosticsSheet(session: network.session, controller: network.controller)
        }
        .sheet(isPresented: $showDomains, onDismiss: { restart() }) {
            if let target = app.target {
                DomainSheet(target: target, demo: network.demo, controller: network.controller)
            }
        }
    }

    private var overview: some View {
        let finding = assessment
        let nodes = report?.nodes.map(scenePolicy).joined(separator: "、") ?? ""
        let matched = report.map { "\($0.matchedCount) / \($0.comparableCount)" } ?? "—"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: finding.0).font(.title2).foregroundStyle(finding.1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(finding.2).font(.headline)
                    Text(finding.3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            HStack(spacing: 18) {
                metric("默认策略", policy).frame(width: 154, alignment: .leading)
                metric("策略相符 / 可核验", report?.comparableCount == 0 ? "—" : matched)
                metric("域名命中", report?.traffic == nil ? "—" : String(report?.domainCount ?? 0))
                metric("未核实", report?.traffic == nil ? "—" : String(report?.unknownCount ?? 0))
                metric("实际节点", nodes.isEmpty ? "未观察到" : nodes).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 20).padding(.vertical, 14).background(Color.primary.opacity(0.035))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium).monospacedDigit().lineLimit(1).help(value)
        }
    }

    private var assessment: (String, Color, String, String) {
        let info = "info.circle.fill", warning = "exclamationmark.triangle.fill"
        if !running {
            return (info, .secondary, "未找到正在运行的应用", "请启动该应用后重新诊断。")
        }
        guard let report else {
            return (info, .secondary, "仅可查看本机连接", "不能可靠确定此应用的分流身份，未核对 Clash 策略。")
        }
        let rejected = report.connections.filter(\.rejected).count
        if rejected > 0 {
            return (warning, .orange, "有 \(rejected) 条连接被 Clash 拒绝", "请检查 REJECT 或 REJECT-DROP 规则。即使路径符合策略，请求也可能被阻止。")
        }
        if let fault = report.policyError {
            switch fault {
            case .notRuleMode: return (warning, .orange, "Clash 未使用规则模式", "请切换到规则模式后重新诊断。")
            case .noProcess: return (warning, .orange, "Clash 进程识别未开启", "请在 Clash 中启用进程识别，以核实应用分流。")
            case .conflict: return (warning, .orange, "应用分流配置冲突", "请检查安装路径、专属策略组及进程规则是否仍匹配。")
            case .denied: return (warning, .orange, "无法访问 Clash 控制接口", "请检查本机控制接口权限。仍可查看本机连接。")
            default: return (info, .secondary, "无法核实 Clash 策略", "请检查 Clash Verge 是否运行。不使用 Clash 时可直接查看本机连接和系统诊断。")
            }
        }
        if report.traffic == nil {
            return (warning, .orange, "Clash 活动连接读取失败", "当前只能核对策略设置，请检查本机控制接口后重试。")
        }
        if report.status?.stale == true {
            return (warning, .orange, "域名规则未能核实", report.rulesReadable ?
                "已保存的规则和 Clash 运行状态不一致。请核对目标节点、重新激活订阅并复测。" :
                "无法读取受管脚本，请在域名分流面板核对自定义规则。")
        }
        if report.connections.isEmpty && report.incomplete == 0 {
            return (info, .secondary, local?.isEmpty == true ? "暂未观察到活动连接" : "未观察到可归属的 Clash 连接",
                    "请在该应用内发起新请求后重新诊断。未观察到连接不能证明应用已断网或正在直连。")
        }
        if report.status?.selection == nil {
            return (info, .secondary, "未接入独立分流", "当前只展示观察到的路径和节点。若需指定应用策略，请在规则中心设置独立分流。")
        }
        if !differences.isEmpty {
            let old = report.olderCount
            let detail = old == 0 ? "请发起新请求，核对域名例外及更高优先级的规则。" :
                "其中 \(old) 条在上次确认切换前建立，可能仍沿用原路径。建议先观察新连接，再决定是否断开旧连接。"
            return (warning, .orange, "\(differences.count) 条连接与当前策略不同", detail)
        }
        if report.unknownCount != 0 {
            return (info, .secondary, "有 \(report.unknownCount) 条连接无法核实", "部分连接缺少可靠的域名、时间或归属信息，未计入策略匹配比例。")
        }
        return ("checkmark.circle.fill", .green, "已核验的连接符合当前策略",
                "核对的是 Clash 连接路径。网站或应用仍不可用时，可继续检查系统代理、DNS 和网站响应。")
    }

    private func policyDetails(_ rows: [DiagnosedConnection]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("域名 / 建立时间").frame(width: 202, alignment: .leading)
                Text("预期策略").frame(width: 158, alignment: .leading)
                Text("实际节点 / 分组路径").frame(maxWidth: .infinity, alignment: .leading)
                Text("核验结果").frame(width: 116, alignment: .leading)
            }.font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(tab == .differences ? "没有已确认的策略差异" : "暂无可展示的 Clash 连接",
                                       systemImage: "network")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.host ?? "未取得域名").fontWeight(.medium).truncationMode(.middle)
                                        .help(row.host ?? "连接未携带可识别的域名")
                                    HStack(spacing: 6) {
                                        Text(row.started, format: .dateTime.month().day().hour().minute().second())
                                            .monospacedDigit().foregroundStyle(.secondary)
                                        if let since, row.started > since {
                                            Text("新").font(.caption).foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }.frame(width: 202, alignment: .leading)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.expected.map(scenePolicy) ?? "—").help(row.expected ?? "未核实")
                                    Text(row.rule?.domain ?? (row.expected == nil ? "未核实" : "应用默认"))
                                        .foregroundStyle(.secondary).truncationMode(.middle)
                                }.frame(width: 158, alignment: .leading)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(scenePolicy(row.route.node)).help(row.route.node)
                                        .foregroundStyle(row.rejected ? Color.orange : .primary)
                                    let chain = row.route.groups.joined(separator: " → ")
                                    Text(chain.isEmpty ? "—" : chain).foregroundStyle(.secondary).help(chain)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                verdict(row.verdict).frame(width: 116, alignment: .leading)
                            }.lineLimit(1).font(.callout).padding(.vertical, 10).textSelection(.enabled)
                            Divider().opacity(0.55)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.horizontal, 20)
    }

    @ViewBuilder private func verdict(_ value: DiagnosedConnection.Verdict) -> some View {
        switch value {
        case .matched: Label("默认相符", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .domain: Label("域名命中", systemImage: "globe").foregroundStyle(.green)
        case .following: Label("跟随规则", systemImage: "arrow.triangle.branch").foregroundStyle(.secondary)
        case .older: Label("切换前建立", systemImage: "clock").foregroundStyle(.orange)
        case .different: Label("策略不同", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .unknown: Label("未核实", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var localDetails: some View {
        if let local, !local.isEmpty {
            let tcp = local.filter { $0.socket.transport == "TCP" }.count
            let proxies = local.filter { !$0.proxies.isEmpty }.count
            let tunnels = local.filter(\.tunnel).count
            VStack(alignment: .leading, spacing: 10) {
                Text("TCP \(tcp)    UDP \(local.count - tcp)    匹配代理端点 \(proxies)    隧道接口 \(tunnels)")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Text("接口 / 协议").frame(width: 132, alignment: .leading)
                    Text("对端").frame(width: 200, alignment: .leading)
                    Text("Clash 分组").frame(maxWidth: .infinity, alignment: .leading)
                    Text("实际节点").frame(maxWidth: .infinity, alignment: .leading)
                }.foregroundStyle(.secondary).font(.callout)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(local) { row in
                            let s = row.socket
                            let route = report?.traffic?.route(transport: s.transport, localIP: s.localIP,
                                localPort: s.localPort, peerIP: s.peerIP, peerPort: s.peerPort, bundlePath: app.target?.path)
                            ConnectionLine(connection: row, route: route)
                            Divider().opacity(0.55)
                        }
                    }
                }
            }.padding(.horizontal, 20)
        } else {
            ContentUnavailableView(local == nil ? "无法读取本机连接" : "未观察到本机连接", systemImage: "network",
                description: Text(local == nil ? "请检查 nettop 的读取权限后重试。" : "请在应用内发起新请求后复测。"))
        }
    }

    private func reconnectPreview(_ snapshot: ApplicationDiagnosis) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("仅断开以下 \(snapshot.differences.count) 条策略不同的连接？").font(.headline)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(network.demo ? "本次仅模拟断开，不影响本机应用。" :
                     "断开可能中断下载或通话，且无法撤销。确认时会重新核对应用、策略、域名和连接身份，跳过已变化的连接。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20)
            policyDetails(snapshot.differences)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(preview != nil ? "返回" : "关闭") {
                if preview != nil { preview = nil } else { dismiss() }
            }.keyboardShortcut(.cancelAction).disabled(switching)
            if let preview {
                Text("是否自动重连由目标应用决定。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                let count = preview.differences.count
                Button(network.demo ? "模拟断开 \(count) 条连接" : "断开 \(count) 条连接", role: .destructive) {
                    switching = true
                    Task { await reconnect(preview) }
                }.disabled(switching)
            } else {
                Text(footnote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !differences.isEmpty && running {
                    Button("仅断开策略不同的 \(differences.count) 条连接…") { preview = report }
                        .fixedSize().disabled(disabled)
                        .help("先核对要断开的连接。是否自动重连由目标应用决定。")
                }
            }
        }.padding(.horizontal, 20).frame(minHeight: 54)
    }

    private var footnote: String {
        if !message.isEmpty { return message }
        if let since {
            let rows = report?.connections.filter { $0.started > since } ?? []
            let count = rows.filter(\.differs).count
            return (observing ? "请在目标应用发起请求。观察中" : "观察已结束") + " · 当前仍活跃的新连接 \(rows.count) 条，其中 \(count) 条与策略不同。"
        }
        if local == nil && sampled != nil { return "本机连接采样失败，请检查 nettop 读取权限。" }
        if let since = report?.switchedAt, !simulateOld {
            return "上次确认默认策略切换于 \(since.formatted(date: .abbreviated, time: .standard))。仅对比本次运行内的切换。"
        }
        return "本机与 Clash 的连接分别统计。诊断只读，未核实的连接不代表直连。"
    }

    private func restart() {
        busy = true
        message = ""
        observing = false
        since = nil
        revision += 1
    }

    private func run() async {
        repeat {
            await sample()
            guard !Task.isCancelled, observing, let since else { return }
            if Date().timeIntervalSince(since) >= 15 || report?.traffic == nil {
                observing = false
                return
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        } while !Task.isCancelled
    }

    private func sample() async {
        busy = true
        defer { if !Task.isCancelled { busy = false } }
        let reader = Task.detached(priority: .userInitiated) { [demo = network.demo] in
            try? ConnectionReader.read(demo: demo)
        }
        var result: ApplicationDiagnosis?
        if let target = app.target {
            result = await network.controller.diagnose(target, simulateOld: simulateOld)
        }
        let snapshot = await reader.value
        guard !Task.isCancelled else { return }
        let owners = snapshot?.apps.filter { candidate in
            guard candidate.isApplication else { return false }
            if let target = app.target { return network.target(candidate) == target }
            return candidate.id == app.id && candidate.name == app.name
        }
        running = owners?.isEmpty != true
        local = owners?.flatMap(\.connections)
        report = result
        if sampled == nil && result?.connections.isEmpty != false { tab = .local }
        sampled = Date()
    }

    private func reconnect(_ snapshot: ApplicationDiagnosis) async {
        defer { switching = false }
        let outcome: String
        do {
            let result = try await network.controller.reconnectDifferences(snapshot, confirmed: true)
            outcome = (network.demo ? "已模拟断开" : "已断开") +
                " \(result.closed) 条，跳过 \(result.skipped) 条，仍未断开 \(result.remaining) 条。已重新诊断。"
        } catch ClashError.conflict {
            outcome = "连接或策略已变化，已停止操作。请核对最新结果后再试。"
        } catch {
            outcome = "无法确认断开结果，请检查 Clash 连接。"
        }
        preview = nil
        tab = .policy
        since = nil
        if simulateOld { simulateOld = false }
        await sample()
        message = outcome
    }
}

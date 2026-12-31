import SwiftUI
import ClashControl

@MainActor
struct DomainSheet: View {
    let target: ClashTarget
    let demo: Bool
    let controller: ClashController
    @Environment(\.dismiss) private var dismiss
    @State private var saved = [DomainRule]()
    @State private var draft = [DomainRule]()
    @State private var status: DomainStatus?
    @State private var activity = [DomainActivity]()
    @State private var showActivity = false
    @State private var filter = ""
    @State private var editing: DomainRule?
    @State private var showDefault = false
    @State private var preview: DomainPlan?
    @State private var undo: DomainPlan?
    @State private var reversing = false
    @State private var discarding = false
    @State private var manual = false
    @State private var busy = false
    @State private var message = ""
    @State private var error = ""

    private var dirty: Bool { draft != saved }
    private var unavailable: Bool { busy || preview != nil }
    private var options: [String] { status?.options ?? ["DIRECT"] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "globe").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(target.name) · 域名分流").font(.title2.weight(.semibold)).lineLimit(1)
                    Text(target.path).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(target.path)
                }
                if demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let selection = status?.selection {
                    Button("默认策略 · " + scenePolicy(selection.current)) { showDefault = true }
                        .lineLimit(1).frame(maxWidth: 185).disabled(unavailable || dirty)
                        .help("修改未命中域名规则时的应用策略")
                }
                Button { Task { await refresh() } } label: {
                    Label("重新检查", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(unavailable)
            }.padding(.horizontal, 20).frame(height: 72)
            Divider()
            if let preview {
                previewBody(preview)
            } else {
                HStack {
                    Picker("查看内容", selection: $showActivity) {
                        Text("域名规则 (\(draft.count))").tag(false)
                        Text("活动域名").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 232)
                    Spacer()
                    if showActivity {
                        TextField("搜索活动域名", text: $filter).textFieldStyle(.roundedBorder).frame(width: 205)
                    } else {
                        Button { add() } label: { Label("添加规则", systemImage: "plus") }
                            .disabled(draft.count >= 128)
                    }
                }.padding(.horizontal, 20).frame(height: 50).disabled(busy)
                if showActivity {
                    activityBody
                } else {
                    rulesBody
                }
            }
            Divider()
            footer
        }
        .frame(width: 800, height: 548)
        .interactiveDismissDisabled(busy || dirty || preview != nil)
        .task { await refresh() }
        .onChange(of: showActivity) { _, visible in
            filter = ""
            if visible { Task { await refresh() } } else { activity = [] }
        }
        .sheet(item: $editing) { rule in
            DomainRuleEditor(original: rule, rules: draft, options: options) { updated in
                draft.removeAll { $0.id == rule.id }
                draft.append(updated)
                draft = DomainRule.ordered(draft)
                showActivity = false
                message = ""
            }
        }
        .sheet(isPresented: $showDefault, onDismiss: { Task { await refresh() } }) {
            ClashSheet(target: target, demo: demo, controller: controller, applications: [target], requestedGroup: nil)
        }
        .alert("放弃未保存的域名规则？", isPresented: $discarding) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃", role: .destructive) { dismiss() }
        }
    }

    private var rulesBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("精确域名优先，其次匹配最长的域名后缀。其余连接沿用应用默认策略。")
                .foregroundStyle(.secondary)
            if manual {
                Label("无法自动管理此扩展脚本。可复制分流函数，手动合并到自定义脚本。", systemImage: "lock")
                    .foregroundStyle(.orange)
            } else if status?.stale == true {
                Label("保存的规则与 Clash 不一致。请重新激活订阅后检查，缺失的节点可改用策略组。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if draft.isEmpty {
                ContentUnavailableView {
                    Label("还没有域名规则", systemImage: "globe")
                } description: {
                    Text("手动添加域名，或从「活动域名」中选择当前连接。")
                } actions: {
                    Button("添加规则") { add() }.buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 10) {
                    Text("启用").frame(width: 42)
                    Text("域名").frame(maxWidth: .infinity, alignment: .leading)
                    Text("匹配方式").frame(width: 85, alignment: .leading)
                    Text("目标策略").frame(width: 160, alignment: .leading)
                    Text("状态").frame(width: 78, alignment: .leading)
                    Spacer().frame(width: 69)
                }.font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(draft) { rule in
                            ruleRow(rule)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 20).padding(.bottom, 10).disabled(busy)
    }

    private func ruleRow(_ rule: DomainRule) -> some View {
        HStack(spacing: 10) {
            Toggle("启用 \(rule.domain)", isOn: Binding(get: { rule.enabled }, set: { value in
                guard let i = draft.firstIndex(where: { $0.id == rule.id }) else { return }
                draft[i] = DomainRule(id: rule.id, domain: rule.domain, match: rule.match,
                                      choice: rule.choice, enabled: value)
                message = ""
            })).labelsHidden().toggleStyle(.switch).controlSize(.small).frame(width: 42)
            Text(rule.domain).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(rule.domain)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(rule.match.label).frame(width: 85, alignment: .leading)
            Text(scenePolicy(rule.choice)).lineLimit(1).help(rule.choice).frame(width: 160, alignment: .leading)
            Group {
                if !saved.contains(rule) { Text("待保存").foregroundStyle(Color.accentColor) }
                else if status == nil { Text("未核实").foregroundStyle(.secondary) }
                else if !rule.enabled && status?.runningGroups.contains(rule.group) == true {
                    Text("待停用").foregroundStyle(.orange)
                }
                else if !rule.enabled { Text("已停用").foregroundStyle(.secondary) }
                else if status?.active.contains(rule.id) == true { Text("已加载").foregroundStyle(.green) }
                else { Text("未生效").foregroundStyle(.orange) }
            }.frame(width: 78, alignment: .leading)
            HStack(spacing: 14) {
                Button { editing = rule } label: { Image(systemName: "pencil") }.help("编辑规则")
                Button {
                    draft.removeAll { $0.id == rule.id }
                    message = ""
                } label: { Image(systemName: "trash") }.help("删除规则，保存后生效")
            }.buttonStyle(.borderless).frame(width: 69)
        }.padding(.vertical, 11)
    }

    private var activityBody: some View {
        let visible = activity.filter { filter.isEmpty || $0.host.localizedCaseInsensitiveContains(filter) }
        let active = saved.filter { status?.active.contains($0.id) == true }
        return VStack(alignment: .leading, spacing: 10) {
            Text("只查看此应用当前可识别的 Clash 连接。域名不写入历史，已建立的连接可能沿用旧策略。")
                .foregroundStyle(.secondary)
            if visible.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "暂无可识别的活动域名" : "没有匹配的域名", systemImage: "network",
                    description: Text("在该应用中访问网站后，点击「重新检查」。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { row in
                            let hit = DomainRule.matching(row.host, in: active)
                            let exact = draft.first { $0.match == .exact && $0.domain == row.host }
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.host).fontWeight(.medium).textSelection(.enabled)
                                    if let hit, row.selector == hit.group,
                                       (row.route.groups.first ?? row.route.node) == hit.choice {
                                        Text("命中 · \(hit.domain)").foregroundStyle(.green)
                                    } else {
                                        Text(row.selector == nil ? "未观察到专属域名规则" : "未核实当前规则")
                                            .foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("策略组 · " + (row.route.groups.isEmpty ? "—" : row.route.groups.joined(separator: " → ")))
                                    Text("实际节点 · " + scenePolicy(row.route.node)).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Button(exact == nil ? "添加规则…" : "编辑规则…") {
                                    if let exact { editing = exact } else { add(row.host) }
                                }.disabled(exact == nil && draft.count >= 128)
                            }.padding(.vertical, 12)
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 20).padding(.bottom, 10).disabled(busy)
    }

    private func previewBody(_ plan: DomainPlan) -> some View {
        let old = reversing ? plan.after : plan.before
        let new = reversing ? plan.before : plan.after
        return VStack(alignment: .leading, spacing: 12) {
            Text(reversing ? "撤销上次域名分流修改" : "确认域名分流变更").font(.title3.weight(.semibold))
            Text(demo ? "仅更新演示数据，不改动本机设置。" :
                "将修改 Clash Verge 全局扩展脚本 Script.js，影响使用该脚本的所有订阅。保存后需在 Clash Verge 重新激活订阅。已有连接不会断开。")
                .foregroundStyle(.secondary)
            if plan.registeringApp {
                Label(reversing ? "撤销也会移除此应用的独立分流。" : "首次保存将同时接入此应用的独立分流，默认跟随规则。",
                      systemImage: "info.circle")
            }
            if !demo {
                Text("脚本会保存应用路径、域名和目标策略。订阅中缺失的策略或仅动态加载的节点会被跳过。")
                    .foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(old.filter { !new.contains($0) }) { rule in previewRow(rule, removing: true) }
                    ForEach(new.filter { !old.contains($0) }) { rule in previewRow(rule, removing: false) }
                }.textSelection(.enabled)
            }
        }.padding(20)
    }

    private func previewRow(_ rule: DomainRule, removing: Bool) -> some View {
        HStack {
            Text(removing ? "移除" : "新增").foregroundStyle(removing ? Color.red : .green)
            Text(rule.domain).frame(maxWidth: .infinity, alignment: .leading)
            Text(rule.match.label).frame(width: 86, alignment: .leading)
            Text(scenePolicy(rule.choice)).frame(maxWidth: .infinity, alignment: .leading)
            Text(rule.enabled ? "启用" : "停用")
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(preview == nil ? "关闭" : "返回") {
                if preview != nil { preview = nil; error = "" }
                else if dirty { discarding = true }
                else { dismiss() }
            }.keyboardShortcut(.cancelAction)
            if !error.isEmpty {
                Text(error).foregroundStyle(.orange).textSelection(.enabled)
            } else if !message.isEmpty {
                Text(message).foregroundStyle(.secondary)
            } else if dirty && preview == nil {
                Text("有未保存的变更").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let preview {
                Button(reversing ? "确认撤销" : demo ? "确认模拟保存" : "确认写入脚本") {
                    Task { await apply(preview) }
                }.buttonStyle(.borderedProminent)
            } else if manual {
                Button("复制分流函数", action: copySnippet).disabled(draft.isEmpty)
            } else {
                if !demo && (status?.stale == true || undo != nil || !message.isEmpty) {
                    Button("打开 Clash Verge") {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if let undo, !dirty {
                    Button("撤销上次保存…") { reversing = true; preview = undo; error = ""; message = "" }
                }
                Button("预览保存…") { Task { await prepare() } }
                    .buttonStyle(.borderedProminent).disabled(!dirty)
            }
        }.font(.callout).disabled(busy).padding(.horizontal, 20).frame(minHeight: 60)
    }

    private func add(_ host: String = "") {
        editing = DomainRule(domain: host, match: host.isEmpty ? .suffix : .exact, choice: "")
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = ""
        if !dirty {
            do {
                let current = try await controller.domainRules(target)
                if undo?.after != current { undo = nil }
                saved = current
                draft = current
                manual = false
            } catch {
                manual = true
                if error as? ClashError != .customScript { self.error = reason(error) }
            }
        }
        do {
            status = try await controller.domainStatus(target, rules: saved)
            if !dirty && !manual && status?.stale == false { message = "" }
        } catch {
            status = nil
            self.error = reason(error)
        }
        if showActivity {
            do { activity = try await controller.domainActivity(target) }
            catch { activity = []; self.error = reason(error) }
        }
    }

    private func prepare() async {
        busy = true
        defer { busy = false }
        reversing = false
        message = ""
        error = ""
        do { preview = try await controller.prepareDomains(target, expected: saved, rules: draft) }
        catch { self.error = reason(error) }
    }

    private func apply(_ plan: DomainPlan) async {
        busy = true
        do {
            try await controller.applyDomains(plan, undo: reversing, confirmed: true)
            saved = reversing ? plan.before : plan.after
            draft = saved
            undo = reversing ? nil : plan
            preview = nil
            busy = false
            await refresh()
            if demo { message = reversing ? "已撤销模拟修改。" : "已模拟保存，可在活动域名查看命中。" }
            else { message = (reversing ? "脚本已还原。" : "脚本已保存。") + "请重新激活订阅，再点「重新检查」。" }
        } catch {
            preview = nil
            busy = false
            self.error = reason(error)
        }
    }

    private func copySnippet() {
        do {
            let code = try ClashSetup.domainSnippet(target, rules: draft)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            message = "已复制此应用的函数，请手动合并并在 main 中调用 macRewindRules。"
            error = ""
        } catch { self.error = reason(error) }
    }

    private func reason(_ error: Error) -> String {
        switch error as? ClashError {
        case .unavailable, .denied: return "无法连接本机 Clash Verge，请检查内核状态和控制权限。"
        case .notRuleMode, .noProcess: return "请在 Clash Verge 打开规则模式和进程识别。"
        case .file: return "脚本不可用或超过大小限制，请检查 Script.js 和目录权限。"
        case .customScript: return "已保留自定义脚本，请重新打开面板。"
        case .missing: return "策略组或节点已失效，请重新检查并编辑规则。"
        case .unverified: return "无法核实脚本写入结果，请检查 Script.js 后重试。"
        default: return "规则或应用路径冲突，请重新打开面板核对。"
        }
    }
}

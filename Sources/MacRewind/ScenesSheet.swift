import SwiftUI
import ClashControl

@MainActor
struct ScenesSheet: View {
    let network: NetworkMenu
    @State private var selected: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var editing: NetworkScene?
    @State private var deleting = false
    @State private var preview: ScenePlan?
    @State private var undoing = false
    @State private var applying = false
    @State private var loading = false
    @State private var revision = 0
    @State private var message = ""
    @State private var problem = ""

    private var library: SceneLibrary { network.library }
    private var current: NetworkScene? {
        library.scenes.first { $0.id == selected } ?? library.scenes.first
    }
    private var plan: ScenePlan? { undoing ? library.undo : preview }

    init(network: NetworkMenu, selected: UUID?) {
        self.network = network
        _selected = State(initialValue: selected ?? network.library.scenes.first?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("网络场景").font(.title2.weight(.semibold))
                if network.demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                if applying || loading { ProgressView().controlSize(.small) }
                Button {
                    library.reload()
                    refresh()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }.disabled(loading || applying || undoing).keyboardShortcut("r")
                Button { editing = NetworkScene(name: "", rules: []) } label: {
                    Label("新建场景", systemImage: "plus")
                }.disabled(applying || undoing || library.readFailed)
            }.padding(.horizontal, 20).frame(height: 58)
            Divider()
            if library.readFailed {
                ContentUnavailableView("无法读取本机场景", systemImage: "exclamationmark.triangle",
                    description: Text("请检查 scenes.json 的内容和目录权限后刷新。原文件不会被覆盖。"))
            } else if current == nil && !undoing {
                ContentUnavailableView {
                    Label("还没有网络场景", systemImage: "square.stack.3d.up")
                } description: {
                    Text("先在规则中心接入应用的独立分流，再把多个应用的新连接策略保存为场景。")
                } actions: {
                    Button("新建场景") { editing = NetworkScene(name: "", rules: []) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 0) {
                    List(library.scenes, selection: $selected) { scene in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scene.name).fontWeight(.medium).lineLimit(1)
                            Text("\(scene.rules.count) 个应用").font(.callout).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).tag(scene.id).help(scene.name)
                    }.listStyle(.sidebar).scrollContentBackground(.hidden)
                        .frame(width: 185).background(Color.primary.opacity(0.045)).disabled(applying || undoing)
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(undoing ? "撤销「\(plan?.name ?? "")」" : current?.name ?? "")
                                .font(.title3.weight(.semibold)).lineLimit(1)
                            Spacer()
                            if let current, !undoing {
                                Button("编辑") { editing = current }
                                Button("删除…") { deleting = true }
                            }
                        }.disabled(applying)
                        Text(undoing ? "将恢复下列应用切换前的策略。若策略已变，会停止撤销。" :
                            "只影响这些应用的新连接。已有连接和共享分组保持原样。")
                            .foregroundStyle(.secondary)
                        if plan?.steps.contains(where: { $0.before.temporary != nil }) == true {
                            Text("确认后将结束所列应用的临时分流，即使策略相同。撤销会恢复临时分流前的策略。")
                                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if !problem.isEmpty && !undoing {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        comparison
                    }.padding(18)
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(applying)
                if !message.isEmpty {
                    Text(message).font(.callout).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if !library.readFailed {
                    if undoing {
                        Button("返回") { refresh() }.disabled(applying)
                    } else if library.undo != nil {
                        Button("预览撤销…") { undoing = true; message = "" }.disabled(applying || loading)
                    }
                    if let plan {
                        let changed = plan.steps.filter(\.requiresChange).count
                        Button(changed == 0 ? "策略已一致" : undoing ? "确认撤销" : network.demo ? "确认模拟切换" : "确认切换") {
                            applying = true
                            Task { await apply(plan) }
                        }.buttonStyle(.borderedProminent).disabled(changed == 0 || applying || loading)
                    }
                }
            }.padding(.horizontal, 20).frame(minHeight: 62)
        }
        .frame(width: 780, height: 500)
        .interactiveDismissDisabled(applying)
        .onChange(of: selected) { _, _ in refresh() }
        .task(id: revision) { await load() }
        .sheet(item: $editing) { draft in
            SceneEditor(network: network, draft: draft) { id in
                if selected == id { refresh() } else { selected = id }
            }
        }
        .alert("删除「\(current?.name ?? "")」？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                guard let current else { return }
                do {
                    try library.save(library.scenes.filter { $0.id != current.id })
                    selected = library.scenes.first?.id
                    refresh()
                } catch { message = "删除失败，请刷新场景并检查存储权限。" }
            }
        } message: {
            Text("只删除本机场景，不会改变 Clash 当前策略。")
        }
    }

    private var comparison: some View {
        let rows = plan?.steps.map { NetworkScene.Rule(target: $0.before.target, choice: $0.choice) } ?? current?.rules ?? []
        let states = plan?.steps.reduce(into: [ClashTarget: ClashSelection]()) { $0[$1.before.target] = $1.before } ?? [:]
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("应用").frame(maxWidth: .infinity, alignment: .leading)
                Text(undoing ? "上次切换后" : "当前策略").frame(width: 142, alignment: .leading)
                Spacer().frame(width: 18)
                Text(undoing ? "撤销后" : "场景策略").frame(width: 142, alignment: .leading)
            }.font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.target) { rule in
                        let app = rule.target
                        let before = states[app]?.current
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).fontWeight(.medium)
                                Text(app.id).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(app.path)
                            Text((states[app]?.temporary != nil ? "临时 · " : "") +
                                 (before.map(scenePolicy) ?? "—")).lineLimit(1).frame(width: 142, alignment: .leading)
                                .help(before.map(scenePolicy) ?? "无法核实")
                            Image(systemName: before == rule.choice ? "checkmark.circle.fill" : "arrow.right")
                                .foregroundStyle(before == rule.choice ? Color.green : .secondary).frame(width: 18)
                            Text(scenePolicy(rule.choice)).lineLimit(1).frame(width: 142, alignment: .leading)
                                .help(scenePolicy(rule.choice))
                        }.padding(.vertical, 10)
                        Divider().opacity(0.5)
                    }
                }
            }
        }
    }

    private func refresh() {
        undoing = false
        preview = nil
        message = ""
        problem = ""
        revision += 1
    }

    private func load() async {
        guard let current, !library.readFailed else { loading = false; return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let plan = try await network.controller.previewScene(current)
            if !Task.isCancelled { preview = plan }
        } catch {
            if !Task.isCancelled { problem = reason(error) }
        }
    }

    private func apply(_ plan: ScenePlan) async {
        defer { applying = false }
        let reversing = undoing
        do {
            let result = try await network.controller.applyScene(plan, confirmed: true)
            network.revision += 1
            refresh()
            if reversing {
                library.undo = result.failed.flatMap { plan.remaining(from: $0) }
            } else if result.appliedCount > 0 {
                library.undo = result.undo
            }
            let count = result.appliedCount
            if let failed = result.failed {
                let status = result.error == .unverified ? "结果未知，请核对 Clash" : "失败，已停止"
                message = "已核实 \(count) 项。\(failed.name) \(status)。"
            } else {
                message = reversing ? "已撤销 \(count) 项策略。" : "已切换并核实 \(count) 项策略。"
            }
        } catch {
            refresh()
            message = "未写入。\(reason(error))"
        }
    }

    private func reason(_ error: Error) -> String {
        switch error as? ClashError {
        case .unavailable, .denied: return "请检查 Clash Verge 的本机控制接口。"
        case .notRuleMode, .noProcess: return "请开启规则模式和进程识别。"
        case .missing: return "请检查应用是否接入独立分流。若临时分流的原策略已失效，请先恢复该节点或在「管理临时分流」中保留当前策略。"
        case .conflict: return "策略、节点或规则已变化，请刷新或编辑场景。"
        default: return "无法核实策略，请检查 Clash 后刷新。"
        }
    }
}

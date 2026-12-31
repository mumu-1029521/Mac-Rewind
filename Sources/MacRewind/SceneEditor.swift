import SwiftUI
import ClashControl

func scenePolicy(_ name: String) -> String {
    switch name {
    case "PASS": return "跟随规则"
    case "DIRECT": return "直连"
    default: return name
    }
}

@MainActor
struct SceneEditor: View {
    let network: NetworkMenu
    @State var draft: NetworkScene
    let saved: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [ClashTarget: ClashSelection] = [:]
    @State private var loading = true
    @State private var failed = false
    @State private var error = ""
    @State private var search = ""

    private var targets: [ClashTarget] {
        let apps = Set(choices.keys).union(draft.rules.map(\.target))
        return apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
            $0.id.localizedCaseInsensitiveContains(search) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var valid: Bool {
        draft.valid && draft.rules.allSatisfy { choices[$0.target]?.options.contains($0.choice) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(network.library.scenes.contains { $0.id == draft.id } ? "编辑场景" : "新建场景")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text("已选 \(draft.rules.count) 个应用").foregroundStyle(.secondary)
            }
            TextField("场景名称，如「工作模式」", text: $draft.name).textFieldStyle(.roundedBorder)
            Text("勾选要切换的应用，再选择新连接策略。未勾选的应用保持原样。")
                .foregroundStyle(.secondary)
            TextField("搜索已接入独立分流的应用", text: $search).textFieldStyle(.roundedBorder)
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if targets.isEmpty {
                ContentUnavailableView(search.isEmpty ? "没有可选的应用" : "没有匹配的应用", systemImage: "app.dashed",
                    description: Text(!search.isEmpty ? "请换一个名称搜索。" : failed ? "请启动 Clash Verge 并检查本地控制接口。" :
                        "请先启动目标应用，在规则中心接入独立分流，再回来刷新。"))
            } else {
                List(targets, id: \.self) { target in
                    editorRow(target).padding(.vertical, 4)
                }.listStyle(.bordered)
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if !loading && !draft.rules.isEmpty && !valid {
                Text("请填写名称，移除不可用或重复的应用，并检查策略。最多选择 64 个应用。")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("刷新应用") { Task { await refresh() } }.disabled(loading)
                Spacer()
                Button("保存场景", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!valid || loading)
            }
        }.padding(22).frame(width: 560, height: 466)
        .task { await refresh() }
    }

    private func editorRow(_ app: ClashTarget) -> some View {
        let rule = draft.rules.first { $0.target == app }
        let options = choices[app]
        return HStack {
            Toggle(isOn: Binding(get: { rule != nil }, set: { enabled in
                draft.rules.removeAll { $0.target == app }
                if enabled, let options { draft.rules.append(.init(target: app, choice: options.current)) }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).fontWeight(.medium).lineLimit(1)
                    Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.toggleStyle(.checkbox).help(app.path)
            Spacer()
            if let options {
                if let rule {
                    let available = options.options.contains(rule.choice)
                    Menu {
                        ForEach(Array(Set(options.options)).sorted(), id: \.self) { name in
                            Button { if let i = draft.rules.firstIndex(where: { $0.target == app }) {
                                draft.rules[i].choice = name
                            } } label: {
                                if name == rule.choice { Label(scenePolicy(name), systemImage: "checkmark") }
                                else { Text(scenePolicy(name)) }
                            }
                        }
                    } label: {
                        Text(available ? scenePolicy(rule.choice) : "策略已失效，请重新选择").lineLimit(1)
                    }.frame(width: 194)
                } else {
                    Text(scenePolicy(options.current)).lineLimit(1).foregroundStyle(.secondary)
                }
            } else {
                Text("无法核实分流，请取消勾选").foregroundStyle(.orange)
            }
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        let known = network.library.scenes.flatMap { $0.rules.map(\.target) } + draft.rules.map(\.target)
        let targets = Set(known + SceneLibrary.runningTargets(demo: network.demo))
        let routes = await network.controller.applicationRoutes(for: Array(targets))
        choices = routes.selections
        failed = routes.traffic == nil && routes.groups.isEmpty
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid else { return }
        var updated = network.library.scenes
        if updated.contains(where: { $0.id != draft.id && $0.name.caseInsensitiveCompare(draft.name) == .orderedSame }) {
            error = "已有同名场景，请换个名称。"
            return
        }
        if let i = updated.firstIndex(where: { $0.id == draft.id }) { updated[i] = draft }
        else { updated.append(draft) }
        do {
            try network.library.save(updated)
            saved(draft.id)
            dismiss()
        } catch ClashError.conflict {
            error = "场景列表已变化，请取消编辑，刷新后再试。"
        } catch { self.error = "未能保存场景，请检查本地存储权限。" }
    }
}

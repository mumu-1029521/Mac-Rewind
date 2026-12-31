import SwiftUI
import ClashControl

extension DomainRule.Match {
    var label: String { self == .exact ? "精确域名" : "含子域名" }
}

struct DomainRuleEditor: View {
    let original: DomainRule
    let rules: [DomainRule]
    let options: [String]
    let save: (DomainRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var host: String
    @State private var match: DomainRule.Match
    @State private var choice: String?
    @State private var filter = ""
    @FocusState private var focused: Bool

    init(original: DomainRule, rules: [DomainRule], options: [String], save: @escaping (DomainRule) -> Void) {
        self.original = original
        self.rules = rules
        self.options = options
        self.save = save
        _host = State(initialValue: original.domain)
        _match = State(initialValue: original.match)
        _choice = State(initialValue: options.contains(original.choice) ? original.choice : nil)
    }

    private var duplicate: Bool {
        guard let domain = DomainRule.normalized(host) else { return false }
        return rules.contains { $0.id != original.id && $0.domain == domain && $0.match == match }
    }

    var body: some View {
        let editing = rules.contains { $0.id == original.id }
        let domain = DomainRule.normalized(host)
        let visible = options.filter { filter.isEmpty || scenePolicy($0).localizedCaseInsensitiveContains(filter) }
        VStack(alignment: .leading, spacing: 12) {
            Text(editing ? "编辑域名规则" : "添加域名规则").font(.title2.weight(.semibold))
            HStack(spacing: 12) {
                TextField("输入域名，如 example.org", text: $host)
                    .textFieldStyle(.roundedBorder).focused($focused)
                Picker("匹配方式", selection: $match) {
                    ForEach(DomainRule.Match.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 182)
            }
            Group {
                if duplicate {
                    Text("此域名已存在相同匹配方式的规则。").foregroundStyle(.orange)
                } else if let domain {
                    Text(match == .exact ? "只匹配 \(domain)" : "匹配 \(domain) 及其所有子域名。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("只填域名，不含协议、通配符、端口、路径或 IP。")
                        .foregroundStyle(host.isEmpty ? Color.secondary : .orange)
                }
            }.lineLimit(2).font(.callout)
            HStack {
                Text("目标策略").font(.headline)
                Spacer()
                TextField("搜索策略组或节点", text: $filter).textFieldStyle(.roundedBorder).frame(width: 198)
                    .onChange(of: filter) { _, _ in
                        if let choice, !visible.contains(choice) { self.choice = nil }
                    }
            }
            List(visible, id: \.self, selection: $choice) { name in
                HStack {
                    Text(scenePolicy(name)).lineLimit(1).help(name)
                    Spacer()
                    if choice == name { Image(systemName: "checkmark") }
                }.padding(.vertical, 3).tag(name)
            }.listStyle(.bordered).overlay {
                if visible.isEmpty { Text("没有匹配的策略").foregroundStyle(.secondary) }
            }
            Text("优先选择稳定的策略组。仅由代理提供者动态加载的节点可能无法生效。")
                .foregroundStyle(.secondary).font(.callout)
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(editing ? "更新规则" : "添加到列表") {
                    guard let domain, let choice else { return }
                    // An old connection must never count as a hit on an edited rule.
                    let unchanged = domain == original.domain && match == original.match && choice == original.choice
                    save(unchanged ? original : DomainRule(domain: domain, match: match, choice: choice, enabled: original.enabled))
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(domain == nil || duplicate || choice == nil || !visible.contains(choice ?? ""))
            }
        }.padding(22).frame(width: 510, height: 424)
            .onAppear { focused = host.isEmpty }
    }
}

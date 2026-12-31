import SwiftUI
import RewindCore
import DiffEngine

struct Timeline: View {
    let entries: [Entry]
    @Binding var selection: Set<Entry.ID>
    let pin: (Snapshot) -> Void

    var body: some View {
        let days = Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.snapshot.date) }
        List(selection: $selection) {
            ForEach(days.keys.sorted(by: >), id: \.self) { date in
                Section {
                    ForEach(days[date] ?? []) { event in
                        TimelineLabel(event: event)
                            .tag(event.id)
                            .contextMenu {
                                Button(event.snapshot.pinned ? "取消重要标记" : "标记为重要") {
                                    pin(event.snapshot)
                                }
                            }
                    }
                } header: {
                    if Calendar.current.isDateInToday(date) { Text("今天") }
                    else if Calendar.current.isDateInYesterday(date) { Text("昨天") }
                    else { Text(date, format: .dateTime.year().month().day()) }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct TimelineLabel: View {
    let event: Entry

    var body: some View {
        let categories = RewindCore.Category.allCases.filter { category in
            event.changes.contains { $0.item.value.category == category }
        }
        let single = categories.count == 1 ? categories.first : nil
        let baseline = event.changes.isEmpty
        let symbol = baseline ? "flag" : (single?.icon ?? "square.stack")
        let names = Set(event.changes.map { $0.item.name }).sorted()
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 20, height: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(baseline ? "基线快照" : categories.map(\.rawValue).joined(separator: "、"))
                        .fontWeight(.medium).lineLimit(1)
                    if event.snapshot.pinned {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange)
                            .accessibilityLabel("重要快照")
                    }
                    Spacer(minLength: 2)
                    Text(event.snapshot.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Group {
                    if baseline { Text("\(event.snapshot.items.count) 项配置") }
                    else { Text(names.prefix(2).joined(separator: "、") + (names.count > 2 ? " 等" : "")) }
                }.font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

struct SnapshotDetail: View {
    let event: Entry
    let full: Bool
    let session: Session
    var earlier: Snapshot?
    @State private var preview: RestoreSheet.Source?
    @State private var filter = ""
    @FocusState private var filtering: Bool

    private static let timestamp = Date.FormatStyle.dateTime.year().month(.twoDigits).day(.twoDigits)
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(Locale(identifier: "zh_CN"))

    private var visibleItems: [Item] {
        event.snapshot.items.filter { item in
            filter.isEmpty || [item.name, item.key, item.value.category.rawValue].contains { $0.localizedCaseInsensitiveContains(filter) }
                || Diff.fields(item.value).contains { $0.0.localizedCaseInsensitiveContains(filter) || $0.1.localizedCaseInsensitiveContains(filter) }
        }
    }

    var body: some View {
        Group {
            if let earlier {
                comparison(from: earlier.date)
            } else {
                singleSnapshot
            }
        }
        .padding(.horizontal, 28)
        .background(Color(nsColor: .textBackgroundColor))
        .sheet(item: $preview) { RestoreSheet(session: session, source: $0) }
    }

    private var singleSnapshot: some View {
        let snapshot = event.snapshot
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(snapshot.date, format: .dateTime.year().month().day())
                        Text(snapshot.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                            .monospacedDigit().foregroundStyle(.secondary).fontWeight(.regular)
                    }.font(.system(size: 21, weight: .semibold))
                    if !event.changes.isEmpty {
                        Text(full ? "\(snapshot.items.count) 项配置" : "\(event.changes.count) 项变化")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if full {
                    TextField("筛选配置", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 158)
                }
                Button {
                    session.pin(snapshot)
                } label: {
                    Image(systemName: snapshot.pinned ? "star.fill" : "star")
                        .font(.system(size: 17)).frame(width: 26, height: 26)
                        .foregroundStyle(snapshot.pinned ? Color.orange : .secondary)
                }.buttonStyle(.plain).help(snapshot.pinned ? "取消重要标记" : "标记为重要")
            }.padding(.top, 24).padding(.bottom, 22)
            if full {
                configurationList
            } else {
                changes(event.changes, old: "变更前", new: "变更后（所选快照）")
            }
        }
    }

    private func comparison(from earlier: Date) -> some View {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = event.changes.filter { $0.matches(term) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("快照对比").font(.system(size: 21, weight: .semibold))
                if !event.changes.isEmpty {
                    Text("\(rows.count) 项变化").foregroundStyle(.secondary)
                    Spacer()
                    TextField("筛选差异", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 158)
                        .focused($filtering)
                        .onExitCommand { filter = ""; filtering = false }
                        .background {
                            Button("筛选差异") { filtering = true }.keyboardShortcut("f").hidden()
                        }
                }
            }.padding(.top, 24).padding(.bottom, 22)
            changes(rows, old: "较早快照\n" + earlier.formatted(Self.timestamp),
                    new: "较新快照\n" + event.snapshot.date.formatted(Self.timestamp))
        }
    }

    private func changes(_ rows: [Change], old: String, new: String) -> some View {
        let grouped = Dictionary(grouping: rows, by: { $0.item.value.category })
        return VStack(spacing: 0) {
            ComparisonLine(label: "配置项", old: old, new: new, heading: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(RewindCore.Category.allCases, id: \.self) { category in
                        if let rows = grouped[category] {
                            if category == .proxy {
                                let services = Dictionary(grouping: rows, by: { $0.item.key })
                                let keys = services.keys.sorted()
                                ForEach(keys, id: \.self) { key in
                                    if let service = services[key], let item = service.first?.item {
                                        proxyHeading(item, first: key == keys.first)
                                        ForEach(service) { change in
                                            ComparisonLine(label: change.label, old: change.old, new: change.new)
                                            Divider().opacity(0.5)
                                        }
                                    }
                                }
                            } else {
                                categoryHeading(category)
                                ForEach(rows) { change in
                                    let label = change.item.name + (change.label == "名称" ? " · 名称" : "")
                                    ComparisonLine(label: label,
                                                   old: displayValue(change.old, for: category),
                                                   new: displayValue(change.new, for: category))
                                    Divider().opacity(0.5)
                                }
                            }
                        }
                    }
                }.padding(.bottom, 28)
            }
            .overlay {
                if event.changes.isEmpty {
                    ContentUnavailableView("两份快照的配置相同", systemImage: "equal.circle")
                } else if rows.isEmpty {
                    ContentUnavailableView("没有匹配的变化", systemImage: "magnifyingglass")
                }
            }
        }
    }

    // Added and removed items include their field name in the stored summary.
    private func displayValue(_ value: String, for category: RewindCore.Category) -> String {
        let prefix = (category == .dns ? "DNS 服务器" : category.rawValue) + " "
        return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }

    private func categoryHeading(_ category: RewindCore.Category) -> some View {
        Label(category.rawValue, systemImage: category.icon)
            .font(.headline).padding(.top, 22).padding(.bottom, 8)
    }

    private var configurationList: some View {
        let items = visibleItems
        return VStack(spacing: 0) {
            Divider()
            if items.isEmpty {
                ContentUnavailableView("没有匹配的配置", systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(RewindCore.Category.allCases, id: \.self) { category in
                            let group = items.filter { $0.value.category == category }
                            if !group.isEmpty {
                                if category == .proxy {
                                    ForEach(group) { item in
                                        proxyHeading(item, first: item.id == group.first?.id)
                                        ForEach(Diff.fields(item.value), id: \.0) { pair in
                                            keyValue(pair.0, pair.1)
                                        }
                                    }
                                } else {
                                    categoryHeading(category)
                                    ForEach(group) { item in
                                        keyValue(item.name, Diff.fields(item.value).first?.1 ?? "")
                                    }
                                }
                            }
                        }
                    }.padding(.bottom, 28)
                }
            }
        }
    }

    private func keyValue(_ name: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(value).multilineTextAlignment(.trailing)
            }.textSelection(.enabled).padding(.vertical, 9)
            Divider().opacity(0.5)
        }
    }

    private func proxyHeading(_ item: Item, first: Bool) -> some View {
        HStack(spacing: 10) {
            if first { Label("代理", systemImage: RewindCore.Category.proxy.icon).font(.headline).fixedSize() }
            Text(item.name).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2).help(item.name)
            Spacer(minLength: 6)
            if full {
                restoreButton(item, at: event.snapshot.date)
            } else if !event.snapshot.items.contains(where: { $0.id == item.id }) {
                readOnly("此服务已移除")
            } else if let earlier {
                if let original = earlier.items.first(where: { $0.id == item.id }) {
                    restoreButton(original, at: earlier.date)
                } else { readOnly("较早快照中无此服务") }
            } else if let original = previousProxy(for: item) {
                restoreButton(original.item, at: original.date)
            } else {
                readOnly("无可核对的原代理配置")
            }
        }.padding(.top, 22).padding(.bottom, 8)
    }

    private func previousProxy(for item: Item) -> (item: Item, date: Date)? {
        // 筛选会隐藏记录和部分字段。清理过期记录后，相邻快照也可能已不对应原差异。
        let history = session.history
        guard let index = history.firstIndex(where: { $0.id == event.id }), index + 1 < history.count else { return nil }
        let previous = history[index + 1].snapshot
        guard let original = previous.items.first(where: { $0.id == item.id }),
              Diff.compare([original], [item]) == history[index].changes.filter({ $0.item.id == item.id }) else { return nil }
        return (original, previous.date)
    }

    @ViewBuilder private func restoreButton(_ item: Item, at date: Date) -> some View {
        if case .proxy(let proxy) = item.value, proxy.restorable {
            Button("预览恢复到 \(date.formatted(Self.timestamp))…") { preview = .snapshot(item, at: date) }
                .controlSize(.small).fixedSize()
                .help("预览此服务在该时间点的完整 HTTP 和 HTTPS 代理设置")
        } else {
            readOnly("仅支持免认证的手动代理")
                .help("自动、需认证、停用或无法完整识别的配置仅供查看")
        }
    }

    private func readOnly(_ reason: String) -> some View {
        Label("只读 · \(reason)", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
    }
}

private struct ComparisonLine: View {
    let label: String
    let old: String
    let new: String
    var heading = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).fixedSize(horizontal: false, vertical: true)
                .frame(width: 160, alignment: .leading)
            value(old).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                .opacity(heading ? 0 : 1).frame(width: 24)
            value(new)
        }
        .font(heading ? .callout : .body)
        .foregroundStyle(heading ? Color.secondary : .primary)
        .textSelection(.enabled)
        .padding(.vertical, heading ? 9 : 12)
    }

    private func value(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 7) {
            if text == "开启" || text == "关闭" {
                Circle().fill(text == "开启" ? Color.teal : Color.secondary.opacity(0.45))
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

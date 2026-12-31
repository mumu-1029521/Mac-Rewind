import SwiftUI
import Charts
import RewindCore
import SnapshotStore

struct TrafficSubject: Identifiable {
    let id: String
    let name: String
    static let all = TrafficSubject(id: "", name: "全部应用")
}

private func volume(_ bytes: Int64) -> String {
    var value = Double(bytes)
    var unit = "B"
    for next in ["KB", "MB", "GB", "TB", "PB", "EB"] where value >= 1000 {
        value /= 1000
        unit = next
    }
    let digits = value < 10 ? 2 : 1
    return value.formatted(.number.precision(.fractionLength(0...digits))) + " " + unit
}

@MainActor
struct TrafficHistorySheet: View {
    let recorder: TrafficRecorder
    let focus: TrafficSubject
    @Environment(\.dismiss) private var dismiss
    @State private var period = TrafficPeriod.today
    @State private var order = TrafficOrder.total
    @State private var selected: String?
    @State private var search = ""
    @State private var report: TrafficReport?
    @State private var loadedRevision = -1
    @State private var confirmingClear = false
    @State private var error = ""
    @State private var details = false

    init(recorder: TrafficRecorder, focus: TrafficSubject = .all) {
        self.recorder = recorder
        self.focus = focus
        _selected = State(initialValue: focus.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("应用流量历史").font(.title2.weight(.semibold))
                if recorder.demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                Picker("统计周期", selection: $period) {
                    ForEach(TrafficPeriod.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 246)
                Divider().frame(height: 20)
                Toggle("记录流量", isOn: Binding(get: { recorder.enabled }, set: { recorder.setEnabled($0) }))
                    .toggleStyle(.switch).controlSize(.small).disabled(!recorder.available)
                    .help("约每 5 秒采样一次，仅在本机保存最近 30 个自然日的应用收发统计。")
            }.padding(.horizontal, 20).frame(height: 62)
            Divider()
            if let report {
                HStack(spacing: 0) {
                    ranking(report)
                    Divider()
                    analytics(report)
                }
            } else {
                ContentUnavailableView("无法读取流量历史", systemImage: "exclamationmark.triangle",
                                       description: Text("请检查历史库和本地存储权限。"))
            }
            Divider()
            HStack(spacing: 12) {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if let problem = error.isEmpty ? recorder.issue : error {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if recorder.enabled {
                    Label("记录中", systemImage: "waveform.path.ecg").foregroundStyle(.green)
                    if let date = recorder.lastSample {
                        Text("上次采样 \(date.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
                    } else {
                        Text("正在建立计数基线…").foregroundStyle(.secondary)
                    }
                } else {
                    Text(recorder.demo ? "演示数据仅保存在内存中。" : "记录已关闭，已保存的流量按 30 个自然日保留。")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { load() } label: { Label("刷新", systemImage: "arrow.clockwise") }.keyboardShortcut("r")
                Button("清空流量历史…", role: .destructive) { confirmingClear = true }.disabled(!recorder.available)
            }.padding(.horizontal, 20).frame(height: 54)
        }
        .frame(width: 876, height: 586)
        .onChange(of: period, initial: true) { _, _ in load() }
        .onChange(of: recorder.enabled) { _, enabled in
            if enabled { load() }
        }
        .onChange(of: recorder.revision) { _, revision in
            guard revision != loadedRevision else { return }
            if revision == loadedRevision + 1, !recorder.latest.isEmpty,
               report?.window == period.window(at: Date()) {
                report?.merge(recorder.latest)
                loadedRevision = revision
            } else { load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in load() }
        .alert(recorder.demo ? "清空演示流量？" : "清空全部应用的流量历史？", isPresented: $confirmingClear) {
            Button("取消", role: .cancel) {}
            Button("清空并停止记录", role: .destructive) {
                do {
                    try recorder.clear()
                    selected = ""
                    search = ""
                    load()
                } catch TrafficLockError.busy {
                    error = "另一个 Mac Rewind 实例正在记录，无法清空。"
                } catch { self.error = "清空失败，请检查本地存储权限。" }
            }
        } message: {
            Text("将删除所有时段的应用流量统计并关闭记录。快照、备份、网络提醒和分流规则不受影响。此操作无法撤销。")
        }
    }

    private func load() {
        do {
            report = try recorder.report(period)
            loadedRevision = recorder.revision
            error = ""
        } catch {
            report = nil
            self.error = "无法读取本机流量记录。"
        }
    }

    private func ranking(_ report: TrafficReport) -> some View {
        let ranked = report.ranked(by: order)
        let matches = ranked.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
            $0.id.localizedCaseInsensitiveContains(search) }
        let high = max(1, ranked.first?.totals.bytes(order) ?? 0)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("应用排行").font(.headline)
                Spacer()
                Picker("排序", selection: $order) {
                    ForEach(TrafficOrder.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                }.labelsHidden().fixedSize().controlSize(.small)
            }.padding(.horizontal, 16).padding(.top, 16)
            TextField("搜索应用或包标识", text: $search).textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16).padding(.vertical, 12)
            List(selection: $selected) {
                HStack {
                    Label("全部应用", systemImage: "square.grid.2x2").fontWeight(.medium)
                    Spacer()
                    Text("\(report.apps.count)").foregroundStyle(.secondary)
                }.padding(.vertical, 6).tag("")
                ForEach(matches) { app in
                    let amount = app.totals.bytes(order)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(app.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 5)
                            Text(volume(amount)).monospacedDigit().font(.callout)
                        }
                        GeometryReader { frame in
                            let fraction = Double(amount) / Double(high)
                            Capsule().fill(Color.primary.opacity(0.09)).overlay(alignment: .leading) {
                                Capsule().fill(selected == app.id ? Color.white : Color.accentColor)
                                    .frame(width: frame.size.width * fraction)
                            }
                        }.frame(height: 4)
                    }.padding(.vertical, 6).tag(app.id).help(app.id)
                }
                if !search.isEmpty && matches.isEmpty {
                    Text("没有匹配的应用").foregroundStyle(.secondary)
                }
            }.listStyle(.sidebar).scrollContentBackground(.hidden)
        }
        .frame(width: 270).background(Color.primary.opacity(0.04))
    }

    @ViewBuilder private func analytics(_ report: TrafficReport) -> some View {
        let id = selected ?? ""
        let app = report.apps[id]
        let totals = app?.totals ?? report.totals
        let title = id.isEmpty ? TrafficSubject.all.name : app?.name ?? (id == focus.id ? focus.name : id)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.weight(.semibold)).lineLimit(1).help(title)
                    if !id.isEmpty {
                        Text(id).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    } else if let first = report.times.first, let last = report.times.last {
                        let start = first.formatted(date: .abbreviated, time: .omitted)
                        Text(period == .today ? start : start + " 至 " + last.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("展示方式", selection: $details) {
                    Text("趋势").tag(false)
                    Text("明细").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
            }
            if report.apps.isEmpty || (!id.isEmpty && app == nil) {
                let empty = report.apps.isEmpty && !recorder.enabled
                ContentUnavailableView {
                    Label(empty ? "暂无流量历史" : "此时段暂无增量记录", systemImage: "chart.bar.xaxis")
                } description: {
                    Text(empty ? "开启后每 5 秒采样一次，只在本机保存应用名称、包标识、小时和收发字节数。" :
                            "试试其他时段。新连接需连续采到两次且流量增加后才会显示。")
                } actions: {
                    if !recorder.enabled && recorder.available {
                        Button("开始记录") { recorder.setEnabled(true) }.buttonStyle(.borderedProminent)
                    }
                }
            } else {
                HStack {
                    metric("总流量", bytes: totals.total, symbol: "arrow.up.arrow.down", color: .secondary)
                    metric("接收", bytes: totals.received, symbol: "arrow.down", color: .blue)
                    metric("发送", bytes: totals.sent, symbol: "arrow.up", color: .teal)
                }.padding(.vertical, 4)
                Divider()
                TrafficTimeline(times: report.times, intervals: app?.intervals ?? report.intervals,
                                hourly: period == .today, details: details)
                    .id(period.rawValue + id)
            }
            Text("仅统计连续采到的连接增量。短连接可能漏计，应用和代理进程的流量可能重复。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func metric(_ title: String, bytes: Int64, symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.callout).foregroundStyle(color)
            Text(volume(bytes)).font(.title.weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7).help("\(bytes) 字节")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TrafficTimeline: View {
    let times: [Date]
    let intervals: [Date: TrafficTotals]
    let hourly: Bool
    let details: Bool
    @State private var hovered: Int?

    private func label(_ time: Date) -> String {
        if hourly { return time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
        let date = Calendar.current.dateComponents([.month, .day], from: time)
        return "\(date.month ?? 0)/\(date.day ?? 0)"
    }

    private var marks: [Int] {
        Array(stride(from: 0, to: times.count, by: hourly ? 4 : times.count > 7 ? 5 : 1))
    }

    var body: some View {
        if details {
            VStack(spacing: 8) {
                line(hourly ? "小时" : "日期", "接收", "发送", "合计").foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(times.reversed(), id: \.self) { time in
                            if let entry = intervals[time] {
                                line(label(time), volume(entry.received), volume(entry.sent), volume(entry.total))
                                    .textSelection(.enabled).padding(.vertical, 9)
                                Divider().opacity(0.5)
                            }
                        }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                let peak = times.indices.max { (intervals[times[$0]]?.total ?? 0) < (intervals[times[$1]]?.total ?? 0) }
                if let index = hovered ?? peak, times.indices.contains(index) {
                    let time = times[index]
                    HStack {
                        Text(hovered == nil ? "峰值" : "选中").foregroundStyle(.secondary)
                        Text(label(time)).fontWeight(.medium)
                        Spacer()
                        if let point = intervals[time] {
                            Label(volume(point.received), systemImage: "arrow.down").foregroundStyle(.blue)
                            Label(volume(point.sent), systemImage: "arrow.up").foregroundStyle(.teal)
                        } else {
                            Text("无记录").foregroundStyle(.secondary)
                        }
                    }.monospacedDigit()
                }
                Chart {
                    ForEach(times.indices, id: \.self) { index in
                        if let value = intervals[times[index]] {
                            BarMark(x: .value("时间", index), y: .value("接收", Double(value.received)))
                                .foregroundStyle(Color.blue)
                                .accessibilityLabel("\(label(times[index])) 接收").accessibilityValue(volume(value.received))
                            BarMark(x: .value("时间", index), y: .value("发送", Double(value.sent)))
                                .foregroundStyle(Color.teal)
                                .accessibilityLabel("\(label(times[index])) 发送").accessibilityValue(volume(value.sent))
                        }
                    }
                    if let hovered {
                        RuleMark(x: .value("选中时间", hovered)).foregroundStyle(Color.secondary.opacity(0.45))
                    }
                }
                .chartXScale(domain: -0.5...(Double(times.count) - 0.5))
                .chartXAxis {
                    AxisMarks(values: marks) { value in
                        if let index = value.as(Int.self), times.indices.contains(index) {
                            AxisValueLabel(centered: false, anchor: .top) { Text(label(times[index])) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                        AxisGridLine()
                        if let amount = value.as(Double.self), let bytes = Int64(exactly: amount.rounded()) {
                            AxisValueLabel { Text(volume(bytes)) }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            if case let .active(location) = phase, let frame = proxy.plotFrame,
                               geometry[frame].contains(location),
                               let x = proxy.value(atX: location.x - geometry[frame].minX, as: Double.self) {
                                hovered = min(times.count - 1, max(0, Int(x.rounded())))
                            } else { hovered = nil }
                        }
                    }
                }
                .padding(.vertical, 6)
            }.frame(maxHeight: .infinity)
        }
    }

    private func line(_ time: String, _ received: String, _ sent: String, _ total: String) -> some View {
        HStack {
            Text(time).frame(width: 84, alignment: .leading)
            Text(received).frame(maxWidth: .infinity, alignment: .trailing)
            Text(sent).frame(maxWidth: .infinity, alignment: .trailing)
            Text(total).frame(maxWidth: .infinity, alignment: .trailing)
        }.monospacedDigit()
    }
}

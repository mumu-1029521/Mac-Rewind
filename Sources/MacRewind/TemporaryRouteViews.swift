import SwiftUI
import ClashControl

struct RouteDurationPicker: View {
    let target: ClashTarget
    let demo: Bool
    let routing: TemporaryRouting
    @Binding var duration: TemporaryDuration?

    var body: some View {
        Picker("生效时间", selection: $duration) {
            Text("持续生效").tag(nil as TemporaryDuration?)
            ForEach(TemporaryDuration.allCases, id: \.self) { value in
                if demo || value != .demo {
                    Text(value.rawValue).tag(Optional(value))
                        .disabled(value == .untilExit && !routing.canWatchExit(target))
                }
            }
        }.fixedSize().help("仅在能唯一识别目标应用的运行实例时支持「直到应用退出」。")
    }
}

struct TemporaryCountdown: View {
    let route: TemporaryRoute

    var body: some View {
        Group {
            if route.failure != nil {
                Label("恢复待核对", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if let deadline = route.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let remaining = ContinuousClock.now.duration(to: deadline)
                    let seconds = max(0, Int(remaining.components.seconds) + (remaining.components.attoseconds > 0 ? 1 : 0))
                    Label(seconds == 0 ? "正在恢复…" : String(format: "临时 %02d:%02d", seconds / 60, seconds % 60),
                          systemImage: "timer").monospacedDigit()
                }
            } else {
                Label("直到应用退出", systemImage: "clock")
            }
        }.lineLimit(1).foregroundStyle(Color.accentColor)
            .help("临时策略 · \(scenePolicy(route.choice))，结束后恢复 · \(scenePolicy(route.original))")
    }
}

@MainActor
struct TemporaryRoutesSheet: View {
    let network: NetworkMenu
    @Environment(\.dismiss) private var dismiss
    @State private var pending: TemporaryRoute?
    @State private var keep = false
    @State private var working = false
    @State private var message = ""

    var body: some View {
        let entries = network.temporary.routes.values.sorted { $0.target.name < $1.target.name }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("管理临时分流").font(.title2.weight(.semibold))
                Spacer()
                if network.demo { Text("演示模式").foregroundStyle(.secondary) }
            }
            Text("提前恢复会核对原策略和当前选择。保留当前策略只会取消自动恢复，不会修改 Clash。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView("没有待恢复的临时分流", systemImage: "timer",
                    description: Text("在应用的「新连接策略」菜单中选择「临时分流…」。"))
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(entries) { route in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(route.target.name).fontWeight(.medium).help(route.target.path)
                                    Text("\(scenePolicy(route.choice)) → \(scenePolicy(route.original))")
                                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                TemporaryCountdown(route: route).font(.callout)
                                Button("保留当前…") { keep = true; pending = route }
                                Button(route.failure != nil ? "重试恢复…" :
                                        network.demo && route.duration == .untilExit ? "模拟退出…" : "提前恢复…") {
                                    keep = false
                                    pending = route
                                }
                            }
                            if let failure = route.failure {
                                Text(reason(failure)).foregroundStyle(.orange).font(.callout)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Divider()
                        }
                    }.disabled(working)
                }
            }
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                if working { ProgressView().controlSize(.small) }
                Text(message).lineLimit(2).foregroundStyle(.secondary)
            }
        }.padding(22).frame(width: 650, height: 390)
        .interactiveDismissDisabled(working)
        .alert(item: $pending) { route in
            let title = keep ? "取消「\(route.target.name)」的自动恢复？" : "恢复「\(route.target.name)」的原策略？"
            let detail = keep ? "仅移除这条计时记录，之后不会自动恢复。" :
                "将重新核对临时策略，并尝试恢复「\(scenePolicy(route.original))」。不会覆盖其他选择或断开已有连接。"
            return Alert(title: Text(title), message: Text(detail),
                         primaryButton: .default(Text(keep ? "确认保留" : "确认恢复")) {
                             working = true
                             Task { await finish(route, keeping: keep) }
                         }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func finish(_ route: TemporaryRoute, keeping: Bool) async {
        defer { working = false }
        do {
            if keeping {
                try await network.controller.keepTemporary(route)
                message = "已取消自动恢复，未修改当前策略。"
            } else {
                let restored = try await network.controller.restoreTemporary(route)
                message = restored ? "已恢复「\(scenePolicy(route.original))」。" : "策略或计时已变化，未覆盖新选择。"
            }
        } catch { message = reason(error as? ClashError ?? .unverified) }
    }

    private func reason(_ error: ClashError) -> String {
        switch error {
        case .missing: return "原策略或独立分流已不可用，请检查订阅和应用规则。"
        case .unverified: return "无法确认写入结果，请核对 Clash 当前策略后再决定是否恢复。"
        case .conflict: return "策略、计时或进程规则已变化，请重新核对。"
        default: return "未能恢复，请检查 Clash 的规则模式、进程识别和本机控制接口后重试。"
        }
    }
}

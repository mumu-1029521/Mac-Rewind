import SwiftUI
import ClashControl

@MainActor
struct ClashSheet: View {
    let target: ClashTarget
    let demo: Bool
    let controller: ClashController
    let applications: [ClashTarget]
    let requestedGroup: String?
    var initialTemporary = false
    @Environment(TemporaryRouting.self) private var temporary
    @Environment(\.dismiss) private var dismiss
    @State private var duration: TemporaryDuration?
    @State private var selection: ClashSelection?
    @State private var choice: String?
    @State private var filter = ""
    @State private var reading = true
    @State private var includeOthers = false
    @State private var installed: ClashSetup?
    @State private var preview: ClashSetup?
    @State private var fault: ClashError?
    @State private var message = ""
    @State private var confirmSwitch = false
    @State private var confirmScript = false

    private var targets: [ClashTarget] {
        includeOthers ? [target] + applications.filter { $0.id != target.id } : [target]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(target.name).lineLimit(1).font(.title2.weight(.semibold))
                Text(duration != nil ? "临时分流" : demo ? "模拟分流" : "Clash Verge").foregroundStyle(.secondary)
                Spacer()
                if reading {
                    ProgressView().controlSize(.small)
                } else if installed == nil && preview == nil {
                    Button { Task { await load() } } label: {
                        Label("重新检查", systemImage: "arrow.clockwise")
                    }.keyboardShortcut("r")
                }
            }
            Text(target.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            if let preview {
                scriptPreview(preview)
            } else if installed != nil {
                reactivation
            } else if let selection {
                selector(selection)
            } else if !reading && !demo && (fault == nil || fault == .customScript) {
                setup
            }
            if let fault {
                Label(reason(fault), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if !message.isEmpty {
                Text(message).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(preview == nil ? "关闭" : "返回") {
                    if preview != nil { preview = nil; fault = nil } else { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(reading)
                Spacer()
                if let preview {
                    Button(preview.adding ? "写入脚本…" : "移除规则…") { confirmScript = true }
                        .disabled(reading || fault != nil)
                } else if installed != nil {
                    Button("撤销脚本修改…") { confirmScript = true }.disabled(reading)
                    Button("重新检查") { Task { await load() } }
                        .buttonStyle(.borderedProminent).disabled(reading)
                } else if let selection {
                    if let route = selection.temporary {
                        Button("提前恢复…") { choice = route.original; duration = nil; confirmSwitch = true }
                            .disabled(reading || !selection.options.contains(route.original))
                    } else if let undo = selection.undo {
                        Button("撤销上次切换…") { choice = undo; duration = nil; confirmSwitch = true }
                    }
                    Button(actionTitle(selection)) { confirmSwitch = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(reading || choice == nil || (choice == selection.current && selection.temporary == nil) ||
                                  (duration != nil && choice == selection.temporary?.original))
                } else if !demo && !reading {
                    if fault == .customScript {
                        Button("复制分流函数") { copyFunction() }
                    } else if fault == nil {
                        Button("预览接入…") { prepare(adding: true) }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(22).frame(width: 540)
        .interactiveDismissDisabled(reading)
        .task {
            if initialTemporary { duration = .tenMinutes }
            await load()
        }
        .onChange(of: temporary.routes[target]) { _, route in
            if !reading && !confirmSwitch && preview == nil && installed == nil && selection?.temporary != route {
                Task { await load() }
            }
        }
        .alert("确认切换 \(target.name) 的策略？", isPresented: $confirmSwitch) {
            Button("取消", role: .cancel) {
                if selection?.temporary != temporary.routes[target] { Task { await load() } }
            }
            if let selection, let choice {
                Button(demo ? "确认模拟" : "确认切换") { Task { await apply(selection, choice) } }
            }
        } message: {
            if let selection, let choice {
                Text("\(label(selection.current)) → \(label(choice))\n" + effect(selection))
            }
        }
        .alert("确认修改 Clash Verge 全局扩展脚本？", isPresented: $confirmScript) {
            Button("取消", role: .cancel) {}
            Button(installed == nil ? "确认修改" : "确认撤销") { writeScript() }
        } message: {
            Text("影响使用这个脚本的所有订阅。不会自动重载订阅或修改系统代理。")
        }
    }

    private func actionTitle(_ state: ClashSelection) -> String {
        if state.temporary != nil && choice == state.current {
            return duration == nil ? "保留当前策略…" : "重新计时…"
        }
        if duration != nil { return demo ? "模拟临时分流…" : "开始临时分流…" }
        return demo ? "模拟切换…" : "切换策略…"
    }

    private func effect(_ state: ClashSelection) -> String {
        let scope = demo ? "仅修改演示数据。" : "仅影响新连接，域名规则优先。不会断开已有连接。"
        if let duration {
            return "\(duration.rawValue)。结束或正常退出 Mac Rewind 时尝试恢复「\(label(state.temporary?.original ?? state.current))」。\n" + scope
        }
        return (state.temporary == nil ? "" : "临时分流将结束，不再自动恢复。\n") + scope
    }

    private func selector(_ state: ClashSelection) -> some View {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let nodes = state.options.filter { term.isEmpty || label($0).localizedCaseInsensitiveContains(term) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前策略").foregroundStyle(.secondary)
                Text(label(state.current)).fontWeight(.medium).lineLimit(1).help(state.current)
                Spacer()
                if let route = state.temporary {
                    TemporaryCountdown(route: route).font(.callout)
                } else if !demo {
                    Button("移除分流…") { prepare(adding: false) }.buttonStyle(.borderless)
                }
            }
            HStack(spacing: 12) {
                RouteDurationPicker(target: target, demo: demo, routing: temporary, duration: $duration)
                if duration != nil {
                    Text("结束后恢复 · " + label(state.temporary?.original ?? state.current))
                        .lineLimit(1).foregroundStyle(.secondary)
                }
            }
            TextField("搜索策略组或节点", text: $filter).textFieldStyle(.roundedBorder)
                .onChange(of: filter) { _, _ in choice = nil }
            List(nodes, id: \.self, selection: $choice) { name in
                HStack {
                    Text(label(name)).lineLimit(1).help(name)
                    Spacer()
                    if name == state.current { Image(systemName: "checkmark").accessibilityLabel("当前策略") }
                }.padding(.vertical, 3).tag(name)
            }.frame(height: 180).overlay {
                if nodes.isEmpty { Text("没有匹配的策略").foregroundStyle(.secondary) }
            }
        }.disabled(reading)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("尚未发现此应用的独立策略组").font(.headline)
            if let requestedGroup {
                Text("准备为 \(target.name) 选择「\(label(requestedGroup))」。接入后需单独确认切换。")
            }
            Text("首次接入需添加进程规则，并在 Clash Verge 的「订阅」页重新激活订阅。之后可以在这里直接切换节点。")
                .fixedSize(horizontal: false, vertical: true)
            if applications.contains(where: { $0.id != target.id }) {
                Toggle("同时接入其他正在运行的普通应用", isOn: $includeOthers)
            }
            Text("只检查并修改全局扩展脚本 Script.js，已有自定义脚本会保留。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func scriptPreview(_ plan: ClashSetup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(plan.adding ? "将添加 \(plan.targets.count) 个独立策略组" : "将移除此应用的策略组和进程规则")
                .font(.headline)
            if plan.removedDomainCount > 0 {
                Label("同时移除此应用的 \(plan.removedDomainCount) 条域名规则。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(plan.targets) { app in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.group).fontWeight(.medium)
                            Text(app.path + "/Contents/…").foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(height: min(175, CGFloat(plan.targets.count) * 52))
            Text(plan.adding ? "规则优先匹配应用及内嵌助手。默认跟随原规则，Clash 可能恢复先前缓存的选择。" :
                 "重新激活订阅后，新连接将按其余 Clash 规则处理。")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
        }
    }

    private var reactivation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("脚本已写入，等待重新激活订阅", systemImage: "clock")
                .font(.headline)
            Text("在 Clash Verge 的「订阅」页点击顶部的「重新激活订阅」，再回到这里点「重新检查」。")
                .fixedSize(horizontal: false, vertical: true)
            Button("打开 Clash Verge") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func label(_ choice: String) -> String {
        switch choice {
        case "PASS": return "跟随 Clash 规则"
        case "DIRECT": return "直连"
        default: return choice
        }
    }

    private func load() async {
        reading = true
        fault = nil
        message = ""
        filter = ""
        selection = nil
        choice = nil
        defer { reading = false }
        do {
            let state = try await controller.read(target)
            if let installed {
                guard installed.adding == (state != nil) else { return }
                if !installed.adding { message = "已确认移除分流规则。" }
                self.installed = nil
            }
            selection = state
            if let state, let requestedGroup, state.options.contains(requestedGroup), state.current != requestedGroup {
                choice = requestedGroup
                message = "已选中「\(label(requestedGroup))」，确认切换后只影响此应用的新连接。"
            } else {
                choice = state?.current
            }
        } catch { fault = error as? ClashError ?? .invalidResponse }
    }

    private func apply(_ state: ClashSelection, _ name: String) async {
        reading = true
        defer { reading = false }
        fault = nil
        do {
            let result: ClashSelection
            if let duration {
                result = try await temporary.change(state, to: name, duration: duration)
            } else {
                result = try await controller.change(state, to: name, confirmed: true)
            }
            selection = result
            choice = result.current
            filter = ""
            if let route = result.temporary {
                message = "临时分流已开启，结束后恢复「\(label(route.original))」。"
            } else {
                message = demo ? "已模拟切换，不影响本机流量。" : "Clash 已回读确认。新策略用于后续匹配的连接。"
            }
        } catch {
            selection = nil
            fault = error as? ClashError ?? .unverified
        }
    }

    private func prepare(adding: Bool) {
        guard !demo else { return }
        fault = nil
        message = ""
        do { preview = try ClashSetup.prepare(adding ? targets : [target], adding: adding) }
        catch { fault = error as? ClashError ?? .file }
    }

    private func writeScript() {
        guard !demo else { return }
        do {
            if let installed {
                try installed.undo(confirmed: true)
                self.installed = nil
                message = "已还原脚本。如已重载，请重新激活订阅。"
            } else if let preview {
                try preview.install(confirmed: true)
                installed = preview
                self.preview = nil
                selection = nil
            }
            fault = nil
        } catch { fault = error as? ClashError ?? .file }
    }

    private func copyFunction() {
        guard !demo, let text = try? ClashSetup.snippet(targets) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        fault = nil
        message = "已复制。将函数加入现有脚本，在 main 末尾调用 return macRewindRules(config)。"
    }

    private func reason(_ error: ClashError) -> String {
        switch error {
        case .unavailable: return "未连接到 Clash Verge 的本地控制接口。请确认内核正在运行。"
        case .denied: return "Clash 拒绝访问。不会尝试读取控制密钥。"
        case .notRuleMode: return "请先在 Clash Verge 中切换到规则模式，再重新检查。"
        case .noProcess: return "Clash 的进程识别不可用，请检查 find-process-mode。"
        case .conflict: return "配置已变化，或策略组并非此应用独享。已停止操作，请重新检查。"
        case .customScript: return "检测到自定义脚本，已保留原文。可复制分流函数后手动合并。"
        case .file: return "无法安全更新 Clash Verge 的 Script.js，请检查安装路径和文件权限。"
        case .pending: return "脚本与运行状态不同步，请在 Clash Verge 重新激活订阅后再检查。"
        case .unverified: return "无法确认修改结果，请重新检查 Clash 状态。"
        case .cancelled: return "已取消。"
        default: return "Clash 接口未返回可用的策略，请检查客户端版本或重新加载。"
        }
    }
}

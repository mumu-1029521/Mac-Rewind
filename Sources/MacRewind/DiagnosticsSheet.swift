import SwiftUI
import AppNetwork
import ClashControl
import Collectors
import RewindCore
import RestoreEngine

@MainActor
struct DiagnosticsSheet: View {
    let session: Session
    let controller: ClashController
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var requestedHost: String?
    @State private var checkGateway = false
    @State private var revision = 0
    @State private var scanning = true
    @State private var rows: [DiagnosticRow] = []
    @State private var repair: Item?
    @State private var rechecking: Item?
    @State private var preview: Item?
    @State private var checkedAt: Date?

    private var host: String { domain.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var findings: Int { rows.filter { $0.level == .error || $0.level == .warning }.count }
    private var summary: String {
        if scanning { return "正在检查网络…" }
        if findings == 0 { return "已检查的项目未发现异常" }
        if findings == 1, let row = rows.first(where: { $0.level == .error || $0.level == .warning }) {
            return row.title + (repair == nil ? " 需要检查" : " 拒绝连接")
        }
        return "有 \(findings) 项需要检查"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("网络诊断").font(.title2.weight(.semibold))
                if session.demo { Text("演示模式").foregroundStyle(.secondary) }
                Spacer()
                if scanning {
                    ProgressView().controlSize(.small)
                } else if let checkedAt {
                    Text(checkedAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Button("测试网关") { check(gateway: true) }.disabled(scanning)
                    .help("向首个默认网关发送一次 ICMP 请求")
                Button { check() } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(scanning)
            }.padding(.horizontal, 22).frame(height: 58)
            Divider()
            HStack(spacing: 12) {
                Image(systemName: scanning ? "waveform.path.ecg" : findings == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title).foregroundStyle(scanning ? Color.accentColor : findings == 0 ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary).font(.headline)
                    Text(requestedHost.map { "本机检查及 \($0) 的域名解析与 HTTPS 测试" } ??
                         (checkGateway ? "本机检查及默认网关响应测试，未测试网站。" : "仅检查本机配置和本地服务，未测试外网。"))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let repair, !scanning {
                    Button("预览关闭故障代理…") { rechecking = repair; check() }.buttonStyle(.borderedProminent)
                        .help("预览关闭拒绝连接的手动代理，保留原地址和端口。")
                }
            }.padding(.horizontal, 22).frame(height: 76).background(Color.primary.opacity(0.035))
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            indicator(row).frame(width: 18)
                            Text(row.title).fontWeight(.medium).frame(width: 118, alignment: .leading)
                            Text(row.detail).foregroundStyle(.secondary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 12)
                        Divider().opacity(0.6)
                    }
                }.padding(.horizontal, 22)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("网站测试").fontWeight(.medium)
                    TextField("输入域名，如 example.com", text: $domain).textFieldStyle(.roundedBorder)
                        .disabled(scanning)
                        .onSubmit { if !scanning && NetworkDiagnostics.validHost(host) { check(host) } }
                    Button("开始测试") { check(host) }
                        .disabled(scanning || !NetworkDiagnostics.validHost(host))
                    Divider().frame(height: 16)
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Text(!host.isEmpty && !NetworkDiagnostics.validHost(host)
                     ? "只需填写域名，不含协议、账号、端口或路径。"
                     : session.demo ? "演示使用虚构结果，不会发起网络请求。" : "点击测试后会解析域名并向该网站发送 HTTPS HEAD 请求。结果仅在本窗口显示。")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 22).padding(.vertical, 16)
        }
        .frame(width: 660, height: 550)
        .task(id: revision) { await scan() }
        .sheet(item: $preview, onDismiss: { check() }) { item in
            RestoreSheet(session: session, source: .repair(item))
        }
    }

    @ViewBuilder private func indicator(_ row: DiagnosticRow) -> some View {
        switch row.level {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("正常")
        case .info: Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityLabel("信息")
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("注意")
        case .error: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("异常")
        }
    }

    private func check(_ host: String? = nil, gateway: Bool = false) {
        requestedHost = host
        checkGateway = gateway
        scanning = true
        rows = []
        repair = nil
        revision += 1
    }

    private func scan() async {
        defer { scanning = false; rechecking = nil }
        let simulated = try? session.simulated?.read(Sample.serviceID)
        do {
            async let groups = try? controller.groups()
            let report = try await NetworkDiagnostics.run(demo: session.demo, host: requestedHost,
                                                           simulatedProxy: simulated, checkGateway: checkGateway)
            let connected = await groups != nil
            try Task.checkCancellation()
            rows = report.rows
            rows.append(DiagnosticRow(title: "Clash Verge", detail: connected ? "本机控制接口可用。" :
                "未连接到本机控制接口。不使用 Clash 时可忽略。", level: connected ? .ok : .info))
            repair = repairTarget(report, simulated: simulated)
            if let rechecking {
                if repair == rechecking {
                    preview = repair
                } else {
                    rows.insert(DiagnosticRow(title: "修复已取消", detail: "检测结果已变化，请核对最新状态。", level: .info), at: 0)
                }
            }
            checkedAt = Date()
        } catch {
            guard !Task.isCancelled else { return }
            rows = [DiagnosticRow(title: "检测失败", detail: "无法完成检测，请检查输入后重试。", level: .error)]
        }
    }

    private func repairTarget(_ report: DiagnosticReport, simulated: Proxy?) -> Item? {
        guard session.engine != nil, !report.failedProxies.isEmpty, let service = report.primaryService else { return nil }
        let item: Item
        if session.demo {
            guard let simulated else { return nil }
            item = Item(service, "示例 Wi-Fi", .proxy(simulated))
        } else {
            guard let live = try? NetworkReader.read().first(where: { $0.key == service && $0.value.category == .proxy })
            else { return nil }
            item = live
        }
        guard case .proxy(let current) = item.value,
              let target = report.repairTarget(service: service, current: current) else { return nil }
        return Item(service, item.name, .proxy(target))
    }
}

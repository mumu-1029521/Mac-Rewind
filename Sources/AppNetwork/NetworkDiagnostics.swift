import Foundation
import Network
import RewindCore
import SystemConfiguration
import dnssd

package struct DiagnosticRow: Identifiable, Sendable {
    package enum Level: Sendable { case ok, info, warning, error }
    package let id = UUID()
    package let title: String
    package let detail: String
    package let level: Level

    package init(title: String, detail: String, level: Level) {
        self.title = title
        self.detail = detail
        self.level = level
    }
}

package struct DiagnosticReport: Sendable {
    package var rows: [DiagnosticRow]
    package let primaryService: String?
    package let failedProxies: [SystemProxies.Setting]

    package func repairTarget(service: String, current: Proxy) -> Proxy? {
        guard service == primaryService, current.restorable else { return nil }
        func updated(_ kind: String, _ endpoint: Endpoint) -> Endpoint {
            guard endpoint.enabled, failedProxies.contains(where: {
                $0.kind == kind && $0.host == endpoint.host && $0.port == endpoint.port
            }) else { return endpoint }
            return Endpoint(false, endpoint.host, endpoint.port)
        }
        let target = Proxy(http: updated("HTTP", current.http), https: updated("HTTPS", current.https), access: .plain)
        return target == current ? nil : target
    }
}

package enum NetworkDiagnostics {
    package static func validHost(_ host: String) -> Bool {
        guard SafeField.host(host), !SafeField.ip(host), host.contains("."),
              let suffix = host.split(separator: ".").last else { return false }
        return suffix.first?.isLetter == true
    }

    package static func run(demo: Bool, host: String? = nil, simulatedProxy: Proxy? = nil,
                            checkGateway: Bool = false) async throws -> DiagnosticReport {
        try Task.checkCancellation()
        if let host, !validHost(host) { throw URLError(.badURL) }
        let state = demo ? State(interfaces: ["Wi-Fi · en0"], gateways: ["192.0.2.1"], dns: ["192.0.2.53"],
                                 tunnels: ["utun3"], service: Sample.serviceID) : State.current()
        var rows = state.rows
        if checkGateway {
            rows.append(try await gatewayResponse(state.gateways.first, demo: demo))
        }
        let proxies = demo ? sample(simulatedProxy) : SystemProxies(SCDynamicStoreCopyProxies(nil) as NSDictionary?)
        let (proxyRows, failed) = try await proxyReport(proxies, demo: demo, probe: connect)
        rows += proxyRows
        if let host {
            async let dns = demo ? true : try resolve(host)
            let status = demo ? (failed.isEmpty ? 200 : nil) : await httpsStatus(host)
            let resolved = try await dns
            rows.append(DiagnosticRow(title: "域名解析", detail: host + (resolved ? " 已解析。" : " 未解析到地址，请核对域名和 DNS。"),
                                      level: resolved ? .ok : .error))
            rows.append(DiagnosticRow(title: "HTTPS 连接", detail: host +
                (status.map { " 返回 HTTP \($0)。" } ?? " 未收到响应，请检查代理、证书或网站状态。"),
                level: status == nil ? .error : (status ?? 0) >= 400 ? .warning : .ok))
        }
        try Task.checkCancellation()
        return DiagnosticReport(rows: rows, primaryService: state.service, failedProxies: failed)
    }

    private static func sample(_ simulated: Proxy?) -> SystemProxies {
        let proxy = simulated ?? Proxy(http: Endpoint(true, "relay.example", 8888),
                                       https: Endpoint(true, "relay.example", 8443), access: .plain)
        var values: [String: Any] = ["ProxyAutoConfigEnable": proxy.pac ? 1 : 0,
                                     "ProxyAutoDiscoveryEnable": proxy.discovery ? 1 : 0]
        for (kind, endpoint) in [("HTTP", proxy.http), ("HTTPS", proxy.https)] where endpoint.enabled {
            values[kind + "Enable"] = 1
            values[kind + "Proxy"] = endpoint.host
            values[kind + "Port"] = endpoint.port
        }
        return SystemProxies(values as NSDictionary)
    }

    enum PortStatus { case open, refused, unknown, skipped }

    static func proxyReport(_ proxies: SystemProxies, demo: Bool = false,
                            probe: (NWEndpoint.Host, Int) async throws -> PortStatus) async throws
        -> (rows: [DiagnosticRow], failedProxies: [SystemProxies.Setting]) {
        var rows = [DiagnosticRow]()
        var failed = [SystemProxies.Setting]()
        if proxies.incomplete {
            rows.append(DiagnosticRow(title: "系统代理", detail: "代理配置缺失或无法完整读取，请核对系统设置。", level: .warning))
        }
        if proxies.automatic {
            rows.append(DiagnosticRow(title: "自动代理", detail: "已开启自动配置或发现，未执行代理脚本。", level: .info))
        }
        if proxies.settings.isEmpty && rows.isEmpty {
            rows.append(DiagnosticRow(title: "系统代理", detail: "未启用手动代理。", level: .info))
        }
        var results = [String: PortStatus]()
        for setting in proxies.settings {
            try Task.checkCancellation()
            let status: PortStatus
            if demo {
                status = setting.kind == "HTTPS" && setting.endpoint == "relay.example:8443" ? .refused : .open
            } else if let previous = results[setting.endpoint] {
                status = previous
            } else {
                let addresses = loopback(setting.host)
                var result: PortStatus = addresses.isEmpty ? .skipped : .refused
                for address in addresses {
                    let attempt = try await probe(address, setting.port)
                    if attempt == .open { result = .open; break }
                    if attempt != .refused { result = .unknown }
                }
                results[setting.endpoint] = result
                status = result
            }
            let detail: String
            let level: DiagnosticRow.Level
            switch status {
            case .open:
                detail = " 接受 TCP 连接。"
                level = .ok
            case .refused:
                detail = " 拒绝连接，请启动代理客户端或核对端口。"
                level = .error
                if !proxies.automatic && !proxies.incomplete { failed.append(setting) }
            case .unknown:
                detail = " 暂时无法确认端口状态，请重试。"
                level = .warning
            case .skipped:
                detail = " 非回环地址，未探测。"
                level = .info
            }
            rows.append(DiagnosticRow(title: setting.kind + " 代理", detail: setting.endpoint + detail, level: level))
        }
        return (rows, failed)
    }

    private static func loopback(_ host: String) -> [NWEndpoint.Host] {
        if host.lowercased() == "localhost" { return [.ipv4(.loopback), .ipv6(.loopback)] }
        if let ip = IPv4Address(host), ip.isLoopback { return [.ipv4(ip)] }
        if let ip = IPv6Address(host) {
            if ip.isLoopback { return [.ipv6(ip)] }
            if ip.isIPv4Mapped, let mapped = ip.asIPv4, mapped.isLoopback { return [.ipv4(mapped)] }
        }
        return []
    }

    private static func connect(_ host: NWEndpoint.Host, _ port: Int) async throws -> PortStatus {
        guard let port = NWEndpoint.Port(rawValue: UInt16(port)) else { return .unknown }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.preferNoProxies = true
        let connection = NWConnection(host: host, port: port, using: parameters)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            switch connection.state {
            case .ready: return .open
            case .waiting(.posix(.ECONNREFUSED)), .failed(.posix(.ECONNREFUSED)): return .refused
            case .failed, .cancelled: return .unknown
            default: try await Task.sleep(for: .milliseconds(25))
            }
        }
        return .unknown
    }

    private struct State {
        let interfaces: [String]
        let gateways: [String]
        let dns: [String]
        let tunnels: [String]
        let service: String?

        var rows: [DiagnosticRow] {
            [
                DiagnosticRow(title: "默认接口", detail: interfaces.isEmpty ? "未找到默认接口，请检查网络连接。" :
                                interfaces.joined(separator: "、"), level: interfaces.isEmpty ? .error : .ok),
                DiagnosticRow(title: "网关配置", detail: gateways.isEmpty ? "未获取到网关地址。" :
                                gateways.joined(separator: "、"), level: .info),
                DiagnosticRow(title: "系统 DNS", detail: dns.isEmpty ? "未获取到全局 DNS，可能使用专用解析器。" :
                                dns.joined(separator: "、"), level: dns.isEmpty ? .warning : .info),
                DiagnosticRow(title: "隧道接口", detail: tunnels.isEmpty ? "未发现启用的隧道接口。" :
                                tunnels.joined(separator: "、") + " · 仅凭接口无法判断 VPN 出口。", level: .info)
            ]
        }

        static func current() -> Self {
            func global(_ entity: CFString) -> [String: Any] {
                let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, entity)
                return SCDynamicStoreCopyValue(nil, key) as? [String: Any] ?? [:]
            }
            let routes = [global(kSCEntNetIPv4), global(kSCEntNetIPv6)].filter { $0["PrimaryInterface"] != nil }
            let services = Set(routes.map { $0["PrimaryService"] as? String })
            let names = Set(routes.compactMap { $0["PrimaryInterface"] as? String })
            var labels = [String: String]()
            for device in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
                guard let name = SCNetworkInterfaceGetBSDName(device) as String?, names.contains(name),
                      let type = SCNetworkInterfaceGetInterfaceType(device) as String? else { continue }
                if type == kSCNetworkInterfaceTypeIEEE80211 as String { labels[name] = "Wi-Fi · " + name }
                if type == kSCNetworkInterfaceTypeEthernet as String { labels[name] = "以太网 · " + name }
            }
            let servers = global(kSCEntNetDNS)["ServerAddresses"] as? [String] ?? []
            let gateways = routes.compactMap { route -> String? in
                guard let router = route["Router"] as? String else { return nil }
                if let ip = IPv6Address(router), ip.isLinkLocal, !router.contains("%"),
                   let device = route["PrimaryInterface"] as? String { return router + "%" + device }
                return router
            }
            return Self(interfaces: names.sorted().map { labels[$0] ?? $0 }, gateways: gateways, dns: servers,
                        tunnels: activeTunnels(), service: services.count == 1 ? services.first ?? nil : nil)
        }

        private static func activeTunnels() -> [String] {
            var list: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&list) == 0, let list else { return [] }
            defer { freeifaddrs(list) }
            var names = Set<String>()
            for node in sequence(first: list, next: { $0.pointee.ifa_next }) {
                guard node.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
                let name = String(cString: node.pointee.ifa_name)
                if ["utun", "tun", "ipsec", "ppp"].contains(where: name.hasPrefix) { names.insert(name) }
            }
            return names.sorted()
        }
    }

    private static func gatewayResponse(_ gateway: String?, demo: Bool) async throws -> DiagnosticRow {
        guard let gateway, IPv4Address(gateway) != nil || IPv6Address(gateway) != nil else {
            return DiagnosticRow(title: "网关响应", detail: "未获取到可测试的默认网关地址。", level: .info)
        }
        let success = DiagnosticRow(title: "网关响应", detail: gateway + " 已响应 ICMP 请求。", level: .ok)
        if demo { return success }
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gateway.contains(":") ? "/sbin/ping6" : "/sbin/ping")
        process.arguments = ["-n", "-c", "1", gateway]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            return DiagnosticRow(title: "网关响应", detail: "无法启动系统 ping 工具。", level: .warning)
        }
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        if !process.isRunning && process.terminationStatus == 0 { return success }
        return DiagnosticRow(title: "网关响应", detail: gateway + " 未响应，网关可能禁用 ICMP，请结合网站测试判断。", level: .warning)
    }

    private static func resolve(_ host: String) async throws -> Bool {
        try Task.checkCancellation()
        var query: DNSServiceRef?
        let answered = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        answered.initialize(to: false)
        defer { answered.deinitialize(count: 1); answered.deallocate() }
        let result = DNSServiceGetAddrInfo(&query, 0, 0, 0, host + ".", { _, _, _, error, _, address, _, context in
            if error == 0, address != nil { context?.assumingMemoryBound(to: Bool.self).pointee = true }
        }, answered)
        guard result == 0, let query else { return false }
        defer { DNSServiceRefDeallocate(query) }
        // Callbacks run synchronously during ProcessResult. Either address family can answer first.
        var descriptor = pollfd(fd: DNSServiceRefSockFD(query), events: Int16(POLLIN), revents: 0)
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if poll(&descriptor, 1, 0) > 0 {
                guard descriptor.revents & Int16(POLLIN) != 0, DNSServiceProcessResult(query) == 0 else { break }
                if answered.pointee { return true }
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    private static func httpsStatus(_ host: String) async -> Int? {
        guard !Task.isCancelled, let url = URL(string: "https://" + host + "/") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let result = try? await session.data(for: request, delegate: NoRedirect())
        return (result?.1 as? HTTPURLResponse)?.statusCode
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

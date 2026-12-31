import Foundation
import Network
import RewindCore

package struct ClashRoute: Hashable, Sendable {
    package let groups: [String]
    package let node: String

    init?(_ chain: [String]) {
        guard let first = chain.first, chain.allSatisfy({ !$0.isEmpty }) else { return nil }
        node = first
        groups = chain.dropFirst().reversed().filter { !$0.hasPrefix("MacRewind-") }
    }
}

package struct ClashTraffic: Decodable, Sendable {
    private struct Endpoint: Hashable, Sendable {
        let ip: Data
        let port: Int

        init?(_ host: String?, _ port: Int?) {
            guard let host, let port, (1...65535).contains(port), SafeField.ip(host) else { return nil }
            if let address = IPv4Address(host) {
                ip = address.rawValue
            } else if let address = IPv6Address(host) {
                ip = address.isIPv4Mapped ? address.asIPv4?.rawValue ?? address.rawValue : address.rawValue
            } else { return nil }
            self.port = port
        }
    }

    private struct Key: Hashable, Sendable {
        let network: String
        let source: Endpoint
    }

    private struct Flow: Sendable {
        let peer: Endpoint?
        let destinationPort: Int?
        let bundle: String?
        let route: ClashRoute
    }

    private var index = [Key: [Flow]]()
    private var byBundle = [String: Set<ClashRoute>]()
    private(set) var tracked = [String: [TrackedConnection]]()
    private(set) var connectionIDs = Set<UUID>()
    private var duplicateIDs = Set<UUID>()

    private enum Keys: String, CodingKey { case connections, id, start, metadata, chains }
    private enum Metadata: String, CodingKey {
        case network, type, sourceIP, sourcePort, inboundIP, inboundPort, destinationIP, destinationPort, processPath
    }

    package init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        if try root.decodeNil(forKey: .connections) { return }
        var connections = try root.nestedUnkeyedContainer(forKey: .connections)
        while !connections.isAtEnd {
            let entry = try connections.superDecoder()
            guard let fields = try? entry.container(keyedBy: Keys.self) else { continue }
            let id = try? fields.decode(UUID.self, forKey: .id)
            if let id, !connectionIDs.insert(id).inserted { duplicateIDs.insert(id) }
            guard let chain = try? fields.decode([String].self, forKey: .chains),
                  let route = ClashRoute(chain),
                  let data = try? fields.nestedContainer(keyedBy: Metadata.self, forKey: .metadata) else { continue }
            func string(_ key: Metadata) -> String? { try? data.decode(String.self, forKey: key) }
            func port(_ key: Metadata) -> Int? {
                (try? data.decode(Int.self, forKey: key)) ?? string(key).flatMap(Int.init)
            }
            guard let network = string(.network)?.uppercased(), network == "TCP" || network == "UDP",
                  let source = Endpoint(string(.sourceIP), port(.sourcePort)) else { continue }
            let path = string(.processPath) ?? ""
            let bundle = path.range(of: ".app/Contents/").map { String(path[..<$0.lowerBound]) + ".app" }
            if let bundle {
                byBundle[bundle, default: []].insert(route)
                if let id, path.hasPrefix("/"), !path.contains("/../"), !path.contains("/./"),
                   let stamp = try? fields.decode(String.self, forKey: .start),
                   let started = try? Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains(".")).parse(stamp) {
                    let selector = chain.last.flatMap { $0.hasPrefix("MacRewind-") ? $0 : nil }
                    tracked[bundle, default: []].append(TrackedConnection(id: id, started: started,
                                                                           route: route, selector: selector))
                }
            }

            // Explicit proxies see the app connect to their listener. TUN sees the destination instead.
            let tunnel = string(.type)?.lowercased() == "tun"
            let peer = tunnel ? Endpoint(string(.destinationIP), port(.destinationPort))
                              : Endpoint(string(.inboundIP), port(.inboundPort))
            let missingDestination = string(.destinationIP)?.isEmpty ?? true
            let flow = Flow(peer: peer, destinationPort: tunnel && missingDestination ? port(.destinationPort) : nil,
                            bundle: path.isEmpty ? nil : (bundle ?? ""), route: route)
            index[Key(network: network, source: source), default: []].append(flow)
        }
    }

    package func routes(for bundlePath: String) -> Set<ClashRoute> { byBundle[bundlePath] ?? [] }

    func connections(for target: ClashTarget) -> [TrackedConnection] {
        (tracked[target.path] ?? []).filter { !duplicateIDs.contains($0.id) }
    }

    package func route(transport: String, localIP: String, localPort: Int, peerIP: String,
                       peerPort: Int, bundlePath: String?) -> ClashRoute? {
        guard let source = Endpoint(localIP, localPort), let peer = Endpoint(peerIP, peerPort),
              let candidates = index[Key(network: transport.uppercased(), source: source)] else { return nil }
        var match: ClashRoute?
        for flow in candidates {
            if let bundlePath, let owner = flow.bundle, owner != bundlePath { continue }
            if let endpoint = flow.peer {
                guard peer == endpoint else { continue }
            } else {
                guard let bundlePath, flow.bundle == bundlePath, flow.destinationPort == peerPort else { continue }
            }
            if let match, match != flow.route { return nil }
            match = flow.route
        }
        return match
    }
}

extension ClashTraffic {
    private init() {}

    static func sample(_ selections: [ClashTarget: ClashSelection]) -> Self {
        var traffic = Self()
        func add(_ id: String, _ ip: String, _ port: Int, _ peer: String, _ peerPort: Int, _ initial: [String]) {
            let selection = selections.first { $0.key.id == id }?.value
            let chain: [String]
            switch selection?.current ?? "PASS" {
            case "PASS": chain = initial
            case "节点选择": chain = ["示例 · 东京", "自动选择", "节点选择"]
            case "影音服务": chain = ["示例 · 新加坡", "影音服务"]
            case "自动选择": chain = ["示例 · 东京", "自动选择"]
            case let node: chain = [node]
            }
            guard let source = Endpoint(ip, port), let route = ClashRoute(chain) else { return }
            if let selection {
                let bundle = selection.target.path
                traffic.tracked[bundle, default: []].append(TrackedConnection(
                    id: UUID(), started: Date(), route: route,
                    selector: selection.current == "PASS" ? nil : selection.target.group))
            }
            let flow = Flow(peer: Endpoint(peer, peerPort), destinationPort: nil, bundle: selection?.target.path, route: route)
            traffic.index[Key(network: "TCP", source: source)] = [flow]
        }
        add("org.example.app101", "127.0.0.1", 58230, "127.0.0.1", 7890, ["示例 · 东京", "自动选择", "节点选择"])
        add("org.example.app101", "2001:db8:10::2", 50630, "2001:db8:10::42", 443, ["示例 · 新加坡", "影音服务"])
        add("org.example.app103", "192.0.2.8", 52349, "198.51.100.28", 1080, ["示例 · 东京", "自动选择"])
        return traffic
    }
}

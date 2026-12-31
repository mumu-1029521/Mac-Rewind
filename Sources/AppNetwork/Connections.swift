import Foundation
import Network
import RewindCore

private func address(_ host: String, _ port: Int) -> String {
    host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
}

package struct SystemProxies: Sendable {
    package struct Setting: Sendable {
        package let kind: String
        package let host: String
        package let port: Int
        package var endpoint: String { address(host, port) }
    }

    package let settings: [Setting]
    package let automatic: Bool
    package let incomplete: Bool

    init(_ values: NSDictionary?) {
        var invalid = values == nil
        settings = ["HTTP", "HTTPS", "SOCKS"].compactMap { kind in
            guard values?[kind + "Enable"] as? Int == 1 else { return nil }
            guard let host = values?[kind + "Proxy"] as? String, SafeField.host(host),
                  let port = values?[kind + "Port"] as? Int, (1...65535).contains(port) else {
                invalid = true
                return nil
            }
            return Setting(kind: kind, host: host, port: port)
        }
        automatic = values?["ProxyAutoConfigEnable"] as? Int == 1 || values?["ProxyAutoDiscoveryEnable"] as? Int == 1
        incomplete = invalid
    }

    private func numericIP(_ host: String) -> Data? {
        guard SafeField.ip(host) else { return nil }
        if let ip = IPv4Address(host) { return ip.rawValue }
        guard let ip = IPv6Address(host) else { return nil }
        if ip.isIPv4Mapped { return ip.asIPv4?.rawValue }
        return ip.rawValue
    }

    func matches(_ socket: SocketRow) -> [String] {
        guard socket.transport == "TCP", let peer = numericIP(socket.peerIP) else { return [] }
        return settings.compactMap { setting in
            guard setting.port == socket.peerPort else { return nil }
            if setting.host.lowercased() == "localhost" {
                return peer == IPv4Address.loopback.rawValue || peer == IPv6Address.loopback.rawValue ? setting.kind : nil
            }
            return numericIP(setting.host) == peer ? setting.kind : nil
        }
    }
}

package struct AppConnection: Identifiable, Sendable {
    package let socket: SocketRow
    package let interfaceType: String
    package let proxies: [String]
    package let localPeer: String?
    package var id: SocketRow { socket }
    package var local: String { address(socket.localIP, socket.localPort) }
    package var peer: String { address(socket.peerIP, socket.peerPort) }
    package var tunnel: Bool { interfaceType == "隧道" }

    package func contains(_ term: String) -> Bool {
        [socket.process, String(socket.pid), socket.transport, socket.interface, interfaceType, local, peer,
         localPeer ?? "", proxies.joined(separator: " / ")].contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

package struct ApplicationConnections: Identifiable, Sendable {
    package let id: Int32
    package let name: String
    package let isApplication: Bool
    package let connections: [AppConnection]
}

package struct ConnectionReport: Sendable {
    package let date = Date()
    package let apps: [ApplicationConnections]
    package let proxies: SystemProxies

    init(sockets: [SocketRow], proxies: SystemProxies, interfaces: [String: String],
         applications: [Int32: String], owners: [Int32: Int32] = [:]) {
        self.proxies = proxies
        var grouped = [Int32: [AppConnection]]()
        // Attribute a local peer only when the reverse socket belongs to one process.
        let localSockets = Dictionary(grouping: sockets.filter { $0.interface == "lo0" && $0.transport == "TCP" }) {
            address($0.localIP, $0.localPort) + " " + address($0.peerIP, $0.peerPort)
        }
        func localPeer(_ row: SocketRow) -> String? {
            guard row.interface == "lo0", row.transport == "TCP",
                  let peers = localSockets[address(row.peerIP, row.peerPort) + " " + address(row.localIP, row.localPort)],
                  let first = peers.first, peers.allSatisfy({ $0.pid == first.pid }) else { return nil }
            return applications[owners[first.pid] ?? first.pid] ?? first.process
        }
        for row in Set(sockets) {
            let type: String
            if row.interface.hasPrefix("utun") || row.interface.hasPrefix("tun") || row.interface.hasPrefix("ipsec") {
                type = "隧道"
            } else if row.interface == "lo0" {
                type = "本机"
            } else {
                type = interfaces[row.interface] ?? ""
            }
            let connection = AppConnection(socket: row, interfaceType: type, proxies: proxies.matches(row),
                                           localPeer: localPeer(row))
            grouped[owners[row.pid] ?? row.pid, default: []].append(connection)
        }
        apps = Set(applications.keys).union(grouped.keys).compactMap { pid -> ApplicationConnections? in
            let connections = (grouped[pid] ?? []).sorted {
                if $0.proxies.isEmpty != $1.proxies.isEmpty { return $1.proxies.isEmpty }
                if $0.tunnel != $1.tunnel { return $0.tunnel }
                if $0.peer != $1.peer { return $0.peer < $1.peer }
                return $0.local < $1.local
            }
            guard let name = applications[pid] ?? connections.first?.socket.process else { return nil }
            return ApplicationConnections(id: pid, name: name, isApplication: applications[pid] != nil,
                                          connections: connections)
        }.sorted {
            if $0.connections.isEmpty != $1.connections.isEmpty { return $1.connections.isEmpty }
            if $0.isApplication != $1.isApplication { return $0.isApplication }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

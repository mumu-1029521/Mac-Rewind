import Foundation
import Testing
@testable import AppNetwork

private func connection(to ip: String, port: Int = 8080, transport: String = "TCP") -> SocketRow {
    SocketRow(pid: 1, process: "Demo", transport: transport, interface: "en0",
              localIP: "192.0.2.1", localPort: 52000, peerIP: ip, peerPort: port)
}

@Test func proxyMatchingRequiresTheFullTCPPeer() {
    let proxies = SystemProxies([
        "HTTPEnable": 1, "HTTPProxy": "192.0.2.2", "HTTPPort": 8080,
        "HTTPSEnable": 1, "HTTPSProxy": "relay.example", "HTTPSPort": 8080,
        "SOCKSEnable": 0, "SOCKSProxy": "192.0.2.3", "SOCKSPort": 8080
    ])
    #expect(proxies.settings.map(\.kind) == ["HTTP", "HTTPS"])
    #expect(proxies.matches(connection(to: "192.0.2.2")) == ["HTTP"])
    #expect(proxies.matches(connection(to: "192.0.2.3")).isEmpty)
    #expect(proxies.matches(connection(to: "192.0.2.2", port: 443)).isEmpty)
    #expect(proxies.matches(connection(to: "192.0.2.2", transport: "UDP")).isEmpty)
    #expect(proxies.matches(connection(to: "relay.example")).isEmpty)
}

@Test func invalidProxySettingsAreExcludedWithoutHidingAutomaticConfiguration() {
    let proxies = SystemProxies([
        "HTTPEnable": 1, "HTTPProxy": "user@relay.example", "HTTPPort": 8080,
        "HTTPSEnable": 1, "HTTPSProxy": "192.0.2.2", "HTTPSPort": 65536,
        "SOCKSEnable": 1, "SOCKSPort": 1080, "ProxyAutoConfigEnable": 1
    ])
    #expect(proxies.incomplete)
    #expect(proxies.automatic)
    #expect(proxies.settings.isEmpty)
    #expect(SystemProxies(nil).incomplete)
}

@Test func proxyMatchingNormalizesNumericAddressesAndLocalhost() {
    let proxies = SystemProxies([
        "HTTPEnable": 1, "HTTPProxy": "Localhost", "HTTPPort": 8080,
        "HTTPSEnable": 1, "HTTPSProxy": "2001:db8::2", "HTTPSPort": 8080,
        "SOCKSEnable": 1, "SOCKSProxy": "192.0.2.2", "SOCKSPort": 8080
    ])
    #expect(proxies.matches(connection(to: "::1")) == ["HTTP"])
    #expect(proxies.matches(connection(to: "127.0.0.1")) == ["HTTP"])
    #expect(proxies.matches(connection(to: "2001:db8:0:0:0:0:0:2")) == ["HTTPS"])
    #expect(proxies.matches(connection(to: "::ffff:192.0.2.2")) == ["SOCKS"])
}

@Test func demoPreservesEachPathAndAttributesEmbeddedHelpers() throws {
    let report = try ConnectionReader.read(demo: true)
    let browser = try #require(report.apps.first { $0.id == 101 })
    #expect(browser.connections.count == 4)
    #expect(!report.apps.contains { $0.id == 102 })
    let helper = try #require(browser.connections.first { $0.tunnel })
    #expect(helper.socket.pid == 102)
    #expect(helper.peer == "[2001:db8:10::42]:443")
    #expect(helper.proxies.isEmpty)
    let loopback = try #require(browser.connections.first { $0.socket.interface == "lo0" })
    #expect(loopback.localPeer == "Tide Relay")
    #expect(loopback.proxies == ["HTTP", "HTTPS"])
    #expect(browser.connections.contains { $0.interfaceType == "Wi-Fi" && $0.proxies.isEmpty })
    #expect(report.apps.contains { $0.id == 105 && !$0.isApplication })
    #expect(report.apps.contains { $0.id == 106 && $0.connections.isEmpty })
}

@Test func ambiguousLocalPeerIsNotAttributedToEitherProcess() throws {
    let sockets = try NetTop.parse("""
        ,interface,state,
        Client.10,,,
        tcp4 127.0.0.1:52000<->127.0.0.1:7890,lo0,Established,
        Relay.11,,,
        tcp4 127.0.0.1:7890<->127.0.0.1:52000,lo0,Established,
        Other.12,,,
        tcp4 127.0.0.1:7890<->127.0.0.1:52000,lo0,Established,
        """)
    let report = ConnectionReport(sockets: sockets, proxies: SystemProxies([:]), interfaces: [:], applications: [:])
    let client = try #require(report.apps.first { $0.id == 10 }?.connections.first)
    #expect(client.localPeer == nil)
    #expect(client.proxies.isEmpty)
}

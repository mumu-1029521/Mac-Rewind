import Foundation
import Testing
@testable import ClashControl

private let orbitPath = "/Applications/Orbit.app"

private func traffic(_ connections: String) throws -> ClashTraffic {
    let json = #"{"downloadTotal":42,"uploadTotal":10,"connections":\#(connections)}"#
    return try JSONDecoder().decode(ClashTraffic.self, from: Data(json.utf8))
}

private func proxyFlow(node: String = "东京") -> String {
    """
    {"metadata":{"network":"tcp","type":"HTTPS",
      "sourceIP":"127.0.0.1","sourcePort":"58230","inboundIP":"127.0.0.1","inboundPort":"7890",
      "destinationIP":"203.0.113.25","destinationPort":"443",
      "processPath":"\(orbitPath)/Contents/Frameworks/Orbit Helper.app/Contents/MacOS/Orbit Helper"},
     "chains":["\(node)","自动选择","影音","MacRewind-org.example.orbit"],"rule":"ProcessPathRegex"}
    """
}

private func proxyRoute(_ snapshot: ClashTraffic, transport: String = "TCP", localPort: Int = 58230,
                        peerIP: String = "127.0.0.1", peerPort: Int = 7890, path: String = orbitPath) -> ClashRoute? {
    snapshot.route(transport: transport, localIP: "127.0.0.1", localPort: localPort,
                   peerIP: peerIP, peerPort: peerPort, bundlePath: path)
}

@Test func clashProxyShowsOuterToInnerGroupsAndActualNode() throws {
    let snapshot = try traffic("[\(proxyFlow())]")
    let route = try #require(proxyRoute(snapshot))
    #expect(route.groups == ["影音", "自动选择"])
    #expect(route.node == "东京")
    #expect(proxyRoute(snapshot, peerIP: "203.0.113.25", peerPort: 443) == nil)
}

@Test func clashProxyRequiresTheSameSocketAndApplication() throws {
    let snapshot = try traffic("[\(proxyFlow())]")
    #expect(proxyRoute(snapshot, transport: "UDP") == nil)
    #expect(proxyRoute(snapshot, localPort: 58231) == nil)
    #expect(proxyRoute(snapshot, peerIP: "127.0.0.2") == nil)
    #expect(proxyRoute(snapshot, peerPort: 7891) == nil)
    #expect(proxyRoute(snapshot, path: "/Applications/Tide.app") == nil)
}

@Test func conflictingClashChainsAreNotAssignedToOneSocket() throws {
    let snapshot = try traffic("[\(proxyFlow()),\(proxyFlow(node: "新加坡"))]")
    #expect(proxyRoute(snapshot) == nil)
    #expect(Set(snapshot.routes(for: orbitPath).map(\.node)) == Set(["东京", "新加坡"]))
}

@Test func clashTunNormalizesIPv6AndRequiresTheDestinationEndpoint() throws {
    let snapshot = try traffic("""
        [{"metadata":{"network":"udp","type":"Tun","sourceIP":"2001:db8::1","sourcePort":51234,
          "destinationIP":"2001:db8::2","destinationPort":443,"inboundIP":"","inboundPort":0,
          "processPath":"\(orbitPath)/Contents/MacOS/Orbit"},"chains":["DIRECT"]}]
        """)
    func route(_ peer: String, port: Int = 443) -> ClashRoute? {
        snapshot.route(transport: "UDP", localIP: "2001:db8:0:0:0:0:0:1", localPort: 51234,
                       peerIP: peer, peerPort: port, bundlePath: orbitPath)
    }
    let direct = try #require(route("2001:db8::2"))
    #expect(direct.node == "DIRECT")
    #expect(direct.groups.isEmpty)
    #expect(route("2001:db8::3") == nil)
    #expect(route("2001:db8::2", port: 8443) == nil)
}

@Test func clashTunMatchesIPv4MappedAddresses() throws {
    let snapshot = try traffic("""
        [{"metadata":{"network":"tcp","type":"Tun","sourceIP":"::ffff:192.0.2.8","sourcePort":"51000",
          "destinationIP":"203.0.113.25","destinationPort":"443","inboundIP":"","inboundPort":"0",
          "processPath":"\(orbitPath)/Contents/MacOS/Orbit"},"chains":["Relay","Web"]}]
        """)
    let route = snapshot.route(transport: "TCP", localIP: "192.0.2.8", localPort: 51000,
                               peerIP: "::ffff:203.0.113.25", peerPort: 443, bundlePath: orbitPath)
    #expect(route?.node == "Relay")
}

@Test func emptyClashSnapshotAcceptsNullConnections() throws {
    let snapshot = try traffic("null")
    #expect(proxyRoute(snapshot) == nil)
}

@Test func routesAreAttributedToTheirEnclosingAppWithoutGuessingFromNames() throws {
    let snapshot = try traffic("[\(proxyFlow()),\(proxyFlow(node: "柏林"))]")
    #expect(snapshot.routes(for: orbitPath).map(\.node).sorted() == ["东京", "柏林"])
    #expect(snapshot.routes(for: "/Other/Orbit.app").isEmpty)
    let other = proxyFlow().replacingOccurrences(of: orbitPath + "/Contents/Frameworks/Orbit Helper.app/Contents/MacOS/Orbit Helper", with: "/usr/bin/Orbit")
    #expect(proxyRoute(try traffic("[\(other)]")) == nil)
}

@Test func perAppDemoSelectionChangesOnlyItsOwnObservedRoutes() async throws {
    let controller = ClashController(demo: true)
    let browser = try #require(ClashTarget(id: "org.example.app101", path: "/Applications/Orbit Browser.app"))
    let mail = try #require(ClashTarget(id: "org.example.app103", path: "/Applications/Tide Mail.app"))
    let before = await controller.applicationRoutes(for: [browser, mail])
    let app = try #require(before.selections[browser])
    _ = try await controller.change(app, to: "影音服务", confirmed: true)
    let after = await controller.applicationRoutes(for: [browser, mail])
    #expect(before.groups == after.groups)
    #expect(before.selections[mail] == after.selections[mail])
    #expect(after.selections[browser]?.undo == "PASS")
    let route = after.traffic?.route(transport: "TCP", localIP: "127.0.0.1", localPort: 58230,
                                     peerIP: "127.0.0.1", peerPort: 7890, bundlePath: browser.path)
    #expect(route?.groups == ["影音服务"])
    #expect(route?.node == "示例 · 新加坡")
}

import Foundation
import Testing
@testable import ClashControl

private let target = ClashTarget(id: "org.example.browser", path: "/Applications/Browser.app")!
private let epoch = Date(timeIntervalSince1970: 100)
private func flow(_ chain: [String], offset: TimeInterval = 2, owned: Bool = true) -> TrackedConnection {
    TrackedConnection(id: UUID(), started: epoch.addingTimeInterval(offset),
                      route: ClashRoute(chain)!, selector: owned ? target.group : nil)
}

@Test func routeCheckRequiresNewFlowsAndTheChosenGroup() {
    var check = RouteCheck(choice: "Main", since: epoch)
    let now = epoch.addingTimeInterval(4)
    let old = flow(["Tokyo", "Main"], offset: -1)
    #expect(check.observe([old], for: target, now: now) == .waiting)
    #expect(check.observe([old], for: target, now: now.addingTimeInterval(30)) == .unobserved)
    #expect(check.observe([flow(["Tokyo", "Auto", "Main"])], for: target, now: now) == .matched)
    #expect(check.observe([flow(["Tokyo", "Other"])], for: target, now: now) == .mixed)
    var withoutSelector = RouteCheck(choice: "Main", since: epoch)
    #expect(withoutSelector.observe([flow(["Tokyo", "Main"], owned: false)], for: target, now: now) == .mismatched)
}

@Test func routeCheckDistinguishesDirectAndFollowingRules() {
    var direct = RouteCheck(choice: "DIRECT", since: epoch)
    var follow = RouteCheck(choice: "PASS", since: epoch)
    let now = epoch.addingTimeInterval(5)
    #expect(direct.observe([flow(["DIRECT"])], for: target, now: now) == .matched)
    #expect(follow.observe([flow(["Tokyo", "Main"], owned: false)], for: target, now: now) == .matched)
}

@Test func routeCheckDecodesMihomoTimestampsAndExcludesMissingOwners() throws {
    let data = Data("""
    {"connections":[{"id":"01900000-0000-4000-8000-000000000101","start":"2026-12-31T14:32:02.200123456+08:00",
    "metadata":{"network":"tcp","sourceIP":"127.0.0.1","sourcePort":"4321","processPath":"/Applications/Browser.app/Contents/MacOS/Main"},
    "chains":["DIRECT","MacRewind-org.example.browser"]}]}
    """.utf8)
    let snapshot = try JSONDecoder().decode(ClashTraffic.self, from: data)
    let item = try #require(snapshot.tracked[target.path]?.first)
    #expect(item.selector == target.group)
    #expect(item.route.node == "DIRECT")
}

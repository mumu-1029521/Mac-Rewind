import Foundation
import os
import Testing
@testable import ClashControl

private let browser = ClashTarget(id: "org.example.browser", path: "/Applications/Orbit.app")!

private struct MemoryClash: ClashTransport {
    enum Scenario { case normal, globalMode, processOff, differentPath, shared, globalSelected, failedReadback }
    let scenario: Scenario
    private let changes = OSAllocatedUnfairLock(initialState: [String]())
    var writes: [String] { changes.withLock { $0 } }

    init(_ scenario: Scenario = .normal) { self.scenario = scenario }

    func request(method: String, path: String, body: Data?) throws -> Data {
        let group = browser.group
        let response: [String: Any]
        switch (method, path) {
        case ("GET", "/configs"):
            response = ["mode": scenario == .globalMode ? "global" : "rule",
                        "find-process-mode": scenario == .processOff ? "off" : "strict"]
        case ("GET", "/rules"):
            let pattern = scenario == .differentPath ? "^/Applications/Other.*" : browser.pattern
            response = ["rules": [["type": "ProcessPathRegex", "payload": pattern, "proxy": group]]]
        case ("GET", "/proxies"):
            if scenario == .failedReadback && !writes.isEmpty { throw ClashError.unavailable }
            let other = scenario == .shared ? "Shared" : "GLOBAL"
            response = ["proxies": [
                group: ["type": "Selector", "now": writes.last ?? "PASS", "all": ["PASS", "DIRECT", "Relay"]],
                other: ["type": "Selector", "now": scenario == .globalSelected ? group : "DIRECT", "all": ["DIRECT", group]]
            ]]
        case ("PUT", "/proxies/" + group):
            let payload = try JSONDecoder().decode([String: String].self, from: body ?? Data())
            guard let name = payload["name"], payload.count == 1 else { throw ClashError.rejected }
            changes.withLock { $0.append(name) }
            return Data()
        default:
            Issue.record("Unexpected Clash request \(method) \(path)")
            throw ClashError.rejected
        }
        return try JSONSerialization.data(withJSONObject: response)
    }
}

@Test func demoClashChangeAndUndoAreLimitedToOneApplication() async throws {
    let controller = ClashController(demo: true)
    let mail = try #require(ClashTarget(id: "org.example.mail", path: "/Applications/Tide.app"))
    let original = try #require(try await controller.read(browser))
    let other = try #require(try await controller.read(mail))
    let result = try await controller.change(original, to: "DIRECT", confirmed: true)
    #expect(result.current == "DIRECT")
    #expect(try await controller.read(mail) == other)
    let undo = try #require(result.undo)
    let restored = try await controller.change(result, to: undo, confirmed: true)
    #expect(restored.current == original.current)
}

@Test func clashChangeRequiresConfirmationAndFreshSelection() async throws {
    let transport = MemoryClash()
    let controller = ClashController(transport: transport)
    let original = try #require(try await controller.read(browser))
    await #expect(throws: ClashError.cancelled) {
        try await controller.change(original, to: "Relay", confirmed: false)
    }
    #expect(transport.writes.isEmpty)
    let result = try await controller.change(original, to: "Relay", confirmed: true)
    #expect(result.current == "Relay")
    #expect(result.undo == "PASS")
    await #expect(throws: ClashError.conflict) {
        try await controller.change(original, to: "DIRECT", confirmed: true)
    }
    #expect(transport.writes == ["Relay"])
}

@Test func clashRechecksModePathAndExclusiveGroupBeforeWriting() async throws {
    let controller = ClashController(transport: MemoryClash())
    let original = try #require(try await controller.read(browser))
    let cases: [(MemoryClash.Scenario, ClashError)] = [
        (.globalMode, .notRuleMode), (.processOff, .noProcess), (.differentPath, .conflict),
        (.shared, .conflict), (.globalSelected, .conflict)
    ]
    for (scenario, error) in cases {
        let transport = MemoryClash(scenario)
        let changed = ClashController(transport: transport)
        await #expect(throws: error) {
            try await changed.change(original, to: "Relay", confirmed: true)
        }
        #expect(transport.writes.isEmpty)
    }
}

@Test func failedClashReadbackDoesNotClaimSuccessOrRetry() async throws {
    let transport = MemoryClash(.failedReadback)
    let controller = ClashController(transport: transport)
    let original = try #require(try await controller.read(browser))
    await #expect(throws: ClashError.unverified) {
        try await controller.change(original, to: "DIRECT", confirmed: true)
    }
    #expect(transport.writes == ["DIRECT"])
}

@Test func clashPathPatternEscapesMetacharactersAndRequiresTheBundleBoundary() throws {
    let path = "/Applications/Orbit (Dev)+[1].app"
    let app = try #require(ClashTarget(id: "org.example.orbit", path: path))
    let regex = try NSRegularExpression(pattern: app.pattern)
    func matches(_ executable: String) -> Bool {
        regex.firstMatch(in: executable, range: NSRange(executable.startIndex..., in: executable)) != nil
    }
    #expect(matches(path + "/Contents/MacOS/Orbit"))
    #expect(!matches(path + ".other/Contents/MacOS/Orbit"))
    #expect(!matches("/Volumes/Test" + path + "/Contents/MacOS/Orbit"))
    #expect(!matches("/Applications/Orbit Dev1Xapp/Contents/MacOS/Orbit"))
}

@Test func readingExistingGroupsRequiresOnlyTheProxyList() async throws {
    let transport = MemoryClash(.globalMode)
    let controller = ClashController(transport: transport)
    let groups = try await controller.groups()
    #expect(groups.map(\.name) == ["GLOBAL"])
    #expect(groups.first?.options == ["DIRECT"])
    #expect(transport.writes.isEmpty)
}

@Test func groupSwitchRequiresFreshStateAndSupportsUndo() async throws {
    let controller = ClashController(demo: true)
    let before = try await controller.groups()
    let group = try #require(before.first { $0.selectable })
    let automatic = try #require(before.first { !$0.selectable })
    await #expect(throws: ClashError.cancelled) {
        try await controller.switchGroup(group, to: "DIRECT", confirmed: false)
    }
    await #expect(throws: ClashError.conflict) {
        try await controller.switchGroup(automatic, to: "示例 · 新加坡", confirmed: true)
    }
    let changed = try await controller.switchGroup(group, to: "DIRECT", confirmed: true)
    let new = try #require(changed.first { $0.name == group.name })
    #expect(new.current == "DIRECT")
    #expect(new.undo == group.current)
    #expect(changed.filter { $0.name != group.name } == before.filter { $0.name != group.name })
    await #expect(throws: ClashError.conflict) {
        try await controller.switchGroup(group, to: "DIRECT", confirmed: true)
    }
    let undo = try #require(new.undo)
    let restored = try await controller.switchGroup(new, to: undo, confirmed: true)
    #expect(restored.first { $0.name == group.name }?.current == group.current)
}

@Test func groupNameIsASingleEncodedPathSegment() {
    func group(_ name: String) -> ClashGroup {
        ClashGroup(name: name, type: "Selector", current: "DIRECT", options: ["DIRECT", "Relay"], undo: nil)
    }
    #expect(group("分组 / +#?%").requestPath == "/proxies/%E5%88%86%E7%BB%84%20%2F%20%2B%23%3F%25")
    for invalid in [".", "..", "", "name%2Fother", "bad\r\nheader"] {
        #expect(!group(invalid).selectable)
    }
}

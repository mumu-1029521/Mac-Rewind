import Foundation
import os
import Testing
@testable import ClashControl

private let orbit = ClashTarget(id: "org.example.orbit", path: "/Applications/Orbit.app")!
private let executable = "/Applications/Orbit.app/Contents/MacOS/Orbit"
private let otherCopy = "/Volumes/Example/Orbit.app/Contents/MacOS/Orbit"
private let firstID = "0190abcd-0000-4000-8000-000000000001"

private func connection(_ id: String = firstID, path: String = executable,
                        start: String = "2026-12-31T14:32:02.200123456+08:00") -> String {
    """
    {"id":"\(id)","start":"\(start)","chains":["DIRECT"],
     "metadata":{"network":"tcp","sourceIP":"127.0.0.1","sourcePort":"4321","processPath":"\(path)"}}
    """
}

private struct ReconnectTransport: ClashTransport {
    private struct State {
        var snapshots: [Data]
        var deleted = [String]()
    }
    private let state: OSAllocatedUnfairLock<State>
    var deleted: [String] { state.withLock { $0.deleted } }

    init(_ snapshots: [[String]]) {
        let frames = snapshots.map { Data(#"{"connections":[\#($0.joined(separator: ","))]}"#.utf8) }
        state = OSAllocatedUnfairLock(initialState: State(snapshots: frames))
    }

    func request(method: String, path: String, body: Data?) throws -> Data {
        try state.withLock { state in
            if method == "GET", path == "/connections", body == nil {
                guard !state.snapshots.isEmpty else { throw ClashError.unavailable }
                return state.snapshots.removeFirst()
            }
            if method == "DELETE", body == nil,
               let id = UUID(uuidString: String(path.dropFirst("/connections/".count))),
               path == "/connections/" + id.uuidString.lowercased() {
                state.deleted.append(path)
                return Data()
            }
            Issue.record("Unexpected reconnect request \(method) \(path)")
            throw ClashError.rejected
        }
    }
}

@Test func reconnectPreviewAndCancellationNeverDeleteConnections() async throws {
    let transport = ReconnectTransport([[connection(), connection(UUID().uuidString, path: otherCopy)]])
    let controller = ClashController(transport: transport)
    let plan = try await controller.prepareReconnect(orbit)
    #expect(plan.count == 1)
    #expect(transport.deleted.isEmpty)
    await #expect(throws: ClashError.cancelled) {
        try await controller.reconnect(plan, confirmed: false)
    }
    #expect(transport.deleted.isEmpty)
}

@Test func reconnectIgnoresMissingOwnersAndInvalidIdentities() async throws {
    let transport = ReconnectTransport([[
        connection(), connection(path: otherCopy),
        connection(UUID().uuidString, path: ""), connection(UUID().uuidString, path: otherCopy),
        connection("not-a-uuid"), connection(UUID().uuidString, start: "invalid")
    ]])
    let controller = ClashController(transport: transport)
    let plan = try await controller.prepareReconnect(orbit)
    #expect(plan.count == 0)
    #expect(transport.deleted.isEmpty)
}

@Test func reconnectOnlyDeletesUnchangedPreviewedConnectionsForTheSelectedApp() async throws {
    let transferred = UUID().uuidString.lowercased()
    let reused = UUID().uuidString.lowercased()
    let old = [connection(), connection(transferred), connection(reused), connection(UUID().uuidString)]
    let untouched = [connection(transferred, path: otherCopy),
                     connection(reused, start: "2026-12-31T14:32:03+08:00"),
                     connection(UUID().uuidString)]
    let transport = ReconnectTransport([old, [connection()] + untouched, untouched])
    let controller = ClashController(transport: transport)
    let plan = try await controller.prepareReconnect(orbit)
    #expect(plan.count == 4)
    let result = try await controller.reconnect(plan, confirmed: true)
    #expect(transport.deleted == ["/connections/" + firstID])
    #expect(result.closed == 1)
    #expect(result.skipped == 3)
    #expect(result.remaining == 0)
}

@Test func reconnectCountsAnOpenConnectionAsRemainingDespiteSuccessfulDelete() async throws {
    let open = [connection()]
    let transport = ReconnectTransport([open, open, open])
    let controller = ClashController(transport: transport)
    let plan = try await controller.prepareReconnect(orbit)
    let result = try await controller.reconnect(plan, confirmed: true)
    #expect(transport.deleted == ["/connections/" + firstID])
    #expect(result.closed == 0)
    #expect(result.skipped == 0)
    #expect(result.remaining == 1)
}

@Test func reconnectReadbackFailureIsUnverifiedAndDoesNotRetryDeletion() async throws {
    let transport = ReconnectTransport([[connection()], [connection()]])
    let controller = ClashController(transport: transport)
    let plan = try await controller.prepareReconnect(orbit)
    await #expect(throws: ClashError.unverified) {
        try await controller.reconnect(plan, confirmed: true)
    }
    #expect(transport.deleted == ["/connections/" + firstID])
}

@Test func reconnectTransportRejectsGlobalOrMalformedDeletion() {
    let socket = VergeSocket(path: "/tmp/\(UUID().uuidString)/fixture.sock")
    for path in ["/connections", "/connections/", "/connections/not-an-id",
                 "/connections/" + firstID + "?all=true", "/connections/" + firstID + "/..", "/configs"] {
        #expect(throws: ClashError.rejected) { try socket.request(method: "DELETE", path: path, body: nil) }
    }
    #expect(throws: ClashError.rejected) {
        try socket.request(method: "DELETE", path: "/connections/" + firstID, body: Data())
    }
}

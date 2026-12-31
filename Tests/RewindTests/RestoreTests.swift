import Foundation
import Testing
import RewindCore
import SnapshotStore
import RestoreEngine

private let previous = Proxy(http: Endpoint(true, "edge.example", 8000),
                             https: Endpoint(true, "secure.example", 8443), access: .plain)
private let target = Proxy(http: Endpoint(false, "relay.example", 8888),
                           https: Endpoint(true, "tunnel.example", 9443), access: .plain)

@Test func confirmedRestoreAffectsOnlySelectedServiceAndCanBeUndone() throws {
    let store = try History()
    let device = MemoryProxy(["wifi": previous, "lan": previous])
    let engine = RestoreEngine(adapter: device, store: store)
    let plan = try engine.preview(service: "wifi", target: target)
    #expect(plan.expected == previous)
    #expect(plan.target == target)
    #expect(try device.read("wifi") == previous)
    let checked = try engine.check(plan)
    let result = try engine.execute(checked, confirmed: true)
    #expect(result.status == .verified)
    #expect(result.observed == target)
    #expect(try device.read("lan") == previous)
    let saved = try #require(try store.backups().first)
    #expect(saved.before == previous)
    let rollback = try engine.rollback(saved)
    let reverted = try engine.execute(engine.check(rollback), confirmed: true)
    #expect(reverted.status == .verified)
    #expect(try device.read("wifi") == previous)
}

@Test func noConfirmationOrStalePreviewCannotWrite() throws {
    let store = try History()
    let device = MemoryProxy(["wifi": previous])
    let engine = RestoreEngine(adapter: device, store: store)
    let plan = try engine.preview(service: "wifi", target: target)
    let checked = try engine.check(plan)
    #expect(throws: RestoreError.cancelled) { try engine.execute(checked, confirmed: false) }
    #expect(try device.read("wifi") == previous)
    try device.apply("wifi", expected: previous, target: Proxy(access: .plain))
    #expect(throws: RestoreError.conflict) { try engine.check(plan) }
    #expect(throws: RestoreError.conflict) { try engine.execute(checked, confirmed: true) }
    #expect(try store.backups().isEmpty)
}

@Test func deniedAuthorizationLeavesServiceUntouched() throws {
    let store = try History()
    let device = MemoryProxy(["wifi": previous])
    let engine = RestoreEngine(adapter: device, store: store)
    device.failure = .denied
    let checked = try engine.check(engine.preview(service: "wifi", target: target))
    #expect(throws: RestoreError.denied) { try engine.execute(checked, confirmed: true) }
    #expect(try device.read("wifi") == previous)
}

@Test func partialWriteExposesVerifiedRollbackAndDetectsInterveningChanges() throws {
    let store = try History()
    let device = MemoryProxy(["wifi": previous])
    let engine = RestoreEngine(adapter: device, store: store)
    device.failure = .onlyHTTP
    let checked = try engine.check(engine.preview(service: "wifi", target: target))
    let result = try engine.execute(checked, confirmed: true)
    #expect(result.status == .partial)
    #expect(result.observed?.http == target.http)
    #expect(result.observed?.https == previous.https)
    device.failure = nil
    let undo = try engine.rollback(result.backup)
    let verified = try engine.execute(engine.check(undo), confirmed: true)
    #expect(verified.status == .verified)
    #expect(try device.read("wifi") == previous)
    try device.apply("wifi", expected: previous, target: target)
    #expect(throws: RestoreError.conflict) { try engine.rollback(result.backup) }
}

@Test func automaticAuthenticatedIncompleteAndUnknownStatesAreReadOnly() throws {
    let engine = RestoreEngine(adapter: MemoryProxy(["wifi": previous]), store: try History())
    for invalid in [Proxy(pac: true, access: .plain), Proxy(discovery: true, access: .plain),
                    Proxy(active: false, access: .plain), Proxy(access: .authenticated), Proxy(),
                    Proxy(http: Endpoint(true, nil, 80), access: .plain),
                    Proxy(https: Endpoint(false, "u:p@relay.example", 0), access: .plain)] {
        #expect(throws: RestoreError.unsupported) { try engine.preview(service: "wifi", target: invalid) }
        let unsafe = RestoreEngine(adapter: MemoryProxy(["wifi": invalid]), store: try History())
        #expect(throws: RestoreError.unsupported) { try unsafe.preview(service: "wifi", target: target) }
    }
}

@Test func commitWithFailedApplyDoesNotClaimSuccess() throws {
    let store = try History()
    let device = MemoryProxy(["wifi": previous])
    let engine = RestoreEngine(adapter: device, store: store)
    device.failure = .afterCommit
    let checked = try engine.check(engine.preview(service: "wifi", target: target))
    let report = try engine.execute(checked, confirmed: true)
    #expect(report.status == .partial)
    #expect(report.observed == target)
    device.failure = nil
    #expect(try engine.rollback(report.backup).target == previous)
    try store.clear()
    #expect(try store.backups().isEmpty)
    #expect(throws: RestoreError.unavailable) { try engine.rollback(report.backup) }
}

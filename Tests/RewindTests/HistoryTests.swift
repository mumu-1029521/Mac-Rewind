import Foundation
import Testing
import RewindCore
import SnapshotStore

@Test func persistentBaselineAndDeduplication() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let data = Sample.history()
    do {
        let store = try History(directory: directory)
        #expect(try store.record(data[0]))
        #expect(try !store.record(Snapshot(items: data[0].items.reversed())))
        #expect(try store.record(data[1]))
    }
    let entries = try History(directory: directory).entries()
    #expect(entries.count == 2)
    #expect(entries.first?.changes.count == 2)
    #expect(entries.last?.changes.isEmpty == true)
    #expect(entries.last?.snapshot.pinned == true)
    for (path, mode) in [(directory, 0o700), (directory.appendingPathComponent("history.sqlite"), 0o600)] {
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        #expect(attributes[.posixPermissions] as? Int == mode)
    }
}

@Test func retentionKeepsImportantSnapshotsUntilCleared() throws {
    let store = try History()
    let now = Date()
    let history = Sample.history(now: now.addingTimeInterval(-31 * 86400))
    for snapshot in history { try store.record(snapshot) }
    try store.pin(history[1].id, true)
    try store.prune(now: now)
    #expect(try store.entries().map(\.id) == [history[1].id, history[0].id])
    try store.clear()
    #expect(try store.entries().isEmpty)
}

@Test func unsafeFieldsNeverEnterHistory() throws {
    let store = try History()
    for value in [Configuration.proxy(Proxy(http: Endpoint(true, "u:p@host.example", 80), access: .plain)),
                  .dns(["https://resolver.example/?token=test"]), .app("1.0 --private")] {
        #expect(throws: StorageError.invalidData) {
            try store.record(Snapshot(items: [Item("example", "示例", value)]))
        }
    }
    #expect(try store.entries().isEmpty)
}

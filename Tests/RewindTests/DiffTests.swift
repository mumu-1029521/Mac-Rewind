import Testing
import RewindCore
import DiffEngine
import SnapshotStore

@Test func proxyFieldChanges() {
    let before = Item("net1", "示例网络", .proxy(Proxy(http: Endpoint(false, "old.example", 8080), access: .plain)))
    let after = Item("net1", "示例网络", .proxy(Proxy(http: Endpoint(true, "new.example", 8888), access: .plain)))
    let changes = Diff.compare([before], [after])
    #expect(changes.map(\.label) == ["HTTP 启用", "HTTP 地址", "HTTP 端口"])
    #expect(changes.map(\.old) == ["关闭", "old.example", "8080"])
    #expect(changes.map(\.new) == ["开启", "new.example", "8888"])
}

@Test func nonAdjacentSnapshotsIncludeChangesFromAllCategories() throws {
    let store = try History()
    for snapshot in Sample.history() { try store.record(snapshot) }
    let entries = try store.entries()
    let latest = try #require(entries.first)
    let baseline = try #require(entries.last)
    let changes = Diff.compare(baseline.snapshot.items, latest.snapshot.items)
    #expect(changes.count == 9)
    #expect(Set(changes.map { $0.item.value.category }) == Set(Category.allCases))
    #expect(changes.filter { $0.new == "8443" }.map(\.label) == ["HTTPS 端口"])
    #expect(changes.first { $0.item.value.category == .app }?.old == "2.3.0")
    #expect(changes.first { $0.item.value.category == .app }?.new == "2.4.0")
    #expect(try store.entries() == entries)
}

@Test func comparingIdenticalEndpointsOmitsIntermediateChanges() throws {
    let store = try History()
    let sample = Sample.history()
    try store.record(sample[0])
    try store.record(sample[1])
    try store.record(Snapshot(items: sample[0].items))
    let entries = try store.entries()
    #expect(entries.count == 3)
    let latest = try #require(entries.first)
    let baseline = try #require(entries.last)
    #expect(!latest.changes.isEmpty)
    #expect(Diff.compare(baseline.snapshot.items, latest.snapshot.items).isEmpty)
}

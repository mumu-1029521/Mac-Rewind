import Foundation
import RestoreEngine
import DiffEngine
import RewindCore
import Collectors
import SnapshotStore

@MainActor @Observable
final class Session {
    let demo: Bool
    private(set) var store: History?
    private(set) var history = [Entry]()
    private(set) var busy = false
    private(set) var engine: RestoreEngine?
    private(set) var simulated: MemoryProxy?
    private(set) var backups: [Backup] = []
    var message = ""
    var timed = false

    init(demo: Bool = CommandLine.arguments.contains("--demo")) {
        self.demo = demo
        do {
            let database = try demo ? History() : History.local()
            if demo {
                for value in Sample.history() { try database.record(value) }
            }
            try database.prune()
            history = try database.entries()
            store = database
            backups = try database.backups()
            if demo {
                let network = MemoryProxy(Dictionary(uniqueKeysWithValues: history[0].snapshot.items.compactMap { item -> (String, Proxy)? in
                    guard case let .proxy(proxy) = item.value else { return nil }
                    return (item.key, proxy)
                }))
                simulated = network
                engine = RestoreEngine(adapter: network, store: database)
            } else {
                engine = .system(store: database)
            }
        } catch { message = "历史库不可用，请检查目录权限。已停止写入。" }
    }

    func capture() async {
        guard let store, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            var skipped = 0
            let items: [Item]
            if demo {
                items = (history.first?.snapshot.items ?? Sample.history()[0].items).map { item in
                    guard case .proxy = item.value, let live = try? simulated?.read(item.key) else { return item }
                    return Item(item.key, item.name, .proxy(live))
                }
            } else {
                let collected = try await Task.detached(priority: .userInitiated) {
                    try SystemCollector.collect()
                }.value
                items = collected.items
                skipped = collected.skippedApps
            }
            try store.prune()
            let added = try store.record(Snapshot(items: items))
            history = try store.entries()
            backups = try store.backups()
            let result = added ? (history.count == 1 ? "已创建基线" : "已记录新快照") : "未发现变化，未写入"
            let hint = skipped == 0 ? "" : " · 跳过 \(skipped) 个重复或无可用元数据的应用"
            message = Date().formatted(date: .omitted, time: .standard) + "  " + result + hint
        } catch { message = "采集或保存失败，请检查目录和系统读取权限。" }
    }

    func refresh() {
        guard let store else { return }
        do {
            try store.prune()
            history = try store.entries()
            backups = try store.backups()
        } catch { message = "自动清理或读取失败，请检查本地数据库。" }
    }

    func pin(_ snapshot: Snapshot) {
        guard let store else { return }
        do {
            try store.pin(snapshot.id, !snapshot.pinned)
            refresh()
        } catch { message = "未能更新重要标记。" }
    }

    func clear() {
        guard let store, !busy else { return }
        timed = false
        do {
            try store.clear()
            history = []
            backups = []
            message = "历史已清空，定时采集已关闭"
        } catch { message = "清空失败，请检查本地数据库。" }
    }
}

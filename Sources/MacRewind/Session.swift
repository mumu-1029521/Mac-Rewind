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
    private var simulatedDNS: [String]?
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

    func demoItems() -> [Item] {
        (history.first?.snapshot.items ?? Sample.history()[0].items).map { item in
            if case .dns = item.value, let simulatedDNS { return Item(item.key, item.name, .dns(simulatedDNS)) }
            guard case .proxy = item.value, let live = try? simulated?.read(item.key) else { return item }
            return Item(item.key, item.name, .proxy(live))
        }
    }

    func simulateNetworkChange(_ categories: Set<RewindCore.Category>) {
        guard demo, let simulated else { return }
        if categories.contains(.proxy), let current = try? simulated.read(Sample.serviceID) {
            let endpoint = Endpoint(true, "relay.example", current.https.port == 8443 ? 9443 : 8443)
            let target = Proxy(http: current.http, https: endpoint, access: .plain)
            try? simulated.apply(Sample.serviceID, expected: current, target: target)
        }
        if categories.contains(.dns) {
            let dns = demoItems().first { $0.value.category == .dns }?.value
            simulatedDNS = dns == .dns(["192.0.2.53"]) ? ["192.0.2.1"] : ["192.0.2.53"]
        }
    }

    @discardableResult
    func capture(background: Bool = false) async -> Snapshot? {
        guard let store, !busy else { return nil }
        busy = true
        defer { busy = false }
        do {
            var skipped = 0
            let items: [Item]
            if demo {
                items = demoItems()
            } else {
                let collected = try await Task.detached(priority: .userInitiated) {
                    try SystemCollector.collect()
                }.value
                items = collected.items
                skipped = collected.skippedApps
            }
            if background && Task.isCancelled { return nil }
            try store.prune()
            let added = try store.record(Snapshot(items: items))
            history = try store.entries()
            backups = try store.backups()
            if background { return history.first?.snapshot }
            let result = added ? (history.count == 1 ? "已创建基线" : "已记录新快照") : "未发现变化，未写入"
            let hint = skipped == 0 ? "" : " · 跳过 \(skipped) 个重复或无可用元数据的应用"
            message = Date().formatted(date: .omitted, time: .standard) + "  " + result + hint
            return history.first?.snapshot
        } catch {
            if !background { message = "采集或保存失败，请检查目录和系统读取权限。" }
            return nil
        }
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

    @discardableResult
    func clear() -> Bool {
        guard let store, !busy else {
            message = "当前无法清空历史，请在采集完成后重试。"
            return false
        }
        do {
            try store.clear()
            timed = false
            history = []
            backups = []
            message = "历史已清空，定时采集和变更提醒已关闭"
            return true
        } catch {
            message = "清空失败，请检查本地数据库。"
            return false
        }
    }
}

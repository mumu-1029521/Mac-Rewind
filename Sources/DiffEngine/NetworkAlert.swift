import Foundation
import RewindCore

package struct NetworkAlert: Identifiable, Sendable {
    package let id: UUID
    package let date: Date
    package let changes: [Change]
    private let originals: [Item]

    package init?(before: [Item], after: [Item], watching: Set<RewindCore.Category>,
                  id: UUID = UUID(), date: Date = Date(),
                  socksBefore: [String: Endpoint] = [:], socksAfter: [String: Endpoint] = [:]) {
        let categories = watching.intersection([.proxy, .dns])
        var changes = Diff.compare(before, after).filter { categories.contains($0.item.value.category) }
        let changed = Set(changes.map(\.item.id))
        if categories.contains(.proxy) {
            for key in Set(socksBefore.keys).union(socksAfter.keys).sorted() where socksBefore[key] != socksAfter[key] {
                guard let service = (after + before).first(where: { $0.key == key && $0.value.category == .proxy })
                else { continue }
                changes.append(Change(item: service, label: "SOCKS 代理", old: Self.describe(socksBefore[key]),
                                      new: Self.describe(socksAfter[key])))
            }
        }
        guard !changes.isEmpty else { return nil }
        self.id = changed.isEmpty ? UUID() : id
        self.date = date
        self.changes = changes
        originals = before.filter { $0.value.category == .proxy && changed.contains($0.id) }
    }

    private static func describe(_ endpoint: Endpoint?) -> String {
        guard let endpoint else { return "未设置" }
        let parts = [endpoint.enabled ? "开启" : "关闭", endpoint.host, endpoint.port.map(String.init)]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    // Keep service names, addresses and values out of the lock screen and menu bar.
    package var summary: String {
        let types = Set(changes.map { $0.item.value.category.rawValue }).sorted().joined(separator: "、")
        return "\(types) · \(changes.count) 项变化"
    }

    package func previousProxy(service: String) -> Item? {
        originals.first { $0.key == service }
    }
}

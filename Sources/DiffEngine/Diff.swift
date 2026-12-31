import RewindCore

public struct Change: Identifiable, Codable, Equatable, Sendable {
    public let item: Item
    public let label, old, new: String
    public var id: String { item.id + "/" + label }
}

public enum Diff {
    public static func fields(_ value: Configuration) -> [(String, String)] {
        func flag(_ b: Bool) -> String { b ? "开启" : "关闭" }
        func fields(_ e: Endpoint, _ name: String) -> [(String, String)] {
            [(name + " 启用", flag(e.enabled)), (name + " 地址", e.host ?? "未设置"),
             (name + " 端口", e.port.map(String.init) ?? "未设置")]
        }
        switch value {
        case .proxy(let p):
            return fields(p.http, "HTTP") + fields(p.https, "HTTPS") + [
                ("自动配置 PAC", flag(p.pac)), ("自动发现", flag(p.discovery)),
                ("服务及代理协议", flag(p.active)), ("认证", p.access.rawValue)]
        case .dns(let servers): return [("DNS 服务器", servers.isEmpty ? "未指定" : servers.joined(separator: " · "))]
        case .startup: return [("启动项", "存在")]
        case .app(let version): return [("应用版本", version)]
        }
    }

    public static func compare(_ before: [Item], _ after: [Item]) -> [Change] {
        let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let new = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [Change] = []
        for id in Set(old.keys).union(new.keys).sorted() where old[id] != new[id] {
            guard let item = new[id] ?? old[id] else { continue }
            func append(_ label: String, _ from: String, _ to: String) {
                result.append(Change(item: item, label: label, old: from, new: to))
            }
            if let a = old[id], let b = new[id] {
                if a.name != b.name { append("名称", a.name, b.name) }
                for (left, right) in zip(fields(a.value), fields(b.value)) where left.1 != right.1 {
                    append(left.0, left.1, right.1)
                }
            } else {
                let summary = fields(item.value).map { $0.0 + " " + $0.1 }.joined(separator: " · ")
                append(item.value.category.rawValue, old[id] == nil ? "无" : summary, new[id] == nil ? "无" : summary)
            }
        }
        return result
    }
}

public struct Entry: Identifiable, Equatable, Sendable {
    public let snapshot: Snapshot
    public let changes: [Change]
    public var id: Snapshot.ID { snapshot.id }
    public init(_ snapshot: Snapshot, _ changes: [Change]) {
        self.snapshot = snapshot
        self.changes = changes
    }
}

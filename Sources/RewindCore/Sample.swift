import Foundation

public enum Sample {
    public static let serviceID = "demo-wifi"
    public static func history(now: Date = Date()) -> [Snapshot] {
        func state(_ http: Endpoint, _ https: Endpoint, _ dns: [String], _ version: String, extra: Bool) -> [Item] {
            var items = [
                Item(serviceID, "示例 Wi-Fi", .proxy(Proxy(http: http, https: https, access: .plain))),
                Item(serviceID, "示例 Wi-Fi", .dns(dns)),
                Item("org.example.orbit", "Orbit Notes", .app(version)),
                Item("agent/org.example.orbit", "org.example.orbit", .startup)
            ]
            if extra { items.append(Item("agent/org.example.tide", "org.example.tide", .startup)) }
            return items
        }
        let off = Endpoint(false, "edge.example", 8080)
        let on = Endpoint(true, "relay.example", 8888)
        let secure = Endpoint(true, "relay.example", 8443)
        return [
            Snapshot(date: now.addingTimeInterval(-93600), items: state(off, Endpoint(), ["192.0.2.1"], "2.3.0", extra: false), pinned: true),
            Snapshot(date: now.addingTimeInterval(-5400), items: state(off, Endpoint(), ["192.0.2.1"], "2.4.0", extra: true)),
            Snapshot(date: now.addingTimeInterval(-2100), items: state(off, Endpoint(), ["192.0.2.53"], "2.4.0", extra: true)),
            Snapshot(date: now.addingTimeInterval(-180), items: state(on, secure, ["192.0.2.53"], "2.4.0", extra: true))
        ]
    }
}

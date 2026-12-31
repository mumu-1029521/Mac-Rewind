import Foundation

package struct DomainActivity: Identifiable, Hashable, Sendable {
    package let host: String
    package let route: ClashRoute
    package let selector: String?
    package var id: Self { self }

    // Only the selected app's domain panel uses this decoder. Ordinary traffic sampling never reads hosts.
    static func read(_ data: Data, for target: ClashTarget) throws -> [DomainActivity] {
        let decoder = JSONDecoder()
        decoder.userInfo[Snapshot.bundleKey] = target.path
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else { throw ClashError.invalidResponse }
        return snapshot.rows.sorted {
            if $0.host != $1.host { return $0.host < $1.host }
            if $0.route.node != $1.route.node { return $0.route.node < $1.route.node }
            if $0.route.groups != $1.route.groups { return $0.route.groups.lexicographicallyPrecedes($1.route.groups) }
            return ($0.selector ?? "") < ($1.selector ?? "")
        }
    }

    private struct Snapshot: Decodable {
        static let bundleKey = CodingUserInfoKey(rawValue: "domainActivityBundle")!
        private enum Keys: String, CodingKey { case connections, chains, metadata, processPath, network, host }
        var rows = Set<DomainActivity>()

        init(from decoder: Decoder) throws {
            guard let bundle = decoder.userInfo[Self.bundleKey] as? String else { throw ClashError.invalidResponse }
            let prefix = bundle + "/Contents/"
            let root = try decoder.container(keyedBy: Keys.self)
            if try root.decodeNil(forKey: .connections) { return }
            var entries = try root.nestedUnkeyedContainer(forKey: .connections)
            while !entries.isAtEnd {
                let entry = try entries.superDecoder()
                guard let fields = try? entry.container(keyedBy: Keys.self),
                      let metadata = try? fields.nestedContainer(keyedBy: Keys.self, forKey: .metadata),
                      let path = try? metadata.decode(String.self, forKey: .processPath),
                      path.hasPrefix(prefix), !path.hasSuffix("/"), !path.contains("//"),
                      !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
                      path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                      let network = try? metadata.decode(String.self, forKey: .network).uppercased(),
                      network == "TCP" || network == "UDP",
                      let rawHost = try? metadata.decode(String.self, forKey: .host),
                      let host = DomainRule.normalized(rawHost),
                      let chain = try? fields.decode([String].self, forKey: .chains),
                      let route = ClashRoute(chain), !route.node.hasPrefix("MacRewind-") else { continue }
                let selector = chain.last.flatMap { name in
                    DomainRule.isDomainGroup(name) && !chain.dropLast().contains { $0.hasPrefix("MacRewind-") } ? name : nil
                }
                rows.insert(DomainActivity(host: host, route: route, selector: selector))
            }
        }
    }

    static func sample(for selection: ClashSelection, rules: [DomainRule]) -> [Self] {
        sample(appID: selection.target.id, fallback: selection.current, rules: rules)
    }

    static func sample(appID: String, fallback: String, rules: [DomainRule]) -> [Self] {
        let hosts: [(String, [String])]
        switch appID {
        case "org.example.app101":
            hosts = [("news.example.org", ["示例 · 东京", "自动选择", "节点选择"]),
                     ("video.example.org", ["示例 · 新加坡", "影音服务"])]
        case "org.example.app103": hosts = [("mail.example.org", ["示例 · 东京", "自动选择"])]
        default: hosts = [("sync.example.org", ["DIRECT"])]
        }
        return hosts.compactMap { host, initial in
            let rule = DomainRule.matching(host, in: rules)
            let chain: [String]
            switch rule?.choice ?? fallback {
            case "PASS": chain = initial
            case "节点选择": chain = ["示例 · 东京", "自动选择", "节点选择"]
            case "影音服务": chain = ["示例 · 新加坡", "影音服务"]
            case "自动选择": chain = ["示例 · 东京", "自动选择"]
            case let node: chain = [node]
            }
            guard let route = ClashRoute(chain) else { return nil }
            return Self(host: host, route: route, selector: rule?.group)
        }
    }
}

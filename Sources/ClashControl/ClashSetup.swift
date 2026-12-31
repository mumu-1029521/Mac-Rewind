import Foundation

package struct ClashSetup: Sendable {
    package let adding: Bool
    package let targets: [ClashTarget]
    package let removedDomainCount: Int
    package let registeringApp: Bool
    private let file: ScriptFile
    private let original: Data
    private let replacement: Data

    package static func prepare(_ targets: [ClashTarget], adding: Bool) throws -> Self {
        try Self(file: .verge(), targets: targets, adding: adding)
    }

    init(file: ScriptFile, targets: [ClashTarget], adding: Bool) throws {
        self.file = file
        self.adding = adding
        original = try file.read()
        var manifest = try Self.decode(original)
        var registered = manifest.targets
        var removed = 0
        var changes = [ClashTarget]()
        for target in targets {
            if let existing = registered.firstIndex(where: { $0.id == target.id }) {
                guard registered[existing] == target else { throw ClashError.conflict }
                if adding { continue }
                registered.remove(at: existing)
                removed += manifest.domains.removeValue(forKey: target.id)?.count ?? 0
            } else if adding {
                guard !registered.contains(where: { $0.path.caseInsensitiveCompare(target.path) == .orderedSame })
                else { throw ClashError.conflict }
                registered.append(target)
            } else { continue }
            changes.append(target)
        }
        guard !changes.isEmpty else { throw ClashError.pending }
        self.targets = changes
        removedDomainCount = removed
        registeringApp = adding
        replacement = try Self.render(registered, domains: manifest.domains)
    }

    package static func domainRules(for target: ClashTarget) throws -> [DomainRule] {
        try domainRules(for: target, file: .verge())
    }

    static func domainRules(for target: ClashTarget, file: ScriptFile) throws -> [DomainRule] {
        try decode(file.read()).rules(for: target)
    }

    package static func prepareDomains(_ target: ClashTarget, expected: [DomainRule], rules: [DomainRule]) throws -> Self {
        try Self(file: .verge(), target: target, expected: expected, rules: rules)
    }

    init(file: ScriptFile, target: ClashTarget, expected: [DomainRule], rules: [DomainRule]) throws {
        self.file = file
        adding = true
        targets = [target]
        original = try file.read()
        var manifest = try Self.decode(original)
        guard try manifest.rules(for: target) == expected else { throw ClashError.conflict }
        try DomainRule.validate(rules)
        let ordered = DomainRule.ordered(rules)
        guard ordered != expected else { throw ClashError.pending }
        registeringApp = !manifest.targets.contains(target)
        if registeringApp { manifest.targets.append(target) }
        let retained = Set(rules.map(\.id))
        removedDomainCount = expected.filter { !retained.contains($0.id) }.count
        manifest.domains[target.id] = rules.isEmpty ? nil : ordered
        replacement = try Self.render(manifest.targets, domains: manifest.domains)
    }

    package func install(confirmed: Bool) throws {
        guard confirmed else { throw ClashError.cancelled }
        try file.replace(expected: original, with: replacement)
    }

    package func undo(confirmed: Bool) throws {
        guard confirmed else { throw ClashError.cancelled }
        try file.replace(expected: replacement, with: original)
    }

    private static let marker = "// MacRewind v1 "
    private static let domainMarker = "// MacRewind v2 "

    private struct Manifest: Codable {
        var targets: [ClashTarget]
        var domains = [String: [DomainRule]]()

        func rules(for target: ClashTarget) throws -> [DomainRule] {
            for app in targets where app.id == target.id || app.path.caseInsensitiveCompare(target.path) == .orderedSame {
                guard app == target else { throw ClashError.conflict }
            }
            return domains[target.id] ?? []
        }
    }

    private static func decode(_ data: Data) throws -> Manifest {
        if data == ScriptFile.original { return Manifest(targets: []) }
        let manifest: Manifest
        guard let newline = data.firstIndex(of: 10) else { throw ClashError.customScript }
        if data.starts(with: marker.utf8),
           let targets = try? JSONDecoder().decode([ClashTarget].self, from: data[marker.utf8.count..<newline]) {
            manifest = Manifest(targets: targets)
        } else if data.starts(with: domainMarker.utf8),
                  let decoded = try? JSONDecoder().decode(Manifest.self, from: data[domainMarker.utf8.count..<newline]) {
            manifest = decoded
        } else { throw ClashError.customScript }
        guard manifest.targets.allSatisfy({ ClashTarget(id: $0.id, path: $0.path) != nil }),
              Set(manifest.targets.map(\.id)).count == manifest.targets.count,
              Set(manifest.targets.map { $0.path.lowercased() }).count == manifest.targets.count,
              (try? render(manifest.targets, domains: manifest.domains)) == data else {
            throw ClashError.customScript
        }
        return manifest
    }

    static func render(_ targets: [ClashTarget], domains: [String: [DomainRule]] = [:]) throws -> Data {
        guard !targets.isEmpty else { return ScriptFile.original }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header: String
        if domains.isEmpty {
            header = marker + String(decoding: try encoder.encode(targets), as: UTF8.self)
        } else {
            let ids = Set(targets.map(\.id))
            var groups = Set<String>()
            for (id, rules) in domains {
                try DomainRule.validate(rules)
                guard ids.contains(id), !rules.isEmpty, rules == DomainRule.ordered(rules),
                      rules.allSatisfy({ groups.insert($0.group).inserted }) else { throw ClashError.conflict }
            }
            let encoded = try encoder.encode(Manifest(targets: targets, domains: domains))
            header = domainMarker + String(decoding: encoded, as: UTF8.self)
        }
        let function = try snippet(targets, domains: domains)
        return Data("""
        \(header)
        function main(config, profileName) {
          return macRewindRules(config);
        }

        \(function)

        """.utf8)
    }

    package static func snippet(_ targets: [ClashTarget]) throws -> String {
        try snippet(targets, domains: [:])
    }

    package static func domainSnippet(_ target: ClashTarget, rules: [DomainRule]) throws -> String {
        try DomainRule.validate(rules)
        return try snippet([target], domains: [target.id: DomainRule.ordered(rules)])
    }

    private static func snippet(_ targets: [ClashTarget], domains: [String: [DomainRule]]) throws -> String {
        let pairs = targets.map { [$0.group, $0.pattern] }
        let json = String(decoding: try JSONEncoder().encode(pairs), as: UTF8.self)
        let sites = targets.flatMap { app in
            (domains[app.id] ?? []).filter(\.enabled).map { [app.group, $0.group, $0.choice, $0.payload(for: app)] }
        }
        // Preserve the exact v1 script when there are no enabled site rules.
        let siteRules = sites.isEmpty ? "" : """

          for (const [owner, group, choice, payload] of \(String(decoding: try JSONEncoder().encode(sites), as: UTF8.self))) {
            if (used.includes(owner) || used.includes(group)) continue;
            if (choice !== "DIRECT" && !used.includes(choice)) continue;
            groups.push({ name: group, type: "select", proxies: [choice], hidden: true });
            rules.push("AND," + payload + "," + group);
          }
        """
        return """
        function macRewindRules(config) {
          const apps = \(json);
          const groups = config["proxy-groups"] || [];
          const used = groups.concat(config.proxies || []).map(p => p.name);
          const choices = groups.map(g => g.name).filter(name =>
            name && !name.startsWith("MacRewind-") && !["PASS", "DIRECT", "GLOBAL"].includes(name));
          const rules = [];\(siteRules)
          for (const [group, pattern] of apps) {
            if (used.includes(group)) continue;
            groups.push({ name: group, type: "select", proxies: ["PASS", "DIRECT"].concat(choices),
                          "include-all": true, hidden: true });
            rules.push("PROCESS-PATH-REGEX," + pattern + "," + group);
          }
          config["proxy-groups"] = groups;
          config.rules = rules.concat(config.rules || []);
          return config;
        }
        """
    }
}

import Foundation

package struct ClashSetup: Sendable {
    package let adding: Bool
    package let targets: [ClashTarget]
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
        var registered = try Self.decode(original)
        var changes = [ClashTarget]()
        for target in targets {
            if let existing = registered.firstIndex(where: { $0.id == target.id }) {
                guard registered[existing] == target else { throw ClashError.conflict }
                if adding { continue }
                registered.remove(at: existing)
            } else if adding {
                guard !registered.contains(where: { $0.path.caseInsensitiveCompare(target.path) == .orderedSame })
                else { throw ClashError.conflict }
                registered.append(target)
            } else { continue }
            changes.append(target)
        }
        guard !changes.isEmpty else { throw ClashError.pending }
        self.targets = changes
        replacement = try Self.render(registered)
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

    private static func decode(_ data: Data) throws -> [ClashTarget] {
        if data == ScriptFile.original { return [] }
        guard data.starts(with: marker.utf8), let newline = data.firstIndex(of: 10),
              let targets = try? JSONDecoder().decode([ClashTarget].self, from: data[marker.utf8.count..<newline]),
              targets.allSatisfy({ ClashTarget(id: $0.id, path: $0.path) != nil }),
              Set(targets.map(\.id)).count == targets.count, try render(targets) == data else {
            throw ClashError.customScript
        }
        return targets
    }

    static func render(_ targets: [ClashTarget]) throws -> Data {
        guard !targets.isEmpty else { return ScriptFile.original }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let manifest = String(decoding: try encoder.encode(targets), as: UTF8.self)
        let function = try snippet(targets)
        return Data("""
        \(marker)\(manifest)
        function main(config, profileName) {
          return macRewindRules(config);
        }

        \(function)

        """.utf8)
    }

    package static func snippet(_ targets: [ClashTarget]) throws -> String {
        let pairs = targets.map { [$0.group, $0.pattern] }
        let json = String(decoding: try JSONEncoder().encode(pairs), as: UTF8.self)
        return """
        function macRewindRules(config) {
          const apps = \(json);
          const groups = config["proxy-groups"] || [];
          const used = groups.concat(config.proxies || []).map(p => p.name);
          const choices = groups.map(g => g.name).filter(name =>
            name && !name.startsWith("MacRewind-") && !["PASS", "DIRECT", "GLOBAL"].includes(name));
          const rules = [];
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

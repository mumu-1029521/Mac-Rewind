import Foundation
import RewindCore

package struct DomainRule: Codable, Equatable, Identifiable, Sendable {
    package enum Match: String, Codable, CaseIterable, Sendable { case exact, suffix }

    package let id: UUID
    package let domain: String
    package let match: Match
    package let choice: String
    package let enabled: Bool

    package init(id: UUID = UUID(), domain: String, match: Match, choice: String, enabled: Bool = true) {
        self.id = id
        self.domain = Self.normalized(domain) ?? domain
        self.match = match
        self.choice = choice
        self.enabled = enabled
    }

    private static let prefix = "MacRewind-Site-"
    package var group: String { Self.prefix + id.uuidString.lowercased() }

    static func isDomainGroup(_ name: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    package static func normalized(_ value: String) -> String? {
        var host = value.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 1024,
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) ||
                  CharacterSet.nonBaseCharacters.contains($0) || $0 == "." || $0 == "-" }) else { return nil }
        if !host.utf8.allSatisfy({ $0 < 128 }) {
            guard let ascii = URL(string: "https://" + host)?.host else { return nil }
            host = ascii.lowercased()
        }
        var address = in_addr()
        guard SafeField.host(host), inet_aton(host, &address) == 0,
              host.split(separator: ".").last?.contains(where: \.isLetter) == true else { return nil }
        return host
    }

    package var valid: Bool {
        Self.normalized(domain) == domain && !choice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        choice.utf8.count <= 1024 && choice.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil &&
        !choice.hasPrefix("MacRewind-") && !["GLOBAL", "PASS", "PASS-RULE"].contains(choice)
    }

    package static func validate(_ rules: [DomainRule]) throws {
        guard rules.count <= 128, rules.allSatisfy(\.valid), Set(rules.map(\.id)).count == rules.count,
              Set(rules.map { $0.match.rawValue + ":" + $0.domain }).count == rules.count else {
            throw ClashError.conflict
        }
    }

    package static func ordered(_ rules: [DomainRule]) -> [DomainRule] {
        rules.sorted {
            if $0.match != $1.match { return $0.match == .exact }
            if $0.domain.count != $1.domain.count { return $0.domain.count > $1.domain.count }
            return $0.domain < $1.domain
        }
    }

    package static func matching(_ host: String, in rules: [DomainRule]) -> DomainRule? {
        guard let host = normalized(host) else { return nil }
        return ordered(rules).first {
            $0.enabled && (host == $0.domain || ($0.match == .suffix && host.hasSuffix("." + $0.domain)))
        }
    }

    static func processPattern(for target: ClashTarget) -> String {
        // Avoid literal parentheses inside the nested Mihomo logical expression.
        target.pattern.replacingOccurrences(of: "\\(", with: "\\x28")
            .replacingOccurrences(of: "\\)", with: "\\x29")
    }

    func payload(for target: ClashTarget) -> String {
        let kind = match == .exact ? "DOMAIN" : "DOMAIN-SUFFIX"
        return "((\(kind),\(domain)),(PROCESS-PATH-REGEX,\(Self.processPattern(for: target))))"
    }

    func activePayload(for target: ClashTarget) -> String {
        let kind = match == .exact ? "Domain" : "DomainSuffix"
        return "((\(kind),\(domain)) && (ProcessPathRegex,\(Self.processPattern(for: target))))"
    }
}

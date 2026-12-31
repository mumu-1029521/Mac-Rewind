import Foundation

package struct TrafficUsage: Equatable, Sendable {
    package let bundleID: String
    package let name: String
    package let received: Int64
    package let sent: Int64

    package init(bundleID: String, name: String, received: Int64, sent: Int64) {
        self.bundleID = bundleID
        self.name = name
        self.received = received
        self.sent = sent
    }

    package var isValid: Bool {
        SafeField.identifier(bundleID) && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            name.utf8.count <= 256 && !name.contains("/") && !name.contains("\\") &&
            name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil &&
            received >= 0 && sent >= 0
    }
}

package struct TrafficBucket: Equatable, Sendable {
    package let start: Date
    package let usage: TrafficUsage

    package init(start: Date, usage: TrafficUsage) {
        self.start = start
        self.usage = usage
    }
}

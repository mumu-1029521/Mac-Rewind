import Foundation

package enum RouteVerification: Sendable, Equatable {
    case waiting, matched, mismatched, mixed, unobserved
}

struct TrackedConnection: Hashable, Sendable {
    let id: UUID
    let started: Date
    let route: ClashRoute
    let selector: String?

    func matchesDefault(_ choice: String, for target: ClashTarget) -> Bool {
        choice == "PASS" ? selector == nil :
            selector == target.group && (route.groups.first ?? route.node) == choice
    }
}

struct RouteCheck: Sendable {
    let choice: String
    let since: Date
    private var sawMatch = false
    private var sawMismatch = false

    init(choice: String, since: Date = Date()) {
        self.choice = choice
        self.since = since
    }

    mutating func observe(_ flows: [TrackedConnection], for target: ClashTarget, now: Date = Date()) -> RouteVerification {
        for flow in flows where flow.started > since && flow.started <= now {
            if let selector = flow.selector, DomainRule.isDomainGroup(selector) { continue }
            if flow.matchesDefault(choice, for: target) { sawMatch = true } else { sawMismatch = true }
        }
        if sawMismatch { return sawMatch ? .mixed : .mismatched }
        if sawMatch { return .matched }
        return now.timeIntervalSince(since) < 30 ? .waiting : .unobserved
    }
}

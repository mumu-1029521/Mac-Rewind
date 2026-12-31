import Foundation

package struct DiagnosedConnection: Identifiable, Equatable, Sendable {
    package enum Verdict: Sendable {
        case matched, domain, following, older, different, unknown
    }

    let flow: TrackedConnection
    package var id: UUID { flow.id }
    package var started: Date { flow.started }
    package var route: ClashRoute { flow.route }
    package let host: String?
    package let rule: DomainRule?
    package let expected: String?
    package let verdict: Verdict
    package var differs: Bool { verdict == .older || verdict == .different }
    package var rejected: Bool { route.node == "REJECT" || route.node == "REJECT-DROP" }

    init(flow: TrackedConnection, host: String?, status: DomainStatus?, rules: [DomainRule], switchedAt: Date?) {
        self.flow = flow
        self.host = host
        let siteSelector = flow.selector.map(DomainRule.isDomainGroup) == true
        guard let status, !status.stale, let selection = status.selection,
              flow.selector == nil || flow.selector == selection.target.group || siteSelector else {
            rule = nil
            expected = nil
            verdict = .unknown
            return
        }

        let site = host.flatMap { DomainRule.matching($0, in: rules) }
        let actual = flow.route.groups.first ?? flow.route.node
        rule = site
        if let site, status.active.contains(site.id) {
            expected = site.choice
            if flow.selector == site.group && actual == site.choice {
                verdict = .domain
            } else {
                verdict = siteSelector ? .unknown : .different
            }
        } else if site != nil || siteSelector || (host == nil && !status.runningGroups.isEmpty) {
            expected = nil
            verdict = .unknown
        } else {
            expected = selection.current
            if flow.matchesDefault(selection.current, for: selection.target) {
                verdict = selection.current == "PASS" ? .following : .matched
            } else {
                // The app selector's clock says nothing about when a domain rule was reloaded.
                verdict = switchedAt.map { flow.started < $0 } == true ? .older : .different
            }
        }
    }
}

package struct ApplicationDiagnosis: Sendable {
    package let target: ClashTarget
    package let status: DomainStatus?
    package let policyError: ClashError?
    package let traffic: ClashTraffic?
    package let trafficError: ClashError?
    package let rulesReadable: Bool
    package let switchedAt: Date?
    package let connections: [DiagnosedConnection]
    package let incomplete: Int

    package var differences: [DiagnosedConnection] { connections.filter(\.differs) }
    package var olderCount: Int { connections.filter { $0.verdict == .older }.count }
    package var domainCount: Int { connections.filter { $0.verdict == .domain }.count }
    package var matchedCount: Int {
        connections.filter { $0.verdict == .matched || $0.verdict == .following || $0.verdict == .domain }.count
    }
    package var comparableCount: Int { connections.filter { $0.verdict != .unknown }.count }
    package var unknownCount: Int { incomplete + connections.count - comparableCount }
    package var nodes: [String] { Set(connections.map { $0.route.node }).sorted() }

    init(target: ClashTarget, status: DomainStatus?, policyError: ClashError?, traffic: ClashTraffic?,
         trafficError: ClashError?, rules: [DomainRule]?, switchedAt: Date?) {
        self.target = target
        self.status = status
        self.policyError = policyError
        self.traffic = traffic
        self.trafficError = trafficError
        self.rulesReadable = rules != nil
        self.switchedAt = switchedAt
        self.incomplete = traffic?.unverifiedCount(for: target) ?? 0
        let validRules = (rules ?? []).filter { status?.active.contains($0.id) == true }
        connections = (traffic?.connections(for: target) ?? []).map {
            DiagnosedConnection(flow: $0, host: traffic?.diagnosticHost(for: $0.id),
                                status: status, rules: validRules, switchedAt: switchedAt)
        }.sorted {
            if $0.differs != $1.differs { return $0.differs }
            if $0.started != $1.started { return $0.started > $1.started }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

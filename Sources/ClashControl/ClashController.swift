import Foundation
import RewindCore

package enum ClashError: Error, Equatable {
    case unavailable, invalidResponse, missing, denied, rejected
    case notRuleMode, noProcess, conflict, unverified, cancelled
    case customScript, file, pending
}

package struct ClashTarget: Codable, Hashable, Sendable, Identifiable {
    package let id: String
    package let path: String
    package var group: String { "MacRewind-" + id }
    package var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    package init?(id: String, path: String) {
        guard SafeField.identifier(id), id.contains("."), !id.hasPrefix("org.macrewind."),
              id != "io.github.clash-verge-rev.clash-verge-rev",
              path.hasPrefix("/"), path.hasSuffix(".app"), path.utf8.count <= 1024,
              !path.contains("/../"), !path.contains("/./"), !path.contains("//"),
              !path.contains(".app/"), !path.contains(","),
              path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        self.id = id
        self.path = path
    }

    var pattern: String {
        let escaped = path.map { "\\.^$|?*+()[]{}".contains($0) ? "\\" + String($0) : String($0) }.joined()
        return "^" + escaped + "/Contents/.*"
    }
}

package struct ClashSelection: Equatable, Sendable {
    package let target: ClashTarget
    package let current: String
    package let options: [String]
    package let undo: String?
    package var temporary: TemporaryRoute?
}

package struct ApplicationRoutes: Sendable {
    package let traffic: ClashTraffic?
    package let groups: [ClashGroup]
    package let selections: [ClashTarget: ClashSelection]
    package var verification = [ClashTarget: RouteVerification]()
}

package struct ReconnectPlan: Identifiable, Sendable {
    package let id = UUID()
    package let target: ClashTarget
    fileprivate let connections: [TrackedConnection]
    fileprivate var diagnosticHosts: [UUID: String]?
    package var count: Int { connections.count }
}

package struct ReconnectResult: Sendable {
    package let closed: Int
    package let skipped: Int
    package let remaining: Int
}

package struct ClashGroup: Identifiable, Equatable, Sendable {
    package let name: String
    package let type: String
    package let current: String?
    package let options: [String]
    package let undo: String?
    package var id: String { name }
    package var selectable: Bool {
        guard type == "Selector", let current, options.contains(current) else { return false }
        return requestPath != nil
    }

    var requestPath: String? {
        // Some core versions unescape a path twice. Refuse ambiguous names.
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 1024,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              name.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) == nil,
              let escaped = name.addingPercentEncoding(withAllowedCharacters:
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))
        else { return nil }
        return "/proxies/" + escaped
    }
}

protocol ClashTransport: Sendable {
    func request(method: String, path: String, body: Data?) throws -> Data
}

extension VergeSocket: ClashTransport {}

package actor ClashController {
    private let transport: (any ClashTransport)?
    private var previous = [ClashTarget: (from: String, to: String)]()
    private var simulated = [ClashTarget: String]()
    private var demoDomains = [ClashTarget: [DomainRule]]()
    private var groupUndo = [String: (from: String, to: String)]()
    private var demoGroups = [String: String]()
    private var checks = [ClashTarget: RouteCheck]()
    private var quitting = false
    private nonisolated let routeEvents = AsyncStream.makeStream(
        of: [ClashTarget: TemporaryRoute].self, bufferingPolicy: .bufferingNewest(1))
    package nonisolated var temporaryUpdates: AsyncStream<[ClashTarget: TemporaryRoute]> { routeEvents.stream }
    package private(set) var temporaryRoutes = [ClashTarget: TemporaryRoute]() {
        didSet { routeEvents.continuation.yield(temporaryRoutes) }
    }

    package init(demo: Bool) {
        transport = demo ? nil : VergeSocket()
    }

    init(transport: any ClashTransport) { self.transport = transport }

    private struct Config: Decodable {
        let mode: String
        let process: String?
        enum CodingKeys: String, CodingKey {
            case mode
            case process = "find-process-mode"
        }
    }

    private struct Rules: Decodable {
        struct Rule: Decodable {
            struct Extra: Decodable { let disabled: Bool? }
            let type: String
            let payload: String
            let proxy: String
            let extra: Extra?
        }
        let rules: [Rule]
    }

    private struct Groups: Decodable {
        struct Group: Decodable {
            let type: String
            let now: String?
            let all: [String]?
        }
        let proxies: [String: Group]
    }

    private func get<T: Decodable>(_ path: String, using transport: any ClashTransport) throws -> T {
        let data = try transport.request(method: "GET", path: path, body: nil)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw ClashError.invalidResponse }
        return value
    }

    package func groups() throws -> [ClashGroup] {
        groupList(try groupData())
    }

    private func groupData() throws -> Groups {
        let data: Groups
        if let transport {
            data = try get("/proxies", using: transport)
        } else {
            let nodes = ["示例 · 东京", "示例 · 新加坡", "示例 · 法兰克福"]
            data = Groups(proxies: [
                "节点选择": .init(type: "Selector", now: demoGroups["节点选择"] ?? "自动选择",
                                  all: ["自动选择", "DIRECT"] + nodes),
                "影音服务": .init(type: "Selector", now: demoGroups["影音服务"] ?? nodes[1],
                                  all: ["节点选择", "DIRECT"] + nodes),
                "自动选择": .init(type: "URLTest", now: nodes[0], all: nodes)
            ])
        }
        return data
    }

    private func groupList(_ data: Groups) -> [ClashGroup] {
        let order = data.proxies["GLOBAL"]?.all ?? []
        var seen = Set<String>()
        return (order + data.proxies.keys.sorted()).compactMap { name in
            guard seen.insert(name).inserted, !name.hasPrefix("MacRewind-"),
                  let group = data.proxies[name], let members = group.all else { return nil }
            var unique = Set<String>()
            let allowed = members.filter { !$0.hasPrefix("MacRewind-") && unique.insert($0).inserted }
            let prior = groupUndo[name]
            let undo = prior?.to == group.now ? prior?.from : nil
            return ClashGroup(name: name, type: group.type, current: group.now, options: allowed,
                              undo: undo.flatMap { allowed.contains($0) ? $0 : nil })
        }
    }

    package func switchGroup(_ expected: ClashGroup, to choice: String, confirmed: Bool) throws -> [ClashGroup] {
        guard confirmed else { throw ClashError.cancelled }
        let name = expected.name
        guard expected.selectable, let current = expected.current, current != choice,
              expected.options.contains(choice), let path = expected.requestPath,
              try groups().first(where: { $0.name == name }) == expected else { throw ClashError.conflict }
        let prior = groupUndo[name]
        groupUndo[name] = (current, choice)
        if let transport {
            do {
                let body = try JSONEncoder().encode(["name": choice])
                _ = try transport.request(method: "PUT", path: path, body: body)
            } catch let error as ClashError where error == .denied || error == .rejected || error == .missing {
                groupUndo[name] = prior
                throw error
            } catch { throw ClashError.unverified }
        } else {
            demoGroups[name] = choice
        }
        guard let updated = try? groups(), updated.first(where: { $0.name == name })?.current == choice
        else { throw ClashError.unverified }
        return updated
    }

    // Sample the controller once per refresh. One app's invalid selector must not hide other flows.
    package func applicationRoutes(for targets: [ClashTarget]) -> ApplicationRoutes {
        guard let transport else {
            var selections = [ClashTarget: ClashSelection]()
            for target in targets { selections[target] = try? read(target) }
            return verify(ApplicationRoutes(traffic: .sample(selections, domains: demoDomains), groups: (try? groups()) ?? [], selections: selections))
        }
        let traffic: ClashTraffic? = try? get("/connections", using: transport)
        guard let data = try? groupData() else {
            return ApplicationRoutes(traffic: traffic, groups: [], selections: [:])
        }
        var selections = [ClashTarget: ClashSelection]()
        let registered = targets.filter { data.proxies[$0.group] != nil }
        if !registered.isEmpty, let rules = try? activeRules(transport) {
            for target in registered {
                selections[target] = try? read(target, rules: rules, groups: data)
            }
        }
        return verify(ApplicationRoutes(traffic: traffic, groups: groupList(data), selections: selections))
    }

    private func verify(_ routes: ApplicationRoutes) -> ApplicationRoutes {
        guard let traffic = routes.traffic else { return routes }
        var result = routes
        for (target, state) in routes.selections {
            guard var check = checks[target] else { continue }
            guard check.choice == state.current else { checks[target] = nil; continue }
            result.verification[target] = check.observe(traffic.connections(for: target), for: target)
            checks[target] = check
        }
        return result
    }

    private func activeRules(_ transport: any ClashTransport) throws -> Rules {
        let config: Config = try get("/configs", using: transport)
        guard config.mode.lowercased() == "rule" else { throw ClashError.notRuleMode }
        guard config.process == "strict" || config.process == "always" else { throw ClashError.noProcess }
        return try get("/rules", using: transport)
    }

    package func prepareReconnect(_ target: ClashTarget) throws -> ReconnectPlan {
        let traffic: ClashTraffic
        if let transport {
            traffic = try get("/connections", using: transport)
        } else {
            traffic = try .sample([target: read(target)].compactMapValues { $0 }, domains: demoDomains)
        }
        return ReconnectPlan(target: target, connections: traffic.connections(for: target))
    }

    package func reconnect(_ plan: ReconnectPlan, confirmed: Bool) async throws -> ReconnectResult {
        guard confirmed else { throw ClashError.cancelled }
        guard let transport else { return ReconnectResult(closed: plan.count, skipped: 0, remaining: 0) }
        let live: Set<TrackedConnection>
        if let hosts = plan.diagnosticHosts {
            let data = try transport.request(method: "GET", path: "/connections", body: nil)
            let latest = try ClashTraffic.diagnosis(data, for: plan.target)
            live = Set(latest.connections(for: plan.target).filter { latest.diagnosticHost(for: $0.id) == hosts[$0.id] })
        } else {
            live = Set(try prepareReconnect(plan.target).connections)
        }
        let eligible = plan.connections.filter(live.contains)
        var requested = Set<UUID>()
        for flow in eligible {
            let path = "/connections/" + flow.id.uuidString.lowercased()
            requested.insert(flow.id)
            do { _ = try transport.request(method: "DELETE", path: path, body: nil) }
            catch { break }
        }
        guard !requested.isEmpty else { return ReconnectResult(closed: 0, skipped: plan.count, remaining: 0) }
        // A successful DELETE response alone does not prove the connection has disappeared.
        try? await Task.sleep(for: .milliseconds(200))
        guard let after: ClashTraffic = try? get("/connections", using: transport) else { throw ClashError.unverified }
        let remaining = requested.intersection(after.connectionIDs).count
        return ReconnectResult(closed: requested.count - remaining, skipped: plan.count - requested.count,
                               remaining: remaining)
    }

    package func read(_ target: ClashTarget) throws -> ClashSelection? {
        if let transport {
            return try read(target, rules: activeRules(transport), groups: groupData())
        }
        return selection(target, current: simulated[target] ?? "PASS",
                         options: ["PASS", "DIRECT", "节点选择", "影音服务", "自动选择", "示例 · 东京", "示例 · 新加坡"])
    }

    private func read(_ target: ClashTarget, rules: Rules, groups: Groups) throws -> ClashSelection? {
        let references = rules.rules.filter { $0.proxy == target.group }
        if references.isEmpty && groups.proxies[target.group] == nil { return nil }
        guard references.count == 1, let rule = references.first, rule.type == "ProcessPathRegex",
              rule.payload == target.pattern, rule.extra?.disabled != true,
              let group = groups.proxies[target.group], group.type == "Selector",
              let selected = group.now, let choices = group.all, choices.contains(selected),
              choices.starts(with: ["PASS", "DIRECT"]),
              !choices.contains(where: { $0.hasPrefix("MacRewind-") || $0 == "GLOBAL" }) else {
            throw ClashError.conflict
        }
        // GLOBAL normally lists every group. A shared route must never be changed via an app selector.
        for (name, other) in groups.proxies where name != target.group {
            if other.now == target.group || (name != "GLOBAL" && other.all?.contains(target.group) == true) {
                throw ClashError.conflict
            }
        }
        return selection(target, current: selected, options: choices)
    }

    private func selection(_ target: ClashTarget, current: String, options: [String]) -> ClashSelection {
        // Once a different choice has been observed, the old timer must never own this group again.
        if var route = temporaryRoutes[target] {
            if route.choice != current && route.priorChoice != current {
                temporaryRoutes[target] = nil
            } else if route.priorChoice != nil {
                // A failed replacement may have left the preceding temporary choice in place.
                route.choice = current
                route.priorChoice = nil
                temporaryRoutes[target] = route
            }
        }
        let prior = previous[target]
        let undo = prior?.to == current ? prior?.from : nil
        return ClashSelection(target: target, current: current, options: options,
                              undo: undo.flatMap { options.contains($0) ? $0 : nil },
                              temporary: temporaryRoutes[target])
    }

    package func change(_ expected: ClashSelection, to choice: String, confirmed: Bool) throws -> ClashSelection {
        guard confirmed else { throw ClashError.cancelled }
        let target = expected.target
        guard (choice != expected.current || expected.temporary != nil), expected.options.contains(choice),
              try read(target) == expected else { throw ClashError.conflict }
        if choice == expected.current, let route = expected.temporary {
            try keepTemporary(route)
            return selection(target, current: choice, options: expected.options)
        }

        let last = previous[target]
        let original = expected.temporary?.original ?? expected.current
        previous[target] = original == choice ? nil : (original, choice)
        if let transport {
            let body = try JSONEncoder().encode(["name": choice])
            do {
                _ = try transport.request(method: "PUT", path: "/proxies/" + target.group, body: body)
            } catch let error as ClashError where error == .denied || error == .rejected || error == .missing {
                previous[target] = last
                throw error
            } catch { throw ClashError.unverified }
        } else {
            simulated[target] = choice
        }
        guard let verified = try? read(target), verified.current == choice else { throw ClashError.unverified }
        checks[target] = RouteCheck(choice: choice)
        return verified
    }
}

package struct DomainStatus: Sendable {
    package let selection: ClashSelection?
    package let options: [String]
    package let active: Set<UUID>
    package let runningGroups: Set<String>
    package let stale: Bool
}

package struct DomainPlan: Sendable {
    package let target: ClashTarget
    package let before: [DomainRule]
    package let after: [DomainRule]
    fileprivate let script: ClashSetup?
    package var registeringApp: Bool { script?.registeringApp == true }
}

extension ClashController {
    package func domainRules(_ target: ClashTarget) throws -> [DomainRule] {
        if transport == nil { return demoDomains[target] ?? [] }
        return try ClashSetup.domainRules(for: target)
    }

    package func domainActivity(_ target: ClashTarget) throws -> [DomainActivity] {
        if let transport {
            let data = try transport.request(method: "GET", path: "/connections", body: nil)
            return try DomainActivity.read(data, for: target)
        }
        guard let selection = try read(target) else { throw ClashError.missing }
        return DomainActivity.sample(for: selection, rules: demoDomains[target] ?? [])
    }

    package func domainStatus(_ target: ClashTarget, rules: [DomainRule]) throws -> DomainStatus {
        guard let transport else {
            let state = try read(target)
            let current = demoDomains[target] ?? []
            let enabled = current.filter(\.enabled)
            return DomainStatus(selection: state, options: state?.options.filter { $0 != "PASS" } ?? [],
                                active: Set(enabled.map(\.id)), runningGroups: Set(enabled.map(\.group)), stale: current != rules)
        }
        let config = try activeRules(transport)
        let groups = try groupData()
        let state = try read(target, rules: config, groups: groups)
        let options = groups.proxies.keys.filter {
            !$0.hasPrefix("MacRewind-") && !["GLOBAL", "PASS", "PASS-RULE", "COMPATIBLE", "REJECT", "REJECT-DROP", "DIRECT"].contains($0)
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let fallback = config.rules.firstIndex { $0.proxy == target.group }
        let suffix = " && (ProcessPathRegex," + DomainRule.processPattern(for: target) + "))"
        let installed = config.rules.enumerated().filter { _, row in
            row.type == "AND" && row.payload.hasSuffix(suffix) && row.extra?.disabled != true &&
                DomainRule.isDomainGroup(row.proxy)
        }
        // Match the live app, predicate, ordering and actual selection. A saved script may not be active yet.
        let desired = DomainRule.ordered(rules).filter(\.enabled)
        var active = Set<UUID>()
        if let fallback {
            for rule in desired {
                guard let group = groups.proxies[rule.group], group.type == "Selector",
                      group.all == [rule.choice], group.now == rule.choice,
                      installed.contains(where: { index, row in
                          index < fallback && row.proxy == rule.group && row.payload == rule.activePayload(for: target)
                      }) else { continue }
                active.insert(rule.id)
            }
        }
        let running = installed.map { $0.element.proxy }
        let stale = running != desired.map(\.group) || active.count != desired.count || (state == nil && !rules.isEmpty)
        return DomainStatus(selection: state, options: ["DIRECT"] + options, active: active,
                            runningGroups: Set(running), stale: stale)
    }

    package func prepareDomains(_ target: ClashTarget, expected: [DomainRule], rules: [DomainRule]) throws -> DomainPlan {
        try DomainRule.validate(rules)
        let ordered = DomainRule.ordered(rules)
        guard expected != ordered else { throw ClashError.pending }
        if transport == nil {
            guard try domainRules(target) == expected else { throw ClashError.conflict }
        }
        let script = try transport == nil ? nil : ClashSetup.prepareDomains(target, expected: expected, rules: ordered)
        return DomainPlan(target: target, before: expected, after: ordered, script: script)
    }

    package func applyDomains(_ plan: DomainPlan, undo: Bool = false, confirmed: Bool) throws {
        guard confirmed else { throw ClashError.cancelled }
        let expected = undo ? plan.after : plan.before
        let next = undo ? plan.before : plan.after
        if transport == nil {
            guard plan.script == nil, try domainRules(plan.target) == expected else { throw ClashError.conflict }
        } else if plan.script == nil { throw ClashError.conflict }
        if !undo {
            let changes = next.filter { $0.enabled && !expected.contains($0) }
            if !changes.isEmpty {
                let status = try domainStatus(plan.target, rules: expected)
                guard changes.allSatisfy({ status.options.contains($0.choice) }) else { throw ClashError.missing }
            }
        }
        if let script = plan.script {
            if undo { try script.undo(confirmed: true) } else { try script.install(confirmed: true) }
        } else {
            demoDomains[plan.target] = next
        }
    }
}

extension ClashController {
    package func diagnose(_ target: ClashTarget, simulateOld: Bool = false) -> ApplicationDiagnosis {
        diagnose(target, rules: try? domainRules(target), simulateOld: simulateOld)
    }

    func diagnose(_ target: ClashTarget, rules: [DomainRule]?, simulateOld: Bool = false) -> ApplicationDiagnosis {
        var status: DomainStatus?
        var policyError: ClashError?
        do { status = try domainStatus(target, rules: rules ?? []) }
        catch { policyError = error as? ClashError ?? .invalidResponse }

        var traffic: ClashTraffic?
        var trafficError: ClashError?
        let simulatedSwitch = transport == nil && simulateOld ? Date().addingTimeInterval(-30) : nil
        if let transport {
            do {
                let data = try transport.request(method: "GET", path: "/connections", body: nil)
                traffic = try ClashTraffic.diagnosis(data, for: target)
            } catch { trafficError = error as? ClashError ?? .invalidResponse }
        } else if let selection = status?.selection {
            traffic = .sample([target: selection], domains: demoDomains, diagnosing: target, simulatedSwitch: simulatedSwitch)
        }
        let check = checks[target]
        let since = check?.choice == status?.selection?.current ? check?.since : nil
        return ApplicationDiagnosis(target: target, status: status, policyError: policyError,
                                    traffic: traffic, trafficError: trafficError, rules: rules,
                                    switchedAt: simulatedSwitch ?? since)
    }

    package func reconnectDifferences(_ report: ApplicationDiagnosis, confirmed: Bool) async throws -> ReconnectResult {
        guard confirmed else { throw ClashError.cancelled }
        let count = report.differences.count
        guard count > 0 else { throw ClashError.missing }
        guard transport != nil else { return ReconnectResult(closed: count, skipped: 0, remaining: 0) }
        let plan = try diagnosticPlan(report, current: diagnose(report.target))
        let result = try await reconnect(plan, confirmed: true)
        return ReconnectResult(closed: result.closed, skipped: count - plan.count + result.skipped,
                               remaining: result.remaining)
    }

    func diagnosticPlan(_ report: ApplicationDiagnosis, current: ApplicationDiagnosis) throws -> ReconnectPlan {
        guard report.target == current.target, current.traffic != nil, current.status?.stale == false,
              current.status?.selection == report.status?.selection else { throw ClashError.conflict }
        // Limit reconnects to the exact previewed flows still showing the same policy difference.
        let live = Dictionary(uniqueKeysWithValues: current.differences.map { ($0.id, $0) })
        let eligible = report.differences.filter { live[$0.id] == $0 }
        guard !eligible.isEmpty else { throw ClashError.conflict }
        let hosts = eligible.reduce(into: [UUID: String]()) { $0[$1.id] = $1.host }
        return ReconnectPlan(target: report.target, connections: eligible.map(\.flow), diagnosticHosts: hosts)
    }
}

extension ClashController {
    package func changeTemporarily(_ expected: ClashSelection, to choice: String, duration: TemporaryDuration,
                                   confirmed: Bool) throws -> ClashSelection {
        guard confirmed, !quitting else { throw ClashError.cancelled }
        guard duration != .demo || transport == nil else { throw ClashError.rejected }
        let target = expected.target
        let original = expected.temporary?.original ?? expected.current
        guard choice != original, expected.options.contains(original) else { throw ClashError.conflict }
        let verified: ClashSelection
        do {
            verified = try change(expected, to: choice, confirmed: true)
        } catch ClashError.unverified {
            var route = TemporaryRoute(target: target, original: original, choice: choice, duration: duration)
            route.failure = .unverified
            route.priorChoice = expected.temporary?.choice
            previous[target] = nil
            temporaryRoutes[target] = route
            throw ClashError.unverified
        }
        previous[target] = nil
        temporaryRoutes[target] = TemporaryRoute(target: target, original: original, choice: choice, duration: duration)
        return selection(target, current: choice, options: verified.options)
    }

    @discardableResult
    package func restoreTemporary(_ route: TemporaryRoute) throws -> Bool {
        let target = route.target
        guard temporaryRoutes[target] == route else { return false }
        do {
            guard let current = try read(target) else { throw ClashError.missing }
            guard current.temporary?.id == route.id else { return false }
            guard current.options.contains(route.original) else { throw ClashError.missing }
            _ = try change(current, to: route.original, confirmed: true)
            return true
        } catch {
            if temporaryRoutes[target]?.id == route.id {
                temporaryRoutes[target]?.failure = error as? ClashError ?? .unverified
            }
            throw error
        }
    }

    package func keepTemporary(_ route: TemporaryRoute) throws {
        guard temporaryRoutes[route.target] == route else { throw ClashError.conflict }
        temporaryRoutes[route.target] = nil
    }

    package func prepareToQuit() -> [TemporaryRoute] {
        quitting = true
        for route in Array(temporaryRoutes.values) {
            _ = try? restoreTemporary(route)
        }
        return Array(temporaryRoutes.values)
    }

    package func cancelQuit() { quitting = false }
}

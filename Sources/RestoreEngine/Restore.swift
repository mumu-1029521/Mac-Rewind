import Foundation
import RewindCore
import SnapshotStore

public protocol ProxyAdapter: AnyObject {
    func read(_ service: String) throws -> Proxy
    func apply(_ service: String, expected: Proxy, target: Proxy) throws
}

public enum RestoreError: Error, Equatable {
    case unsupported, conflict, cancelled, denied, noChange, unavailable, backupFailed, applyFailed
}

public struct Plan: Identifiable {
    public let id = UUID()
    public let service: String
    public let expected: Proxy
    public let target: Proxy
    fileprivate let owner: UUID
}

public struct CheckedPlan {
    public let plan: Plan
    fileprivate init(_ plan: Plan) { self.plan = plan }
}

public struct Report {
    public enum Status { case verified, partial, unchanged, unverified }
    public let status: Status
    public let observed: Proxy?
    public let backup: Backup
}

public final class RestoreEngine {
    private let adapter: ProxyAdapter
    private let store: History
    private let owner = UUID()
    public init(adapter: ProxyAdapter, store: History) {
        self.adapter = adapter
        self.store = store
    }

    public func preview(service: String, target: Proxy) throws -> Plan {
        guard target.restorable, SafeField.identifier(service) else { throw RestoreError.unsupported }
        let expected = try adapter.read(service)
        guard expected.restorable else { throw RestoreError.unsupported }
        guard expected != target else { throw RestoreError.noChange }
        return Plan(service: service, expected: expected, target: target, owner: owner)
    }

    @discardableResult public func check(_ plan: Plan) throws -> CheckedPlan {
        guard plan.owner == owner, try adapter.read(plan.service) == plan.expected else { throw RestoreError.conflict }
        return CheckedPlan(plan)
    }

    public func execute(_ checked: CheckedPlan, confirmed: Bool) throws -> Report {
        guard confirmed else { throw RestoreError.cancelled }
        let plan = checked.plan
        try check(plan)
        let backup = Backup(service: plan.service, before: plan.expected, requested: plan.target)
        do {
            try store.save(backup)
            guard try store.backups().first == backup else { throw RestoreError.backupFailed }
        } catch { throw RestoreError.backupFailed }
        var applySucceeded = true
        do {
            try adapter.apply(plan.service, expected: plan.expected, target: plan.target)
        } catch let error as RestoreError where error == .denied || error == .conflict || error == .unsupported {
            // The adapter rejects these cases before making any change.
            throw error
        } catch { applySucceeded = false }

        guard let actual = try? adapter.read(plan.service) else {
            return Report(status: .unverified, observed: nil, backup: backup)
        }
        guard actual != plan.expected else {
            return Report(status: .unchanged, observed: actual, backup: backup)
        }
        // Only complete endpoint values attributable to this operation are safe to undo.
        guard actual.restorable, [plan.expected.http, plan.target.http].contains(actual.http),
              [plan.expected.https, plan.target.https].contains(actual.https) else {
            return Report(status: .unverified, observed: actual, backup: backup)
        }
        var finished = backup
        finished.observed = actual
        do {
            try store.save(finished)
            guard try store.backups().contains(finished) else { throw RestoreError.backupFailed }
        } catch { return Report(status: .unverified, observed: actual, backup: backup) }
        return Report(status: applySucceeded && actual == plan.target ? .verified : .partial,
                      observed: actual, backup: finished)
    }

    public func rollback(_ backup: Backup) throws -> Plan {
        guard try store.backups().contains(backup), let after = backup.observed else { throw RestoreError.unavailable }
        let plan = try preview(service: backup.service, target: backup.before)
        guard plan.expected == after else { throw RestoreError.conflict }
        return plan
    }
}

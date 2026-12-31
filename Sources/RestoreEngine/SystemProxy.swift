import Foundation
import SystemConfiguration
import RewindCore
import Collectors
import SnapshotStore
import Permissions

extension RestoreEngine {
    public static func system(store: History) -> RestoreEngine {
        RestoreEngine(adapter: SystemProxy(), store: store)
    }
}

private final class SystemProxy: ProxyAdapter {
    private func resolve(_ id: String, _ prefs: SCPreferences) throws -> (SCNetworkProtocol, NSDictionary, Proxy) {
        guard UUID(uuidString: id) != nil,
              let service = try NetworkReader.services(prefs).first(where: { SCNetworkServiceGetServiceID($0) as String? == id })
        else { throw RestoreError.unavailable }
        return try NetworkReader.proxy(service)
    }

    func read(_ service: String) throws -> Proxy {
        guard let prefs = SCPreferencesCreate(nil, "Mac Rewind" as CFString, nil) else { throw RestoreError.unavailable }
        return try resolve(service, prefs).2
    }

    func apply(_ service: String, expected: Proxy, target: Proxy) throws {
        guard expected.restorable, target.restorable else { throw RestoreError.unsupported }
        do {
            try NetworkAuthorization.withLockedPreferences { prefs in
                let (proto, config, current) = try resolve(service, prefs)
                guard current == expected else { throw RestoreError.conflict }
                guard let update = config.mutableCopy() as? NSMutableDictionary else { throw RestoreError.unsupported }
                // Preserve unrelated settings such as the exceptions list. Commit both schemes together.
                for (prefix, endpoint) in [("HTTP", target.http), ("HTTPS", target.https)] {
                    update[prefix + "Enable"] = endpoint.enabled ? 1 : 0
                    update[prefix + "Proxy"] = endpoint.host
                    update[prefix + "Port"] = endpoint.port
                }
                guard NetworkReader.project(update, active: true) == target else { throw RestoreError.unsupported }
                guard SCNetworkProtocolSetConfiguration(proto, update as CFDictionary),
                      SCPreferencesCommitChanges(prefs) else {
                    if SCError() == kSCStatusAccessError { throw RestoreError.denied }
                    throw RestoreError.applyFailed
                }
                guard SCPreferencesApplyChanges(prefs) else { throw RestoreError.applyFailed }
            }
        } catch PermissionError.denied { throw RestoreError.denied }
        catch PermissionError.busy { throw RestoreError.conflict }
    }
}

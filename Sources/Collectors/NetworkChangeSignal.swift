import Foundation
import SystemConfiguration
import RewindCore

@MainActor
package final class NetworkChangeSignal {
    private final class Callback {
        weak var signal: NetworkChangeSignal?
    }

    private final class Subscription {
        let preferences: SCPreferences

        init(_ preferences: SCPreferences) { self.preferences = preferences }

        deinit {
            SCPreferencesSetDispatchQueue(preferences, nil)
            SCPreferencesSetCallback(preferences, nil, nil)
        }
    }

    private var subscription: Subscription?
    private let callback = Callback()
    private let onChange: @MainActor @Sendable () -> Void

    package init?(onChange: @escaping @MainActor @Sendable () -> Void) {
        guard let preferences = SCPreferencesCreate(nil, "Mac Rewind" as CFString, nil) else { return nil }
        self.onChange = onChange

        // The session retains the callback context, never the signal that owns it.
        callback.signal = self
        var context = SCPreferencesContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { _ = Unmanaged<Callback>.fromOpaque($0).retain(); return $0 },
            release: { Unmanaged<Callback>.fromOpaque($0).release() }, copyDescription: nil)
        guard SCPreferencesSetCallback(preferences, { _, _, info in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { callback.signal?.onChange() }
        }, &context), SCPreferencesSetDispatchQueue(preferences, .main) else { return nil }
        subscription = Subscription(preferences)
    }

    package func stop() {
        callback.signal = nil
        subscription = nil
    }

    // SOCKS endpoints are compared in memory and never added to the snapshot schema.
    nonisolated package static func socksSettings() throws -> [String: Endpoint] {
        guard let preferences = SCPreferencesCreate(nil, "Mac Rewind" as CFString, nil) else {
            throw ReadError.unavailable
        }
        var result = [String: Endpoint]()
        for service in try NetworkReader.services(preferences) {
            guard let id = SCNetworkServiceGetServiceID(service) as String?,
                  let (_, config, _) = try? NetworkReader.proxy(service) else { continue }
            let host = (config["SOCKSProxy"] as? String).flatMap { SafeField.host($0) ? $0 : nil }
            let port = (config["SOCKSPort"] as? Int).flatMap { (1...65535).contains($0) ? $0 : nil }
            let enabled = config["SOCKSEnable"] as? Int == 1
            if enabled || host != nil || port != nil { result[id] = Endpoint(enabled, host, port) }
        }
        return result
    }
}

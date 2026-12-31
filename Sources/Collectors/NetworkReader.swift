import Foundation
import SystemConfiguration
import RewindCore

public enum ReadError: Error { case unavailable, missingService, invalid }

public enum NetworkReader {
    // Only inspect key presence for credentials. Do not look up usernames, PAC scripts or URLs.
    public static func project(_ values: NSDictionary, active: Bool) -> Proxy {
        let keys = Set(values.allKeys.compactMap { $0 as? String })
        let recognized: Set<String> = [
            "HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy", "HTTPSPort",
            "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable", "ExceptionsList", "ExcludeSimpleHostnames",
            "FTPEnable", "FTPPassive", "GopherEnable", "RTSPEnable", "SOCKSEnable"
        ]
        var valid = keys.count == values.count && keys.isSubset(of: recognized)
        func flag(_ key: String) -> Bool {
            guard keys.contains(key) else { return false }
            guard let n = values[key] as? Int, n == 0 || n == 1 else { valid = false; return false }
            return n == 1
        }
        func endpoint(_ prefix: String) -> Endpoint {
            let enabled = flag(prefix + "Enable")
            let raw = values[prefix + "Proxy"] as? String
            let host = raw.flatMap { SafeField.host($0) ? $0 : nil }
            let port = (values[prefix + "Port"] as? Int).flatMap { (1...65535).contains($0) ? $0 : nil }
            if (keys.contains(prefix + "Proxy") && host == nil) || (keys.contains(prefix + "Port") && port == nil)
                || (enabled && (host == nil || port == nil)) { valid = false }
            return Endpoint(enabled, host, port)
        }
        let http = endpoint("HTTP"), https = endpoint("HTTPS")
        let pac = flag("ProxyAutoConfigEnable"), discovery = flag("ProxyAutoDiscoveryEnable")
        for key in ["FTPEnable", "GopherEnable", "RTSPEnable", "SOCKSEnable"] where flag(key) { valid = false }
        let auth = !keys.isDisjoint(with: ["HTTPUser", "HTTPSUser", "HTTPPassword", "HTTPSPassword"])
        return Proxy(http: http, https: https, pac: pac, discovery: discovery, active: active,
                     access: auth ? .authenticated : (valid ? .plain : .unknown))
    }

    public static func services(_ preferences: SCPreferences) throws -> [SCNetworkService] {
        guard let set = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else { throw ReadError.unavailable }
        return services
    }

    public static func proxy(_ service: SCNetworkService) throws -> (SCNetworkProtocol, NSDictionary, Proxy) {
        guard let proto = SCNetworkServiceCopyProtocol(service, kSCEntNetProxies),
              let values = SCNetworkProtocolGetConfiguration(proto) as NSDictionary? else { throw ReadError.unavailable }
        let active = SCNetworkServiceGetEnabled(service) && SCNetworkProtocolGetEnabled(proto)
        return (proto, values, project(values, active: active))
    }

    public static func read() throws -> [Item] {
        guard let preferences = SCPreferencesCreate(nil, "Mac Rewind" as CFString, nil) else { throw ReadError.unavailable }
        var items: [Item] = []
        for service in try services(preferences) {
            guard let key = SCNetworkServiceGetServiceID(service) as String?, UUID(uuidString: key) != nil else { continue }
            let interface = SCNetworkServiceGetInterface(service).flatMap { SCNetworkInterfaceGetBSDName($0) as String? }
            let label = (interface.flatMap { SafeField.identifier($0) ? $0 : nil } ?? "网络服务") + " · " + key.prefix(8)
            if let (_, _, state) = try? proxy(service) {
                items.append(Item(key, label, .proxy(state)))
            }
            if let dns = SCNetworkServiceCopyProtocol(service, kSCEntNetDNS) {
                let config = SCNetworkProtocolGetConfiguration(dns) as NSDictionary?
                let addresses = config?[kSCPropNetDNSServerAddresses] as? [String] ?? []
                items.append(Item(key, label, .dns(addresses.filter(SafeField.ip))))
            }
        }
        return items
    }
}

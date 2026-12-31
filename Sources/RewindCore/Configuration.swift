import Foundation

public enum Category: String, Codable, CaseIterable, Sendable {
    case proxy = "代理", dns = "DNS", startup = "启动项", app = "应用版本"
}

public struct Endpoint: Equatable, Codable, Sendable {
    public let enabled: Bool
    public let host: String?
    public let port: Int?

    public init(_ enabled: Bool = false, _ host: String? = nil, _ port: Int? = nil) {
        self.enabled = enabled
        self.host = host
        self.port = port
    }
}

public struct Proxy: Equatable, Codable, Sendable {
    public enum Access: String, Codable, Sendable {
        case plain = "无认证", authenticated = "需认证", unknown = "未知"
    }
    public let http: Endpoint
    public let https: Endpoint
    public let pac: Bool
    public let discovery: Bool
    public let active: Bool
    public let access: Access

    public init(http: Endpoint = Endpoint(), https: Endpoint = Endpoint(),
                pac: Bool = false, discovery: Bool = false, active: Bool = true,
                access: Access = .unknown) {
        self.http = http
        self.https = https
        self.pac = pac
        self.discovery = discovery
        self.active = active
        self.access = access
    }
}

public enum Configuration: Equatable, Codable, Sendable {
    case proxy(Proxy)
    case dns([String])
    case startup
    case app(String)

    public var category: Category {
        switch self {
        case .proxy: return .proxy
        case .dns: return .dns
        case .startup: return .startup
        case .app: return .app
        }
    }
}

public struct Item: Identifiable, Equatable, Codable, Sendable {
    public let key: String
    public let name: String
    public let value: Configuration
    public var id: String { value.category.rawValue + "/" + key }

    public init(_ key: String, _ name: String, _ value: Configuration) {
        self.key = key
        self.name = name
        self.value = value
    }
}

public struct Snapshot: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let date: Date
    public let items: [Item]
    public var pinned: Bool

    public init(id: UUID = UUID(), date: Date = Date(), items: [Item], pinned: Bool = false) {
        self.id = id
        self.date = date
        self.items = items.sorted { $0.id < $1.id }
        self.pinned = pinned
    }
}

public enum SafeField {
    public static func ip(_ value: String) -> Bool {
        guard !value.utf8.contains(0), value.utf8.count <= 45 else { return false }
        var address = in6_addr()
        return inet_pton(AF_INET6, value, &address) == 1 || inet_pton(AF_INET, value, &address) == 1
    }

    public static func host(_ value: String) -> Bool {
        if ip(value) { return true }
        guard !value.isEmpty, value.utf8.count <= 253 else { return false }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    public static func version(_ value: String) -> Bool {
        value.range(of: #"^[0-9]{1,9}(\.[0-9]{1,9}){0,5}([a-zA-Z]{1,6}[0-9]{0,5})?\z"#,
                    options: .regularExpression) != nil
    }

    public static func identifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 160 && value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
            && !value.contains(where: { $0.isNewline })
    }
}

extension Proxy {
    public var restorable: Bool {
        guard active, !pac, !discovery, access == .plain else { return false }
        return [http, https].allSatisfy { endpoint in
            if let host = endpoint.host, let port = endpoint.port {
                return SafeField.host(host) && (1...65535).contains(port)
            }
            return !endpoint.enabled && endpoint.host == nil && endpoint.port == nil
        }
    }
}

public struct Backup: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let service: String
    public let before: Proxy
    public let requested: Proxy
    public let date: Date
    public var observed: Proxy?

    public init(service: String, before: Proxy, requested: Proxy) {
        id = UUID()
        date = Date()
        self.service = service
        self.before = before
        self.requested = requested
    }
}

extension Item {
    public var safeToStore: Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ SafeField.identifier(String($0)) }),
              !name.isEmpty, name.utf8.count <= 256,
              name.allSatisfy({ $0.isLetter || $0.isNumber || " ·-._/".contains($0) }) else { return false }
        switch value {
        case .proxy(let proxy):
            return [proxy.http, proxy.https].allSatisfy {
                $0.host.map(SafeField.host) != false && $0.port.map { (1...65535).contains($0) } != false
            }
        case .dns(let servers): return servers.allSatisfy(SafeField.ip)
        case .app(let version): return SafeField.version(version)
        case .startup: return true
        }
    }
}

import RewindCore

public final class MemoryProxy: ProxyAdapter {
    public enum Failure { case denied, onlyHTTP, afterCommit }
    public var failure: Failure?
    private var values: [String: Proxy]
    public init(_ values: [String: Proxy]) { self.values = values }

    public func read(_ service: String) throws -> Proxy {
        guard let result = values[service] else { throw RestoreError.unavailable }
        return result
    }

    public func apply(_ service: String, expected: Proxy, target: Proxy) throws {
        guard try read(service) == expected else { throw RestoreError.conflict }
        if failure == .denied { throw RestoreError.denied }
        if failure == .onlyHTTP {
            values[service] = Proxy(http: target.http, https: expected.https, access: .plain)
            return
        }
        values[service] = target
        if failure == .afterCommit { throw RestoreError.applyFailed }
    }
}

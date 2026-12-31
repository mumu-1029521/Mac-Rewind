import Darwin
import Foundation

struct VergeSocket: Sendable {
    private let socketPath: String

    init(path: String = "/tmp/verge/verge-mihomo.sock") {
        socketPath = path
    }

    func request(method: String, path: String, body: Data?) throws -> Data {
        let group = path != "/proxies/." && path != "/proxies/.." && path.range(
            of: #"^/proxies/(?:[A-Za-z0-9._~-]|%[0-9A-F]{2})+\z"#, options: .regularExpression) != nil
        let connection = method == "DELETE" && body == nil && path.hasPrefix("/connections/") &&
            UUID(uuidString: String(path.dropFirst("/connections/".count))).map {
                path == "/connections/" + $0.uuidString.lowercased()
            } == true
        guard (method == "GET" && body == nil && ["/proxies", "/configs", "/rules", "/connections"].contains(path)) ||
              connection ||
              (method == "PUT" && group && (1...65536).contains(body?.count ?? 0)) else { throw ClashError.rejected }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClashError.unavailable }
        defer { close(fd) }
        try connectSocket(fd)

        var header = "\(method) \(path) HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n"
        if let body { header += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        var request = Data((header + "\r\n").utf8)
        if let body { request.append(body) }
        try request.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw ClashError.unavailable }
            var offset = 0
            while offset < bytes.count {
                let count = send(fd, base.advanced(by: offset), bytes.count - offset, 0)
                guard count > 0 else { throw ClashError.unavailable }
                offset += count
            }
        }
        return try response(fd)
    }

    private func connectSocket(_ fd: Int32) throws {
        var address = sockaddr_un()
        guard socketPath.hasPrefix("/"), !socketPath.utf8.contains(0),
              socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ClashError.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: socketPath.utf8) }

        var one: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0 else { throw ClashError.unavailable }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw ClashError.unavailable }
    }

    private func response(_ fd: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        let deadline = DispatchTime.now() + 5
        func readMore() throws -> Bool {
            guard DispatchTime.now() < deadline else { throw ClashError.unavailable }
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count >= 0 else { throw ClashError.unavailable }
            guard data.count + count <= 32 * 1024 * 1024 else { throw ClashError.invalidResponse }
            data.append(buffer, count: count)
            return count > 0
        }

        let separator = Data("\r\n\r\n".utf8)
        while data.range(of: separator) == nil {
            guard data.count < 64 * 1024, try readMore() else { throw ClashError.invalidResponse }
        }
        guard let end = data.range(of: separator) else { throw ClashError.invalidResponse }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0] == "HTTP/1.0" || status[0] == "HTTP/1.1",
              let code = Int(status[1]) else { throw ClashError.invalidResponse }
        switch code {
        case 401, 403: throw ClashError.denied
        case 404: throw ClashError.missing
        case 204: return Data()
        case 200...299: break
        default: throw ClashError.rejected
        }

        var length: Int?
        var chunked = false
        for line in lines.dropFirst() {
            let fields = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw ClashError.invalidResponse }
            let value = fields[1].trimmingCharacters(in: .whitespaces)
            switch fields[0].lowercased() {
            case "content-length":
                guard let n = Int(value), n >= 0, length == nil else { throw ClashError.invalidResponse }
                length = n
            case "transfer-encoding":
                guard value.lowercased() == "chunked" else { throw ClashError.invalidResponse }
                chunked = true
            default: break
            }
        }
        data.removeSubrange(..<end.upperBound)
        if let length {
            guard !chunked else { throw ClashError.invalidResponse }
            while data.count < length {
                guard try readMore() else { throw ClashError.invalidResponse }
            }
            guard data.count == length else { throw ClashError.invalidResponse }
            return data
        }
        // HTTP/1.0 uses connection close for responses without an explicit length.
        while try readMore() {}
        return chunked ? try decodeChunks(data) : data
    }

    private func decodeChunks(_ data: Data) throws -> Data {
        let crlf = Data("\r\n".utf8)
        var input = data[...]
        var output = Data()
        while let end = input.range(of: crlf) {
            let size = input[..<end.lowerBound].prefix { $0 != UInt8(ascii: ";") }
            input = input[end.upperBound...]
            guard let n = Int(String(decoding: size, as: UTF8.self), radix: 16), n >= 0,
                  n <= input.count - 2, input.dropFirst(n).starts(with: crlf) else { throw ClashError.invalidResponse }
            if n == 0 { return output }
            output.append(input.prefix(n))
            input = input.dropFirst(n + 2)
        }
        throw ClashError.invalidResponse
    }
}

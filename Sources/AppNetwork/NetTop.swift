import Foundation
import RewindCore

package struct SocketRow: Hashable, Sendable {
    package let pid: Int32
    package let process: String
    package let transport: String
    package let interface: String
    package let localIP: String
    package let localPort: Int
    package let peerIP: String
    package let peerPort: Int
    package let bytesIn: UInt64?
    package let bytesOut: UInt64?

    package init(pid: Int32, process: String, transport: String, interface: String,
                 localIP: String, localPort: Int, peerIP: String, peerPort: Int,
                 bytesIn: UInt64? = nil, bytesOut: UInt64? = nil) {
        self.pid = pid
        self.process = process
        self.transport = transport
        self.interface = interface
        self.localIP = localIP
        self.localPort = localPort
        self.peerIP = peerIP
        self.peerPort = peerPort
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }

    // Counters can change between samples of the same socket.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pid == rhs.pid && lhs.process == rhs.process && lhs.transport == rhs.transport &&
        lhs.interface == rhs.interface && lhs.localIP == rhs.localIP && lhs.localPort == rhs.localPort &&
        lhs.peerIP == rhs.peerIP && lhs.peerPort == rhs.peerPort
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(process)
        hasher.combine(transport)
        hasher.combine(interface)
        hasher.combine(localIP)
        hasher.combine(localPort)
        hasher.combine(peerIP)
        hasher.combine(peerPort)
    }
}

package enum NetTop {
    private enum Failure: Error { case unavailable, invalidOutput }

    package static func read(pid: Int32? = nil) throws -> [SocketRow] {
        var arguments = ["-n", "-L", "1", "-x", "-J", "interface,state,bytes_in,bytes_out"]
        if let pid {
            guard pid > 0 else { throw Failure.unavailable }
            arguments += ["-p", String(pid)]
        }

        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        command.arguments = arguments
        command.environment = ["LC_ALL": "C", "LANG": "C"]
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { throw Failure.unavailable }

        let timeout = DispatchWorkItem {
            if command.isRunning { command.terminate() }
        }
        let deadline = DispatchTime.now() + 5
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: timeout)
        defer { timeout.cancel() }

        // Drain stdout before waiting so a full pipe cannot block nettop.
        guard let data = try? pipe.fileHandleForReading.readToEnd() else {
            if command.isRunning { command.terminate() }
            throw Failure.unavailable
        }
        command.waitUntilExit()
        guard DispatchTime.now() < deadline, command.terminationReason == .exit,
              command.terminationStatus == 0 else { throw Failure.unavailable }
        let rows = try parse(String(decoding: data, as: UTF8.self))
        if let pid { return rows.filter { $0.pid == pid } }
        return rows
    }

    package static func parse(_ output: String) throws -> [SocketRow] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let header = lines.first?.split(separator: ",", omittingEmptySubsequences: false),
              header.first == "", let interface = header.firstIndex(of: "interface"),
              let state = header.firstIndex(of: "state") else { throw Failure.invalidOutput }

        let incoming = header.firstIndex(of: "bytes_in")
        let outgoing = header.firstIndex(of: "bytes_out")
        var owner: (name: String, pid: Int32)?
        var rows = [SocketRow]()
        for line in lines.dropFirst() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > max(interface, state) else { owner = nil; continue }
            // Names can contain commas and dots. The last dot separates the PID.
            let extra = max(0, fields.count - header.count)
            let label = fields[...extra].joined(separator: ",").trimmingCharacters(in: .whitespaces)
            let parts = label.split(separator: " ")
            guard parts.count == 2, parts[1].contains("<->") else {
                owner = nil
                let name = label.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard let dot = name.lastIndex(of: "."), dot != name.startIndex,
                      let pid = Int32(name[name.index(after: dot)...]), pid > 0 else { continue }
                owner = (String(name[..<dot]), pid)
                continue
            }

            let transport: String
            switch parts[0] {
            case "tcp4", "tcp6":
                guard fields[state] == "Established" else { continue }
                transport = "TCP"
            case "udp4", "udp6": transport = "UDP"
            default: owner = nil; continue
            }
            let endpoints = parts[1].components(separatedBy: "<->")
            guard let owner, endpoints.count == 2, let local = endpoint(endpoints[0]),
                  let peer = endpoint(endpoints[1]) else { continue }
            func counter(_ index: Int?) -> UInt64? {
                guard let index, fields.indices.contains(index),
                      fields[index].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return UInt64(fields[index])
            }
            let device = String(fields[interface])
            rows.append(SocketRow(pid: owner.pid, process: owner.name, transport: transport,
                                  interface: SafeField.identifier(device) ? device : "",
                                  localIP: local.ip, localPort: local.port, peerIP: peer.ip, peerPort: peer.port,
                                  bytesIn: counter(incoming), bytesOut: counter(outgoing)))
        }
        return rows
    }

    private static func endpoint(_ value: String) -> (ip: String, port: Int)? {
        // nettop uses a dot before the IPv6 port, including for scoped addresses.
        guard let separator = value.lastIndex(where: { $0 == ":" || $0 == "." }),
              let port = Int(value[value.index(after: separator)...]), (1...65535).contains(port) else { return nil }
        let ip = String(value[..<separator])
        let parts = ip.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard let address = parts.first, SafeField.ip(String(address)),
              address.contains(where: { !"0.:".contains($0) }) else { return nil }
        if parts.count == 2 && (!address.contains(":") || !SafeField.identifier(String(parts[1]))) { return nil }
        return (ip, port)
    }
}

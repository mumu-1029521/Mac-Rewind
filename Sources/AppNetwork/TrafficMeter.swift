import Foundation

package struct AppTraffic: Sendable {
    package var received: Double = 0
    package var sent: Double = 0
    package var download: Double?
    package var upload: Double?
    package var speed: Double { (download ?? 0) + (upload ?? 0) }
}

package struct TrafficMeter {
    private struct Sample {
        let name: String
        let sockets: [SocketRow: (received: UInt64, sent: UInt64)]
        let traffic: AppTraffic
    }

    private var samples = [Int32: Sample]()
    private var timestamp: TimeInterval?

    package init() {}

    package subscript(_ pid: Int32) -> AppTraffic? { samples[pid]?.traffic }

    package mutating func record(_ apps: [ApplicationConnections], at now: TimeInterval) {
        let elapsed = now - (timestamp ?? now)
        var next = [Int32: Sample]()
        for app in apps {
            let old = samples[app.id].flatMap { $0.name == app.name ? $0 : nil }
            var traffic = old?.traffic ?? AppTraffic()
            traffic.download = nil
            traffic.upload = nil
            var sockets = [SocketRow: (received: UInt64, sent: UInt64)]()
            for connection in app.connections {
                let row = connection.socket
                guard let received = row.bytesIn, let sent = row.bytesOut else { continue }
                sockets[row] = (received, sent)
                guard elapsed > 0, let prior = old?.sockets[row],
                      received >= prior.received, sent >= prior.sent else { continue }
                let incoming = Double(received - prior.received)
                let outgoing = Double(sent - prior.sent)
                traffic.received += incoming
                traffic.sent += outgoing
                traffic.download = (traffic.download ?? 0) + incoming / elapsed
                traffic.upload = (traffic.upload ?? 0) + outgoing / elapsed
            }
            next[app.id] = Sample(name: app.name, sockets: sockets, traffic: traffic)
        }
        samples = next
        timestamp = now
    }
}

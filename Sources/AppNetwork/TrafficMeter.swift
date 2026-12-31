import Foundation
import RewindCore

private typealias Counters = (received: UInt64, sent: UInt64)

private func increase(_ received: UInt64, _ sent: UInt64, since prior: Counters?) -> Counters? {
    guard let prior, received >= prior.received, sent >= prior.sent else { return nil }
    return (received - prior.received, sent - prior.sent)
}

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
        let sockets: [SocketRow: Counters]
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
            var sockets = [SocketRow: Counters]()
            for connection in app.connections {
                let row = connection.socket
                guard let received = row.bytesIn, let sent = row.bytesOut else { continue }
                sockets[row] = (received, sent)
                guard elapsed > 0, let delta = increase(received, sent, since: old?.sockets[row]) else { continue }
                let incoming = Double(delta.received)
                let outgoing = Double(delta.sent)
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

package struct TrafficHistoryMeter: Sendable {
    private struct Key: Hashable, Sendable {
        let bundleID: String
        let owner: Int32
        let ownerStart: UInt64
        let processStart: UInt64
        let socket: SocketRow
    }

    private var previous = [Key: Counters]()

    package init() {}

    package mutating func sample(demo: Bool) throws -> [TrafficUsage] {
        do {
            let sample = try ConnectionReader.historySample(demo: demo)
            return record(sample.apps, identifiers: sample.identifiers, starts: sample.starts)
        } catch {
            previous.removeAll()
            throw error
        }
    }

    mutating func record(_ apps: [ApplicationConnections], identifiers: [Int32: String],
                         starts: [Int32: UInt64]) -> [TrafficUsage] {
        var next = [Key: Counters]()
        var totals = [String: TrafficUsage]()
        for app in apps where app.isApplication {
            guard let id = identifiers[app.id], let ownerStart = starts[app.id],
                  TrafficUsage(bundleID: id, name: app.name, received: 0, sent: 0).isValid else { continue }
            for connection in app.connections {
                let row = connection.socket
                guard let received = row.bytesIn, let sent = row.bytesOut, let start = starts[row.pid] else { continue }
                let key = Key(bundleID: id, owner: app.id, ownerStart: ownerStart, processStart: start, socket: row)
                next[key] = (received, sent)
                guard let delta = increase(received, sent, since: previous[key]),
                      delta.received > 0 || delta.sent > 0,
                      let down = Int64(exactly: delta.received), let up = Int64(exactly: delta.sent) else { continue }
                let old = totals[id]
                let incoming = (old?.received ?? 0).addingReportingOverflow(down)
                let outgoing = (old?.sent ?? 0).addingReportingOverflow(up)
                guard !incoming.overflow, !outgoing.overflow else { continue }
                totals[id] = TrafficUsage(bundleID: id, name: app.name, received: incoming.partialValue,
                                          sent: outgoing.partialValue)
            }
        }
        previous = next
        return Array(totals.values)
    }
}

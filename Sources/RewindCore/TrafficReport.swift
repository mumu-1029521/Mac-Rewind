import Foundation

package enum TrafficPeriod: String, CaseIterable, Sendable {
    case today = "今天", week = "近 7 天", month = "近 30 天"

    package func window(at now: Date, calendar: Calendar = .current) -> DateInterval {
        let days = self == .today ? 1 : self == .week ? 7 : 30
        let first = calendar.date(byAdding: .day, value: 1 - days, to: now)!
        return DateInterval(start: calendar.startOfDay(for: first), end: calendar.dateInterval(of: .day, for: now)!.end)
    }
}

package enum TrafficOrder: String, CaseIterable {
    case total = "总流量", received = "接收", sent = "发送"
}

package struct TrafficTotals: Equatable, Sendable {
    package private(set) var received: Int64 = 0
    package private(set) var sent: Int64 = 0
    package var total: Int64 { Self.add(received, sent) }

    private static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let sum = a.addingReportingOverflow(b)
        return sum.overflow ? .max : sum.partialValue
    }

    mutating func include(_ value: TrafficUsage) {
        received = Self.add(received, value.received)
        sent = Self.add(sent, value.sent)
    }

    package func bytes(_ order: TrafficOrder) -> Int64 {
        switch order {
        case .total: return total
        case .received: return received
        case .sent: return sent
        }
    }
}

package struct TrafficReport: Sendable {
    package struct Application: Identifiable, Sendable {
        package let id: String
        package fileprivate(set) var name: String
        package fileprivate(set) var totals = TrafficTotals()
        package fileprivate(set) var intervals = [Date: TrafficTotals]()
    }

    package let window: DateInterval
    package let times: [Date]
    package private(set) var totals = TrafficTotals()
    package private(set) var intervals = [Date: TrafficTotals]()
    package private(set) var apps = [String: Application]()

    package init(_ buckets: [TrafficBucket], period: TrafficPeriod, now: Date, calendar: Calendar = .current) {
        window = period.window(at: now, calendar: calendar)
        var time = window.start
        var ticks = [Date]()
        while time < window.end {
            ticks.append(time)
            if period == .today {
                time = time.addingTimeInterval(3600)
            } else {
                guard let next = calendar.dateInterval(of: .day, for: time)?.end, next > time else { break }
                time = next
            }
        }
        times = ticks
        merge(buckets)
    }

    package mutating func merge(_ buckets: [TrafficBucket]) {
        var previous: Date?
        var slot = window.start
        for bucket in buckets where bucket.start >= window.start && bucket.start < window.end {
            let usage = bucket.usage
            guard usage.received > 0 || usage.sent > 0 else { continue }
            if previous != bucket.start {
                slot = times.last { $0 <= bucket.start } ?? window.start
                previous = bucket.start
            }
            let id = usage.bundleID
            totals.include(usage)
            intervals[slot, default: TrafficTotals()].include(usage)
            apps[id, default: Application(id: id, name: usage.name)].name = usage.name
            apps[id]?.totals.include(usage)
            apps[id]?.intervals[slot, default: TrafficTotals()].include(usage)
        }
    }

    package func ranked(by order: TrafficOrder) -> [Application] {
        apps.values.sorted {
            let left = $0.totals.bytes(order), right = $1.totals.bytes(order)
            if left != right { return left > right }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.id < $1.id
        }
    }
}

extension TrafficBucket {
    // Counters span the sampling interval. Split a boundary crossing without losing the rounding remainder.
    package static func split(_ values: [TrafficUsage], from start: Date, to end: Date,
                              calendar: Calendar = .current) -> [TrafficBucket] {
        let elapsed = end.timeIntervalSince(start)
        guard elapsed > 0, elapsed <= 30, let day = calendar.dateInterval(of: .day, for: start) else { return [] }
        let anchor = day.start + floor(start.timeIntervalSince(day.start) / 3600) * 3600
        let hour = DateInterval(start: anchor, end: min(anchor + 3600, day.end))
        guard end > hour.end else { return values.map { TrafficBucket(start: hour.start, usage: $0) } }
        let share = hour.end.timeIntervalSince(start) / elapsed
        func portion(_ bytes: Int64) -> Int64 {
            let part = Double(bytes) * share
            return part >= Double(bytes) ? bytes : Int64(part)
        }
        var buckets = [TrafficBucket]()
        for value in values {
            let received = portion(value.received), sent = portion(value.sent)
            if received > 0 || sent > 0 {
                buckets.append(TrafficBucket(start: hour.start, usage: TrafficUsage(bundleID: value.bundleID,
                    name: value.name, received: received, sent: sent)))
            }
            if received < value.received || sent < value.sent {
                buckets.append(TrafficBucket(start: hour.end, usage: TrafficUsage(bundleID: value.bundleID,
                    name: value.name, received: value.received - received, sent: value.sent - sent)))
            }
        }
        return buckets
    }
}

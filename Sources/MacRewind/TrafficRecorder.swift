import AppNetwork
import Foundation
import Observation
import RewindCore
import SnapshotStore

@MainActor @Observable
final class TrafficRecorder {
    let demo: Bool
    private let store: History?
    private let preference = "recordAppTraffic"
    @ObservationIgnored private var started = false
    @ObservationIgnored private var worker: Task<Void, Never>?
    private(set) var enabled = false
    private(set) var lastSample: Date?
    private(set) var issue: String?
    private(set) var revision = 0
    private(set) var latest = [TrafficBucket]()
    var available: Bool { store != nil }

    init(store: History?, demo: Bool) {
        self.store = store
        self.demo = demo
    }

    deinit { worker?.cancel() }

    func start() {
        guard !started else { return }
        started = true
        guard let store else { issue = "历史库不可用，无法记录流量。"; return }
        if demo {
            do { try store.recordTraffic(Self.demoData()) }
            catch { issue = "未能加载演示流量。" }
        } else if UserDefaults.standard.bool(forKey: preference) {
            setEnabled(true)
        }
    }

    func setEnabled(_ value: Bool) {
        guard let store else { return }
        if value {
            guard !enabled else { return }
            do { try store.beginTrafficRecording() }
            catch TrafficLockError.busy {
                issue = "另一个 Mac Rewind 实例正在记录，请先在该实例中停止记录。"
                return
            } catch {
                issue = "无法开始记录，请检查本机存储权限。"
                return
            }
        }
        worker?.cancel()
        worker = nil
        if !value { store.endTrafficRecording() }
        enabled = value
        lastSample = nil
        issue = nil
        if !demo { UserDefaults.standard.set(value, forKey: preference) }
        guard enabled else { return }
        // This sampler owns its baseline. Refreshing other panels must never add to history.
        worker = Task.detached(priority: .utility) { [weak self, demo] in
            var meter = TrafficHistoryMeter()
            var previous: Date?
            while !Task.isCancelled {
                do {
                    let usage = try meter.sample(demo: demo)
                    let now = Date()
                    let buckets = previous.map { TrafficBucket.split(usage, from: $0, to: now) } ?? []
                    previous = now
                    await self?.save(buckets, at: now)
                } catch {
                    previous = nil
                    await self?.samplingFailed()
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func save(_ buckets: [TrafficBucket], at date: Date) {
        guard !Task.isCancelled, enabled, let store else { return }
        do {
            try store.recordTraffic(buckets)
            if !buckets.isEmpty || lastSample.map({ !Calendar.current.isDate($0, inSameDayAs: date) }) == true {
                latest = buckets
                revision += 1
            }
            lastSample = date
            issue = nil
        } catch {
            setEnabled(false)
            issue = "写入流量历史失败，已停止记录。请检查本地存储后重新开启。"
        }
    }

    private func samplingFailed() {
        guard !Task.isCancelled, enabled else { return }
        issue = "本次采样失败，将在 5 秒后重试并重新建立计数基线。"
    }

    func report(_ period: TrafficPeriod, now: Date = Date()) throws -> TrafficReport {
        guard let store else { throw StorageError.unavailable }
        let window = period.window(at: now)
        let rows = try store.traffic(from: window.start, until: window.end)
        return TrafficReport(rows, period: period, now: now)
    }

    func clear() throws {
        guard let store else { throw StorageError.unavailable }
        try store.clearTraffic()
        didClear()
    }

    func didClear() {
        setEnabled(false)
        latest = []
        revision += 1
    }

    private static func demoData() -> [TrafficBucket] {
        let calendar = Calendar.current
        let now = Date()
        let days = TrafficReport([], period: .month, now: now, calendar: calendar).times
        let apps = [(101, "Orbit Browser", 15, 2), (103, "Tide Mail", 2, 1),
                    (104, "Tide Relay", 7, 4), (106, "Orbit Notes", 1, 3)]
        var result = [TrafficBucket]()
        var index = 0
        for date in days.flatMap({ TrafficReport([], period: .today, now: $0, calendar: calendar).times }) where date <= now {
            let hour = calendar.component(.hour, from: date)
            for (id, name, down, up) in apps {
                let factor = (8...21).contains(hour) ? 8 : 1
                let incoming = (index * 37 + id * 11) % 29 + 1
                let outgoing = (index * 19 + id * 5) % 23 + 1
                let usage = TrafficUsage(bundleID: "org.example.app\(id)", name: name,
                                         received: Int64(incoming * factor * down * 53_000),
                                         sent: Int64(outgoing * factor * up * 43_000))
                result.append(TrafficBucket(start: date, usage: usage))
            }
            index += 1
        }
        return result
    }
}

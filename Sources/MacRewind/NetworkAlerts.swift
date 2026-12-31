import Foundation
import Observation
import RewindCore
import DiffEngine
import Collectors

@MainActor @Observable
final class NetworkAlerts {
    private let session: Session
    let notifications: AlertNotifications
    private(set) var watching: Set<RewindCore.Category> = []
    private(set) var recent = [NetworkAlert]()
    private(set) var unread = 0 { didSet { badgeChanged?(unread) } }
    private(set) var lastChecked: Date?
    private(set) var problem: String?
    @ObservationIgnored var badgeChanged: ((Int) -> Void)?
    @ObservationIgnored private var signal: NetworkChangeSignal?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var previous = [Item]()
    @ObservationIgnored private var previousSOCKS = [String: Endpoint]()
    @ObservationIgnored private var ready: Set<RewindCore.Category> = []
    private let preference = "networkChangeAlerts"

    init(session: Session) {
        self.session = session
        notifications = AlertNotifications(demo: session.demo)
    }

    func start() {
        guard !session.demo else { return }
        let saved = UserDefaults.standard.stringArray(forKey: preference) ?? []
        watching = Set(saved.compactMap(RewindCore.Category.init(rawValue:))).intersection([.proxy, .dns])
        if !watching.isEmpty { listen() }
    }

    func set(_ category: RewindCore.Category, enabled: Bool) {
        guard category == .proxy || category == .dns else { return }
        if enabled { watching.insert(category) } else { watching.remove(category) }
        if !session.demo { UserDefaults.standard.set(watching.map(\.rawValue), forKey: preference) }
        ready.formIntersection(watching)
        if watching.isEmpty { stop() } else { listen() }
    }

    private func listen() {
        if !session.demo && signal == nil {
            signal = NetworkChangeSignal { [weak self] in self?.schedule() }
        }
        schedule(after: .zero)
    }

    private func stop() {
        signal?.stop()
        signal = nil
        pending?.cancel()
        pending = nil
        previous = []
        previousSOCKS = [:]
        ready = []
        lastChecked = nil
        problem = nil
        markRead()
    }

    func clear() {
        watching = []
        if !session.demo { UserDefaults.standard.removeObject(forKey: preference) }
        stop()
        recent = []
    }

    func markRead() {
        unread = 0
        notifications.clear()
    }

    func simulate() {
        guard session.demo, !watching.isEmpty else { return }
        session.simulateNetworkChange(watching)
        schedule()
    }

    func schedule(after delay: Duration = .milliseconds(1200)) {
        guard !watching.isEmpty else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                while self?.session.busy == true { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
                await self?.check()
            } catch { return }
        }
    }

    private func check() async {
        let current: [Item]
        let socks: [String: Endpoint]
        do {
            if session.demo {
                current = session.demoItems()
                socks = [:]
            } else {
                let proxy = watching.contains(.proxy)
                (current, socks) = try await Task.detached(priority: .utility) {
                    (try NetworkReader.read(), proxy ? try NetworkChangeSignal.socksSettings() : [:])
                }.value
            }
        } catch {
            guard !Task.isCancelled else { return }
            problem = "暂时无法读取网络设置，30 秒后重试。"
            schedule(after: .seconds(30))
            return
        }
        guard !Task.isCancelled else { return }
        if session.busy { schedule(); return }
        let fallback = !session.demo && signal == nil
        problem = fallback ? "系统事件不可用，暂时每 30 秒检查一次网络配置。" : nil
        lastChecked = Date()
        // Newly enabled categories first establish their own silent baseline.
        let active = ready.intersection(watching)
        let changed = NetworkAlert(before: previous, after: current, watching: active,
                                   socksBefore: previousSOCKS, socksAfter: socks) != nil
        if changed || ready != watching {
            let snapshot = await session.capture(background: true)
            guard !Task.isCancelled else { return }
            if snapshot == nil { problem = "未能保存完整快照，提醒详情仅在本次运行内保留。" }
            let observed = (snapshot?.items ?? current).filter { $0.value.category == .proxy || $0.value.category == .dns }
            let alert = NetworkAlert(before: previous, after: observed, watching: active, id: snapshot?.id ?? UUID(),
                                     socksBefore: previousSOCKS, socksAfter: socks)
            previous = observed
            previousSOCKS = socks
            ready = watching
            if let alert {
                recent.insert(alert, at: 0)
                if recent.count > 20 { recent.removeLast() }
                unread = min(unread + 1, recent.count)
                await notifications.post(id: alert.id, summary: alert.summary)
            }
        }
        // Catch settings changed while macOS was asleep or a notification was missed.
        if !session.demo && !Task.isCancelled { schedule(after: .seconds(fallback ? 30 : 60)) }
    }
}

import AppKit
import ClashControl
import Observation

@MainActor @Observable
final class TemporaryRouting {
    private let controller: ClashController
    private let demo: Bool
    private(set) var routes = [ClashTarget: TemporaryRoute]()
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var timers = [UUID: Task<Void, Never>]()
    @ObservationIgnored private var exits = [UUID: (NSRunningApplication, NSKeyValueObservation)]()
    @ObservationIgnored private var quitting = false

    init(controller: ClashController, demo: Bool) {
        self.controller = controller
        self.demo = demo
        let stream = controller.temporaryUpdates
        updates = Task { [weak self] in
            for await latest in stream { self?.receive(latest) }
        }
    }

    deinit {
        updates?.cancel()
        for timer in timers.values { timer.cancel() }
    }

    private func receive(_ latest: [ClashTarget: TemporaryRoute]) {
        for route in routes.values where latest[route.target] != route {
            timers.removeValue(forKey: route.id)?.cancel()
            exits.removeValue(forKey: route.id)?.1.invalidate()
        }
        for route in latest.values where routes[route.target] != route && route.failure == nil {
            guard let deadline = route.deadline else { continue }
            timers[route.id] = Task { [controller] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                _ = try? await controller.restoreTemporary(route)
            }
        }
        routes = latest
    }

    private func instance(_ target: ClashTarget) -> NSRunningApplication? {
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: target.id)
            .filter { $0.bundleURL?.path == target.path && !$0.isTerminated }
        return matches.count == 1 ? matches.first : nil
    }

    func canWatchExit(_ target: ClashTarget) -> Bool {
        demo || instance(target) != nil
    }

    func change(_ expected: ClashSelection, to choice: String, duration: TemporaryDuration) async throws -> ClashSelection {
        guard !quitting else { throw ClashError.cancelled }
        let watchExit = duration == .untilExit && !demo
        let app = watchExit ? instance(expected.target) : nil
        guard !watchExit || app != nil else { throw ClashError.conflict }
        let result = try await controller.changeTemporarily(expected, to: choice, duration: duration, confirmed: true)
        if let app, let route = result.temporary, route.failure == nil,
           await controller.temporaryRoutes[route.target] == route {
            // The initial callback catches exits during the switch without looking up a reused PID.
            let observation = app.observe(\.isTerminated, options: [.initial, .new]) { [controller] running, _ in
                guard running.isTerminated else { return }
                Task { _ = try? await controller.restoreTemporary(route) }
            }
            exits[route.id] = (app, observation)
        }
        return result
    }

    func shouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        // The UI mirror may still be waiting for a change already accepted by the controller.
        Task.detached { [self, controller] in
            let failures = await controller.prepareToQuit()
            Self.duringTermination {
                if failures.isEmpty || self.confirmQuit(failures) {
                    sender.reply(toApplicationShouldTerminate: true)
                } else {
                    Task.detached { [controller] in
                        await controller.cancelQuit()
                        Self.duringTermination {
                            self.quitting = false
                            sender.reply(toApplicationShouldTerminate: false)
                        }
                    }
                }
            }
        }
        return .terminateLater
    }

    // AppKit runs a nested modal loop while waiting. The main dispatch queue may be blocked by terminate().
    private nonisolated static func duringTermination(_ action: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.modalPanel, .common, .default]) {
            MainActor.assumeIsolated { action() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func confirmQuit(_ failures: [TemporaryRoute]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "有 \(failures.count) 个应用的原策略未能恢复"
        let names = failures.map { $0.target.name }.sorted().joined(separator: "、")
        alert.informativeText = "\(names)\n仍然退出后，Clash 可能继续使用临时策略。取消退出可稍后重试。"
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "仍然退出")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

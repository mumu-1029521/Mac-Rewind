import SwiftUI
import AppNetwork
import ClashControl

@MainActor @Observable
final class NetworkMenu: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    enum Tool: Hashable, Identifiable {
        case diagnostics, scenes(UUID?), alerts, traffic
        var id: Self { self }
    }

    let demo = CommandLine.arguments.contains("--demo")
    let session: Session
    let recorder: TrafficRecorder
    let alerts: NetworkAlerts
    var requestedSnapshot: UUID?
    var requestedAlert: UUID?
    let controller: ClashController
    let temporary: TemporaryRouting
    let library: SceneLibrary
    var manageTemporary = false
    var temporaryFocus = false
    var tool: Tool?
    var pinned = Set<ClashTarget>()
    var presented = false
    var centerBusy = false
    var canOpenTool: Bool {
        !centerBusy && tool == nil && !NSApp.windows.contains { $0.attachedSheet != nil }
    }
    var focus: ClashTarget?
    var revision = 0

    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private let popover = NSPopover()

    override init() {
        session = Session(demo: demo)
        recorder = TrafficRecorder(store: session.store, demo: demo)
        alerts = NetworkAlerts(session: session)
        controller = ClashController(demo: demo)
        temporary = TemporaryRouting(controller: controller, demo: demo)
        library = SceneLibrary(demo: demo)
        super.init()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        temporary.shouldTerminate(sender)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        alerts.notifications.install { [weak self] id in
            guard let self else { return }
            guard self.canOpenTool || self.tool == .alerts else {
                self.openMainWindow()
                return
            }
            if self.alerts.recent.contains(where: { $0.id == id }) {
                self.requestedAlert = id
                self.openTool(.alerts)
            } else {
                self.showSnapshot(id)
            }
        }
    }

    func openMainWindow() {
        popover.performClose(nil)
        openWindow?(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSnapshot(_ id: UUID) {
        openMainWindow()
        requestedSnapshot = id
    }

    func install(_ openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        guard item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "Mac Rewind")
        status.button?.toolTip = demo ? "Mac Rewind · 演示模式" : "Mac Rewind"
        status.button?.target = self
        status.button?.action = #selector(toggle)
        item = status
        alerts.badgeChanged = { [weak self] count in
            guard let self else { return }
            let title = self.demo ? "Mac Rewind · 演示模式" : "Mac Rewind"
            let label = count == 0 ? title : "\(title) · \(count) 条未读网络提醒"
            status.button?.image = NSImage(systemSymbolName: count == 0 ? "clock.arrow.circlepath" : "bell.badge.fill",
                                           accessibilityDescription: label)
            status.button?.toolTip = label
        }
        alerts.start()
        recorder.start()
        Task { [weak self] in
            while self != nil {
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                self?.session.refresh()
            }
        }
        popover.behavior = .transient
        popover.delegate = self
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let anchor = item?.button else { return }
        let view = ConnectionsSheet(network: self, compact: true)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .preferredColorScheme(demo && CommandLine.arguments.contains("--dark") ? .dark : nil)
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }

    func openCenter(_ target: ClashTarget? = nil, temporaryFocus: Bool = false) {
        openMainWindow()
        focus = target
        self.temporaryFocus = temporaryFocus
        revision += 1
        presented = true
    }

    func openTool(_ tool: Tool) {
        openMainWindow()
        self.tool = tool
    }

    func togglePin(_ target: ClashTarget) {
        if !pinned.insert(target).inserted { pinned.remove(target) }
    }

    func target(_ app: ApplicationConnections) -> ClashTarget? {
        guard app.isApplication else { return nil }
        if demo { return ClashTarget(id: "org.example.app\(app.id)", path: "/Applications/\(app.name).app") }
        guard let running = NSRunningApplication(processIdentifier: app.id), running.localizedName == app.name,
              let id = running.bundleIdentifier, let path = running.bundleURL?.path else { return nil }
        return ClashTarget(id: id, path: path)
    }
}

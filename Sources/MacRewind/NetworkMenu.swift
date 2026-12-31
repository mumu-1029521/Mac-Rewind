import SwiftUI
import AppNetwork
import ClashControl

@MainActor @Observable
final class NetworkMenu: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    enum Tool: Hashable, Identifiable {
        case diagnostics, scenes(UUID?)
        var id: Self { self }
    }

    let demo = CommandLine.arguments.contains("--demo")
    let controller: ClashController
    let library: SceneLibrary
    var tool: Tool?
    var pinned = Set<ClashTarget>()
    var presented = false
    var focus: ClashTarget?
    var revision = 0

    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private let popover = NSPopover()

    override init() {
        controller = ClashController(demo: demo)
        library = SceneLibrary(demo: demo)
        super.init()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func install(_ openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        guard item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "Mac Rewind")
        status.button?.toolTip = demo ? "Mac Rewind · 演示模式" : "Mac Rewind"
        status.button?.target = self
        status.button?.action = #selector(toggle)
        item = status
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

    func openCenter(_ target: ClashTarget? = nil) {
        popover.performClose(nil)
        openWindow?(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        focus = target
        revision += 1
        presented = true
    }

    func openTool(_ tool: Tool) {
        popover.performClose(nil)
        openWindow?(id: "main")
        NSApp.activate(ignoringOtherApps: true)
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

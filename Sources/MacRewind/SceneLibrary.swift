import SwiftUI
import AppNetwork
import ClashControl

@MainActor @Observable
final class SceneLibrary {
    private let demo: Bool
    private(set) var scenes: [NetworkScene] = []
    private(set) var readFailed = false
    var undo: ScenePlan?

    init(demo: Bool) {
        self.demo = demo
        if demo {
            let apps = Self.runningTargets(demo: true).filter { ["org.example.app101", "org.example.app103"].contains($0.id) }
            scenes = [
                NetworkScene(name: "工作模式", rules: apps.map {
                    .init(target: $0, choice: $0.id == "org.example.app101" ? "DIRECT" : "节点选择")
                }),
                NetworkScene(name: "日常模式", rules: apps.map { .init(target: $0, choice: "PASS") })
            ]
        } else {
            reload()
        }
    }

    func reload() {
        guard !demo else { return }
        do {
            scenes = try SceneStore.local().load()
            readFailed = false
        } catch {
            readFailed = true
        }
    }

    func save(_ updated: [NetworkScene]) throws {
        guard !readFailed else { throw ClashError.file }
        if !demo { try SceneStore.local().save(updated, replacing: scenes) }
        scenes = updated
    }

    static func runningTargets(demo: Bool) -> [ClashTarget] {
        if demo {
            let apps = (try? ConnectionReader.read(demo: true).apps) ?? []
            return apps.filter(\.isApplication).compactMap {
                ClashTarget(id: "org.example.app\($0.id)", path: "/Applications/\($0.name).app")
            }
        }
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  let path = app.bundleURL?.path else { return nil }
            return ClashTarget(id: id, path: path)
        }
    }
}

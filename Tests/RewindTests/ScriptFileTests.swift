import Foundation
import Testing
@testable import ClashControl

private func withTemporaryScript(_ body: (ScriptFile) throws -> Void) throws {
    let manager = FileManager.default
    let resolved = try #require(realpath(manager.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let dir = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: dir) }
    try body(ScriptFile(url: dir.appendingPathComponent("Script.js")))
}

private let sampleScript = Data("// MacRewind v1 sample\nfunction main(config) { return config; }\n".utf8)

@Test func scriptFileInstallsAndRestoresExactTemplate() throws {
    try withTemporaryScript { script in
        #expect(ScriptFile.original.count == 96)
        try ScriptFile.original.write(to: script.url)
        try script.replace(expected: script.read(), with: sampleScript)
        #expect(try script.read() == sampleScript)
        let attributes = try FileManager.default.attributesOfItem(atPath: script.url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(throws: ClashError.conflict) { try script.replace(expected: ScriptFile.original, with: sampleScript) }
        try script.replace(expected: sampleScript, with: ScriptFile.original)
        #expect(try script.read() == ScriptFile.original)
        let files = try FileManager.default.contentsOfDirectory(atPath: script.url.deletingLastPathComponent().path)
        #expect(files == ["Script.js"])
    }
}

@Test func scriptFileRejectsMissingCustomAndOversizedScripts() throws {
    try withTemporaryScript { script in
        #expect(throws: ClashError.file) { try script.read() }
        #expect(throws: ClashError.file) { try script.replace(expected: ScriptFile.original, with: sampleScript) }
        #expect(!FileManager.default.fileExists(atPath: script.url.path))
        let custom = Data("function main(config) { return config; }".utf8)
        try custom.write(to: script.url)
        #expect(throws: ClashError.customScript) { try script.read() }
        #expect(throws: ClashError.customScript) { try script.replace(expected: custom, with: sampleScript) }
        #expect(throws: ClashError.customScript) { try script.replace(expected: sampleScript, with: custom) }
        #expect(throws: ClashError.conflict) { try script.replace(expected: ScriptFile.original, with: sampleScript) }
        #expect(try Data(contentsOf: script.url) == custom)
        let oversized = sampleScript + Data(repeating: 0x20, count: 256 * 1024)
        try oversized.write(to: script.url)
        #expect(throws: ClashError.file) { try script.read() }
        #expect(throws: ClashError.file) { try script.replace(expected: sampleScript, with: oversized) }
    }
}

@Test func scriptFileRefusesLinksWithoutChangingTheirTarget() throws {
    try withTemporaryScript { script in
        let dir = script.url.deletingLastPathComponent()
        let target = dir.appendingPathComponent("original.js")
        let manager = FileManager.default
        try ScriptFile.original.write(to: target)
        try manager.createSymbolicLink(at: script.url, withDestinationURL: target)
        #expect(throws: ClashError.file) { try script.read() }
        #expect(throws: ClashError.file) { try script.replace(expected: ScriptFile.original, with: sampleScript) }
        try manager.removeItem(at: script.url)
        try manager.linkItem(at: target, to: script.url)
        #expect(throws: ClashError.file) { try script.read() }
        #expect(throws: ClashError.file) { try script.replace(expected: ScriptFile.original, with: sampleScript) }
        #expect(try Data(contentsOf: target) == ScriptFile.original)
        try manager.removeItem(at: target)
        let alias = dir.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: dir)
        let linked = ScriptFile(url: alias.appendingPathComponent("Script.js"))
        #expect(throws: ClashError.file) { try linked.read() }
        #expect(throws: ClashError.file) { try linked.replace(expected: ScriptFile.original, with: sampleScript) }
        #expect(try script.read() == ScriptFile.original)
    }
}

@Test func clashSetupRequiresConfirmationAndPreservesOtherApplications() throws {
    try withTemporaryScript { file in
        let one = try #require(ClashTarget(id: "org.example.orbit", path: "/Applications/Orbit.app"))
        let two = try #require(ClashTarget(id: "org.example.tide", path: "/Applications/Tide.app"))
        try ScriptFile.original.write(to: file.url)
        let first = try ClashSetup(file: file, targets: [one], adding: true)
        #expect(throws: ClashError.cancelled) { try first.install(confirmed: false) }
        #expect(try file.read() == ScriptFile.original)
        try first.install(confirmed: true)
        let second = try ClashSetup(file: file, targets: [one, two], adding: true)
        #expect(second.targets == [two])
        try second.install(confirmed: true)
        #expect(try file.read() == ClashSetup.render([one, two]))
        #expect(throws: ClashError.conflict) { try first.undo(confirmed: true) }
        let remove = try ClashSetup(file: file, targets: [one], adding: false)
        try remove.install(confirmed: true)
        #expect(try file.read() == ClashSetup.render([two]))
        try remove.undo(confirmed: true)
        try second.undo(confirmed: true)
        try first.undo(confirmed: true)
        #expect(try file.read() == ScriptFile.original)
    }
}

@Test func clashSetupRefusesTamperedManagedScript() throws {
    try withTemporaryScript { file in
        let app = try #require(ClashTarget(id: "org.example.browser", path: "/Applications/Browser.app"))
        let edited = try ClashSetup.render([app]) + Data("// Edited".utf8)
        try edited.write(to: file.url)
        #expect(throws: ClashError.customScript) { try ClashSetup(file: file, targets: [app], adding: false) }
        #expect(try file.read() == edited)
    }
}

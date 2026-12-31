import Foundation
import CoreServices
import RewindCore

public struct CollectionResult: Sendable {
    public let items: [Item]
    public let skippedApps: Int
}

public enum SystemCollector {
    public static func collect() throws -> CollectionResult {
        var items = try NetworkReader.read()
        let manager = FileManager.default
        func children(_ folder: URL) throws -> [URL] {
            do {
                let entries = try manager.contentsOfDirectory(at: folder,
                    includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles])
                return try entries.filter { try $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return []
            }
        }

        // Use directory entries only. Launch plists are never opened.
        for (scope, domain) in [("local", FileManager.SearchPathDomainMask.localDomainMask), ("user", .userDomainMask)] {
            guard let library = manager.urls(for: .libraryDirectory, in: domain).first else { continue }
            for subfolder in scope == "local" ? ["LaunchAgents", "LaunchDaemons"] : ["LaunchAgents"] {
                let prefix = scope + "/" + subfolder + "/"
                for url in try children(library.appendingPathComponent(subfolder)) where url.pathExtension == "plist" {
                    let label = url.deletingPathExtension().lastPathComponent
                    guard SafeField.identifier(label), label.contains(".") else { continue }
                    items.append(Item(prefix + label, label + " · " + scope + "/" + subfolder, .startup))
                }
            }
        }

        var skipped = 0
        var seen = Set<String>()
        for (scope, domain) in [("local", FileManager.SearchPathDomainMask.localDomainMask),
                                ("user", .userDomainMask), ("system", .systemDomainMask)] {
            guard let folder = manager.urls(for: .applicationDirectory, in: domain).first else { continue }
            for url in try children(folder).sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where url.pathExtension == "app" {
                guard let meta = MDItemCreateWithURL(nil, url as CFURL),
                      let bundle = MDItemCopyAttribute(meta, kMDItemCFBundleIdentifier) as? String,
                      SafeField.identifier(bundle), bundle.contains("."),
                      let version = MDItemCopyAttribute(meta, kMDItemVersion) as? String,
                      SafeField.version(version),
                      seen.insert(scope + "/" + bundle).inserted else {
                    skipped += 1
                    continue
                }
                items.append(Item(scope + "/" + bundle, bundle + " · " + scope, .app(version)))
            }
        }
        return CollectionResult(items: items, skippedApps: skipped)
    }
}

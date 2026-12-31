import Darwin
import Foundation

struct ScriptFile: Sendable {
    let url: URL
    static let original = Data("""
    // Define main function (script entry)

    function main(config, profileName) {
      return config;
    }

    """.utf8)
    private static let limit = 256 * 1024

    static func verge() throws -> ScriptFile {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { throw ClashError.file }
        return ScriptFile(url: support.appending(path: "io.github.clash-verge-rev.clash-verge-rev/profiles/Script.js"))
    }

    private func folder() throws -> Int32 {
        guard url.isFileURL, url.lastPathComponent == "Script.js", !url.path.utf8.contains(0) else { throw ClashError.file }
        let dir = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard dir >= 0 else { throw ClashError.file }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            close(dir)
            throw ClashError.file
        }
        return dir
    }

    private func contents(_ dir: Int32, _ name: String) throws -> Data {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ClashError.file }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_size <= Self.limit else { throw ClashError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = (try? file.read(upToCount: Self.limit + 1)) ?? Data()
        guard data.count == info.st_size else { throw ClashError.file }
        return data
    }

    private func check(_ data: Data) throws {
        guard data.count <= Self.limit else { throw ClashError.file }
        guard data == Self.original || data.starts(with: "// MacRewind v1 ".utf8)
                || data.starts(with: "// MacRewind v2 ".utf8) else { throw ClashError.customScript }
    }

    func read() throws -> Data {
        let dir = try folder()
        defer { close(dir) }
        let data = try contents(dir, "Script.js")
        try check(data)
        return data
    }

    func replace(expected: Data, with replacement: Data) throws {
        try check(expected)
        try check(replacement)
        let dir = try folder()
        defer { close(dir) }
        let temp = ".macrewind-\(UUID().uuidString).tmp"
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ClashError.file }
        var staged = true
        defer {
            if staged { unlinkat(dir, temp, 0) }
            close(fd)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            try file.write(contentsOf: replacement)
            try file.synchronize()
        } catch { throw ClashError.file }

        func swap() -> Bool {
            renameatx_np(dir, temp, dir, "Script.js", UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0
        }
        guard try contents(dir, temp) == replacement else { throw ClashError.file }
        guard try contents(dir, "Script.js") == expected else { throw ClashError.conflict }
        guard swap() else { throw ClashError.file }
        staged = false

        // The swap keeps the exact displaced file until both sides have been verified.
        let previous = try? contents(dir, temp)
        let observed = try? contents(dir, "Script.js")
        if previous == expected, observed == replacement, unlinkat(dir, temp, 0) == 0 {
            return
        }

        // Never roll back over another writer's changes, including edits in place.
        var ours = stat(), live = stat()
        guard observed == nil || observed == replacement, fstat(fd, &ours) == 0,
              fstatat(dir, "Script.js", &live, AT_SYMLINK_NOFOLLOW) == 0, live.st_nlink == 1,
              live.st_ino == ours.st_ino, live.st_dev == ours.st_dev, swap() else { throw ClashError.unverified }
        staged = true
        guard let previous, (try? contents(dir, "Script.js")) == previous else { throw ClashError.unverified }
        throw previous == expected ? ClashError.file : ClashError.conflict
    }
}

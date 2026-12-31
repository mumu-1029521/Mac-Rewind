import Darwin
import Foundation

package struct SceneStore {
    private let directory: URL
    private let filename = "scenes.json"

    package init(directory: URL) { self.directory = directory }

    package static func local() throws -> SceneStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return SceneStore(directory: support.appendingPathComponent("org.macrewind.local"))
    }

    private func folder() throws -> Int32 {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw ClashError.file }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ClashError.file }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw ClashError.file
        }
        return fd
    }

    package func load() throws -> [NetworkScene] {
        let dir = try folder()
        defer { close(dir) }
        return try load(in: dir)
    }

    private func load(in dir: Int32) throws -> [NetworkScene] {
        let fd = openat(dir, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return [] }
        guard fd >= 0 else { throw ClashError.file }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size <= 4 * 1024 * 1024 else { throw ClashError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try file.read(upToCount: Int(info.st_size)), data.count == info.st_size else {
            throw ClashError.file
        }
        let scenes = try JSONDecoder().decode([NetworkScene].self, from: data)
        try validate(scenes)
        return scenes
    }

    private func validate(_ scenes: [NetworkScene]) throws {
        guard scenes.allSatisfy(\.valid), Set(scenes.map(\.id)).count == scenes.count,
              Set(scenes.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }).count == scenes.count
        else { throw ClashError.conflict }
    }

    package func save(_ scenes: [NetworkScene], replacing expected: [NetworkScene]) throws {
        try validate(scenes)
        let data = try JSONEncoder().encode(scenes)
        guard data.count <= 4 * 1024 * 1024 else { throw ClashError.file }
        let dir = try folder()
        defer { close(dir) }
        // The file is replaced atomically, so coordinate writers on the stable directory.
        guard flock(dir, LOCK_EX | LOCK_NB) == 0, try load(in: dir) == expected else { throw ClashError.conflict }
        let temp = ".scenes-\(UUID().uuidString)"
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ClashError.file }
        defer { close(fd); unlinkat(dir, temp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try file.write(contentsOf: data)
        try file.synchronize()
        guard renameat(dir, temp, dir, filename) == 0 else { throw ClashError.file }
    }
}

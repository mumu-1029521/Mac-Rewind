import Foundation
import SQLite3
import RewindCore
import DiffEngine

public enum StorageError: Error { case unsafePath, unavailable, invalidData }
package enum TrafficLockError: Error, Equatable { case busy }

public final class History {
    private let db: OpaquePointer
    private let directory: URL?
    private var trafficLock: Int32?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public static func local() throws -> History {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return try History(directory: support.appendingPathComponent("org.macrewind.local"))
    }

    // Only the app's own directory and its single database file may be opened.
    private static func secureFile(_ directory: URL) throws -> String {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw StorageError.unavailable }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw StorageError.unsafePath }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), fchmod(folder, 0o700) == 0 else {
            throw StorageError.unsafePath
        }
        let fd = openat(folder, "history.sqlite", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw StorageError.unsafePath }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, fchmod(fd, 0o600) == 0 else { throw StorageError.unsafePath }
        // Resolve the macOS temporary directory alias before asking SQLite to reject symlinks.
        guard let base = realpath(directory.path, nil) else { throw StorageError.unsafePath }
        defer { free(base) }
        return String(cString: base) + "/history.sqlite"
    }

    public init(directory: URL? = nil) throws {
        self.directory = directory
        let path = try directory.map(Self.secureFile) ?? ":memory:"
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let handle = connection else {
            sqlite3_close(connection)
            throw StorageError.unavailable
        }
        db = handle
        sqlite3_busy_timeout(db, 1500)
        try run("""
            PRAGMA secure_delete = ON;
            PRAGMA trusted_schema = OFF;
            PRAGMA synchronous = FULL;
            CREATE TABLE IF NOT EXISTS backups (id TEXT PRIMARY KEY, time REAL NOT NULL, payload TEXT NOT NULL);
            PRAGMA temp_store = MEMORY;
            CREATE TABLE IF NOT EXISTS snapshots (
                id TEXT PRIMARY KEY, time REAL NOT NULL, pinned INTEGER NOT NULL,
                items TEXT NOT NULL, changes TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS traffic (
                hour INTEGER NOT NULL, bundle TEXT NOT NULL, name TEXT NOT NULL,
                received INTEGER NOT NULL CHECK(typeof(received) = 'integer' AND received >= 0),
                sent INTEGER NOT NULL CHECK(typeof(sent) = 'integer' AND sent >= 0),
                PRIMARY KEY(hour, bundle)
            ) WITHOUT ROWID;
            """)
    }

    deinit {
        endTrafficRecording()
        sqlite3_close(db)
    }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StorageError.unavailable }
    }

    private func query(_ sql: String, _ args: [String] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw StorageError.unavailable
        }
        defer { sqlite3_finalize(stmt) }
        for (i, argument) in args.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i + 1), argument, -1,
                                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw StorageError.unavailable
            }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try row(stmt)
            case SQLITE_DONE: return
            default: throw StorageError.unavailable
            }
        }
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func column(_ stmt: OpaquePointer, _ index: Int32) throws -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { throw StorageError.invalidData }
        return String(cString: ptr)
    }

    @discardableResult public func record(_ snapshot: Snapshot) throws -> Bool {
        guard snapshot.items.allSatisfy(\.safeToStore),
              Set(snapshot.items.map(\.id)).count == snapshot.items.count else { throw StorageError.invalidData }
        try run("BEGIN IMMEDIATE")
        do {
            let previous = try read(latest: true).first?.snapshot
            if previous?.items == snapshot.items {
                try run("COMMIT")
                return false
            }
            let changes = previous.map { Diff.compare($0.items, snapshot.items) } ?? []
            try query("INSERT INTO snapshots(id,time,pinned,items,changes) VALUES(?,?,?,?,?)",
                      [snapshot.id.uuidString, String(snapshot.date.timeIntervalSince1970), snapshot.pinned ? "1" : "0",
                       try json(snapshot.items), try json(changes)])
            try run("COMMIT")
            return true
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    public func entries() throws -> [Entry] { try read(latest: false) }

    private func read(latest: Bool) throws -> [Entry] {
        var result: [Entry] = []
        try query("SELECT id,time,pinned,items,changes FROM snapshots ORDER BY rowid DESC" + (latest ? " LIMIT 1" : "")) { stmt in
            guard let id = UUID(uuidString: try column(stmt, 0)) else { throw StorageError.invalidData }
            let items = try decoder.decode([Item].self, from: Data(column(stmt, 3).utf8))
            let changes = try decoder.decode([Change].self, from: Data(column(stmt, 4).utf8))
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            let snapshot = Snapshot(id: id, date: date, items: items, pinned: sqlite3_column_int(stmt, 2) != 0)
            result.append(Entry(snapshot, changes))
        }
        return result
    }
}

extension History {
    package func beginTrafficRecording() throws {
        guard let directory, trafficLock == nil else { return }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw StorageError.unsafePath }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw StorageError.unsafePath
        }
        // Use a separate lock file so the scene directory and SQLite keep their own locking semantics.
        let fd = openat(folder, "traffic.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw StorageError.unsafePath }
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, fchmod(fd, 0o600) == 0 else {
            close(fd)
            throw StorageError.unsafePath
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            close(fd)
            if failure == EWOULDBLOCK { throw TrafficLockError.busy }
            throw StorageError.unavailable
        }
        trafficLock = fd
    }

    package func endTrafficRecording() {
        if let trafficLock { close(trafficLock) }
        trafficLock = nil
    }

    private func withTrafficLock(_ action: () throws -> Void) throws {
        let alreadyLocked = trafficLock != nil
        try beginTrafficRecording()
        defer { if !alreadyLocked { endTrafficRecording() } }
        try action()
    }

    package func recordTraffic(_ buckets: [TrafficBucket]) throws {
        guard !buckets.isEmpty else { return }
        try withTrafficLock { try appendTraffic(buckets) }
    }

    private func appendTraffic(_ buckets: [TrafficBucket]) throws {
        try run("BEGIN IMMEDIATE")
        do {
            for bucket in buckets {
                let usage = bucket.usage
                guard usage.isValid, let hour = Int64(exactly: bucket.start.timeIntervalSince1970) else {
                    throw StorageError.invalidData
                }
                guard usage.received != 0 || usage.sent != 0 else { continue }
                try query("""
                    INSERT INTO traffic(hour,bundle,name,received,sent) VALUES(?,?,?,?,?)
                    ON CONFLICT(hour,bundle) DO UPDATE SET name=excluded.name,
                        received=received+excluded.received, sent=sent+excluded.sent
                    """, [String(hour), usage.bundleID, usage.name, String(usage.received), String(usage.sent)])
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    package func traffic(from start: Date, until end: Date) throws -> [TrafficBucket] {
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite else {
            throw StorageError.invalidData
        }
        var result = [TrafficBucket]()
        var validatedNames = [String: String]()
        try query("""
            SELECT hour,bundle,name,received,sent FROM traffic
            WHERE hour >= ? AND hour < ? ORDER BY hour,bundle
            """, [String(start.timeIntervalSince1970), String(end.timeIntervalSince1970)]) { stmt in
            guard sqlite3_column_type(stmt, 0) == SQLITE_INTEGER,
                  sqlite3_column_type(stmt, 3) == SQLITE_INTEGER,
                  sqlite3_column_type(stmt, 4) == SQLITE_INTEGER else { throw StorageError.invalidData }
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            let usage = TrafficUsage(bundleID: try column(stmt, 1), name: try column(stmt, 2),
                                     received: sqlite3_column_int64(stmt, 3), sent: sqlite3_column_int64(stmt, 4))
            guard usage.received >= 0, usage.sent >= 0 else { throw StorageError.invalidData }
            if validatedNames[usage.bundleID] != usage.name {
                guard usage.isValid else { throw StorageError.invalidData }
                validatedNames[usage.bundleID] = usage.name
            }
            result.append(TrafficBucket(start: date, usage: usage))
        }
        return result
    }

    package func clearTraffic() throws {
        try withTrafficLock { try run("DELETE FROM traffic") }
    }
}

extension History {
    public func pin(_ id: UUID, _ value: Bool) throws {
        try query("UPDATE snapshots SET pinned=? WHERE id=?", [value ? "1" : "0", id.uuidString])
    }

    public func prune(now: Date = Date()) throws {
        let cutoff = [String(now.timeIntervalSince1970 - 30 * 86400)]
        try query("DELETE FROM snapshots WHERE pinned=0 AND time < ?", cutoff)
        try query("DELETE FROM backups WHERE time < ?", cutoff)
        let calendar = Calendar.current
        guard let oldest = calendar.date(byAdding: .day, value: -29, to: now) else {
            throw StorageError.invalidData
        }
        try query("DELETE FROM traffic WHERE hour < ?", [String(calendar.startOfDay(for: oldest).timeIntervalSince1970)])
    }

    public func clear() throws {
        try withTrafficLock {
            do { try run("BEGIN IMMEDIATE; DELETE FROM snapshots; DELETE FROM backups; DELETE FROM traffic; COMMIT") }
            catch { try? run("ROLLBACK"); throw error }
        }
    }

    public func save(_ backup: Backup) throws {
        guard backup.before.restorable, backup.requested.restorable,
              backup.observed?.restorable != false, SafeField.identifier(backup.service) else { throw StorageError.invalidData }
        try query("""
            INSERT INTO backups(id,time,payload) VALUES(?,?,?)
            ON CONFLICT(id) DO UPDATE SET payload=excluded.payload
            """, [backup.id.uuidString, String(Date().timeIntervalSince1970), try json(backup)])
    }

    public func backups() throws -> [Backup] {
        var values: [Backup] = []
        try query("SELECT payload FROM backups ORDER BY rowid DESC") { stmt in
            values.append(try decoder.decode(Backup.self, from: Data(column(stmt, 0).utf8)))
        }
        return values
    }
}

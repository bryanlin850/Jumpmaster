import Foundation
import SQLite3

// This optional read-only adapter is isolated from the Accessibility driver.
// SQL is shared with the preview. The server never accepts SQL or a profile path.
struct TaskMonitor {
    private struct Database: Equatable {
        let file: URL
        let device: dev_t
        let inode: ino_t

        init?() {
            let root = home.appending(path: "Library/Application Support/com.openai.sky.dive/Tasks")
            var info = stat()
            guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            else { return nil }
            let profiles = items.filter { item in
                lstat(item.path, &info) != 0 || [S_IFDIR, S_IFLNK].contains(info.st_mode & S_IFMT)
            }
            guard profiles.count == 1, lstat(profiles[0].path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR else { return nil }
            file = profiles[0].appending(path: "primary.sqlite3")
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }

        func query<T>(_ name: String, _ read: (OpaquePointer) -> T?) -> T? {
            guard let url = Bundle.main.url(forResource: name, withExtension: "sql"),
                  let sql = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                  sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA busy_timeout=40; PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK
            else { return nil }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
            return read(statement)
        }
    }

    struct Observation {
        let id: Int64
        let state: String
        let reason: String?
        let newer: Bool
        var json: Object {
            var result: Object = ["id": id, "state": state, "source": "local_task_store"]
            result["reason"] = reason
            if newer { result["newer_task"] = true }
            return result
        }
    }

    private let db: Database
    private let last: Int64
    private let start: Double
    init?() {
        guard UserDefaults.standard.bool(forKey: "monitorTasks"),
              let source = Database(),
              let id: Int64 = source.query("checkpoint", { s in
                  guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) == SQLITE_INTEGER else { return nil }
                  return sqlite3_column_int64(s, 0)
              }), id >= 0 else { return nil }
        db = source
        last = id
        start = Date().timeIntervalSince1970 - 1
    }

    func track(_ instruction: String) -> () -> Observation? {
        let end = Date().timeIntervalSince1970 + 1
        var pinned: (Int64, String)?
        return {
            guard Database() == db else { return nil }
            return db.query("match") { s in
                guard sqlite3_bind_int64(s, 1, last) == SQLITE_OK, sqlite3_bind_double(s, 2, start) == SQLITE_OK,
                      sqlite3_bind_double(s, 3, end) == SQLITE_OK,
                      sqlite3_bind_text(s, 4, instruction, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                      sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) == SQLITE_INTEGER,
                      sqlite3_column_type(s, 1) == SQLITE_TEXT, let token = sqlite3_column_text(s, 1),
                      let phase = sqlite3_column_text(s, 2) else { return nil }
                let id = sqlite3_column_int64(s, 0)
                let submission = String(cString: token)
                guard !submission.isEmpty else { return nil }
                if let pinned, pinned != (id, submission) { return nil }
                let item = Observation(id: id, state: String(cString: phase),
                    reason: sqlite3_column_text(s, 3).map { String(cString: $0) }, newer: sqlite3_column_int(s, 4) != 0)
                guard sqlite3_step(s) == SQLITE_DONE else { return nil }
                pinned = (id, submission)
                return item
            }
        }
    }
}

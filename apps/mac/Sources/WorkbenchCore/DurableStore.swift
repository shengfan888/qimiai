import Foundation
import CSQLite

public enum QueueState: String, Codable, Sendable { case queued, leased, reconcile, complete, failed }
public enum ReplayPolicy: String, Codable, Sendable { case idempotent, requiresReconciliation }

public struct QueueItem: Codable, Sendable, Equatable {
    public let id: String
    public let accountID: String
    public let kind: String
    public let payload: Data
    public let idempotencyKey: String
    public let replayPolicy: ReplayPolicy
    public let state: QueueState
    public let attempts: Int
    public let leaseToken: String?
}

/// A single serial connection. Transactions are durable before an operation is
/// acknowledged to capture/sync. Payloads must never contain device credentials.
public final class DurableStore: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    public static let schemaVersion = 3
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        try FileDurability.makePrivateDirectory(url.deletingLastPathComponent())
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }; db = nil
            throw WorkbenchError.database(message)
        }
        do {
            try exec("PRAGMA journal_mode=WAL")
            try exec("PRAGMA synchronous=FULL")
            try exec("PRAGMA fullfsync=ON")
            try exec("PRAGMA checkpoint_fullfsync=ON")
            try exec("PRAGMA busy_timeout=5000")
            let version = try scalarInt("PRAGMA user_version")
            guard version <= Self.schemaVersion else { throw WorkbenchError.unavailable("Local schema is newer; rollback blocked") }
            if version == 0 {
                try transaction {
                    try exec("""
                    CREATE TABLE queue (
                      id TEXT PRIMARY KEY, account_id TEXT NOT NULL, kind TEXT NOT NULL,
                      payload BLOB NOT NULL, idempotency_key TEXT NOT NULL, replay_policy TEXT NOT NULL,
                      state TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
                      ready_at REAL NOT NULL, lease_token TEXT, lease_until REAL,
                      UNIQUE(account_id, idempotency_key));
                    CREATE INDEX queue_ready ON queue(account_id,state,ready_at);
                    CREATE TABLE documents (namespace TEXT NOT NULL, key TEXT NOT NULL,
                      value BLOB NOT NULL, PRIMARY KEY(namespace,key));
                    PRAGMA user_version=1;
                    """)
                }
            }
            if version < 2 {
                try transaction {
                    try exec("CREATE TABLE account_control(account_id TEXT PRIMARY KEY, active INTEGER NOT NULL, reason TEXT NOT NULL); PRAGMA user_version=2;")
                }
            }
            if version < 3 {
                // v3 adds Agent-owned recovery bookmarks and native enrollment
                // markers to documents. Rows and queues remain intact; the version
                // gate prevents older hosts from silently ignoring these semantics.
                try transaction { try exec("PRAGMA user_version=3") }
            }
            // Earlier clients exhausted idempotent transfer retries after 12 tries.
            // Reopening must recover those durable jobs without changing their key.
            try run("UPDATE queue SET state='queued',ready_at=0,lease_token=NULL,lease_until=NULL WHERE state='failed' AND replay_policy='idempotent' AND attempts>=12")
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { if let db { sqlite3_close(db) }; db = nil; throw error }
    }

    deinit { if let db { sqlite3_close(db) } }

    @discardableResult
    public func enqueue(accountID: String, kind: String, payload: Data, key: String,
                        replayPolicy: ReplayPolicy, now: Date = Date(), maximumPending: Int = 10_000) throws -> String {
        try Identifiers.requireUUID7(key)
        guard !accountID.isEmpty, !kind.isEmpty, payload.count <= 1_048_576 else { throw WorkbenchError.invalid("Queue input") }
        return try transaction {
            if let prior = try queryItem("SELECT * FROM queue WHERE account_id=? AND idempotency_key=?", [.text(accountID), .text(key)]) {
                guard prior.kind == kind, prior.payload == payload, prior.replayPolicy == replayPolicy else { throw WorkbenchError.conflict("Idempotency key reused with different operation") }
                return prior.id
            }
            let count = try scalarInt("SELECT count(*) FROM queue WHERE state NOT IN ('complete','failed')")
            guard count < maximumPending else { throw WorkbenchError.unavailable("Queue backpressure") }
            let id = Identifiers.uuid7()
            try run("INSERT INTO queue(id,account_id,kind,payload,idempotency_key,replay_policy,state,ready_at) VALUES(?,?,?,?,?,?,'queued',?)",
                    [.text(id), .text(accountID), .text(kind), .blob(payload), .text(key), .text(replayPolicy.rawValue), .real(now.timeIntervalSince1970)])
            return id
        }
    }

    public func lease(accountID: String, now: Date = Date(), duration: TimeInterval = 120) throws -> QueueItem? {
        guard duration > 0 else { throw WorkbenchError.invalid("Lease duration") }
        return try transaction {
            guard try accountIsActive(accountID) else { return nil }
            // An interrupted uncertain write is never silently sent again.
            try run("UPDATE queue SET state=CASE replay_policy WHEN 'idempotent' THEN 'queued' ELSE 'reconcile' END,lease_token=NULL,lease_until=NULL WHERE state='leased' AND lease_until<=?",
                    [.real(now.timeIntervalSince1970)])
            guard let item = try queryItem("SELECT * FROM queue WHERE account_id=? AND state='queued' AND ready_at<=? ORDER BY ready_at,id LIMIT 1", [.text(accountID), .real(now.timeIntervalSince1970)]) else { return nil }
            let token = Identifiers.uuid7()
            try run("UPDATE queue SET state='leased',attempts=attempts+1,lease_token=?,lease_until=? WHERE id=?",
                    [.text(token), .real(now.addingTimeInterval(duration).timeIntervalSince1970), .text(item.id)])
            return try queryItem("SELECT * FROM queue WHERE id=?", [.text(item.id)])
        }
    }

    public func finish(id: String, token: String) throws {
        try transition(id: id, token: token, state: .complete, ready: Date())
    }
    public func renew(id: String, token: String, until: Date) throws {
        try transaction {
            try run("UPDATE queue SET lease_until=? WHERE id=? AND state='leased' AND lease_token=?", [.real(until.timeIntervalSince1970), .text(id), .text(token)])
            guard sqlite3_changes(db) == 1 else { throw WorkbenchError.conflict("Cannot renew a stale lease") }
        }
    }
    public func requireReconciliation(id: String, token: String) throws { try transition(id: id, token: token, state: .reconcile, ready: Date()) }
    public func fail(id: String, token: String, outcomeKnownNotApplied: Bool, now: Date = Date()) throws {
        try transaction {
            guard let item = try queryItem("SELECT * FROM queue WHERE id=?", [.text(id)]) else { throw WorkbenchError.invalid("Unknown queue entry") }
            let mayRetry = item.replayPolicy == .idempotent || outcomeKnownNotApplied
            let state: QueueState = mayRetry ? .queued : .reconcile
            let delay = min(3600.0, pow(2, Double(min(item.attempts, 12))))
            try transition(id: id, token: token, state: state, ready: now.addingTimeInterval(delay))
        }
    }
    public func item(id: String) throws -> QueueItem? {
        lock.lock(); defer { lock.unlock() }
        return try queryItem("SELECT * FROM queue WHERE id=?", [.text(id)])
    }
    public func pendingCount(accountID: String) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        return try scalarInt("SELECT count(*) FROM queue WHERE account_id=? AND state NOT IN ('complete','failed')", [.text(accountID)])
    }
    /// Queue IDs contain the actual enqueue wall time. ready_at is a retry deadline
    /// and must never be reported as the age of pending work.
    public func oldestPendingAt(accountID: String) throws -> Date? {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare("SELECT min(id) FROM queue WHERE account_id=? AND state NOT IN ('complete','failed')", [.text(accountID)])
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw error() }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        let id = string(statement, 0); try Identifiers.requireUUID7(id)
        guard let milliseconds = UInt64(id.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { throw WorkbenchError.database("Queue ID timestamp") }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
    public func accountIsActive(_ accountID: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        return try scalarInt("SELECT count(*) FROM account_control WHERE account_id=? AND active=0", [.text(accountID)]) == 0
    }
    public func suspendAccount(_ accountID: String, reason: String) throws {
        try transaction { try run("INSERT INTO account_control VALUES(?,0,?) ON CONFLICT(account_id) DO UPDATE SET active=0,reason=excluded.reason", [.text(accountID), .text(reason)]) }
    }
    /// Requires a new explicitly authorized device session; queued bytes stay account-bound.
    public func reactivateAccount(_ accountID: String) throws {
        try transaction { try run("DELETE FROM account_control WHERE account_id=?", [.text(accountID)]) }
    }
    public func removeDocument(namespace: String, key: String) throws {
        try transaction { try run("DELETE FROM documents WHERE namespace=? AND key=?", [.text(namespace), .text(key)]) }
    }
    public func checkpoint() throws {
        lock.lock(); defer { lock.unlock() }
        guard transactionDepth == 0 else { throw WorkbenchError.conflict("Checkpoint inside transaction") }
        guard sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_FULL, nil, nil) == SQLITE_OK else { throw error() }
    }
    public func put<T: Encodable>(_ value: T, namespace: String, key: String) throws {
        let data = try JSONEncoder().encode(value)
        try transaction { try run("INSERT INTO documents(namespace,key,value) VALUES(?,?,?) ON CONFLICT(namespace,key) DO UPDATE SET value=excluded.value", [.text(namespace), .text(key), .blob(data)]) }
    }
    public func get<T: Decodable>(_ type: T.Type, namespace: String, key: String) throws -> T? {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare("SELECT value FROM documents WHERE namespace=? AND key=?", [.text(namespace), .text(key)])
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw error() }
        return try JSONDecoder().decode(type, from: blob(statement, 0))
    }
    public func all<T: Decodable>(_ type: T.Type, namespace: String) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare("SELECT value FROM documents WHERE namespace=? ORDER BY key", [.text(namespace)])
        defer { sqlite3_finalize(statement) }
        var values: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return values }
            guard result == SQLITE_ROW else { throw error() }
            values.append(try JSONDecoder().decode(type, from: blob(statement, 0)))
        }
    }
    func documentNamespaces(prefix: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare("SELECT DISTINCT namespace FROM documents WHERE instr(namespace,?)=1 ORDER BY namespace", [.text(prefix)])
        defer { sqlite3_finalize(statement) }
        var result: [String] = []
        while true {
            let state = sqlite3_step(statement)
            if state == SQLITE_DONE { return result }
            guard state == SQLITE_ROW else { throw error() }
            result.append(string(statement, 0))
        }
    }
    private func transition(id: String, token: String, state: QueueState, ready: Date) throws {
        try transaction {
            try run("UPDATE queue SET state=?,ready_at=?,lease_token=NULL,lease_until=NULL WHERE id=? AND state='leased' AND lease_token=?",
                    [.text(state.rawValue), .real(ready.timeIntervalSince1970), .text(id), .text(token)])
            guard sqlite3_changes(db) == 1 else { throw WorkbenchError.conflict("Stale lease") }
        }
    }
    private var transactionDepth = 0
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if transactionDepth > 0 { return try body() }
        try exec("BEGIN IMMEDIATE")
        transactionDepth += 1; defer { transactionDepth -= 1 }
        do { let value = try body(); try exec("COMMIT"); return value }
        catch { try? exec("ROLLBACK"); throw error }
    }
    private enum Value { case text(String), blob(Data), real(Double) }
    private func prepare(_ sql: String, _ values: [Value] = []) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let text): result = sqlite3_bind_text(statement, position, text, -1, transient)
            case .blob(let data): result = data.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), transient) }
            case .real(let real): result = sqlite3_bind_double(statement, position, real)
            }
            guard result == SQLITE_OK else { sqlite3_finalize(statement); throw error() }
        }
        return statement
    }
    private func run(_ sql: String, _ values: [Value] = []) throws {
        let statement = try prepare(sql, values); defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw error() }
    }
    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }
    private func scalarInt(_ sql: String, _ values: [Value] = []) throws -> Int {
        let statement = try prepare(sql, values); defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw error() }
        return Int(sqlite3_column_int64(statement, 0))
    }
    private func queryItem(_ sql: String, _ values: [Value]) throws -> QueueItem? {
        let statement = try prepare(sql, values); defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw error() }
        guard let policy = ReplayPolicy(rawValue: string(statement, 5)), let state = QueueState(rawValue: string(statement, 6)) else { throw WorkbenchError.database("Invalid queue state") }
        return QueueItem(id: string(statement, 0), accountID: string(statement, 1), kind: string(statement, 2), payload: blob(statement, 3), idempotencyKey: string(statement, 4), replayPolicy: policy, state: state, attempts: Int(sqlite3_column_int(statement, 7)), leaseToken: sqlite3_column_type(statement, 9) == SQLITE_NULL ? nil : string(statement, 9))
    }
    private func string(_ statement: OpaquePointer, _ index: Int32) -> String { String(cString: sqlite3_column_text(statement, index)) }
    private func blob(_ statement: OpaquePointer, _ index: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(statement, index))
        return count == 0 ? Data() : Data(bytes: sqlite3_column_blob(statement, index)!, count: count)
    }
    private func error() -> WorkbenchError { .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "Closed database") }
}

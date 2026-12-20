import SQLite3
import XCTest
@testable import BadgeBar

final class NotificationDatabaseTests: XCTestCase {
    private var url: URL!
    private var db: OpaquePointer?

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("db")
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        run("PRAGMA journal_mode = WAL")
        // The first read creates the -wal and -shm files, which macOS leaves behind too.
        run("SELECT * FROM sqlite_master")
    }

    override func tearDownWithError() throws {
        sqlite3_close(db)
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func run(_ sql: String) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    /// What macOS 27 left behind after a reset: one 4 KB page, with no tables.
    func testDatabaseWithNoTablesIsNoticed() throws {
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        XCTAssertEqual(size, 4096)
        XCTAssertTrue(NotificationDatabase.hasNoTables(at: url))
    }

    func testDatabaseWithNoNotificationsYetIsFine() {
        run("CREATE TABLE record (rec_id INTEGER PRIMARY KEY)")
        XCTAssertFalse(NotificationDatabase.hasNoTables(at: url))
    }

    func testLockedDatabaseIsNotMistakenForALostOne() {
        run("PRAGMA locking_mode = EXCLUSIVE")
        run("BEGIN EXCLUSIVE")
        run("CREATE TABLE other (id INTEGER)")
        XCTAssertFalse(NotificationDatabase.hasNoTables(at: url))
        run("ROLLBACK")
    }
}

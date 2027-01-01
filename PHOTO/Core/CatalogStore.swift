import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum CatalogError: Error, CustomStringConvertible {
    case message(String)
    public var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}

private final class CatalogDatabaseHandle: @unchecked Sendable {
    var pointer: OpaquePointer?
}

/// Actor-isolated SQLite catalog. The catalog file is an index only: originals
/// and sidecars on external volumes remain authoritative and are never moved
/// or rewritten by ordinary catalog operations.
public actor CatalogStore {
    /// Resolves a user-chosen catalog location (a `.photo` package directory
    /// or a catalog file) to the SQLite database URL inside it.
    public static func databaseURL(forCatalogLocation location: URL) -> URL {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory)
        if exists, isDirectory.boolValue {
            return location.appendingPathComponent("catalog.sqlite3")
        }
        return location
    }

    public let url: URL
    private let dbHandle = CatalogDatabaseHandle()

    private static let schemaSQL = """
    PRAGMA journal_mode=WAL;
    PRAGMA foreign_keys=ON;
    PRAGMA synchronous=FULL;
    PRAGMA busy_timeout=5000;
    PRAGMA user_version=2;

    CREATE TABLE IF NOT EXISTS volumes (
        id                  TEXT PRIMARY KEY,
        volume_uuid         TEXT,
        volume_name         TEXT NOT NULL,
        root_path           TEXT,
        filesystem_type     TEXT,
        total_bytes         INTEGER,
        free_bytes_seen     INTEGER,
        first_seen_at       TEXT NOT NULL,
        last_seen_at        TEXT,
        is_online           INTEGER NOT NULL DEFAULT 0,
        user_label          TEXT
    );
    CREATE UNIQUE INDEX IF NOT EXISTS volumes_uuid_uq ON volumes(volume_uuid) WHERE volume_uuid IS NOT NULL;
    CREATE INDEX IF NOT EXISTS volumes_root_idx ON volumes(root_path) WHERE root_path IS NOT NULL;

    CREATE TABLE IF NOT EXISTS folders (
        id                  TEXT PRIMARY KEY,
        volume_id           TEXT NOT NULL REFERENCES volumes(id) ON DELETE CASCADE,
        relative_path       TEXT NOT NULL,
        last_seen_at        TEXT,
        UNIQUE(volume_id, relative_path)
    );

    CREATE TABLE IF NOT EXISTS camera_bodies (
        id                  TEXT PRIMARY KEY,
        make                TEXT NOT NULL,
        model               TEXT NOT NULL,
        nickname            TEXT,
        role                TEXT,
        notes               TEXT,
        UNIQUE(make, model, nickname)
    );

    CREATE TABLE IF NOT EXISTS assets (
        id                  TEXT PRIMARY KEY,
        volume_id           TEXT NOT NULL REFERENCES volumes(id),
        folder_id           TEXT NOT NULL REFERENCES folders(id),
        relative_path       TEXT NOT NULL,
        filename            TEXT NOT NULL,
        extension           TEXT NOT NULL,
        kind                TEXT NOT NULL CHECK(kind IN ('jpeg','raw','tiff','heic','dng','other')),
        file_size           INTEGER NOT NULL,
        mtime_ns            INTEGER NOT NULL,
        capture_time        TEXT,
        camera_body_id      TEXT REFERENCES camera_bodies(id),
        camera_make         TEXT,
        camera_model        TEXT,
        rating              INTEGER CHECK(rating IS NULL OR rating BETWEEN 0 AND 5),
        colour_label_id     INTEGER CHECK(colour_label_id IS NULL OR colour_label_id BETWEEN 1 AND 6),
        external_label_raw  TEXT,
        flag                TEXT CHECK(flag IS NULL OR flag IN ('pick','reject')),
        fingerprint_fast    TEXT,
        fingerprint_sha256  TEXT,
        ingest_job_id       TEXT,
        first_indexed_at    TEXT NOT NULL,
        last_seen_at        TEXT,
        UNIQUE(volume_id, relative_path)
    );
    CREATE INDEX IF NOT EXISTS assets_capture_idx ON assets(capture_time);
    CREATE INDEX IF NOT EXISTS assets_body_idx ON assets(camera_body_id);
    CREATE INDEX IF NOT EXISTS assets_rating_label_idx ON assets(rating, colour_label_id, flag);
    CREATE INDEX IF NOT EXISTS assets_sha_idx ON assets(fingerprint_sha256) WHERE fingerprint_sha256 IS NOT NULL;

    CREATE TABLE IF NOT EXISTS metadata_cache (
        asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        caption             TEXT,
        headline            TEXT,
        creator             TEXT,
        copyright           TEXT,
        description         TEXT,
        gps_lat             REAL,
        gps_lon             REAL,
        source_xmp_hash     TEXT,
        -- PHOTO 1.3 (schema v2): full PhotoMetadata JSON carrying the
        -- IPTC Core/Extension fields that have no dedicated columns.
        -- File + sidecar remain authoritative; this is the cache.
        extended_json       TEXT,
        read_at             TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS asset_keywords (
        asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
        keyword             TEXT NOT NULL,
        hierarchical        TEXT NOT NULL DEFAULT '',
        PRIMARY KEY(asset_id, keyword, hierarchical)
    );
    CREATE INDEX IF NOT EXISTS keywords_kw_idx ON asset_keywords(keyword);

    CREATE TABLE IF NOT EXISTS adjustments (
        asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        version             INTEGER NOT NULL DEFAULT 1,
        engine              TEXT NOT NULL,
        settings_json       TEXT NOT NULL,
        updated_at          TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS sidecars (
        asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        relative_path       TEXT NOT NULL,
        sha256              TEXT,
        last_written_at     TEXT,
        last_verified_at    TEXT,
        backup_ref          TEXT
    );

    CREATE TABLE IF NOT EXISTS cache_files (
        asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
        cache_kind          TEXT NOT NULL CHECK(cache_kind IN ('thumb256','thumb512','preview1600','preview2560')),
        relative_path       TEXT NOT NULL,
        byte_size           INTEGER,
        width               INTEGER,
        height              INTEGER,
        source_fingerprint  TEXT,
        generated_at        TEXT NOT NULL,
        PRIMARY KEY(asset_id, cache_kind)
    );

    CREATE TABLE IF NOT EXISTS ingest_jobs (
        id                  TEXT PRIMARY KEY,
        kind                TEXT NOT NULL,
        source_volume_id    TEXT REFERENCES volumes(id),
        started_at          TEXT NOT NULL,
        finished_at         TEXT,
        files_seen          INTEGER DEFAULT 0,
        files_copied        INTEGER DEFAULT 0,
        files_verified      INTEGER DEFAULT 0,
        errors_json         TEXT
    );

    CREATE TABLE IF NOT EXISTS relink_candidates (
        id                  TEXT PRIMARY KEY,
        asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
        candidate_volume_id TEXT REFERENCES volumes(id),
        candidate_path      TEXT NOT NULL,
        score               INTEGER NOT NULL,
        score_json          TEXT NOT NULL,
        status              TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','confirmed','rejected')),
        created_at          TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS relink_pending_idx ON relink_candidates(status, asset_id);

    CREATE TABLE IF NOT EXISTS resource_packs (
        id                  TEXT PRIMARY KEY,
        kind                TEXT NOT NULL,
        subject             TEXT NOT NULL,
        source_url          TEXT,
        licence_ref         TEXT NOT NULL,
        byte_size           INTEGER,
        sha256              TEXT,
        install_path        TEXT,
        status              TEXT NOT NULL CHECK(status IN ('available','installed','invalid','removed')),
        installed_at        TEXT
    );

    CREATE TABLE IF NOT EXISTS export_presets (
        id                  TEXT PRIMARY KEY,
        name                TEXT NOT NULL,
        format              TEXT NOT NULL DEFAULT 'jpeg',
        max_bytes           INTEGER,
        quality_floor       REAL NOT NULL DEFAULT 0.70,
        max_dimension       INTEGER,
        strip_unshared      INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS pending_metadata_writes (
        asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
        metadata_json       TEXT NOT NULL,
        queued_at           TEXT NOT NULL
    );

    CREATE VIRTUAL TABLE IF NOT EXISTS assets_fts USING fts5(
        filename, caption, headline, creator, content='', tokenize='unicode61 remove_diacritics 2'
    );
    """

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown SQLite open error"
            if let handle { sqlite3_close(handle) }
            throw CatalogError.message("Could not open catalog at \(url.path): \(message)")
        }
        dbHandle.pointer = handle
        sqlite3_busy_timeout(handle, 5000)
        try exec("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")
        let version = try queryInt("PRAGMA user_version")
        if version == 0 {
            try exec(Self.schemaSQL)
        } else if version == 1 {
            // v1 → v2 (PHOTO 1.3, P3): one additive column; all v1 data
            // stays valid and new IPTC fields simply start empty.
            try exec("ALTER TABLE metadata_cache ADD COLUMN extended_json TEXT; PRAGMA user_version=2;")
        } else if version != 2 {
            throw CatalogError.message("Unsupported catalog schema version \(version)")
        }
        try seedExportPresetsIfNeeded()
    }

    public func close() {
        if let db = dbHandle.pointer {
            sqlite3_close(db)
            dbHandle.pointer = nil
        }
    }

    // MARK: - Low-level SQLite helpers

    private nonisolated func lastError() -> String {
        guard let db = dbHandle.pointer else { return "catalog is closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private nonisolated func exec(_ sql: String) throws {
        guard let db = dbHandle.pointer else { throw CatalogError.message("catalog is closed") }
        var error: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &error)
        if code != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? lastError()
            if let error { sqlite3_free(error) }
            throw CatalogError.message("SQLite exec failed (\(code)): \(message) — SQL: \(sql.prefix(300))")
        }
    }

    private nonisolated func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db = dbHandle.pointer else { throw CatalogError.message("catalog is closed") }
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard code == SQLITE_OK, let stmt else {
            throw CatalogError.message("SQLite prepare failed (\(code)): \(lastError()) — SQL: \(sql.prefix(300))")
        }
        return stmt
    }

    private nonisolated func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private nonisolated func bindInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64?) {
        if let value {
            sqlite3_bind_int64(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private nonisolated func bindDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private nonisolated func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: pointer)
    }

    private nonisolated func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return sqlite3_column_int64(stmt, index)
    }

    private nonisolated func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return sqlite3_column_double(stmt, index)
    }

    private nonisolated func queryInt(_ sql: String) throws -> Int64 {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int64(stmt, 0)
    }

    private nonisolated func stepDone(_ stmt: OpaquePointer) throws {
        let code = sqlite3_step(stmt)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw CatalogError.message("SQLite step failed (\(code)): \(lastError())")
        }
    }

    // MARK: - Integrity / backup

    public func integrityCheck() throws -> String {
        let stmt = try prepare("PRAGMA integrity_check")
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return columnText(stmt, 0) ?? "unknown"
        }
        return "no result"
    }

    public func backupCatalog() throws -> URL {
        try exec("PRAGMA wal_checkpoint(TRUNCATE)")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let destination = backupDirectory.appendingPathComponent("catalog-\(formatter.string(from: Date())).sqlite3")
        if FileManager.default.fileExists(atPath: destination.path) {
            throw CatalogError.message("Backup already exists at \(destination.path)")
        }
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }

    // MARK: - Volumes and folders

    public func registerVolume(_ candidate: VolumeCandidate) throws -> String {
        let now = ISO8601Clock.nowString()
        func stampMarker() {
            guard let uuid = candidate.volumeUUID else { return }
            VolumeIdentity.writeMarkerIfAbsent(uuid: uuid, at: URL(fileURLWithPath: candidate.rootPath))
        }
        if let uuid = candidate.volumeUUID {
            if let existing = try volumeID(condition: "volume_uuid = ?", bind: uuid) {
                try updateVolume(id: existing, candidate: candidate, now: now)
                stampMarker()
                return existing
            }
        }
        if let existing = try volumeID(condition: "root_path = ?", bind: candidate.rootPath) {
            try updateVolume(id: existing, candidate: candidate, now: now)
            stampMarker()
            return existing
        }

        let id = UUID().uuidString
        let stmt = try prepare("""
        INSERT INTO volumes(id, volume_uuid, volume_name, root_path, filesystem_type, total_bytes,
                            free_bytes_seen, first_seen_at, last_seen_at, is_online, user_label)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, NULL)
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, candidate.volumeUUID)
        bindText(stmt, 3, candidate.name)
        bindText(stmt, 4, candidate.rootPath)
        bindText(stmt, 5, candidate.filesystemType)
        bindInt(stmt, 6, candidate.totalBytes)
        bindInt(stmt, 7, candidate.freeBytes)
        bindText(stmt, 8, now)
        bindText(stmt, 9, now)
        try stepDone(stmt)
        stampMarker()
        return id
    }

    private func volumeID(condition: String, bind value: String) throws -> String? {
        let stmt = try prepare("SELECT id FROM volumes WHERE \(condition) LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, value)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    private func updateVolume(id: String, candidate: VolumeCandidate, now: String) throws {
        let stmt = try prepare("""
        UPDATE volumes SET volume_uuid = COALESCE(?, volume_uuid), volume_name = ?, root_path = ?,
               filesystem_type = COALESCE(?, filesystem_type), total_bytes = COALESCE(?, total_bytes),
               free_bytes_seen = COALESCE(?, free_bytes_seen), last_seen_at = ?, is_online = 1
        WHERE id = ?
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, candidate.volumeUUID)
        bindText(stmt, 2, candidate.name)
        bindText(stmt, 3, candidate.rootPath)
        bindText(stmt, 4, candidate.filesystemType)
        bindInt(stmt, 5, candidate.totalBytes)
        bindInt(stmt, 6, candidate.freeBytes)
        bindText(stmt, 7, now)
        bindText(stmt, 8, id)
        try stepDone(stmt)
    }

    public struct VolumeRefreshReport: Sendable, Equatable {
        public var recognized: Int = 0
        public var moved: Int = 0
        public var renamed: Int = 0
        public var offline: Int = 0
        public init() {}
    }

    /// Reconciles stored volumes with currently mounted candidates.
    /// Recognition order per candidate: filesystem UUID, then marker UUID
    /// (from `.photo-volume.json` at the candidate root), then — only when
    /// neither side conflicts — identical root path. Matched volumes are
    /// marked online with name/root refreshed (moves and renames are
    /// reported, never silent); previously-online volumes with no
    /// candidate are marked offline. The catalog stays fully usable for
    /// offline volumes; no checksums are computed here.
    @discardableResult
    public func refreshVolumesFromMounted(_ candidates: [VolumeCandidate]) throws -> VolumeRefreshReport {
        var report = VolumeRefreshReport()
        let stored = try volumes()
        var matchedIDs = Set<String>()
        let now = ISO8601Clock.nowString()

        for candidate in candidates {
            let markerUUID = VolumeIdentity.markerUUID(at: URL(fileURLWithPath: candidate.rootPath))
            var match: VolumeRecord?
            if let uuid = candidate.volumeUUID {
                match = stored.first { $0.volumeUUID == uuid }
            }
            if match == nil, let markerUUID {
                match = stored.first { $0.volumeUUID == markerUUID }
            }
            if match == nil {
                match = stored.first {
                    $0.rootPath == candidate.rootPath
                        && ($0.volumeUUID == nil || candidate.volumeUUID == nil || $0.volumeUUID == candidate.volumeUUID)
                }
            }
            guard let existing = match, !matchedIDs.contains(existing.id) else { continue }
            matchedIDs.insert(existing.id)
            try updateVolume(id: existing.id, candidate: candidate, now: now)
            if let uuid = candidate.volumeUUID {
                VolumeIdentity.writeMarkerIfAbsent(uuid: uuid, at: URL(fileURLWithPath: candidate.rootPath))
            }
            report.recognized += 1
            if existing.rootPath != candidate.rootPath { report.moved += 1 }
            if existing.name != candidate.name { report.renamed += 1 }
        }

        for volume in stored where !matchedIDs.contains(volume.id) && volume.isOnlineCached {
            let stmt = try prepare("UPDATE volumes SET is_online = 0 WHERE id = ?")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, volume.id)
            try stepDone(stmt)
            report.offline += 1
        }
        return report
    }

    public func volumes() throws -> [VolumeRecord] {
        let stmt = try prepare("""
        SELECT id, volume_uuid, volume_name, root_path, filesystem_type, total_bytes, free_bytes_seen,
               first_seen_at, last_seen_at, is_online, user_label
        FROM volumes ORDER BY volume_name, root_path
        """)
        defer { sqlite3_finalize(stmt) }
        var result: [VolumeRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(VolumeRecord(
                id: columnText(stmt, 0) ?? "",
                volumeUUID: columnText(stmt, 1),
                name: columnText(stmt, 2) ?? "",
                rootPath: columnText(stmt, 3),
                filesystemType: columnText(stmt, 4),
                totalBytes: columnInt(stmt, 5),
                freeBytes: columnInt(stmt, 6),
                firstSeenAt: columnText(stmt, 7) ?? "",
                lastSeenAt: columnText(stmt, 8),
                isOnlineCached: columnInt(stmt, 9) == 1,
                userLabel: columnText(stmt, 10)
            ))
        }
        return result
    }

    public func setVolumeOnline(_ volumeID: String, online: Bool) throws {
        let stmt = try prepare("UPDATE volumes SET is_online = ?, last_seen_at = ? WHERE id = ?")
        defer { sqlite3_finalize(stmt) }
        bindInt(stmt, 1, online ? 1 : 0)
        bindText(stmt, 2, online ? ISO8601Clock.nowString() : nil)
        bindText(stmt, 3, volumeID)
        try stepDone(stmt)
    }

    public func folderID(volumeID: String, relativePath: String) throws -> String {
        let select = try prepare("SELECT id FROM folders WHERE volume_id = ? AND relative_path = ? LIMIT 1")
        bindText(select, 1, volumeID)
        bindText(select, 2, relativePath)
        if sqlite3_step(select) == SQLITE_ROW {
            let id = columnText(select, 0) ?? UUID().uuidString
            sqlite3_finalize(select)
            return id
        }
        sqlite3_finalize(select)

        let id = UUID().uuidString
        let stmt = try prepare("INSERT INTO folders(id, volume_id, relative_path, last_seen_at) VALUES (?, ?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, volumeID)
        bindText(stmt, 3, relativePath)
        bindText(stmt, 4, ISO8601Clock.nowString())
        try stepDone(stmt)
        return id
    }

    // MARK: - Assets

    private func assetRow(_ stmt: OpaquePointer) -> AssetRecord {
        AssetRecord(
            id: columnText(stmt, 0) ?? "",
            volumeID: columnText(stmt, 1) ?? "",
            folderID: columnText(stmt, 2) ?? "",
            relativePath: columnText(stmt, 3) ?? "",
            filename: columnText(stmt, 4) ?? "",
            fileExtension: columnText(stmt, 5) ?? "",
            kind: AssetKind(rawValue: columnText(stmt, 6) ?? "other") ?? .other,
            fileSize: columnInt(stmt, 7) ?? 0,
            mtimeNS: columnInt(stmt, 8) ?? 0,
            captureTime: columnText(stmt, 9),
            cameraBodyID: columnText(stmt, 10),
            cameraMake: columnText(stmt, 11),
            cameraModel: columnText(stmt, 12),
            rating: columnInt(stmt, 13).map(Int.init),
            colourLabelID: columnInt(stmt, 14).map(Int.init),
            externalLabelRaw: columnText(stmt, 15),
            flag: columnText(stmt, 16).flatMap(ImageFlag.init(rawValue:)),
            fingerprintFast: columnText(stmt, 17),
            fingerprintSHA256: columnText(stmt, 18),
            ingestJobID: columnText(stmt, 19),
            firstIndexedAt: columnText(stmt, 20) ?? "",
            lastSeenAt: columnText(stmt, 21)
        )
    }

    private var assetSelectSQL: String {
        """
        SELECT id, volume_id, folder_id, relative_path, filename, extension, kind, file_size, mtime_ns,
               capture_time, camera_body_id, camera_make, camera_model, rating, colour_label_id,
               external_label_raw, flag, fingerprint_fast, fingerprint_sha256, ingest_job_id,
               first_indexed_at, last_seen_at
        FROM assets
        """
    }

    public func assets() throws -> [AssetRecord] {
        let stmt = try prepare(assetSelectSQL + " ORDER BY capture_time IS NULL, capture_time, filename")
        defer { sqlite3_finalize(stmt) }
        var result: [AssetRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW { result.append(assetRow(stmt)) }
        return result
    }

    public func asset(id: String) throws -> AssetRecord? {
        let stmt = try prepare(assetSelectSQL + " WHERE id = ? LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return assetRow(stmt)
    }

    public func assets(volumeID: String) throws -> [AssetRecord] {
        let stmt = try prepare(assetSelectSQL + " WHERE volume_id = ? ORDER BY capture_time IS NULL, capture_time, filename")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, volumeID)
        var result: [AssetRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW { result.append(assetRow(stmt)) }
        return result
    }

    @discardableResult
    public func upsertAsset(_ asset: AssetRecord) throws -> AssetRecord {
        let now = ISO8601Clock.nowString()
        if let existing = try existingAsset(volumeID: asset.volumeID, relativePath: asset.relativePath) {
            var updated = existing
            updated.folderID = asset.folderID
            updated.filename = asset.filename
            updated.fileExtension = asset.fileExtension
            updated.kind = asset.kind
            updated.fileSize = asset.fileSize
            updated.mtimeNS = asset.mtimeNS
            updated.captureTime = asset.captureTime ?? existing.captureTime
            updated.cameraBodyID = asset.cameraBodyID ?? existing.cameraBodyID
            updated.cameraMake = asset.cameraMake ?? existing.cameraMake
            updated.cameraModel = asset.cameraModel ?? existing.cameraModel
            updated.fingerprintFast = asset.fingerprintFast ?? existing.fingerprintFast
            updated.fingerprintSHA256 = asset.fingerprintSHA256 ?? existing.fingerprintSHA256
            updated.ingestJobID = asset.ingestJobID ?? existing.ingestJobID
            updated.lastSeenAt = now

            let stmt = try prepare("""
            UPDATE assets SET folder_id=?, filename=?, extension=?, kind=?, file_size=?, mtime_ns=?,
                   capture_time=?, camera_body_id=?, camera_make=?, camera_model=?,
                   fingerprint_fast=?, fingerprint_sha256=?, ingest_job_id=?, last_seen_at=?
            WHERE id=?
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, updated.folderID)
            bindText(stmt, 2, updated.filename)
            bindText(stmt, 3, updated.fileExtension)
            bindText(stmt, 4, updated.kind.rawValue)
            bindInt(stmt, 5, updated.fileSize)
            bindInt(stmt, 6, updated.mtimeNS)
            bindText(stmt, 7, updated.captureTime)
            bindText(stmt, 8, updated.cameraBodyID)
            bindText(stmt, 9, updated.cameraMake)
            bindText(stmt, 10, updated.cameraModel)
            bindText(stmt, 11, updated.fingerprintFast)
            bindText(stmt, 12, updated.fingerprintSHA256)
            bindText(stmt, 13, updated.ingestJobID)
            bindText(stmt, 14, now)
            bindText(stmt, 15, updated.id)
            try stepDone(stmt)
            return updated
        }

        var inserted = asset
        inserted.firstIndexedAt = asset.firstIndexedAt.isEmpty ? now : asset.firstIndexedAt
        inserted.lastSeenAt = now
        let stmt = try prepare("""
        INSERT INTO assets(id, volume_id, folder_id, relative_path, filename, extension, kind, file_size, mtime_ns,
                           capture_time, camera_body_id, camera_make, camera_model, rating, colour_label_id,
                           external_label_raw, flag, fingerprint_fast, fingerprint_sha256, ingest_job_id,
                           first_indexed_at, last_seen_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, inserted.id)
        bindText(stmt, 2, inserted.volumeID)
        bindText(stmt, 3, inserted.folderID)
        bindText(stmt, 4, inserted.relativePath)
        bindText(stmt, 5, inserted.filename)
        bindText(stmt, 6, inserted.fileExtension)
        bindText(stmt, 7, inserted.kind.rawValue)
        bindInt(stmt, 8, inserted.fileSize)
        bindInt(stmt, 9, inserted.mtimeNS)
        bindText(stmt, 10, inserted.captureTime)
        bindText(stmt, 11, inserted.cameraBodyID)
        bindText(stmt, 12, inserted.cameraMake)
        bindText(stmt, 13, inserted.cameraModel)
        bindInt(stmt, 14, inserted.rating.map(Int64.init))
        bindInt(stmt, 15, inserted.colourLabelID.map(Int64.init))
        bindText(stmt, 16, inserted.externalLabelRaw)
        bindText(stmt, 17, inserted.flag?.rawValue)
        bindText(stmt, 18, inserted.fingerprintFast)
        bindText(stmt, 19, inserted.fingerprintSHA256)
        bindText(stmt, 20, inserted.ingestJobID)
        bindText(stmt, 21, inserted.firstIndexedAt)
        bindText(stmt, 22, inserted.lastSeenAt)
        try stepDone(stmt)
        return inserted
    }

    private func existingAsset(volumeID: String, relativePath: String) throws -> AssetRecord? {
        let stmt = try prepare(assetSelectSQL + " WHERE volume_id = ? AND relative_path = ? LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, volumeID)
        bindText(stmt, 2, relativePath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return assetRow(stmt)
    }

    public func updateAssetUserFields(id: String, rating: Int?, flag: ImageFlag?, colourLabel: ColourLabel?, externalLabelRaw: String?) throws {
        let stmt = try prepare("UPDATE assets SET rating=?, flag=?, colour_label_id=?, external_label_raw=? WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindInt(stmt, 1, rating.map(Int64.init))
        bindText(stmt, 2, flag?.rawValue)
        bindInt(stmt, 3, colourLabel.map { Int64($0.rawValue) })
        bindText(stmt, 4, externalLabelRaw)
        bindText(stmt, 5, id)
        try stepDone(stmt)
    }

    public func setAssetSHA256(id: String, sha256: String) throws {
        let stmt = try prepare("UPDATE assets SET fingerprint_sha256=? WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sha256)
        bindText(stmt, 2, id)
        try stepDone(stmt)
    }

    public func relinkAsset(id: String, volumeID: String, folderID: String, relativePath: String) throws {
        let stmt = try prepare("UPDATE assets SET volume_id=?, folder_id=?, relative_path=?, last_seen_at=? WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, volumeID)
        bindText(stmt, 2, folderID)
        bindText(stmt, 3, relativePath)
        bindText(stmt, 4, ISO8601Clock.nowString())
        bindText(stmt, 5, id)
        try stepDone(stmt)
    }

    public func deleteAsset(id: String) throws {
        let stmt = try prepare("DELETE FROM assets WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        try stepDone(stmt)
    }

    // MARK: - Metadata cache / keywords / pending writes

    public func replaceMetadata(assetID: String, metadata: PhotoMetadata, sourceHash: String?) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            let stmt = try prepare("""
            INSERT INTO metadata_cache(asset_id, caption, headline, creator, copyright, description, gps_lat, gps_lon, source_xmp_hash, extended_json, read_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(asset_id) DO UPDATE SET caption=excluded.caption, headline=excluded.headline,
                creator=excluded.creator, copyright=excluded.copyright, description=excluded.description,
                gps_lat=excluded.gps_lat, gps_lon=excluded.gps_lon, source_xmp_hash=excluded.source_xmp_hash,
                extended_json=excluded.extended_json, read_at=excluded.read_at
            """)
            bindText(stmt, 1, assetID)
            bindText(stmt, 2, metadata.caption)
            bindText(stmt, 3, metadata.headline)
            bindText(stmt, 4, metadata.creator)
            bindText(stmt, 5, metadata.copyright)
            bindText(stmt, 6, metadata.caption)
            bindDouble(stmt, 7, metadata.gpsLatitude)
            bindDouble(stmt, 8, metadata.gpsLongitude)
            bindText(stmt, 9, sourceHash)
            let extendedJSON = (try? JSONEncoder().encode(metadata)).flatMap { String(data: $0, encoding: .utf8) }
            bindText(stmt, 10, extendedJSON)
            bindText(stmt, 11, ISO8601Clock.nowString())
            try stepDone(stmt)
            sqlite3_finalize(stmt)

            let delete = try prepare("DELETE FROM asset_keywords WHERE asset_id=?")
            bindText(delete, 1, assetID)
            try stepDone(delete)
            sqlite3_finalize(delete)

            var seen: Set<String> = []
            func insertKeyword(_ keyword: String, hierarchical: String) throws {
                let key = "\(keyword)\u{1f}\(hierarchical)"
                guard seen.insert(key).inserted else { return }
                let stmt = try prepare("INSERT OR IGNORE INTO asset_keywords(asset_id, keyword, hierarchical) VALUES (?, ?, ?)")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, assetID)
                bindText(stmt, 2, keyword)
                bindText(stmt, 3, hierarchical)
                try stepDone(stmt)
            }

            for keyword in metadata.keywords {
                let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let matchingPath = metadata.hierarchicalKeywords.first { path in
                    path.split(separator: "|").last.map(String.init) == trimmed
                } ?? ""
                try insertKeyword(trimmed, hierarchical: matchingPath)
            }
            for path in metadata.hierarchicalKeywords {
                let components = path.split(separator: "|").map(String.init)
                if let last = components.last {
                    try insertKeyword(last, hierarchical: path)
                }
            }

            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    public func metadata(assetID: String) throws -> PhotoMetadata? {
        let stmt = try prepare("SELECT caption, headline, creator, copyright, gps_lat, gps_lon, extended_json FROM metadata_cache WHERE asset_id=?")
        bindText(stmt, 1, assetID)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            sqlite3_finalize(stmt)
            return nil
        }
        var metadata = PhotoMetadata(
            caption: columnText(stmt, 0),
            headline: columnText(stmt, 1),
            creator: columnText(stmt, 2),
            copyright: columnText(stmt, 3),
            gpsLatitude: columnDouble(stmt, 4),
            gpsLongitude: columnDouble(stmt, 5)
        )
        let extendedJSON = columnText(stmt, 6)
        sqlite3_finalize(stmt)

        let kwStmt = try prepare("SELECT keyword, hierarchical FROM asset_keywords WHERE asset_id=? ORDER BY rowid")
        defer { sqlite3_finalize(kwStmt) }
        bindText(kwStmt, 1, assetID)
        var keywords: [String] = []
        var hierarchical: [String] = []
        while sqlite3_step(kwStmt) == SQLITE_ROW {
            if let keyword = columnText(kwStmt, 0), !keywords.contains(keyword) {
                keywords.append(keyword)
            }
            if let path = columnText(kwStmt, 1), !path.isEmpty, !hierarchical.contains(path) {
                hierarchical.append(path)
            }
        }
        metadata.keywords = keywords
        metadata.hierarchicalKeywords = hierarchical
        // Schema v2: IPTC fields ride along as JSON. The dedicated
        // columns above stay authoritative for the core fields they
        // carry; the extended snapshot contributes everything else.
        if let extendedJSON, let data = extendedJSON.data(using: .utf8),
           let extended = try? JSONDecoder().decode(PhotoMetadata.self, from: data) {
            Self.overlayMetadata(extended, onto: &metadata)
        }
        return metadata
    }

    public func queueMetadata(assetID: String, metadata: PhotoMetadata) throws {
        let data = try JSONEncoder().encode(metadata)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO pending_metadata_writes(asset_id, metadata_json, queued_at) VALUES (?, ?, ?)
        ON CONFLICT(asset_id) DO UPDATE SET metadata_json=excluded.metadata_json, queued_at=excluded.queued_at
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        bindText(stmt, 2, json)
        bindText(stmt, 3, ISO8601Clock.nowString())
        try stepDone(stmt)
    }

    public func pendingMetadataWrites() throws -> [(assetID: String, metadata: PhotoMetadata)] {
        let stmt = try prepare("SELECT asset_id, metadata_json FROM pending_metadata_writes ORDER BY queued_at")
        defer { sqlite3_finalize(stmt) }
        var result: [(String, PhotoMetadata)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let assetID = columnText(stmt, 0),
                  let json = columnText(stmt, 1),
                  let data = json.data(using: .utf8),
                  let metadata = try? JSONDecoder().decode(PhotoMetadata.self, from: data)
            else { continue }
            result.append((assetID, metadata))
        }
        return result
    }

    public func deletePendingMetadata(assetID: String) throws {
        let stmt = try prepare("DELETE FROM pending_metadata_writes WHERE asset_id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        try stepDone(stmt)
    }

    public struct MetadataFlushReport: Sendable, Equatable {
        public var written = 0
        public var failed = 0
        public var remaining = 0
        public init() {}
    }

    /// Non-empty patch fields win; empty/nil fields keep current values
    /// (mirrors the semantics used when writing metadata to files).
    private static func overlayMetadata(_ source: PhotoMetadata, onto target: inout PhotoMetadata) {
        if let value = source.caption, !value.isEmpty { target.caption = value }
        if let value = source.headline, !value.isEmpty { target.headline = value }
        if let value = source.creator, !value.isEmpty { target.creator = value }
        if let value = source.copyright, !value.isEmpty { target.copyright = value }
        if !source.keywords.isEmpty { target.keywords = source.keywords }
        if !source.hierarchicalKeywords.isEmpty { target.hierarchicalKeywords = source.hierarchicalKeywords }
        if let rating = source.rating { target.rating = rating }
        if let flag = source.flag { target.flag = flag }
        if let label = source.colourLabel {
            target.colourLabel = label
            target.externalLabelRaw = nil
        } else if let raw = source.externalLabelRaw, !raw.isEmpty {
            target.colourLabel = nil
            target.externalLabelRaw = raw
        }
        if let latitude = source.gpsLatitude { target.gpsLatitude = latitude }
        if let longitude = source.gpsLongitude { target.gpsLongitude = longitude }
        // IPTC (P3): same non-empty-wins patch semantics as above, so
        // batch edits touch only the fields the patch actually carries.
        if let value = source.descriptionWriter, !value.isEmpty { target.descriptionWriter = value }
        if let value = source.instructions, !value.isEmpty { target.instructions = value }
        if let value = source.creditLine, !value.isEmpty { target.creditLine = value }
        if let value = source.source, !value.isEmpty { target.source = value }
        if let value = source.dateCreated, !value.isEmpty { target.dateCreated = value }
        if let value = source.jobID, !value.isEmpty { target.jobID = value }
        if let value = source.transmissionReference, !value.isEmpty { target.transmissionReference = value }
        if let value = source.creatorJobTitle, !value.isEmpty { target.creatorJobTitle = value }
        if let value = source.creatorEmail, !value.isEmpty { target.creatorEmail = value }
        if let value = source.creatorPhone, !value.isEmpty { target.creatorPhone = value }
        if let value = source.creatorWebsite, !value.isEmpty { target.creatorWebsite = value }
        if let value = source.creatorAddress, !value.isEmpty { target.creatorAddress = value }
        if let value = source.creatorCity, !value.isEmpty { target.creatorCity = value }
        if let value = source.creatorStateProvince, !value.isEmpty { target.creatorStateProvince = value }
        if let value = source.creatorCountry, !value.isEmpty { target.creatorCountry = value }
        if let value = source.creatorPostalCode, !value.isEmpty { target.creatorPostalCode = value }
        if !source.copyrightOwners.isEmpty { target.copyrightOwners = source.copyrightOwners }
        if let value = source.usageTerms, !value.isEmpty { target.usageTerms = value }
        if let value = source.webStatement, !value.isEmpty { target.webStatement = value }
        if let value = source.city, !value.isEmpty { target.city = value }
        if let value = source.stateProvince, !value.isEmpty { target.stateProvince = value }
        if let value = source.country, !value.isEmpty { target.country = value }
        if let value = source.countryCode, !value.isEmpty { target.countryCode = value }
        if let value = source.sublocation, !value.isEmpty { target.sublocation = value }
        if let value = source.worldRegion, !value.isEmpty { target.worldRegion = value }
        if let value = source.intellectualGenre, !value.isEmpty { target.intellectualGenre = value }
        if !source.sceneCodes.isEmpty { target.sceneCodes = source.sceneCodes }
        if !source.subjectCodes.isEmpty { target.subjectCodes = source.subjectCodes }
        if !source.personsShown.isEmpty { target.personsShown = source.personsShown }
        if !source.organisationsShown.isEmpty { target.organisationsShown = source.organisationsShown }
        if let value = source.modelReleaseStatus, !value.isEmpty { target.modelReleaseStatus = value }
        if let value = source.propertyReleaseStatus, !value.isEmpty { target.propertyReleaseStatus = value }
    }

    /// Batch culling: applies `patch` to every asset immediately in the
    /// catalog (so the UI is correct while a volume is offline) and
    /// queues a file write for each. Use flushPendingMetadataWrites
    /// when volumes reconnect.
    @discardableResult
    public func queueBatchMetadata(assetIDs: [String], patch: PhotoMetadata) throws -> Int {
        var queued = 0
        for assetID in assetIDs {
            guard let asset = try asset(id: assetID) else { continue }
            var merged = (try metadata(assetID: assetID)) ?? PhotoMetadata()
            if merged.rating == nil { merged.rating = asset.rating }
            if merged.flag == nil { merged.flag = asset.flag }
            if merged.colourLabel == nil {
                merged.colourLabel = asset.colourLabel
                merged.externalLabelRaw = asset.externalLabelRaw
            }
            Self.overlayMetadata(patch, onto: &merged)
            try replaceMetadata(assetID: assetID, metadata: merged, sourceHash: nil)
            try updateAssetUserFields(id: assetID, rating: merged.rating, flag: merged.flag, colourLabel: merged.colourLabel, externalLabelRaw: merged.externalLabelRaw)
            try queueMetadata(assetID: assetID, metadata: merged)
            queued += 1
        }
        return queued
    }

    /// Sets or clears only the pick/reject flag for the given assets.
    /// Unlike `PhotoMetadata` patches (where a nil flag means "leave
    /// unchanged"), a nil flag here is an explicit clear — keyboard
    /// toggling (P/R) needs that distinction.
    @discardableResult
    public func queueFlagUpdates(assetIDs: [String], flag: ImageFlag?) throws -> Int {
        var queued = 0
        for assetID in assetIDs {
            guard let asset = try asset(id: assetID) else { continue }
            var merged = (try metadata(assetID: assetID)) ?? PhotoMetadata()
            if merged.rating == nil { merged.rating = asset.rating }
            if merged.colourLabel == nil {
                merged.colourLabel = asset.colourLabel
                merged.externalLabelRaw = asset.externalLabelRaw
            }
            merged.flag = flag
            try replaceMetadata(assetID: assetID, metadata: merged, sourceHash: nil)
            try updateAssetUserFields(id: assetID, rating: merged.rating, flag: merged.flag, colourLabel: merged.colourLabel, externalLabelRaw: merged.externalLabelRaw)
            try queueMetadata(assetID: assetID, metadata: merged)
            queued += 1
        }
        return queued
    }

    /// Writes queued metadata changes into original files where the
    /// volume is reachable (`resolveURL` returns nil for offline assets,
    /// which stay queued). Successful writes leave the queue; write
    /// failures stay queued and are counted in `failed`.
    @discardableResult
    public func flushPendingMetadataWrites(
        resolveURL: @Sendable (String) -> URL?,
        backupDirectory: URL
    ) throws -> MetadataFlushReport {
        var report = MetadataFlushReport()
        for (assetID, metadata) in try pendingMetadataWrites() {
            guard let url = resolveURL(assetID), FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                let ext = url.pathExtension.lowercased()
                if ext == "jpg" || ext == "jpeg" {
                    _ = try MetadataService.embed(metadata: metadata, intoJPEGAt: url, backupDirectory: backupDirectory)
                } else {
                    _ = try MetadataService.writeSidecar(metadata: metadata, for: url, backupDirectory: backupDirectory)
                }
                try deletePendingMetadata(assetID: assetID)
                report.written += 1
            } catch {
                report.failed += 1
            }
        }
        report.remaining = try pendingMetadataWrites().count
        return report
    }

    public func recordSidecar(assetID: String, relativePath: String, sha256: String?, backupRef: String?) throws {
        let now = ISO8601Clock.nowString()
        let stmt = try prepare("""
        INSERT INTO sidecars(asset_id, relative_path, sha256, last_written_at, last_verified_at, backup_ref)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(asset_id) DO UPDATE SET relative_path=excluded.relative_path, sha256=excluded.sha256,
            last_written_at=excluded.last_written_at, last_verified_at=excluded.last_verified_at,
            backup_ref=excluded.backup_ref
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        bindText(stmt, 2, relativePath)
        bindText(stmt, 3, sha256)
        bindText(stmt, 4, now)
        bindText(stmt, 5, now)
        bindText(stmt, 6, backupRef)
        try stepDone(stmt)
    }

    public func recordCacheFile(assetID: String, kind: String, relativePath: String, byteSize: Int64?, width: Int?, height: Int?, sourceFingerprint: String?) throws {
        let stmt = try prepare("""
        INSERT INTO cache_files(asset_id, cache_kind, relative_path, byte_size, width, height, source_fingerprint, generated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(asset_id, cache_kind) DO UPDATE SET relative_path=excluded.relative_path, byte_size=excluded.byte_size,
            width=excluded.width, height=excluded.height, source_fingerprint=excluded.source_fingerprint,
            generated_at=excluded.generated_at
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, relativePath)
        bindInt(stmt, 4, byteSize)
        bindInt(stmt, 5, width.map(Int64.init))
        bindInt(stmt, 6, height.map(Int64.init))
        bindText(stmt, 7, sourceFingerprint)
        bindText(stmt, 8, ISO8601Clock.nowString())
        try stepDone(stmt)
    }

    public func removeCacheFile(relativePath: String) throws {
        let stmt = try prepare("DELETE FROM cache_files WHERE relative_path = ?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, relativePath)
        try stepDone(stmt)
    }

    @discardableResult
    public func clearCacheFiles() throws -> Int {
        let stmt = try prepare("DELETE FROM cache_files")
        defer { sqlite3_finalize(stmt) }
        try stepDone(stmt)
        guard let db = dbHandle.pointer else { return 0 }
        return Int(sqlite3_changes(db))
    }

    // MARK: - Adjustments

    public func adjustments(assetID: String) throws -> Adjustments? {
        let stmt = try prepare("SELECT settings_json FROM adjustments WHERE asset_id=? LIMIT 1")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        guard sqlite3_step(stmt) == SQLITE_ROW, let json = columnText(stmt, 0), let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Adjustments.self, from: data)
    }

    public func saveAdjustments(assetID: String, adjustments: Adjustments) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(adjustments)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO adjustments(asset_id, version, engine, settings_json, updated_at) VALUES (?, 1, ?, ?, ?)
        ON CONFLICT(asset_id) DO UPDATE SET version=version+1, engine=excluded.engine,
            settings_json=excluded.settings_json, updated_at=excluded.updated_at
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, assetID)
        bindText(stmt, 2, adjustments.engine)
        bindText(stmt, 3, json)
        bindText(stmt, 4, ISO8601Clock.nowString())
        try stepDone(stmt)
    }

    // MARK: - Ingest jobs / relink

    public func beginIngestJob(id: String, kind: String, volumeID: String?) throws {
        let stmt = try prepare("INSERT INTO ingest_jobs(id, kind, source_volume_id, started_at) VALUES (?, ?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, volumeID)
        bindText(stmt, 4, ISO8601Clock.nowString())
        try stepDone(stmt)
    }

    public func finishIngestJob(id: String, seen: Int, copied: Int, verified: Int, errors: [String]) throws {
        let errorsData = (try? JSONEncoder().encode(errors)) ?? Data()
        let errorsJSON = String(data: errorsData, encoding: .utf8)
        let stmt = try prepare("""
        UPDATE ingest_jobs SET finished_at=?, files_seen=?, files_copied=?, files_verified=?, errors_json=? WHERE id=?
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, ISO8601Clock.nowString())
        bindInt(stmt, 2, Int64(seen))
        bindInt(stmt, 3, Int64(copied))
        bindInt(stmt, 4, Int64(verified))
        bindText(stmt, 5, errorsJSON)
        bindText(stmt, 6, id)
        try stepDone(stmt)
    }

    public func insertRelinkCandidate(_ candidate: RelinkCandidateRecord) throws {
        let breakdownData = (try? JSONEncoder().encode(candidate.breakdown)) ?? Data()
        let breakdownJSON = String(data: breakdownData, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO relink_candidates(id, asset_id, candidate_volume_id, candidate_path, score, score_json, status, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, candidate.id)
        bindText(stmt, 2, candidate.assetID)
        bindText(stmt, 3, candidate.candidateVolumeID)
        bindText(stmt, 4, candidate.candidatePath)
        bindInt(stmt, 5, Int64(candidate.score))
        bindText(stmt, 6, breakdownJSON)
        bindText(stmt, 7, candidate.status)
        bindText(stmt, 8, candidate.createdAt)
        try stepDone(stmt)
    }

    public func relinkCandidates(status: String = "pending") throws -> [RelinkCandidateRecord] {
        let stmt = try prepare("SELECT id, asset_id, candidate_volume_id, candidate_path, score, score_json, status, created_at FROM relink_candidates WHERE status=? ORDER BY score DESC, created_at")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, status)
        var result: [RelinkCandidateRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let breakdownJSON = columnText(stmt, 5) ?? "{}"
            let breakdown = (breakdownJSON.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
            result.append(RelinkCandidateRecord(
                id: columnText(stmt, 0) ?? UUID().uuidString,
                assetID: columnText(stmt, 1) ?? "",
                candidateVolumeID: columnText(stmt, 2),
                candidatePath: columnText(stmt, 3) ?? "",
                score: Int(columnInt(stmt, 4) ?? 0),
                breakdown: breakdown,
                status: columnText(stmt, 6) ?? status,
                createdAt: columnText(stmt, 7) ?? ""
            ))
        }
        return result
    }

    public func setRelinkCandidateStatus(id: String, status: String) throws {
        let stmt = try prepare("UPDATE relink_candidates SET status=? WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, status)
        bindText(stmt, 2, id)
        try stepDone(stmt)
    }

    // MARK: - Camera bodies / resource packs / presets

    public func cameraBodies() throws -> [CameraBodyRecord] {
        let stmt = try prepare("SELECT id, make, model, nickname, role, notes FROM camera_bodies ORDER BY make, model, nickname")
        defer { sqlite3_finalize(stmt) }
        var result: [CameraBodyRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(CameraBodyRecord(
                id: columnText(stmt, 0) ?? UUID().uuidString,
                make: columnText(stmt, 1) ?? "",
                model: columnText(stmt, 2) ?? "",
                nickname: columnText(stmt, 3),
                role: columnText(stmt, 4),
                notes: columnText(stmt, 5)
            ))
        }
        return result
    }

    public func addCameraBody(_ body: CameraBodyRecord) throws {
        let stmt = try prepare("INSERT INTO camera_bodies(id, make, model, nickname, role, notes) VALUES (?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, body.id)
        bindText(stmt, 2, body.make)
        bindText(stmt, 3, body.model)
        bindText(stmt, 4, body.nickname)
        bindText(stmt, 5, body.role)
        bindText(stmt, 6, body.notes)
        try stepDone(stmt)
    }

    public func deleteCameraBody(id: String) throws {
        // Assets keep their as-read make/model if a body is removed.
        let update = try prepare("UPDATE assets SET camera_body_id=NULL WHERE camera_body_id=?")
        bindText(update, 1, id)
        try stepDone(update)
        sqlite3_finalize(update)

        let stmt = try prepare("DELETE FROM camera_bodies WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        try stepDone(stmt)
    }

    public func matchingCameraBodyID(make: String?, model: String?) throws -> String? {
        guard let make = make?.trimmingCharacters(in: .whitespacesAndNewlines), !make.isEmpty,
              let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
        let stmt = try prepare("""
        SELECT id FROM camera_bodies
        WHERE lower(trim(make)) = lower(?) AND lower(trim(model)) = lower(?)
        ORDER BY nickname IS NOT NULL DESC LIMIT 1
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, make)
        bindText(stmt, 2, model)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    public func resourcePacks() throws -> [ResourcePackRecord] {
        let stmt = try prepare("""
        SELECT id, kind, subject, source_url, licence_ref, byte_size, sha256, install_path, status, installed_at
        FROM resource_packs ORDER BY subject, kind
        """)
        defer { sqlite3_finalize(stmt) }
        var result: [ResourcePackRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(ResourcePackRecord(
                id: columnText(stmt, 0) ?? UUID().uuidString,
                kind: columnText(stmt, 1) ?? "",
                subject: columnText(stmt, 2) ?? "",
                sourceURL: columnText(stmt, 3),
                licenceRef: columnText(stmt, 4) ?? "",
                byteSize: columnInt(stmt, 5),
                sha256: columnText(stmt, 6),
                installPath: columnText(stmt, 7),
                status: columnText(stmt, 8) ?? "available",
                installedAt: columnText(stmt, 9)
            ))
        }
        return result
    }

    public func addResourcePack(_ pack: ResourcePackRecord) throws {
        let stmt = try prepare("""
        INSERT INTO resource_packs(id, kind, subject, source_url, licence_ref, byte_size, sha256, install_path, status, installed_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, pack.id)
        bindText(stmt, 2, pack.kind)
        bindText(stmt, 3, pack.subject)
        bindText(stmt, 4, pack.sourceURL)
        bindText(stmt, 5, pack.licenceRef)
        bindInt(stmt, 6, pack.byteSize)
        bindText(stmt, 7, pack.sha256)
        bindText(stmt, 8, pack.installPath)
        bindText(stmt, 9, pack.status)
        bindText(stmt, 10, pack.installedAt)
        try stepDone(stmt)
    }

    public func deleteResourcePack(id: String) throws {
        let stmt = try prepare("DELETE FROM resource_packs WHERE id=?")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        try stepDone(stmt)
    }

    public func exportPresets() throws -> [ExportPreset] {
        let stmt = try prepare("SELECT id, name, format, max_bytes, quality_floor, max_dimension, strip_unshared FROM export_presets ORDER BY name")
        defer { sqlite3_finalize(stmt) }
        var result: [ExportPreset] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(ExportPreset(
                id: columnText(stmt, 0) ?? UUID().uuidString,
                name: columnText(stmt, 1) ?? "",
                format: columnText(stmt, 2) ?? "jpeg",
                maxBytes: columnInt(stmt, 3),
                qualityFloor: columnDouble(stmt, 4) ?? 0.70,
                maxDimension: columnInt(stmt, 5).map(Int.init),
                stripUnsharedMetadata: columnInt(stmt, 6) == 1
            ))
        }
        return result
    }

    private nonisolated func seedExportPresetsIfNeeded() throws {
        // INSERT OR IGNORE below is idempotent, so existing catalogs gain
        // new seed presets (e.g. the v1.1 delivery size caps) on upgrade.
        for preset in ExportPreset.seedPresets {
            let stmt = try prepare("""
            INSERT OR IGNORE INTO export_presets(id, name, format, max_bytes, quality_floor, max_dimension, strip_unshared)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, preset.id)
            bindText(stmt, 2, preset.name)
            bindText(stmt, 3, preset.format)
            bindInt(stmt, 4, preset.maxBytes)
            bindDouble(stmt, 5, preset.qualityFloor)
            bindInt(stmt, 6, preset.maxDimension.map(Int64.init))
            bindInt(stmt, 7, preset.stripUnsharedMetadata ? 1 : 0)
            try stepDone(stmt)
        }
    }
}

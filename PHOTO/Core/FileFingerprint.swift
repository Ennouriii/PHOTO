import CryptoKit
import Foundation

public enum FileFingerprint {
    public static func sha256Hex(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Tier-1 fingerprint: size, modification time, and the first/last 64 KiB.
    /// Cheap enough for scans; never treated as a cryptographic identity.
    public static func fastFingerprint(url: URL, fileSize: Int64? = nil, mtimeNS: Int64? = nil) throws -> String {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = fileSize ?? Int64(values.fileSize ?? 0)
        let mtime = mtimeNS ?? Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1_000_000_000)

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let blockSize = 65_536
        let head = try handle.read(upToCount: blockSize) ?? Data()
        var tail = Data()
        if size > Int64(blockSize) {
            try handle.seek(toFileOffset: UInt64(size - Int64(blockSize)))
            tail = try handle.read(upToCount: blockSize) ?? Data()
        }
        var combined = Data("\(size)|\(mtime)|".utf8)
        combined.append(head)
        combined.append(tail)
        return sha256Hex(data: combined)
    }

    public static func stat(url: URL) throws -> (size: Int64, mtimeNS: Int64) {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let date = values.contentModificationDate ?? Date(timeIntervalSince1970: 0)
        return (
            size: Int64(values.fileSize ?? 0),
            mtimeNS: Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded())
        )
    }
}

import Foundation
import CryptoKit
import Darwin

public enum WorkbenchError: Error, Equatable {
    case invalid(String), unavailable(String), conflict(String), permission(String)
    case io(String, Int32), database(String), http(Int, String), unknownOutcome(String)
}

public enum Identifiers {
    public static func uuid7(now: Date = Date()) -> String {
        let milliseconds = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        var bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
        for index in 0..<6 { bytes[index] = UInt8(truncatingIfNeeded: milliseconds >> (8 * (5 - index))) }
        bytes[6] = (bytes[6] & 0x0f) | 0x70
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map {
            String(hex[hex.index(hex.startIndex, offsetBy: $0.lowerBound)..<hex.index(hex.startIndex, offsetBy: $0.upperBound)])
        }
        return parts.joined(separator: "-")
    }
    public static func requireUUID7(_ value: String) throws {
        guard value.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression) != nil else {
            throw WorkbenchError.invalid("Expected canonical UUIDv7")
        }
    }
}

public enum FileDurability {
    public static func makePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(url.path, 0o700) == 0 else { throw WorkbenchError.io("chmod directory", errno) }
    }
    public static func synchronize(_ fd: Int32) throws {
        guard fsync(fd) == 0 else { throw WorkbenchError.io("fsync", errno) }
        // F_FULLFSYNC asks the storage device to flush its write cache on macOS.
        guard fcntl(fd, F_FULLFSYNC) == 0 else { throw WorkbenchError.io("F_FULLFSYNC", errno) }
    }
    public static func synchronizeDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkbenchError.io("open directory", errno) }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw WorkbenchError.io("fsync directory", errno) }
    }
    public static func writeAtomically(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try makePrivateDirectory(parent)
        let temporary = parent.appendingPathComponent(".\(Identifiers.uuid7()).part")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw WorkbenchError.io("create temporary file", errno) }
        var finished = false
        defer { Darwin.close(fd); if !finished { try? FileManager.default.removeItem(at: temporary) } }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw WorkbenchError.io("write", errno) }
                offset += count
            }
        }
        try synchronize(fd)
        guard rename(temporary.path, destination.path) == 0 else { throw WorkbenchError.io("rename", errno) }
        finished = true
        try synchronizeDirectory(parent)
    }
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

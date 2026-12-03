import Foundation

public struct WorktreeDescriptor: Codable, Equatable, Sendable {
    public let repositoryRoot: String
    public let worktreePath: String
    public let branch: String
    public let baseBranch: String
    public let baseCommit: String
}

public struct WorktreeStatus: Codable, Equatable, Sendable {
    public let branch: String
    public let headCommit: String
    public let changedFiles: [String]
}

/// Manages strict per-session Git worktrees so parallel agents never clobber the
/// same checkout. Isolation failures always throw and never fall back to shared root.
public enum WorktreeManager {
    public static func prepare(repository: URL, sessionID: String) throws -> WorktreeDescriptor {
        try Identifiers.requireUUID7(sessionID)
        let topLevel = try git(["rev-parse", "--show-toplevel"], in: repository)
        let repoRoot = URL(fileURLWithPath: topLevel, isDirectory: true).standardizedFileURL
        let commonDirPath = try git(["rev-parse", "--git-common-dir"], in: repoRoot)
        let commonDir = commonDirPath.hasPrefix("/")
            ? URL(fileURLWithPath: commonDirPath, isDirectory: true)
            : repoRoot.appendingPathComponent(commonDirPath, isDirectory: true).standardizedFileURL
        let baseCommit = try git(["rev-parse", "--verify", "HEAD"], in: repoRoot)
        let baseBranch = (try? git(["rev-parse", "--abbrev-ref", "HEAD"], in: repoRoot)) ?? "HEAD"

        try ensureExcluded(commonDir: commonDir)

        let worktreesRoot = repoRoot.appendingPathComponent(".fde/worktrees", isDirectory: true)
        try FileDurability.makePrivateDirectory(worktreesRoot)
        let worktreeURL = worktreesRoot.appendingPathComponent(sessionID, isDirectory: true)
        let shortID = String(sessionID.replacingOccurrences(of: "-", with: "").prefix(12))
        let branch = "fde/session-" + shortID

        if FileManager.default.fileExists(atPath: worktreeURL.path) {
            // Reattach only if it is already the valid registered worktree for this session.
            let currentTop = try? git(["rev-parse", "--show-toplevel"], in: worktreeURL)
            if let currentTop,
               URL(fileURLWithPath: currentTop).resolvingSymlinksInPath() == worktreeURL.resolvingSymlinksInPath() {
                return WorktreeDescriptor(
                    repositoryRoot: repoRoot.path,
                    worktreePath: worktreeURL.path,
                    branch: branch,
                    baseBranch: baseBranch,
                    baseCommit: baseCommit
                )
            }
            throw WorkbenchError.conflict("隔离工作树目录已存在且状态冲突，未回退到主目录")
        }

        do {
            _ = try git(["worktree", "add", "-b", branch, worktreeURL.path, baseCommit], in: repoRoot)
        } catch {
            throw WorkbenchError.conflict("无法创建独立 Git worktree（\(error.localizedDescription)）；已阻止并发共享主目录")
        }

        return WorktreeDescriptor(
            repositoryRoot: repoRoot.path,
            worktreePath: worktreeURL.path,
            branch: branch,
            baseBranch: baseBranch,
            baseCommit: baseCommit
        )
    }

    public static func status(worktree: URL) throws -> WorktreeStatus {
        let head = try git(["rev-parse", "HEAD"], in: worktree)
        let branch = (try? git(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree)) ?? "HEAD"
        let raw = try git(["status", "--porcelain"], in: worktree, trim: false)
        let files = raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return WorktreeStatus(branch: branch, headCommit: head, changedFiles: files)
    }

    public static func remove(repository: URL, worktree: URL) throws {
        _ = try git(["worktree", "remove", "--force", worktree.path], in: repository)
    }

    private static func ensureExcluded(commonDir: URL) throws {
        let infoDir = commonDir.appendingPathComponent("info", isDirectory: true)
        try FileDurability.makePrivateDirectory(infoDir)
        let exclude = infoDir.appendingPathComponent("exclude")
        let existing = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !lines.contains(".fde/") && !lines.contains("/.fde/") {
            let prefix = existing.isEmpty || existing.hasSuffix("\n") ? existing : existing + "\n"
            try FileDurability.writeAtomically(Data((prefix + ".fde/\n").utf8), to: exclude)
        }
    }

    @discardableResult
    private static func git(_ args: [String], in directory: URL, trim: Bool = true) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw WorkbenchError.conflict(errText.isEmpty ? "git \(args.first ?? "") failed" : errText)
        }
        let text = String(decoding: outData, as: UTF8.self)
        return trim ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}

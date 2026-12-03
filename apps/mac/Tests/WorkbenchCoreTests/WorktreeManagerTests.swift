import Foundation
import Testing
@testable import WorkbenchCore

struct WorktreeManagerTests {
    private func runGit(_ args: [String], in dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = dir
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func parallelSessionsGetIsolatedWorktreesAndNeverFallbackOnNonGitDir() throws {
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent("fde-wt-\(UUID().uuidString)", isDirectory: true)
        let nonGit = root.appendingPathComponent("plain-dir", isDirectory: true)
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: nonGit, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Non-git folder MUST fail explicitly, never falling back to shared directory.
        #expect(throws: WorkbenchError.self) {
            _ = try WorktreeManager.prepare(repository: nonGit, sessionID: Identifiers.uuid7())
        }

        // Create a real repo with an initial commit.
        try runGit(["init"], in: repo)
        try runGit(["config", "user.email", "test@fde.local"], in: repo)
        try runGit(["config", "user.name", "FDE Test"], in: repo)
        try Data("hello\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        try runGit(["add", "README.md"], in: repo)
        try runGit(["commit", "-m", "init"], in: repo)

        let s1 = Identifiers.uuid7()
        let s2 = Identifiers.uuid7()
        let wt1 = try WorktreeManager.prepare(repository: repo, sessionID: s1)
        let wt2 = try WorktreeManager.prepare(repository: repo, sessionID: s2)
        #expect(wt1.worktreePath != wt2.worktreePath)
        #expect(wt1.branch != wt2.branch)
        #expect(wt1.baseCommit == wt2.baseCommit)

        // Writing in wt1 does not touch wt2 or main checkout.
        try Data("agent1 change\n".utf8).write(to: URL(fileURLWithPath: wt1.worktreePath).appendingPathComponent("agent1.txt"))
        let st1 = try WorktreeManager.status(worktree: URL(fileURLWithPath: wt1.worktreePath))
        let st2 = try WorktreeManager.status(worktree: URL(fileURLWithPath: wt2.worktreePath))
        #expect(st1.changedFiles.contains("agent1.txt"))
        #expect(st2.changedFiles.isEmpty)

        // Cleanup worktrees cleanly.
        try WorktreeManager.remove(repository: repo, worktree: URL(fileURLWithPath: wt1.worktreePath))
        try WorktreeManager.remove(repository: repo, worktree: URL(fileURLWithPath: wt2.worktreePath))
    }
}

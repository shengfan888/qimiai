import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct NativeSessionHistoryTests {
    private let session = "00000000-0000-4000-8000-000000000001"
    private let secondSession = "00000000-0000-4000-8000-000000000002"

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private func transcript(_ root: URL, workspace: URL, id: String, rows: [JSONValue]) throws -> URL {
        let bucket = workspace.path.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        let file = root.appendingPathComponent("projects").appendingPathComponent(bucket).appendingPathComponent(id + ".jsonl")
        var bytes = Data()
        for row in rows { bytes.append(try JSONEncoder().encode(row)); bytes.append(10) }
        try write(bytes, to: file)
        return file
    }

    private func entry(_ id: String, parent: String? = nil, role: String, content: JSONValue,
                       workspace: URL, sessionID: String? = nil, response: String? = nil,
                       extra: [String: JSONValue] = [:]) -> JSONValue {
        var message: [String: JSONValue] = ["content": content]
        if let response { message["id"] = .string(response) }
        var row: [String: JSONValue] = ["uuid": .string(id), "parentUuid": parent.map(JSONValue.string) ?? .null,
            "type": .string(role), "message": .object(message), "cwd": .string(workspace.path),
            "sessionId": .string(sessionID ?? session), "timestamp": .string("2026-11-30T12:00:00.000Z")]
        row.merge(extra) { _, new in new }
        return .object(row)
    }

    private func source(_ workspace: URL, id: String? = nil, tool: LocalCLITool = .claude) -> NativeSessionSource {
        .init(tool: tool, sessionID: id ?? session, workspace: workspace.path, title: "Untrusted caller title")
    }

    private struct Step {
        let method: String
        let result: JSONValue
        var contains: [String] = []
    }
    private func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }

    private func executable(_ root: URL, steps: [Step], initial: JSONValue? = nil) throws -> URL {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var script = "#!/bin/sh\n"
        func expect(_ method: String, contains: [String] = []) {
            script += "IFS= read -r request || exit 10\n"
            for text in ["\"method\":\"\(method)\""] + contains {
                script += "case \"$request\" in *\(quote(text))*) ;; *) exit 11 ;; esac\n"
            }
        }
        func reply(_ value: JSONValue) throws {
            script += "printf '%s\\n' \(quote(String(decoding: try encoder.encode(value), as: UTF8.self)))\n"
        }
        expect("initialize", contains: ["\"experimentalApi\":false"])
        try reply(initial ?? .object(["id": .integer(1), "result": .object([:])]))
        expect("initialized")
        for (offset, step) in steps.enumerated() {
            expect(step.method, contains: step.contains)
            try reply(.object(["id": .integer(Int64(offset + 2)), "result": step.result]))
        }
        script += "while IFS= read -r request; do exit 12; done\n"
        let file = root.appendingPathComponent("fake-codex-" + UUID().uuidString)
        try write(Data(script.utf8), to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func thread(_ workspace: URL, mode: String = "legacy", id: String? = nil) -> JSONValue {
        .object(["id": .string(id ?? session), "cwd": .string(workspace.path), "name": .string("Verified title"),
            "updatedAt": .integer(100), "status": .object(["type": .string("notLoaded")]), "historyMode": .string(mode)])
    }

    @Test func claudeDiscoveryScopesWorkspacePagesAndRejectsUnsafeSources() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace"), other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try transcript(root, workspace: workspace, id: session, rows: [entry("u", role: "user", content: .string("First title"), workspace: workspace)])
        let second = try transcript(root, workspace: workspace, id: secondSession, rows: [entry("u2", role: "user", content: .string("Second title"), workspace: workspace, sessionID: secondSession)])
        let history = NativeSessionHistory(claudeConfigDirectory: root)
        let first = try await history.list(tool: .claude, workspace: workspace, limit: 1)
        #expect(first.items.map(\.sessionID) == [session])
        let cursor = try #require(first.nextCursor)
        let next = try await history.list(tool: .claude, workspace: workspace, cursor: cursor, limit: 1)
        #expect(next.items.map(\.sessionID) == [secondSession] && next.nextCursor == nil)
        await #expect(throws: (any Error).self) { try await history.list(tool: .claude, workspace: other, cursor: cursor) }
        await #expect(throws: (any Error).self) { try await history.read(source: source(workspace, id: "../outside")) }
        _ = try transcript(root, workspace: workspace, id: secondSession, rows: [entry("u2", role: "user", content: .string("Outside"), workspace: other, sessionID: secondSession)])
        await #expect(throws: (any Error).self) { try await history.read(source: source(workspace, id: secondSession)) }
        let filtered = try await history.list(tool: .claude, workspace: workspace)
        #expect(filtered.items.map(\.sessionID) == [session])
        try FileManager.default.removeItem(at: second)
        let outside = root.appendingPathComponent("outside.jsonl")
        try write(Data("{}\n".utf8), to: outside)
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)
        await #expect(throws: (any Error).self) { try await history.read(source: source(workspace, id: secondSession)) }
    }

    @Test func claudeReconstructsMainChainParallelToolsAndCompaction() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let call1 = JSONValue.object(["type": .string("tool_use"), "id": .string("c1"), "name": .string("Read"), "input": .object([:])])
        let call2 = JSONValue.object(["type": .string("tool_use"), "id": .string("c2"), "name": .string("Search"), "input": .object([:])])
        func result(_ id: String, _ text: String) -> JSONValue { .object(["type": .string("tool_result"), "tool_use_id": .string(id), "content": .string(text)]) }
        let rows = [entry("u", role: "user", content: .string("Question"), workspace: root),
            entry("a1", parent: "u", role: "assistant", content: .array([call1]), workspace: root, response: "response"),
            entry("a2", parent: "a1", role: "assistant", content: .array([call2]), workspace: root, response: "response"),
            entry("r1", parent: "a1", role: "user", content: .array([result("c1", "Result one")]), workspace: root),
            entry("r2", parent: "a2", role: "user", content: .array([result("c2", "Result two")]), workspace: root),
            entry("meta", role: "user", content: .string("Hidden meta"), workspace: root, extra: ["isMeta": .bool(true)]),
            entry("side", role: "assistant", content: .string("Hidden sidechain"), workspace: root, extra: ["isSidechain": .bool(true)]),
            entry("answer", parent: "r1", role: "assistant", content: .string("Answer"), workspace: root)]
        _ = try transcript(root, workspace: root, id: session, rows: rows)
        let history = NativeSessionHistory(claudeConfigDirectory: root)
        let read = try await history.read(source: source(root))
        #expect(read.complete)
        #expect(read.messages.map(\.id) == ["u", "a1:0", "a2:0", "r2:0", "r1:0", "answer"])
        #expect(read.messages.filter { $0.role == "tool" }.count == 4)
        #expect(read.messages.allSatisfy { !$0.text.contains("Hidden") })
        #expect(read.messages.first?.createdAt != nil)
        let compacted = [entry("old", role: "user", content: .string("Old context"), workspace: root),
            entry("boundary", role: "system", content: .string(""), workspace: root, extra: ["logicalParentUuid": .string("old")]),
            entry("summary", parent: "boundary", role: "user", content: .string("Compacted summary"), workspace: root, extra: ["isCompactSummary": .bool(true)]),
            entry("new", parent: "summary", role: "assistant", content: .string("New answer"), workspace: root)]
        _ = try transcript(root, workspace: root, id: session, rows: compacted)
        let compact = try await history.read(source: source(root))
        #expect(compact.complete && compact.messages.map(\.text) == ["Compacted summary", "New answer"])
    }

    @Test func claudeNeverLabelsMalformedUnsupportedOrOversizedHistoryComplete() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let image = JSONValue.object(["type": .string("image"), "source": .object([:])])
        let file = try transcript(root, workspace: root, id: session, rows: [entry("u", role: "user", content: .array([image]), workspace: root)])
        let history = NativeSessionHistory(claudeConfigDirectory: root)
        let unknown = try await history.read(source: source(root))
        #expect(!unknown.complete && unknown.notice != nil)
        var bytes = try Data(contentsOf: file); bytes.append(Data("{unfinished".utf8)); try bytes.write(to: file)
        let unfinished = try await history.read(source: source(root))
        #expect(!unfinished.complete)
        try Data(repeating: 32, count: NativeSessionHistory.byteLimit + 1).write(to: file)
        await #expect(throws: (any Error).self) { try await history.read(source: source(root)) }
    }

    @Test func codexUsesReadOnlyMethodsAndPaginatesLegacyTurns() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let metadata = thread(root)
        let listing = try executable(root, steps: [.init(method: "thread/list", result: .object(["data": .array([metadata]), "nextCursor": .string("next")]), contains: ["\"useStateDbOnly\":true", "\"cwd\":\"\(root.path)\""])])
        let page = try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: listing).list(tool: .codex, workspace: root)
        #expect(page.items.map(\.sessionID) == [session] && page.nextCursor != nil)
        let user = JSONValue.object(["id": .string("user"), "type": .string("userMessage"), "content": .array([.object(["type": .string("text"), "text": .string("Question")])])])
        let answer = JSONValue.object(["id": .string("answer"), "type": .string("agentMessage"), "text": .string("Answer")])
        func turn(_ id: String, item: JSONValue) -> JSONValue { .object(["id": .string(id), "status": .string("completed"), "startedAt": .integer(90), "itemsView": .string("full"), "items": .array([item])]) }
        let executable = try executable(root, steps: [
            .init(method: "thread/read", result: .object(["thread": metadata]), contains: ["\"includeTurns\":false"]),
            .init(method: "thread/turns/list", result: .object(["data": .array([turn("t1", item: user)]), "nextCursor": .string("turn-next")]), contains: ["\"itemsView\":\"full\""]),
            .init(method: "thread/turns/list", result: .object(["data": .array([turn("t2", item: answer)]), "nextCursor": .null]), contains: ["\"cursor\":\"turn-next\""]),
            .init(method: "thread/read", result: .object(["thread": metadata]))])
        let result = try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: executable).read(source: source(root, tool: .codex))
        #expect(result.complete && result.messages.map(\.text) == ["Question", "Answer"])
        #expect(result.source.title == "Verified title")
    }

    @Test func codexPagedItemsVerifySourceAndRejectUnexpectedApproval() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let metadata = thread(root, mode: "paginated")
        func item(_ id: String, _ text: String) -> JSONValue {
            .object(["turnId": .string("t1"), "item": .object(["id": .string(id), "type": .string("agentMessage"), "text": .string(text)])])
        }
        let executable = try executable(root, steps: [
            .init(method: "thread/read", result: .object(["thread": metadata])),
            .init(method: "thread/turns/list", result: .object(["data": .array([.object(["id": .string("t1"), "status": .string("completed"), "items": .array([]), "itemsView": .string("notLoaded")])])]), contains: ["\"itemsView\":\"notLoaded\""]),
            .init(method: "thread/items/list", result: .object(["data": .array([item("a1", "One")]), "nextCursor": .string("items-next")])),
            .init(method: "thread/items/list", result: .object(["data": .array([item("a2", "Two")])]), contains: ["\"cursor\":\"items-next\""]),
            .init(method: "thread/read", result: .object(["thread": metadata]))])
        let result = try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: executable).read(source: source(root, tool: .codex))
        #expect(result.complete && result.messages.map(\.text) == ["One", "Two"])
        let foreign = try self.executable(root, steps: [.init(method: "thread/read", result: .object(["thread": thread(root, id: secondSession)]))])
        await #expect(throws: (any Error).self) { try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: foreign).read(source: source(root, tool: .codex)) }
        let other = root.appendingPathComponent("other-workspace")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let wrongWorkspace = try self.executable(root, steps: [.init(method: "thread/read", result: .object(["thread": thread(other)]))])
        await #expect(throws: (any Error).self) { try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: wrongWorkspace).read(source: source(root, tool: .codex)) }
        let approval = try self.executable(root, steps: [], initial: .object(["id": .integer(1), "method": .string("item/commandExecution/requestApproval"), "params": .object([:])]))
        await #expect(throws: WorkbenchError.permission("历史读取拒绝 CLI 工具或审批请求")) {
            try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: approval).list(tool: .codex, workspace: root)
        }
    }

    @Test func codexBoundsOutputAndTimeWithoutRunningAnyRealCLI() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let oversized = root.appendingPathComponent("oversized.json")
        try write(Data(repeating: 32, count: NativeSessionHistory.byteLimit + 1), to: oversized)
        let output = root.appendingPathComponent("output")
        try write(Data("#!/bin/sh\ncat \(quote(oversized.path))\nwhile IFS= read -r request; do :; done\n".utf8), to: output)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: output.path)
        await #expect(throws: (any Error).self) { try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: output).list(tool: .codex, workspace: root) }
        let stalled = root.appendingPathComponent("stalled")
        try write(Data("#!/bin/sh\nsleep 10\n".utf8), to: stalled)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stalled.path)
        let start = Date()
        await #expect(throws: (any Error).self) { try await NativeSessionHistory(claudeConfigDirectory: root, codexExecutable: stalled, timeout: 0.1).list(tool: .codex, workspace: root) }
        #expect(Date().timeIntervalSince(start) < 3)
    }
}

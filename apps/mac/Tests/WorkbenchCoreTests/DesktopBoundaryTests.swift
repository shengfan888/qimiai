import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct DesktopBoundaryTests {
    @Test func providerReadReportsUseOnlyDocumentedReadTemplatesAndGates() throws {
        let names: [(V42ReadOnlyReport, [String], String)] = [(.resources, ["resources"], "resources"), (.team, ["team", "show"], "team.show"), (.members, ["team", "members"], "team.members"), (.usage, ["usage"], "usage"), (.deviceUsage, ["usage", "--devices"], "usage")]
        let hash = String(repeating: "a", count: 64)
        let policy = try V42ReleasePolicy(version: "fixture", sha256: hash, allowedCapabilities: Dictionary(names.map { ($0.2, V42Effect.read) }, uniquingKeysWith: { left, _ in left }))
        let snapshot = V42CapabilitySnapshot(version: "fixture", binarySHA256: hash, capabilities: policy.allowedCapabilities, observedAt: Date())
        for (report, arguments, capability) in names {
            #expect(try V42Template.arguments(report.operation) == ["--agent-name", "fde-workbench", "--format", "json"] + arguments)
            #expect(report.operation.expectedEffect == .read)
            #expect(report.operation.capabilityName == capability)
            #expect(snapshot.admits(report.operation, policy: policy))
            let noPermission = try V42ReleasePolicy(version: policy.version, sha256: hash, allowedCapabilities: [:])
            #expect(!snapshot.admits(report.operation, policy: noPermission))
            let wrongEffect = V42CapabilitySnapshot(version: policy.version, binarySHA256: hash, capabilities: [capability: .write], observedAt: Date())
            #expect(!wrongEffect.admits(report.operation, policy: policy))
            let wrongHash = V42CapabilitySnapshot(version: policy.version, binarySHA256: String(repeating: "b", count: 64), capabilities: policy.allowedCapabilities, observedAt: Date())
            #expect(!wrongHash.admits(report.operation, policy: policy))
            let wrongVersion = V42CapabilitySnapshot(version: "unverified", binarySHA256: hash, capabilities: policy.allowedCapabilities, observedAt: Date())
            #expect(!wrongVersion.admits(report.operation, policy: policy))
            let now = Date(); try report.requireFreshClick(now, now: now)
            #expect(throws: (any Error).self) { try report.requireFreshClick(now.addingTimeInterval(-30), now: now) }
            #expect(throws: (any Error).self) { try report.requireFreshClick(now.addingTimeInterval(1), now: now) }
        }
        #expect(V42ReadOnlyReport(rawValue: "team.member.remove") == nil)
        #expect(V42ReadOnlyReport(rawValue: "usage redeem") == nil)
    }
    @Test func intentOriginAndSchemaAreClosed() throws {
        let id = Identifiers.uuid7()
        let production = try DesktopOriginPolicy(origin: URL(string: "https://work.example")!)
        #expect(try DesktopOriginPolicy(origin: URL(string: "https://work.example:443/")!).serializedOrigin == "https://work.example")
        let body = ["run_id": id, "action": "start"]
        #expect(try production.executionMessage(body, source: URL(string: "https://work.example:443")!, topFrame: true).runID == id)
        for source in ["http://work.example", "https://work.example:444", "https://work.example.evil", "https://user@work.example"] {
            #expect(throws: (any Error).self) { try production.executionMessage(body, source: URL(string: source)!, topFrame: true) }
        }
        #expect(throws: (any Error).self) { try production.executionMessage(body, source: production.origin, topFrame: false) }
        #expect(throws: (any Error).self) { try production.executionMessage(body.merging(["command": "touch /tmp/no"]) { $1 }, source: production.origin, topFrame: true) }
        #expect(throws: (any Error).self) { try DesktopOriginPolicy(origin: URL(string: "http://localhost:5173")!) }
        let development = try DesktopOriginPolicy(origin: URL(string: "http://localhost:5173")!, development: true)
        #expect(try development.executionMessage(body, source: development.origin, topFrame: true).action == .start)
        #expect(!development.allows(URL(string: "http://127.0.0.1:5173")!))
        #expect(throws: (any Error).self) { try DesktopOriginPolicy(origin: URL(string: "http://public.example")!, development: true) }
    }
    @Test func terminalAndEnrollmentRejectUnboundedAuthority() throws {
        for value in ["file:///etc/passwd", "javascript:alert(1)", "fdewb://execution/a/start", "https://user:password@example.com"] { #expect(throws: (any Error).self) { try TerminalBoundary.link(value) } }
        #expect(try TerminalBoundary.link("https://example.com/report").host == "example.com")
        #expect(try TerminalBoundary.binary("\u{00ff}") == Data([255]))
        #expect(throws: (any Error).self) { try TerminalBoundary.binary("中文") }
        #expect(throws: (any Error).self) { try TerminalBoundary.resize(columns: 0, rows: 65_536) }
        let proof = try LoginHandoffProof(); let second = try LoginHandoffProof()
        #expect(proof.verifier.count == 43); #expect(proof.challenge.count == 43); #expect(proof.verifier != second.verifier)
        let values = ["account_id": Identifiers.uuid7(), "device_id": Identifiers.uuid7(), "token": "synthetic-only", "expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))]
        let parsed = try DeviceEnrollmentFile(data: JSONSerialization.data(withJSONObject: values))
        #expect(parsed.credential.token == "synthetic-only")
        #expect(throws: (any Error).self) { try DeviceEnrollmentFile(data: JSONSerialization.data(withJSONObject: values.merging(["command": "bad"]) { $1 })) }
        #expect(throws: (any Error).self) { try DeviceEnrollmentFile(data: JSONSerialization.data(withJSONObject: values), now: Date().addingTimeInterval(7200)) }
    }
}

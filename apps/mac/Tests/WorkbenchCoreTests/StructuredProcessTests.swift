import Darwin
import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct StructuredProcessTests {
    private let shell = URL(fileURLWithPath: "/bin/sh")
    private let environment = ["PATH": "/usr/bin:/bin", "STRUCTURED_FIXTURE": "explicit-only"]

    @Test func separatePipesWorkingDirectoryAndStartupErrors() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fde-process-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolved = try #require(realpath(directory.path, nil))
        defer { free(resolved) }
        let canonicalDirectory = String(cString: resolved)
        let process = try StructuredProcess(executable: shell, arguments: ["-c", """
            IFS= read -r line
            printf '%s|%s|%s' "$PWD" "$STRUCTURED_FIXTURE" "$line"
            printf 'separate stderr' >&2
            exit 7
            """], directory: directory, environment: environment)
        for handle in [process.input, process.output, process.errorOutput] {
            #expect(fcntl(handle.fileDescriptor, F_GETFD) & FD_CLOEXEC != 0)
        }
        try process.input.write(contentsOf: Data("literal input\n".utf8))
        try process.input.close()
        #expect(String(decoding: process.output.readDataToEndOfFile(), as: UTF8.self) ==
                "\(canonicalDirectory)|explicit-only|literal input")
        #expect(String(decoding: process.errorOutput.readDataToEndOfFile(), as: UTF8.self) == "separate stderr")
        #expect(process.wait() == 7)
        #expect(process.wait() == 7)
        #expect(throws: (any Error).self) {
            try StructuredProcess(executable: directory.appendingPathComponent("missing-executable"),
                                  arguments: [], directory: directory, environment: environment)
        }
        #expect(throws: (any Error).self) {
            try StructuredProcess(executable: shell, arguments: ["-c", "exit 0"],
                                  directory: directory.appendingPathComponent("missing-directory"), environment: environment)
        }
    }

    @Test func terminationEscalatesForTheWholeGroupWithoutTouchingAnotherProcess() async throws {
        let directory = FileManager.default.temporaryDirectory
        let protected = try StructuredProcess(executable: shell,
            arguments: ["-c", "printf 'protected ready\\n'; IFS= read -r line; printf 'protected alive\\n'"],
            directory: directory, environment: environment)
        #expect(String(decoding: protected.output.availableData, as: UTF8.self) == "protected ready\n")
        let process = try StructuredProcess(executable: shell,
            arguments: ["-c", "trap '' TERM; /bin/sleep 30 & printf '%s\\n' \"$$\"; wait"],
            directory: directory, environment: environment)
        let leader = try #require(Int32(String(decoding: process.output.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        process.stop()
        #expect(Darwin.kill(leader, 0) == 0)
        let started = Date()
        async let first: Void = process.terminateAndWait()
        async let second: Void = process.terminateAndWait()
        await first
        await second
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(process.wait() == 128 + SIGKILL)
        // The sleep inherits stdout; EOF proves that its pipe is no longer open.
        #expect(process.output.readDataToEndOfFile().isEmpty)
        try protected.input.write(contentsOf: Data("continue\n".utf8))
        try protected.input.close()
        #expect(String(decoding: protected.output.readDataToEndOfFile(), as: UTF8.self) == "protected alive\n")
        #expect(protected.wait() == 0)
    }

    @Test func normalLeaderExitAlsoTerminatesItsResidualChildren() throws {
        let process = try StructuredProcess(executable: shell,
            arguments: ["-c", "trap '' TERM; /bin/sleep 30 & printf 'leader finished\\n'; exit 0"],
            directory: FileManager.default.temporaryDirectory, environment: environment)
        #expect(String(decoding: process.output.readDataToEndOfFile(), as: UTF8.self) == "leader finished\n")
        #expect(process.wait() == 0)
        process.stop() // An already reaped group is never signalled again.
    }
}

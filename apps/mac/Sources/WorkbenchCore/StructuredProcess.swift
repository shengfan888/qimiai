import CWorkbench
import Darwin
import Foundation

/// A direct executable with isolated pipes and a separately owned process group.
/// Drain stdout and stderr while it runs; waiting alone cannot empty full pipes.
/// This is lifecycle containment, not an OS sandbox: a program that deliberately
/// creates a new session/process group can escape group-based termination.
public final class StructuredProcess: @unchecked Sendable {
    private let standardOutput: FileHandle
    private let standardError: FileHandle
    private let standardInput: FileHandle
    private let lifecycle: StructuredProcessLifecycle

    public var output: FileHandle { standardOutput }
    public var errorOutput: FileHandle { standardError }
    public var input: FileHandle { standardInput }

    public init(executable: URL, arguments: [String], directory: URL,
                environment: [String: String]) throws {
        let argumentValues = [executable.path] + arguments
        guard executable.isFileURL, directory.isFileURL,
              !directory.path.contains("\0"), argumentValues.allSatisfy({ !$0.contains("\0") }),
              environment.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") &&
                  !$0.key.contains("\0") && !$0.value.contains("\0") }) else {
            throw WorkbenchError.invalid("Invalid executable, directory, argument, or environment")
        }
        let argumentStrings = argumentValues.map { strdup($0) }
        defer { argumentStrings.forEach { free($0) } }
        let environmentStrings = environment.keys.sorted().map { strdup("\($0)=\(environment[$0]!)") }
        defer { environmentStrings.forEach { free($0) } }
        guard argumentStrings.allSatisfy({ $0 != nil }), environmentStrings.allSatisfy({ $0 != nil }) else {
            throw WorkbenchError.io("allocate process arguments", ENOMEM)
        }
        var argv = argumentStrings + [nil]
        var envp = environmentStrings + [nil]
        var inputDescriptor: Int32 = -1, outputDescriptor: Int32 = -1, errorDescriptor: Int32 = -1
        let pid = argv.withUnsafeMutableBufferPointer { arguments in
            envp.withUnsafeMutableBufferPointer { environment in
                fde_spawn_pipes(executable.path, arguments.baseAddress!, environment.baseAddress!, directory.path,
                                &inputDescriptor, &outputDescriptor, &errorDescriptor)
            }
        }
        guard pid > 0 else { throw WorkbenchError.io("spawn structured process", errno) }
        standardInput = FileHandle(fileDescriptor: inputDescriptor, closeOnDealloc: true)
        standardOutput = FileHandle(fileDescriptor: outputDescriptor, closeOnDealloc: true)
        standardError = FileHandle(fileDescriptor: errorDescriptor, closeOnDealloc: true)
        lifecycle = StructuredProcessLifecycle(pid: pid)
        lifecycle.observeExit()
    }

    /// Send SIGTERM only to the group created for this process.
    public func stop() { lifecycle.stop() }

    /// Wait for this process's sole reaper. Concurrent/repeated callers share its result.
    public func wait() -> Int32 { lifecycle.wait() }

    /// Cancellation of the calling Swift task does not cancel process cleanup.
    public func terminateAndWait() async {
        lifecycle.terminate()
        await withCheckedContinuation { continuation in lifecycle.afterReaping(continuation) }
    }

    deinit {
        lifecycle.terminate()
        try? standardInput.close()
        try? standardOutput.close()
        try? standardError.close()
    }
}

private final class StructuredProcessLifecycle: @unchecked Sendable {
    private let pid: pid_t
    private let condition = NSCondition()
    private var result: Int32?
    private var escalationScheduled = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    init(pid: pid_t) { self.pid = pid }

    func stop() {
        condition.lock()
        if result == nil { _ = Darwin.kill(-pid, SIGTERM) }
        condition.unlock()
    }

    func terminate() {
        condition.lock()
        guard result == nil else { condition.unlock(); return }
        _ = Darwin.kill(-pid, SIGTERM)
        if !escalationScheduled {
            escalationScheduled = true
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [self] in
                condition.lock()
                // The reaper holds this lock through waitpid and result publication,
                // so a late timer can never signal a recycled PID/process group.
                if result == nil {
                    _ = Darwin.kill(-pid, SIGKILL)
                    // We still own the unreaped leader even if it moved itself
                    // out of the original group. Never signal its replacement group.
                    _ = Darwin.kill(pid, SIGKILL)
                }
                condition.unlock()
            }
        }
        condition.unlock()
    }

    func wait() -> Int32 {
        condition.lock()
        while result == nil { condition.wait() }
        let status = result!
        condition.unlock()
        return status
    }

    func afterReaping(_ continuation: CheckedContinuation<Void, Never>) {
        condition.lock()
        if result != nil {
            condition.unlock()
            continuation.resume()
        } else {
            continuations.append(continuation)
            condition.unlock()
        }
    }

    func observeExit() {
        // Capture only the lifecycle, not StructuredProcess: dropping the public
        // owner still initiates bounded termination and closes its pipe handles.
        DispatchQueue.global(qos: .utility).async { [self] in
            var information = siginfo_t()
            var observed: Int32
            repeat { observed = waitid(P_PID, id_t(pid), &information, WEXITED | WNOWAIT) }
            while observed < 0 && errno == EINTR
            let observationError = observed < 0 ? errno : 0
            condition.lock()
            var status: Int32 = 0
            var reaped: pid_t = -1
            if observationError != ECHILD {
                // WNOWAIT retains the exited leader's PID until this group is
                // signalled. Also kill residual tools when the leader exits normally.
                _ = Darwin.kill(-pid, SIGTERM)
                _ = Darwin.kill(-pid, SIGKILL)
                _ = Darwin.kill(pid, SIGKILL)
                repeat { reaped = waitpid(pid, &status, 0) } while reaped < 0 && errno == EINTR
            }
            if reaped == pid {
                let signal = status & 0x7f
                result = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            } else {
                // An external SIGCHLD handler/reaper must not own these children.
                // If ownership was already lost, never signal a potentially reused PID.
                result = 255
            }
            let pending = continuations
            continuations.removeAll()
            condition.broadcast()
            condition.unlock()
            pending.forEach { $0.resume() }
        }
    }
}

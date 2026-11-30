import AppKit
import AuthenticationServices
import WorkbenchCore

/// Retained by DesktopModel, not the settings view. Only the native login button
/// creates a session; unsolicited deep links cannot enroll a device.
@MainActor final class NativeLoginSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var authentication: ASWebAuthenticationSession?
    private var completion: CheckedContinuation<URL, Error>?
    private var anchor: NSWindow?
    private var timeout: Task<Void, Never>?
    private var cancelled = false
    private var generation = UUID()

    func login(backendOrigin: URL, allowLoopbackHTTP: Bool, window: NSWindow) async throws -> DeviceCredential {
        guard authentication == nil else { throw WorkbenchError.conflict("已有登录正在进行。") }
        let transaction = try NativeLoginTransaction(backendOrigin: backendOrigin, allowLoopbackHTTP: allowLoopbackHTTP, deviceName: String((Host.current().localizedName ?? "FDE Workbench Mac").prefix(100)))
        anchor = window; cancelled = false
        let generation = UUID(); self.generation = generation
        defer { authentication = nil; anchor = nil; timeout?.cancel(); timeout = nil }
        let callback = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                completion = continuation
                let session = ASWebAuthenticationSession(url: transaction.authorizationURL, callback: .customScheme(NativeLoginTransaction.callbackScheme)) { [weak self] url, failure in
                    Task { @MainActor in
                        guard let self, self.generation == generation else { return }
                        if let failure {
                            let error = failure as NSError
                            let cancelled = error.domain == ASWebAuthenticationSessionErrorDomain && error.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
                            self.finish(.failure(WorkbenchError.unavailable(cancelled ? "登录已取消，未连接账号。" : "系统登录窗口未能完成，请重新登录。")))
                        } else if let url { self.finish(.success(url)) }
                        else { self.finish(.failure(WorkbenchError.invalid("系统登录未返回有效回调。"))) }
                    }
                }
                session.presentationContextProvider = self
                authentication = session
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(600)) } catch { return }
                    guard self?.generation == generation else { return }
                    self?.cancel(message: "本次登录已失效，请重新开始登录。")
                }
                if !session.start() { finish(.failure(WorkbenchError.unavailable("无法打开系统登录窗口，请重试。"))) }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.cancel() } }
        guard !cancelled else { throw WorkbenchError.unavailable("登录已取消，未保存凭据。") }
        let credential = try await NativeLoginExchange().exchange(transaction, callback: callback)
        guard !cancelled else { throw WorkbenchError.unavailable("登录已取消，未保存凭据；下次请重新登录。") }
        return credential
    }
    func cancel(message: String = "登录已取消，未连接账号。") {
        cancelled = true
        finish(.failure(WorkbenchError.unavailable(message))); authentication?.cancel()
    }
    private func finish(_ result: Result<URL, Error>) {
        guard let completion else { return }
        self.completion = nil; timeout?.cancel(); timeout = nil; completion.resume(with: result)
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Set before starting; this host remains retained for the entire session.
        anchor ?? NSApp.mainWindow ?? NSWindow()
    }
}

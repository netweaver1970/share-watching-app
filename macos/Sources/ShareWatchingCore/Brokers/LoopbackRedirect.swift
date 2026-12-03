// SPDX-License-Identifier: Apache-2.0
// Catches an OAuth redirect in the app: a tiny HTTP listener on this Mac's loopback interface
// only, on a free port, answering one request on the expected path and handing back its query.
import Foundation
import Network

public final class LoopbackRedirect: @unchecked Sendable {
    private let listener: NWListener
    private let path: String
    private let queue = DispatchQueue(label: "sharewatching.redirect")
    private let lock = NSLock()
    private var ready: CheckedContinuation<UInt16, Error>?
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    public init(path: String) throws {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        p.acceptLocalOnly = true
        listener = try NWListener(using: p, on: .any)
        self.path = path
    }

    /// Starts listening; the redirect URL with the port it got.
    public func start() async throws -> URL {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.resumeReady(.failure(BrokerError.unsupported("listening for the sign-in on this Mac (no loopback port within 10 s)")))
        }
        defer { timer.cancel() }
        let port: UInt16 = try await withCheckedThrowingContinuation { c in
            lock.withLock { ready = c }
            listener.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready: self.resumeReady(.success(self.listener.port?.rawValue ?? 0))
                case .failed(let e), .waiting(let e): self.resumeReady(.failure(e))
                case .cancelled: self.resumeReady(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] c in self?.handle(c) }
            listener.start(queue: queue)
        }
        return URL(string: "http://localhost:\(port)\(path)")!
    }

    private func resumeReady(_ r: Result<UInt16, Error>) {
        let c = lock.withLock { () -> CheckedContinuation<UInt16, Error>? in defer { ready = nil }; return ready }
        c?.resume(with: r)
    }

    /// The redirect's query parameters, once the browser comes back (or a timeout).
    public func wait(seconds: Double) async throws -> [String: String] {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.finish(.failure(BrokerError.notSignedIn("the sign-in in the browser was not finished within \(Int(seconds / 60)) minutes")))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let done = lock.withLock { () -> Result<[String: String], Error>? in
                    if result == nil { waiting = c }
                    return result
                }
                if let done { c.resume(with: done) }
            }
        } onCancel: { [weak self] in self?.finish(.failure(CancellationError())) }
    }

    private func finish(_ r: Result<[String: String], Error>) {
        let c = lock.withLock { () -> CheckedContinuation<[String: String], Error>? in
            guard result == nil else { return nil }
            result = r
            defer { waiting = nil }
            return waiting
        }
        c?.resume(with: r)
    }

    public func stop() {
        listener.cancel()
        finish(.failure(CancellationError()))
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { c.cancel(); return }
            let head = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            // "GET /path?query HTTP/1.1"
            let target = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://localhost" + target)
            let ours = comps?.path == self.path
            var params: [String: String] = [:]
            for q in comps?.queryItems ?? [] { params[q.name] = q.value ?? "" }
            let body = ours
                ? "<html><body style=\"font-family:-apple-system;padding:2em\"><h2>Share Watching</h2><p>\(params["error"] == nil ? "Signed in. You can close this tab and go back to the app." : "The sign-in did not finish. Go back to the app and try again.")</p></body></html>"
                : "Not found"
            let response = "HTTP/1.1 \(ours ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            c.send(content: Data(response.utf8), completion: .contentProcessed { _ in c.cancel() })
            if ours && (params["code"] != nil || params["error"] != nil) { self.finish(.success(params)) }
        }
    }
}

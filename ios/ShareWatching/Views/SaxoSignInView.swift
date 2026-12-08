// SPDX-License-Identifier: Apache-2.0
// Signing in to Saxo on this iPhone or iPad, for Saxo prices and orders. Saxo's sign-in page opens in a
// sheet; its redirect to http://localhost (the address the Mac uses too) is caught before it
// loads, so the same developer.saxo app works here as on the Mac, with nothing to add.
// The session is this device's own: Saxo replaces the refresh token on each use, so the Mac's
// can't be shared.
import ShareWatchingCore
import SwiftUI
import WebKit

/// A broker connection that signs in through its web page (Saxo): signed in on this device or not.
/// Under Data provider keys for Saxo prices, and on the trade screen for its orders.
struct SignInRow: View {
    @Environment(PhoneModel.self) private var model
    let title: String
    /// The broker connection (nil: there is none).
    let brokerID: String?
    @State private var signedIn: Bool?
    @State private var signingIn: SaxoSignIn?
    @State private var message: String?

    var broker: (any BrowserSignIn)? { brokerID.flatMap { model.broker($0) as? any BrowserSignIn } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if broker == nil {
                LabeledContent(title) { Text("No Saxo connection").foregroundStyle(.secondary) }
            } else {
                LabeledContent(title) {
                    switch signedIn {
                    case true?:
                        Menu {
                            Button("Sign Out on This Device", role: .destructive) {
                                Task { if let brokerID { await model.signOut(broker: brokerID) }; await check() }
                            }
                        } label: {
                            Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    case false?:
                        Button("Sign in…") { start() }
                    case nil:
                        ProgressView()
                    }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
        }
        .task(id: "\(model.secretsRevision)|\(brokerID ?? "")") { await check() }
        .sheet(item: $signingIn) { s in
            SaxoSignInSheet(signIn: s) { reply in
                signingIn = nil
                Task { await finish(s, reply) }
            }
        }
    }

    /// The redirect the Mac sends too: http://localhost on a port, with the registration's path
    /// ("/" when it has none). Saxo accepts any port for localhost; nothing listens on it here,
    /// the sheet catches the redirect before it loads.
    static func loopback(_ template: URL) -> URL {
        URL(string: "http://localhost:51123" + (template.path.isEmpty ? "/" : template.path))!
    }

    func check() async {
        signedIn = await broker?.isSignedIn() ?? false
    }

    func start() {
        message = nil
        guard let b = broker else { return }
        let state = UUID().uuidString
        do {
            let redirect = Self.loopback(b.redirectTemplate)
            let (url, verifier) = try b.signInRequest(redirect: redirect, state: state)
            signingIn = SaxoSignIn(url: url, redirect: redirect, state: state, verifier: verifier)
        } catch {
            message = error.localizedDescription
        }
    }

    /// The page's answer: the code is exchanged for this device's session.
    func finish(_ s: SaxoSignIn, _ reply: [String: String]?) async {
        guard let reply, let b = broker else { return }
        let name = b.displayName
        do {
            // Only an answer to this sign-in counts (its state), an error included.
            guard reply["state"] == s.state else { throw BrokerError.notSignedIn("\(name): the answer did not match this sign-in") }
            if let e = reply["error"] { throw BrokerError.notSignedIn("\(name): \(reply["error_description"] ?? e)") }
            guard let code = reply["code"] else { throw BrokerError.notSignedIn("\(name): no code in the answer") }
            _ = try await b.completeSignIn(code: code, verifier: s.verifier, redirect: s.redirect)
            model.saxoSessionChanged()
        } catch let e as BrokerError {
            if case .notSignedIn(let m) = e { message = m } else { message = e.localizedDescription }
        } catch {
            message = error.localizedDescription
        }
        await check()
    }
}

struct SaxoSignIn: Identifiable {
    var url: URL
    var redirect: URL
    var state: String
    var verifier: String
    var id: String { state }
}

/// Saxo's sign-in page; hands back the redirect's query (nil when cancelled).
struct SaxoSignInSheet: View {
    let signIn: SaxoSignIn
    let done: ([String: String]?) -> Void

    var body: some View {
        NavigationStack {
            SaxoWebView(url: signIn.url, redirect: signIn.redirect, done: done)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to Saxo")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
                }
        }
    }
}

struct SaxoWebView: UIViewRepresentable {
    let url: URL
    let redirect: URL
    let done: ([String: String]?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(redirect: redirect, done: done) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let redirect: URL
        let done: ([String: String]?) -> Void
        private var answered = false

        init(redirect: URL, done: @escaping ([String: String]?) -> Void) {
            self.redirect = redirect
            self.done = done
        }

        /// The redirect to the registered URL (any port, as on the Mac): caught, never loaded.
        static func isRedirect(_ url: URL, to redirect: URL) -> Bool {
            let local = ["localhost", "127.0.0.1"]
            guard url.scheme == redirect.scheme, let h = url.host, local.contains(h) || h == redirect.host else { return false }
            let want = redirect.path.isEmpty ? "/" : redirect.path, got = url.path.isEmpty ? "/" : url.path
            return want == got
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, Self.isRedirect(url, to: redirect) else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard !answered else { return }
            answered = true
            var reply: [String: String] = [:]
            for q in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { reply[q.name] = q.value ?? "" }
            done(reply)
        }
    }
}

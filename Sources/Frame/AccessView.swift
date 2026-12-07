#if os(iOS)
import SwiftUI
import WebKit
#if SWIFT_PACKAGE
import FrameCore
#endif

struct AccessChallenge: Identifiable {
    let id = UUID()
    let url: URL
    let relay: Bool
}

@MainActor struct AccessLoginView: View {
    let challenge: AccessChallenge
    let api: FrameAPI
    let completion: ([HTTPCookie]) -> Void
    let cancel: () -> Void
    @State private var error: String?
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("Sign in to Cloudflare Access for \(challenge.url.host ?? "Frame").")
                    .font(.footnote).foregroundStyle(.secondary).padding()
                if let error { Text(error).foregroundStyle(.red).padding() }
                AccessWebView(target: challenge.url, initialCookies: api.cookies(for: challenge.url), completion: completion,
                              failure: { error = $0 })
            }
            .navigationTitle("Secure connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
        .interactiveDismissDisabled()
    }
}

// WebKit is used only for the Access identity-provider flow. The app and player are native.
@MainActor struct AccessWebView: UIViewRepresentable {
    let target: URL
    let initialCookies: [HTTPCookie]
    let completion: ([HTTPCookie]) -> Void
    let failure: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        Task { @MainActor in
            for cookie in initialCookies { await config.websiteDataStore.httpCookieStore.setCookie(cookie) }
            web.load(URLRequest(url: target))
        }
        return web
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: AccessWebView
        var completed = false
        init(_ parent: AccessWebView) { self.parent = parent }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, url.scheme == "https" || url.absoluteString == "about:blank" else {
                parent.failure("The identity provider requested an unsupported sign-in link.")
                decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !completed, let url = webView.url, url.scheme == parent.target.scheme,
                  url.host == parent.target.host, url.port == parent.target.port, url.path == parent.target.path,
                  url.query == parent.target.query else { return }
            completed = true
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                Task { @MainActor in self.parent.completion(cookies) }
            }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.failure("Sign-in could not load. Check your connection and retry.") }
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, navigationAction.request.url?.scheme == "https" { webView.load(navigationAction.request) }
            return nil
        }
    }
}

#endif

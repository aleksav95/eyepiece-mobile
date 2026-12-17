// The site in a web view. Links that leave it open in Safari.
import SwiftUI
import WebKit

struct WebScreen: UIViewRepresentable {
    let bridge: NativeBridge

    func makeCoordinator() -> Coordinator { Coordinator(bridge) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(WebSite(), forURLScheme: WebSite.scheme)
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "tinkerglass")
        #if DEBUG
        // the page's errors in Xcode's console
        config.userContentController.add(PageLog(), name: "log")
        config.userContentController.addUserScript(WKUserScript(source: """
            for (const k of ["error", "unhandledrejection"]) addEventListener(k, (e) => webkit.messageHandlers.log.postMessage(
              `${k}: ${e.message ?? e.reason?.stack ?? e.reason ?? ""} ${e.filename ?? e.target?.src ?? ""}:${e.lineno ?? ""}`), true);
            const ce = console.error; console.error = (...a) => { webkit.messageHandlers.log.postMessage(a.map(String).join(" ")); ce(...a); };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #endif
        let v = WKWebView(frame: .zero, configuration: config)
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        v.allowsBackForwardNavigationGestures = true
        v.isOpaque = false
        v.backgroundColor = .clear
        #if DEBUG
        v.isInspectable = true
        #endif
        v.load(URLRequest(url: WebSite.start))
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let bridge: NativeBridge
        init(_ b: NativeBridge) { bridge = b }

        func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            // the panels' frames are documents the site writes itself; they go nowhere else
            if let f = action.targetFrame, !f.isMainFrame { return url.scheme == "about" ? .allow : .cancel }
            if url.scheme == WebSite.scheme, url.host == "app" { return .allow }
            if action.navigationType == .linkActivated, ["https", "http", "mailto"].contains(url.scheme) { await UIApplication.shared.open(url) }
            return .cancel
        }

        /// target=_blank
        func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.sourceFrame.isMainFrame, let url = action.request.url, ["https", "http"].contains(url.scheme) { UIApplication.shared.open(url) }
            return nil
        }

        func webView(_ v: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { bridge.reset() }

        /// iOS ended the page's process (memory): load it again, it finds the goggles itself.
        func webViewWebContentProcessDidTerminate(_ v: WKWebView) { v.reload() }
    }
}

#if DEBUG
private final class PageLog: NSObject, WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { NSLog("page: %@", String(describing: m.body)) }
}
#endif

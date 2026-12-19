import AppKit
import WebKit

/// Short-lived child of iqiyipublic.py. Never shares the main application's login store.
@main @MainActor
final class MetadataReader: NSObject, WKNavigationDelegate {
    private let page: URL
    private let web: WKWebView

    init(page: URL) {
        self.page = page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 2, let url = URL(string: args[1]), PublicPage.accepts(url) else {
            finish()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let reader = MetadataReader(page: url)
        reader.web.load(URLRequest(url: url, timeoutInterval: 12))
        DispatchQueue.main.asyncAfter(deadline: .now() + 16) { finish() }
        withExtendedLifetime(reader) { app.run() }
    }

    private static func finish(_ result: [String: Any] = ["error": "unavailable"]) -> Never {
        let data = try? JSONSerialization.data(withJSONObject: result)
        let fallback = Data(#"{"error":"unavailable"}"#.utf8)
        FileHandle.standardOutput.write(data.flatMap { $0.count <= 6000 ? $0 : nil } ?? fallback)
        exit(0)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // No off-site redirects, new windows or embedded login flows.
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == page ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        inspect()
    }

    private func inspect() {
        guard web.url == page else { Self.finish() }
        web.evaluateJavaScript(PublicPage.inspection) { [weak self] value, _ in
            guard let self, self.web.url == self.page else { Self.finish() }
            if var result = value as? [String: Any], !result.isEmpty {
                if result["error"] != nil { Self.finish(["error": "restricted"]) }
                result["url"] = self.page.absoluteString
                Self.finish(result)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.inspect() }
        }
    }
}

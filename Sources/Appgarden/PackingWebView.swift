import SwiftUI
import WebKit

struct PackingWebView: NSViewRepresentable {
    let pageURL: URL

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        load(pageURL, in: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if nsView.url != pageURL {
            load(pageURL, in: nsView)
        }
    }

    private func load(_ url: URL, in webView: WKWebView) {
        guard url.isFileURL,
              FileManager.default.isReadableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile) == true else {
            webView.loadHTMLString(
                "<meta name='viewport' content='width=device-width'><p>このアプリを読み込めませんでした。</p>",
                baseURL: nil
            )
            return
        }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}

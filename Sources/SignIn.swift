import AppKit
import WebKit

@MainActor
final class SignIn: NSObject, NSWindowDelegate, WKNavigationDelegate {
    private let window: NSWindow
    private let webView: WKWebView
    private var completing = false
    private let completion: ([SessionCookie]?) -> Void

    init(completion: @escaping ([SessionCookie]?) -> Void) {
        self.completion = completion
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 700),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "Sign In · chat.waibee.com"
        window.contentView = webView
        window.center()
        webView.navigationDelegate = self
        webView.load(URLRequest(url: URL(string: "https://chat.waibee.com/")!))
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        webView.navigationDelegate = nil
        webView.stopLoading()
        completion(nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        guard let url = action.request.url, url.scheme == "https" else {
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame == nil && action.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(action.targetFrame == nil ? .cancel : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard response.isForMainFrame, let url = response.response.url,
              url.scheme == "https", url.host == "chat.waibee.com", url.port == nil,
              url.path == "/auth/success", (response.response as? HTTPURLResponse)?.statusCode == 200 else {
            decisionHandler(.allow)
            return
        }
        completing = true
        decisionHandler(.cancel)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        if #available(macOS 27, *) {
            store.getCookies(for: BalanceAPI.profileURL) { [weak self] in self?.finish($0) }
        } else {
            store.getAllCookies { [weak self] in self?.finish($0) }
        }
    }

    private func finish(_ cookies: [HTTPCookie]) {
        guard window.isVisible else { return }
        let session = cookies.compactMap(SessionCookie.init).filter {
            BalanceAPI.profileURL.path.hasPrefix($0.path) && $0.httpCookie != nil
        }
        guard !session.isEmpty else { return failed() }
        window.delegate = nil
        window.close()
        completion(session)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        window.title = "Sign In · " + (webView.url?.host ?? "Waibee")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        if completing { return }
        failed()
    }

    private func failed() {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Could not complete sign-in"
        alert.informativeText = "Try again or use Connect session… from the menu to connect manually."
        alert.beginSheetModal(for: window) { [weak self] _ in self?.window.close() }
    }
}

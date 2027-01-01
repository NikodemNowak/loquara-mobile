import UIKit
import WebKit

/// iOS refuses its audio interfaces to keyboards, but web pages record in a process of WebKit. So a page
/// in an unnoticeable web view opens the microphone and passes the samples on.
///
/// `view` has to stay on the screen, as WebKit does not let hidden pages record.
@MainActor
final class WebMicrophone: KeyboardMicrophone {
    static let page = URL(string: "loquara-microphone://keyboard/microphone.html")!

    var onEvent: (MicrophoneEvent) -> Void = { _ in }
    /// Made only when somebody asks for it, as WebKit starts processes of its own for it.
    private(set) lazy var view = makeView()

    private let handler = PageHandler()
    private var isReady = false
    private var isWanted = false
    nonisolated(unsafe) private var heartbeat: Timer?

    private func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // Pages may record only in a secure context, which a page with its own scheme is.
        configuration.setURLSchemeHandler(handler, forURLScheme: Self.page.scheme!)
        configuration.userContentController.add(handler, name: "microphone")
        #if targetEnvironment(simulator)
            // The simulator would otherwise give pages a test tone.
            if configuration.preferences.responds(to: NSSelectorFromString("_setMockCaptureDevicesEnabled:")) {
                configuration.preferences.setValue(false, forKey: "mockCaptureDevicesEnabled")
            }
        #endif
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.uiDelegate = handler
        view.navigationDelegate = handler
        handler.onMessage = { [weak self] in self?.receive($0) }
        handler.onCrash = { [weak self] in self?.reload() }
        view.load(URLRequest(url: Self.page))
        return view
    }

    deinit {
        heartbeat?.invalidate()
    }

    func start() {
        isWanted = true
        if isReady { startPage() } else { _ = view }
    }

    func stop() {
        guard isWanted else { return }
        isWanted = false
        heartbeat?.invalidate()
        view.evaluateJavaScript("stop()")
    }

    private func startPage() {
        view.evaluateJavaScript("void start()")
        heartbeat?.invalidate()
        heartbeat = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak view] _ in
            MainActor.assumeIsolated { view?.evaluateJavaScript("beat()") }
        }
    }

    private func receive(_ message: Any) {
        if (message as? [String: String])?["event"] == "ready" {
            isReady = true
            if isWanted { startPage() }
            return
        }
        guard isWanted, let event = MicrophoneEvent(message: message) else { return }
        if case .stopped = event {
            isWanted = false
            heartbeat?.invalidate()
        }
        onEvent(event)
    }

    private func reload() {
        isReady = false
        view.load(URLRequest(url: Self.page))
        guard isWanted else { return }
        isWanted = false
        heartbeat?.invalidate()
        onEvent(.stopped(reason: "crashed"))
    }
}

/// Apart from `WebMicrophone`, because the web view keeps its handlers alive.
private final class PageHandler: NSObject, WKURLSchemeHandler, WKScriptMessageHandler, WKUIDelegate,
    WKNavigationDelegate
{
    var onMessage: (Any) -> Void = { _ in }
    var onCrash: () -> Void = {}

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard
            let url = task.request.url,
            let file = Bundle(for: Self.self).url(forResource: url.lastPathComponent, withExtension: nil),
            let content = try? Data(contentsOf: file)
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let type = url.pathExtension == "js" ? "text/javascript" : "text/html"
        task.didReceive(
            URLResponse(url: url, mimeType: type, expectedContentLength: content.count, textEncodingName: "utf-8")
        )
        task.didReceive(content)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage(message.body)
    }

    /// iOS has already asked the user on behalf of the app.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(origin.protocol == WebMicrophone.page.scheme && type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onCrash()
    }
}

import AppKit
import WebKit

final class MailModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["miwa-toolbar": ExactNativeFactory { MailToolbar($0, $1) },
         "miwa-list": ExactNativeFactory { try MailList($0, $1) },
         "miwa-empty": ExactNativeFactory { MailPlaceholder($0, $1) },
         "miwa-address": ExactNativeFactory { MailAddressView($0, $1) },
         "miwa-tabs": ExactNativeFactory { MailTabs($0, $1) },
         "miwa-message": ExactNativeFactory { props, events in
            MailView(props: props, events: events)
        }]
    }
}

let exactModule: ExactModule.Type = MailModule.self

private final class MailNavigation: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if action.navigationType == .linkActivated,
           ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
    }
}

private final class HeightObserver: NSObject, WKScriptMessageHandler {
    let events: ExactNativeEvents
    init(_ events: ExactNativeEvents) { self.events = events }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let height = message.body as? Double, height.isFinite, height > 0 else { return }
        events.intrinsicSize(CGSize(width: 1, height: min(height + 16, 2400)))
    }
}

private final class MailView: ExactNativeInstance {
    private let web: WKWebView
    private let navigation = MailNavigation()
    private var rendered: String?
    override var view: ExactNativeView { web }

    init(props: [String: String], events: ExactNativeEvents) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Only the isolated sizing script runs. Email content cannot access this channel.
        let scripts = config.userContentController
        scripts.add(HeightObserver(events), contentWorld: .defaultClient, name: "height")
        let measure = """
        new ResizeObserver(() => {
          window.webkit.messageHandlers.height.postMessage(Math.ceil(document.body.getBoundingClientRect().height));
        }).observe(document.body);
        """
        scripts.addUserScript(WKUserScript(source: measure, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true, in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: config)
        super.init(events: events)
        web.navigationDelegate = navigation
        render(props)
    }

    override func setProps(_ props: [String: String]) throws { render(props) }

    private func render(_ props: [String: String]) {
        let images = props["remote"] == "true" ? "data: https: http:" : "data:"
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(images); style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
        <meta name="referrer" content="no-referrer">
        <style>body { font: 14px -apple-system, sans-serif; line-height: 1.5; overflow-wrap: anywhere; }
        img { max-width: 100%; height: auto; }</style></head>
        <body>\(props["content"] ?? "")</body></html>
        """
        guard html != rendered else { return }
        rendered = html
        web.loadHTMLString(html, baseURL: nil)
    }

    override func destroy() {
        web.stopLoading()
        web.navigationDelegate = nil
    }
}

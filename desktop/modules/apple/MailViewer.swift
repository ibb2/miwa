import AppKit
import WebKit

final class MailModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["miwa-toolbar": ExactNativeFactory { MailToolbar($0, $1) },
         "miwa-avatar": ExactNativeFactory { SenderAvatar($0, $1) },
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

private func inlineImages(_ props: [String:String]) -> [String:String] {
    guard let json = props["inlineData"], !json.isEmpty else { return [:] }
    return (try? JSONDecoder().decode([String:String].self, from: Data(json.utf8))) ?? [:]
}

private final class SenderAvatar: ExactNativeInstance {
    private static let session = URLSession(configuration: .ephemeral)
    private static let cache = NSCache<NSString, NSImage>()
    private let image = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private let container = NSView(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
    private var task: URLSessionDataTask?
    private var current = ""
    override var view: NSView { container }

    init(_ props: [String:String], _ events: ExactNativeEvents) {
        super.init(events: events)
        container.wantsLayer = true
        container.layer?.cornerRadius = 19
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.89, blue: 0.87, alpha: 1).cgColor
        initials.frame = NSRect(x: 0, y: 10, width: 38, height: 18)
        initials.alignment = .center
        initials.font = .systemFont(ofSize: 13, weight: .semibold)
        initials.textColor = NSColor(srgbRed: 0.55, green: 0.32, blue: 0.28, alpha: 1)
        container.addSubview(initials)
        image.frame = container.bounds
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.backgroundColor = NSColor.white.cgColor
        image.isHidden = true
        container.addSubview(image)
        setProps(props)
    }

    override func setProps(_ props: [String:String]) {
        initials.stringValue = props["initials"] ?? ""
        var src = props["logo"] ?? ""
        if src.hasPrefix("cid:") {
            src = inlineImages(props)[(props["mailId"] ?? "") + ":" + src.dropFirst(4)] ?? ""
        }
        let embedded = src.hasPrefix("data:image/")
        if !embedded && props["remote"] != "true" { src = "" }
        guard src != current else { return }
        task?.cancel()
        current = src
        image.isHidden = true
        guard !src.isEmpty else { return }
        if let cached = Self.cache.object(forKey: src as NSString) {
            image.image = cached
            image.isHidden = false
            return
        }
        if embedded, let comma = src.firstIndex(of: ","),
           let data = Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters) {
            image.image = NSImage(data: data)
            image.isHidden = image.image == nil
            return
        }
        guard let url = URL(string: src), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        let key = src
        task = Self.session.dataTask(with: url) { [weak self] data, response, _ in
            guard response?.mimeType?.hasPrefix("image/") == true, let data else { return }
            DispatchQueue.main.async {
                guard let self, self.current == key, let icon = NSImage(data: data) else { return }
                Self.cache.setObject(icon, forKey: key as NSString, cost: data.count)
                self.image.image = icon
                self.image.isHidden = false
            }
        }
        task?.resume()
    }

    override func destroy() { task?.cancel() }
}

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
    private var previous: CGFloat = 0
    let events: ExactNativeEvents
    init(_ events: ExactNativeEvents) { self.events = events }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let height = message.body as? Double, height.isFinite, height > 0 else { return }
        guard height != previous else { return }
        previous = height
        events.intrinsicSize(CGSize(width: 1, height: height + 16))
    }
}

private final class MailView: ExactNativeInstance {
    private let web: WKWebView
    private let navigation = MailNavigation()
    private var rendered: String?
    private var wheelMonitor: Any?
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
        const measure = () => {
          const body = document.body;
          window.webkit.messageHandlers.height.postMessage(Math.ceil(Math.max(body.scrollHeight, body.getBoundingClientRect().height)));
        };
        new ResizeObserver(measure).observe(document.body);
        document.addEventListener('load', measure, true);
        measure();
        """
        scripts.addUserScript(WKUserScript(source: measure, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true, in: .defaultClient))
        web = WKWebView(frame: .zero, configuration: config)
        super.init(events: events)
        web.navigationDelegate = navigation
        // WebKit normally consumes wheel events in its own scroll view.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak web] event in
            guard let web, let window = web.window, window === event.window,
                  web.visibleRect.contains(web.convert(event.locationInWindow, from: nil)),
                  let page = web.enclosingScrollView else { return event }
            page.scrollWheel(with: event)
            return nil
        }
        render(props)
    }

    override func setProps(_ props: [String: String]) throws { render(props) }

    private func render(_ props: [String: String]) {
        let images = props["remote"] == "true" ? "data: https: http:" : "data:"
        var content = props["content"] ?? ""
        if content.contains("cid:"), let id = props["mailId"] {
            let prefix = id + ":"
            for (key, data) in inlineImages(props) where key.hasPrefix(prefix) {
                content = content.replacingOccurrences(of: "cid:" + key.dropFirst(prefix.count), with: data)
            }
        }
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(images); style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
        <meta name="referrer" content="no-referrer">
        <style>body { font: 14px -apple-system, sans-serif; line-height: 1.5; overflow-wrap: anywhere; }
        html, body { overflow: hidden !important; height: auto !important; min-height: 0 !important; }
        body { display: flow-root; margin: 8px !important; }
        img { max-width: 100%; height: auto; } table { max-width: 100%; }</style></head>
        <body>\(content)</body></html>
        """
        guard html != rendered else { return }
        rendered = html
        web.loadHTMLString(html, baseURL: nil)
    }

    override func destroy() {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        web.stopLoading()
        web.navigationDelegate = nil
    }
}

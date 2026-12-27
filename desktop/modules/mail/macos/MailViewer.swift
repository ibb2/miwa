import ExactAppModules
import AppKit
import WebKit

final class MailModule: ExactModule {
    let worker = MailWorker()
    override class var views: [String: ExactNativeFactory] {
        ["miwa-toolbar": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in MailToolbar(props, events) },
         "miwa-avatar": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in SenderAvatar(props, events) },
         "miwa-gatekeeper": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in try GatekeeperView(props, events) },
         "miwa-list": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in try MailList(props, events) },
         "miwa-empty": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in MailPlaceholder(props, events) },
         "miwa-address": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in MailAddressView(props, events) },
         "miwa-tabs": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in MailTabs(props, events) },
         "miwa-message": ExactNativeFactory(for: MailModule.self, firstFrame: true) { _, props, events in
            MailView(props: props, events: events)
        }]
    }
}


func imageMap(_ json: String?) -> [String:String] {
    guard let json, !json.isEmpty else { return [:] }
    return (try? JSONDecoder().decode([String:String].self, from: Data(json.utf8))) ?? [:]
}

private final class SenderAvatar: ExactNativeInstance {
    private let icon = SenderIconView()
    override var view: NSView { icon }

    init(_ props: [String:String], _ events: ExactNativeEvents) {
        super.init(events: events)
        setProps(props)
    }

    override func setProps(_ props: [String:String]) {
        let profile = imageMap(props["portraits"])[props["address"] ?? ""]
        let src = props["remote"] == "true" ? (profile ?? props["logo"] ?? "") : ""
        icon.update(initials: props["initials"] ?? "", source: src)
    }

    override func destroy() { icon.cancel() }
}

final class SenderIconView: NSView {
    private static let session = URLSession(configuration: .ephemeral)
    private static let cache = NSCache<NSString, NSImage>()
    private let image = NSImageView()
    private let initials = NSTextField(labelWithString: "")
    private var task: URLSessionDataTask?
    private var current = ""

    init(size: CGFloat = 38) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.89, blue: 0.87, alpha: 1).cgColor
        initials.frame = NSRect(x: 0, y: (size - 18) / 2, width: size, height: 18)
        initials.alignment = .center
        initials.font = .systemFont(ofSize: min(13, size * 0.4), weight: .semibold)
        initials.textColor = NSColor(srgbRed: 0.55, green: 0.32, blue: 0.28, alpha: 1)
        addSubview(initials)
        image.frame = bounds
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.backgroundColor = NSColor.white.cgColor
        image.isHidden = true
        addSubview(image)
    }

    required init?(coder: NSCoder) { nil }

    func update(initials text: String, source src: String) {
        initials.stringValue = text
        guard src != current else { return }
        task?.cancel()
        current = src
        image.isHidden = true
        task = Self.load(src) { [weak self] icon in
            guard let self, self.current == src else { return }
            self.image.image = icon
            self.image.isHidden = false
        }
    }

    static func load(_ src: String, completion: @escaping @MainActor (NSImage) -> Void) -> URLSessionDataTask? {
        guard !src.isEmpty else { return nil }
        if let cached = cache.object(forKey: src as NSString) {
            completion(cached)
            return nil
        }
        guard let url = URL(string: src), url.scheme == "https" else { return nil }
        let task = session.dataTask(with: url) { data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response?.mimeType?.hasPrefix("image/") == true, let data else { return }
            DispatchQueue.main.async {
                guard let icon = NSImage(data: data) else { return }
                cache.setObject(icon, forKey: src as NSString, cost: data.count)
                completion(icon)
            }
        }
        task.resume()
        return task
    }

    func cancel() { task?.cancel() }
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

@MainActor private final class HeightObserver: NSObject, WKScriptMessageHandler {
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
            for (key, data) in imageMap(props["inlineData"]) where key.hasPrefix(prefix) {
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

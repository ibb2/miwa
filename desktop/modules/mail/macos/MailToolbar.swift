import ExactAppModules
import AppKit
import SwiftUI

// The attachment view stays mounted across navigation so the search editor keeps focus.
private final class ToolbarAnchor: NSView {
    var attach: ((NSWindow) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { attach?(window) }
    }
}

// Keep the count visible and current while the pointer rests on the ring.
private final class DownloadRing: NSProgressIndicator {
    private let count = NSTextField(labelWithString: "")
    private let tip = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        style = .spinning
        controlSize = .small
        isDisplayedWhenStopped = true
        setAccessibilityLabel("Inbox download")
        tip.isOpaque = false
        tip.backgroundColor = .clear
        tip.hasShadow = true
        tip.ignoresMouseEvents = true
        tip.animationBehavior = .none
        tip.isReleasedWhenClosed = false
        let surface = NSVisualEffectView()
        surface.material = .toolTip
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 8
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.addSubview(count)
        tip.contentView = surface
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    func update(completed: Int, total: Int) {
        isIndeterminate = total == 0
        let text: String
        if total > 0 {
            stopAnimation(nil)
            maxValue = Double(total)
            doubleValue = Double(completed)
            let unit = total == 1 ? "email" : "emails"
            text = "\(completed.formatted()) of \(total.formatted()) \(unit) downloaded"
        } else {
            text = "Preparing download…"
            startAnimation(nil)
        }
        setAccessibilityValueDescription(text)
        let label = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor
        ])
        if total > 0 {
            let prefix = "\(completed.formatted()) of \(total.formatted())"
            label.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                               range: NSRange(location: 0, length: prefix.utf16.count))
        }
        count.attributedStringValue = label
        count.sizeToFit()
        count.setFrameOrigin(NSPoint(x: 9, y: 6))
        if tip.isVisible { positionTip() }
    }

    private func positionTip() {
        guard let window else { return }
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let size = NSSize(width: count.frame.width + 18, height: count.frame.height + 12)
        let x = max(window.frame.minX + 8, anchor.midX - size.width / 2)
        tip.setFrame(NSRect(x: x.rounded(), y: (anchor.minY - size.height - 12).rounded(),
                            width: size.width, height: size.height), display: true)
    }

    override func mouseEntered(with event: NSEvent) {
        guard let window, tip.parent == nil else { return }
        tip.appearance = window.effectiveAppearance
        positionTip()
        window.addChildWindow(tip, ordered: .above)
    }

    private func hideTip() {
        tip.parent?.removeChildWindow(tip)
        tip.orderOut(nil)
    }

    override func mouseExited(with event: NSEvent) { hideTip() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hideTip() }
        super.viewWillMove(toWindow: newWindow)
    }
}

private struct GatekeeperButton: View {
    let count: Int
    let action: () -> Void

    private var button: some View {
        Button(action: action) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 16))
                .frame(width: 24, height: 24)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                button.buttonStyle(.glass)
            } else {
                button.buttonStyle(.bordered)
            }
        }
        .frame(width: 36, height: 36)
        .padding(.vertical, 2)
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text(String(count))
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(.black, in: Capsule())
                    .fixedSize()
                    .offset(x: 2)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Gatekeeper")
        .accessibilityValue(String(count))
    }
}

final class MailToolbar: ExactNativeInstance {
    private let anchor = ToolbarAnchor()
    private let controller: ToolbarController
    override var view: NSView { anchor }
    init(_ props: [String:String], _ events: ExactNativeEvents) {
        controller = ToolbarController(events)
        super.init(events: events)
        anchor.attach = { [weak controller] in controller?.install(in: $0) }
        setProps(props)
    }
    override func setProps(_ props: [String:String]) { controller.update(props) }
    override func destroy() { controller.close() }
}

@MainActor final class ToolbarController: NSObject, NSToolbarDelegate {
    private let events: ExactNativeEvents
    private weak var window: NSWindow?
    private var settings: NSWindow?
    private var menuItem: NSMenuItem?
    private var props = [String:String]()
    private var search: NSSearchField?
    private var findMonitor: Any?
    private var pictureTasks: [URLSessionDataTask] = []
    private var profileImages: [String: NSImage] = [:]
    private var accounts: [String] { (props["accounts"] ?? "").split(separator: "\n").map(String.init) }
    private var detail: Bool { props["detail"] == "true" }
    private var gate: Bool { props["gate"] == "true" }
    private var busy: Bool { props["busy"] == "true" }
    private var downloading: Bool { props["downloading"] == "true" }
    init(_ events: ExactNativeEvents) { self.events = events }

    func install(in window: NSWindow) {
        self.window = window
        updateTitle()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        if let menu = NSApp.mainMenu?.items.first?.submenu, menuItem == nil {
            let entry = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
            entry.target = self
            menu.insertItem(entry, at: min(2, menu.items.count))
            menuItem = entry
        }
        if findMonitor == nil {
            findMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.window?.isKeyWindow == true,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers == "f",
                      let item = self.window?.toolbar?.items.first(where: { $0 is NSSearchToolbarItem }) as? NSSearchToolbarItem
                else { return event }
                item.beginSearchInteraction()
                item.searchField.selectText(nil)
                return nil
            }
        }
        rebuild()
    }

    func close() {
        if let menuItem { menuItem.menu?.removeItem(menuItem) }
        if let findMonitor { NSEvent.removeMonitor(findMonitor) }
        pictureTasks.forEach { $0.cancel() }
        settings?.close()
        window?.toolbar = nil
    }

    private func updateTitle() {
        guard let window else { return }
        let subject = props["readingTitle"] ?? ""
        window.title = subject.isEmpty ? "Miwa" : subject
        window.titleVisibility = subject.isEmpty ? .hidden : .visible
    }

    func update(_ next: [String:String]) {
        let old = props
        props = next
        if old["accountPictures"] != next["accountPictures"] {
            loadAccountPictures()
        }
        if old["readingTitle"] != next["readingTitle"] { updateTitle() }
        if let host = settings?.contentView as? NSHostingView<MailSettings> {
            host.rootView = MailSettings(props: props, events: events)
        }
        var layout = ["gate", "detail"]
        if detail { layout += ["read", "pinned", "done", "busy"] }
        else if gate { layout += ["blocked", "pending", "deniedCount", "busy"] }
        if layout.contains(where: { old[$0] != next[$0] }) {
            rebuild()
            return
        }
        if let bar = window?.toolbar {
            if !detail && !gate { updateInbox(bar, previous: old) }
            if ["downloading", "downloaded", "downloadTotal"].contains(where: { old[$0] != next[$0] }) {
                updateProgress(bar)
            }
        }
        if let search, old["account"] != next["account"] || old["query"] != next["query"] {
            let query = next["query"] ?? ""
            if search.stringValue != query { search.stringValue = query }
        }
    }

    private func loadAccountPictures() {
        pictureTasks.forEach { $0.cancel() }
        let pictures = imageMap(props["accountPictures"])
        profileImages.removeAll()
        pictureTasks = pictures.compactMap { email, url in
            SenderIconView.load(url) { [weak self] photo in
                guard let self, imageMap(self.props["accountPictures"])[email] == url else { return }
                let icon = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
                    NSBezierPath(ovalIn: rect).addClip()
                    photo.draw(in: rect)
                    return true
                }
                icon.accessibilityDescription = "Profile photo for " + email
                self.profileImages[email] = icon
                if let group = self.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "accounts" }) as? NSToolbarItemGroup,
                   let index = self.accounts.firstIndex(of: email), group.subitems.indices.contains(index + 1) {
                    group.subitems[index + 1].image = icon
                }
            }
        }
    }

    private var accountIndex: Int {
        (accounts.firstIndex(of: props["account"] ?? "") ?? -1) + 1
    }

    // Keep the search field mounted when the mailbox or its sync state changes.
    private func updateInbox(_ bar: NSToolbar, previous: [String:String]) {
        if previous["accounts"] != props["accounts"],
           let index = bar.items.firstIndex(where: { $0.itemIdentifier.rawValue == "accounts" }) {
            bar.removeItem(at: index)
            bar.insertItem(withItemIdentifier: .init("accounts"), at: index)
        }
        for item in bar.items {
            switch item.itemIdentifier.rawValue {
            case "accounts" where previous["account"] != props["account"]:
                (item as? NSToolbarItemGroup)?.selectedIndex = accountIndex
            case "showDone" where previous["showDone"] != props["showDone"]:
                updateShowDone(item)
            case "gate" where previous["pending"] != props["pending"]:
                updateGateButton(item)
            default: break
            }
        }
    }

    private func updateProgress(_ bar: NSToolbar) {
        let progress = NSToolbarItem.Identifier("progress")
        if let index = bar.items.firstIndex(where: { $0.itemIdentifier == progress }) {
            if !downloading {
                bar.removeItem(at: index)
            } else if let ring = bar.items[index].view as? DownloadRing {
                configureProgress(ring)
            }
        } else if downloading {
            let index = bar.items.firstIndex(where: { $0.itemIdentifier == .flexibleSpace }) ?? 1
            bar.insertItem(withItemIdentifier: progress, at: min(index, bar.items.count))
        }
    }

    private func configureProgress(_ ring: DownloadRing) {
        ring.update(completed: Int(props["downloaded"] ?? "") ?? 0,
                    total: Int(props["downloadTotal"] ?? "") ?? 0)
    }

    private func updateShowDone(_ item: NSToolbarItem) {
        let active = props["showDone"] == "true"
        item.toolTip = active ? "Hide Done" : "Show Done"
        if #available(macOS 26, *) {
            item.style = active ? .prominent : .plain
        } else {
            item.image = NSImage(systemSymbolName: active ? "checkmark.circle.fill" : "checkmark",
                                 accessibilityDescription: item.toolTip)
        }
    }

    private func updateGateButton(_ item: NSToolbarItem) {
        let count = Int(props["pending"] ?? "") ?? 0
        item.toolTip = count > 0 ? "Gatekeeper (\(count))" : "Gatekeeper"
        // A standard toolbar item needs no hosting view until it has a badge.
        if count == 0 {
            item.view = nil
            item.image = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: "Gatekeeper")
            item.isBordered = true
            return
        }
        item.isBordered = false
        let button = GatekeeperButton(count: count) { [events] in events.message("gate") }
        if let host = item.view as? NSHostingView<GatekeeperButton> {
            host.rootView = button
        } else {
            item.view = NSHostingView(rootView: button)
        }
    }

    @objc private func openSettings() {
        if settings == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                                 styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
            panel.title = "Settings"
            panel.minSize = NSSize(width: 600, height: 440)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: MailSettings(props: props, events: events))
            panel.setContentSize(NSSize(width: 720, height: 560))
            panel.center()
            panel.setFrameAutosaveName("MiwaSettingsWindow")
            settings = panel
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    private var items: [NSToolbarItem.Identifier] {
        var keys = detail || gate ? ["back"] : ["accounts"]
        if gate && !detail { keys.append("senders") }
        if downloading { keys.append("progress") }
        keys.append("flex")
        if detail {
            keys += ["reply","replyAll","forward","space"]
            if !gate { keys += ["done","read","archive","pin","space"] }
            keys.append("trash")
        }
        if !detail {
            keys += ["search", "space"]
            if !gate { keys += ["showDone", "space", "gate", "space"] }
            keys.append("compose")
        }
        return keys.map { $0 == "flex" ? .flexibleSpace : $0 == "space" ? .space : .init($0) }
    }

    private func rebuild() {
        guard let window else { return }
        let focused = search?.currentEditor()
        let selection = focused?.selectedRange
        search = nil
        let name = gate ? (detail ? "MiwaGatekeeperMessageToolbar" : "MiwaGatekeeperToolbarV3")
                        : (detail ? "MiwaMessageToolbarV3" : "MiwaSearchInboxToolbarV6")
        let bar = NSToolbar(identifier: name)
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.allowsUserCustomization = true
        bar.autosavesConfiguration = true
        bar.showsBaselineSeparator = false
        window.toolbar = bar
        bar.isVisible = true
        updateProgress(bar)
        if let selection, let search {
            window.makeFirstResponder(search)
            search.currentEditor()?.selectedRange = selection
        }
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        Set(items.filter { $0 != .space && $0 != .flexibleSpace })
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { items }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { items }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let key = id.rawValue
        if key == "accounts" || key == "senders" {
            let group: NSToolbarItemGroup
            if key == "accounts" {
                let tray = NSImage(systemSymbolName: "tray.full", accessibilityDescription: "All inboxes")!
                let icons = accounts.map { email in
                    if let photo = profileImages[email] { return photo }
                    return NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
                        NSColor.controlAccentColor.setFill()
                        NSBezierPath(ovalIn: rect).fill()
                        let letter = String(email.prefix(1)).uppercased() as NSString
                        let style: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 9, weight: .semibold),.foregroundColor:NSColor.white]
                        let size = letter.size(withAttributes: style)
                        letter.draw(at: NSPoint(x: (18-size.width)/2, y: (18-size.height)/2), withAttributes: style)
                        return true
                    }
                }
                group = NSToolbarItemGroup(itemIdentifier: id, images: [tray]+icons, selectionMode: .selectOne,
                    labels: ["All inboxes"]+accounts, target: self, action: #selector(segment))
                group.selectedIndex = accountIndex
                group.label = "Inbox account"
            } else {
                let titles = ["New (\(props["pending"] ?? "0"))", "Blocked (\(props["deniedCount"] ?? "0"))"]
                group = NSToolbarItemGroup(itemIdentifier: id, titles: titles, selectionMode: .selectOne,
                    labels: titles, target: self, action: #selector(segment))
                group.selectedIndex = props["blocked"] == "true" ? 1 : 0
                group.label = "Sender status"
            }
            group.isNavigational = true
            return group
        }
        if key == "search" {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = gate ? "Search senders or emails" : "Search mail"
            item.preferredWidthForSearchField = 260
            let field = item.searchField
            field.identifier = .init(gate ? "gatekeeper-search" : "mail-search")
            field.stringValue = props["query"] ?? ""
            field.placeholderString = item.label
            field.target = self
            field.action = #selector(searchChanged(_:))
            field.sendsWholeSearchString = false
            field.sendsSearchStringImmediately = false
            field.toolTip = "Search downloaded mail (⌘F) · from: · subject: · body: · filename: · is:unread · has:attachment"
            search = field
            return item
        }
        let item = NSToolbarItem(itemIdentifier: id)
        if key == "progress" {
            let ring = DownloadRing()
            configureProgress(ring)
            item.view = ring
            item.isBordered = false
            item.label = "Inbox download"
            return item
        }
        let controls = [
            "back": (gate && detail ? "Back to senders" : "Back to inbox", "chevron.left"),
            "showDone": ("Show Done", "checkmark"),
            "gate": ("Gatekeeper","checkmark.shield"), "compose": ("New email","square.and.pencil"),
            "reply": ("Reply","arrowshape.turn.up.left"), "replyAll": ("Reply All","arrowshape.turn.up.left.2"),
            "forward": ("Forward","arrowshape.turn.up.right"), "archive": ("Archive","archivebox"),
            "done": props["done"] == "true" ? ("Mark as not done","checkmark.circle.fill") : ("Done","checkmark.circle"),
            "read": props["read"] == "true" ? ("Mark as unread","envelope.open") : ("Mark as read","envelope.badge"),
            "pin": props["pinned"] == "true" ? ("Unpin","pin.slash") : ("Pin","pin"),
            "trash": ("Move to Trash","trash")
        ]
        guard let (label, icon) = controls[key] else { return nil }
        item.label = label
        item.toolTip = label
        item.isNavigational = key == "back"
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        if #available(macOS 26, *), key == "compose" { item.isBordered = true }
        item.target = self
        item.action = #selector(press)
        item.autovalidates = false
        item.isEnabled = !detail || key == "back" || !busy
        if key == "showDone" {
            item.isBordered = true
            item.action = #selector(toggleDone)
            updateShowDone(item)
        } else if key == "gate" {
            updateGateButton(item)
        }
        return item
    }
    @objc private func searchChanged(_ field: NSSearchField) {
        guard field === search else { return }
        events.change(field.stringValue)
    }
    @objc private func toggleDone() { events.message("toggle") }
    @objc private func press(_ item: NSToolbarItem) { events.message(item.itemIdentifier.rawValue) }
    @objc private func segment(_ group: NSToolbarItemGroup) {
        let index = group.selectedIndex
        if gate { events.message(index == 0 ? "new" : "blocked") }
        else if index == 0 { events.message("account:") }
        else if accounts.indices.contains(index-1) { events.message("account:" + accounts[index-1]) }
    }
}

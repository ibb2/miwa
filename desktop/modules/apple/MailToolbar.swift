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

final class ToolbarController: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {
    private let events: ExactNativeEvents
    private weak var window: NSWindow?
    private var settings: NSWindow?
    private var menuItem: NSMenuItem?
    private var props = [String:String]()
    private var search: NSSearchField?
    private var accounts: [String] { (props["accounts"] ?? "").split(separator: "\n").map(String.init) }
    private var detail: Bool { props["detail"] == "true" }
    private var gate: Bool { props["gate"] == "true" }
    private var busy: Bool { props["busy"] == "true" }
    init(_ events: ExactNativeEvents) { self.events = events }

    func install(in window: NSWindow) {
        self.window = window
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        if let menu = NSApp.mainMenu?.items.first?.submenu, menuItem == nil {
            let entry = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
            entry.target = self
            menu.insertItem(entry, at: min(2, menu.items.count))
            menuItem = entry
        }
        rebuild()
    }

    func close() {
        if let menuItem { menuItem.menu?.removeItem(menuItem) }
        settings?.close()
        window?.toolbar = nil
    }

    func update(_ next: [String:String]) {
        let old = props
        props = next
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
        if !detail && !gate, let bar = window?.toolbar {
            updateInbox(bar, previous: old)
        }
        if let search, old["account"] != next["account"] || search.currentEditor() == nil {
            let query = next["query"] ?? ""
            if search.stringValue != query { search.stringValue = query }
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
                (item.view as? NSSwitch)?.state = props["showDone"] == "true" ? .on : .off
            case "gate" where previous["pending"] != props["pending"]:
                if let button = item.view as? NSButton { updateGateButton(button) }
            default: break
            }
        }
        if previous["busy"] != props["busy"] { updateProgress(bar) }
    }

    private func updateProgress(_ bar: NSToolbar) {
        let progress = NSToolbarItem.Identifier("progress")
        if let index = bar.items.firstIndex(where: { $0.itemIdentifier == progress }) {
            if !busy { bar.removeItem(at: index) }
        } else if busy, let index = bar.items.firstIndex(where: { $0.itemIdentifier.rawValue == "compose" }) {
            bar.insertItem(withItemIdentifier: progress, at: index)
        }
    }

    private func updateGateButton(_ button: NSButton) {
        let count = props["pending"] ?? "0"
        button.title = count == "0" ? "" : count
        button.imagePosition = count == "0" ? .imageOnly : .imageLeading
        button.contentTintColor = count == "0" ? .controlTextColor : .controlAccentColor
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
        keys.append("flex")
        if detail {
            keys += ["reply","replyAll","forward","space"]
            if !gate { keys += ["done","read","archive","pin","space"] }
            keys.append("trash")
        }
        if busy { keys.append("progress") }
        if !detail {
            keys += ["compose", "space"]
            if !gate { keys += ["gate", "space", "showDone", "space"] }
            keys.append("search")
        }
        return keys.map { $0 == "flex" ? .flexibleSpace : $0 == "space" ? .space : .init($0) }
    }

    private func rebuild() {
        guard let window else { return }
        let focused = search?.currentEditor()
        let selection = focused?.selectedRange
        search = nil
        let name = gate ? (detail ? "MiwaGatekeeperMessageToolbar" : "MiwaGatekeeperToolbarV2")
                        : (detail ? "MiwaMessageToolbarV3" : "MiwaSearchInboxToolbarV3")
        let bar = NSToolbar(identifier: name)
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.allowsUserCustomization = true
        bar.autosavesConfiguration = true
        bar.showsBaselineSeparator = false
        window.toolbar = bar
        bar.isVisible = true
        if !detail && !gate { updateProgress(bar) }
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
                    NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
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
            field.delegate = self
            field.sendsSearchStringImmediately = true
            search = field
            return item
        }
        let item = NSToolbarItem(itemIdentifier: id)
        if key == "showDone" {
            item.label = "Show Done"
            item.toolTip = item.label
            let toggle = NSSwitch()
            toggle.state = props["showDone"] == "true" ? .on : .off
            toggle.controlSize = .small
            toggle.target = self
            toggle.action = #selector(toggleDone)
            toggle.setAccessibilityLabel(item.label)
            toggle.toolTip = item.label
            item.view = toggle
            item.isBordered = false
            return item
        }
        if key == "progress" {
            let ring = NSProgressIndicator(frame: NSRect(x: 0,y: 0,width: 18,height: 18))
            ring.style = .spinning
            ring.startAnimation(nil)
            item.view = ring
            item.label = "Syncing Mail"
            return item
        }
        let controls = [
            "back": (gate && detail ? "Back to senders" : "Back to inbox", "chevron.left"),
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
        if #available(macOS 26, *), key == "compose" || key == "gate" { item.isBordered = true }
        item.target = self
        item.action = #selector(press)
        item.autovalidates = false
        item.isEnabled = !detail || key == "back" || !busy
        if key == "gate" {
            let button = NSButton(title: "", image: item.image!, target: self, action: #selector(showGate))
            button.bezelStyle = .texturedRounded
            updateGateButton(button)
            button.setAccessibilityLabel(label)
            item.view = button
        }
        return item
    }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField { events.change(field.stringValue) }
    }
    @objc private func toggleDone() { events.message("toggle") }
    @objc private func showGate() { events.message("gate") }
    @objc private func press(_ item: NSToolbarItem) { events.message(item.itemIdentifier.rawValue) }
    @objc private func segment(_ group: NSToolbarItemGroup) {
        let index = group.selectedIndex
        if gate { events.message(index == 0 ? "new" : "blocked") }
        else if index == 0 { events.message("account:") }
        else if accounts.indices.contains(index-1) { events.message("account:" + accounts[index-1]) }
    }
}

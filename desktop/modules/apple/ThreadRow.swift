import AppKit

public final class NativeThreadRowView: NSView {
  public var rowKey = ""
  public var sender = ""
  public var subject = ""
  public var preview = ""
  public var dateText = ""
  public var messageCount = 0
  public var unread = false
  public var done = false
  public var pinned = false
  public var hasAttachments = false
  public var showPreview = true
  public var compact = false
  public var accentHex = ""

  var action: ((String) -> Void)?

  private var appliedRowKey: String?
  private var subjectWidth: CGFloat = 0
  private var hovered = false
  private var pressed = false
  private var trackingInstalled = false
  // The pointer has one hover owner, even while the table moves and recycles rows.
  private static weak var hoveredRow: NativeThreadRowView?
  private static var scrollSuppressUntil: TimeInterval = 0
  private static var unsuppressWork: DispatchWorkItem?

  private var senderIcon: SenderIconView?

  func updateIcon(initials: String?, logo: String) {
    guard let initials else {
      senderIcon?.cancel()
      senderIcon?.removeFromSuperview()
      senderIcon = nil
      return
    }
    if senderIcon == nil {
      let icon = SenderIconView(size: 30)
      icon.setAccessibilityElement(false)
      addSubview(icon)
      senderIcon = icon
    }
    senderIcon?.update(initials: initials, source: logo)
  }

  private let dotView = NSView()
  private let senderField = NativeThreadRowView.makeLabel(
    font: .systemFont(ofSize: 13), color: .labelColor, alignment: .left)
  private let countField = NativeThreadRowView.makeLabel(
    font: .systemFont(ofSize: 11), color: .secondaryLabelColor, alignment: .left)
  private let attachmentView = NSImageView()
  private let subjectField = NativeThreadRowView.makeLabel(
    font: .systemFont(ofSize: 13), color: .labelColor, alignment: .left)
  private let previewField = NativeThreadRowView.makeLabel(
    font: .systemFont(ofSize: 12), color: .secondaryLabelColor, alignment: .left)
  private let dateField = NativeThreadRowView.makeLabel(
    font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
    color: .secondaryLabelColor, alignment: .right)

  private let doneButton = NativeThreadRowView.makeButton()
  private let readButton = NativeThreadRowView.makeButton()
  private let archiveButton = NativeThreadRowView.makeButton()
  private let pinButton = NativeThreadRowView.makeButton()

  required init?(coder: NSCoder) { nil }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous

    dotView.wantsLayer = true
    dotView.layer?.cornerRadius = 3.5
    addSubview(dotView)

    addSubview(senderField)
    addSubview(countField)

    attachmentView.imageScaling = .scaleProportionallyDown
    attachmentView.contentTintColor = .secondaryLabelColor
    addSubview(attachmentView)

    addSubview(subjectField)
    addSubview(previewField)
    addSubview(dateField)

    doneButton.target = self
    doneButton.action = #selector(handleDone(_:))
    doneButton.isHidden = true
    addSubview(doneButton)

    readButton.target = self
    readButton.action = #selector(handleRead(_:))
    readButton.isHidden = true
    addSubview(readButton)

    archiveButton.target = self
    archiveButton.action = #selector(handleArchive(_:))
    archiveButton.isHidden = true
    addSubview(archiveButton)

    pinButton.target = self
    pinButton.action = #selector(handlePin(_:))
    pinButton.isHidden = true
    addSubview(pinButton)

    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }

  override public var isFlipped: Bool { true }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard !trackingInstalled else { return }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingInstalled = true
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      setHovered(false)
    }
  }

  public override func layout() {
    compact = bounds.width < 924
    previewField.isHidden = !showsPreviewText()
    super.layout()
    layoutRow()
  }

  public func refresh() {
    if appliedRowKey != rowKey {
      appliedRowKey = rowKey
      setHovered(false)
    }

    alphaValue = done ? 0.45 : 1

    senderField.stringValue = sender
    senderField.font = .systemFont(ofSize: 13, weight: unread ? .bold : .regular)
    senderField.textColor = .labelColor

    countField.stringValue = messageCount > 1 ? "\(messageCount)" : ""
    countField.font = .systemFont(ofSize: 11, weight: .regular)
    countField.textColor = .secondaryLabelColor
    countField.isHidden = messageCount <= 1

    if hasAttachments {
      attachmentView.image = NSImage(
        systemSymbolName: "paperclip", accessibilityDescription: "Has attachment")
      attachmentView.contentTintColor = .secondaryLabelColor
    } else {
      attachmentView.image = nil
    }
    attachmentView.isHidden = !hasAttachments

    subjectField.stringValue = subject
    subjectField.font = .systemFont(ofSize: 13, weight: unread ? .bold : .regular)
    subjectField.textColor = .labelColor
    subjectWidth = ceil((subject as NSString).size(withAttributes: [
      .font: subjectField.font ?? NSFont.systemFont(ofSize: 13)
    ]).width) + 4

    previewField.stringValue = preview
    previewField.font = .systemFont(ofSize: 12, weight: .regular)
    previewField.textColor = .secondaryLabelColor
    previewField.isHidden = !showsPreviewText()

    dateField.stringValue = dateText
    dateField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    dateField.textColor = .secondaryLabelColor
    dateField.isHidden = hovered

    if hovered { configureActions() }

    let subjectLabel: String
    if subject.isEmpty || subject == "(No subject)" {
      subjectLabel = "No subject"
    } else {
      subjectLabel = subject
    }
    var label = "\(sender), \(subjectLabel)"
    if hasAttachments {
      label += ", has attachment"
    }
    setAccessibilityLabel(label)

    updateBackground()
    needsLayout = true
  }

  public override func mouseEntered(with event: NSEvent) {
    updateHoverFromMouseLocation()
  }

  public override func scrollWheel(with event: NSEvent) {
    suppressHoverForScroll()
    super.scrollWheel(with: event)
  }

  public override func mouseExited(with event: NSEvent) {
    updateHoverFromMouseLocation()
  }

  public override func mouseDown(with event: NSEvent) {
    pressed = true
    updateBackground()
  }

  public override func mouseUp(with event: NSEvent) {
    let wasPressed = pressed
    pressed = false
    updateBackground()
    guard wasPressed else { return }
    let location = convert(event.locationInWindow, from: nil)
    guard visibleRect.contains(location) else { return }
    guard !isInVisibleButton(location) else { return }
    action?("open")
  }

  public override func resetCursorRects() {
    super.resetCursorRects()
    if hovered {
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  @objc private func handleDone(_ sender: NSButton) {
    action?("done")
  }

  @objc private func handleRead(_ sender: NSButton) {
    action?("read")
  }

  @objc private func handleArchive(_ sender: NSButton) {
    action?("archive")
  }

  @objc private func handlePin(_ sender: NSButton) {
    action?("pin")
  }

  private func showsPreviewText() -> Bool {
    showPreview && !compact && !preview.isEmpty
  }

  private func suppressHoverForScroll() {
    Self.hoveredRow?.setHovered(false)
    setHovered(false)
    Self.scrollSuppressUntil = ProcessInfo.processInfo.systemUptime + 0.25
    guard Self.unsuppressWork == nil else { return }
    let work = DispatchWorkItem { [weak window] in
      Self.unsuppressWork = nil
      guard let window else { return }
      if let row = Self.rowUnderMouse(in: window), NSApp.isActive {
        if ProcessInfo.processInfo.systemUptime < Self.scrollSuppressUntil {
          row.suppressHoverForScroll()
        } else {
          row.setHovered(true)
        }
      }
    }
    Self.unsuppressWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }

  private func updateHoverFromMouseLocation() {
    guard ProcessInfo.processInfo.systemUptime >= Self.scrollSuppressUntil,
      let window, NSApp.isActive, visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)),
      Self.rowUnderMouse(in: window) === self
    else {
      setHovered(false)
      return
    }
    setHovered(true)
  }

  private static func rowUnderMouse(in window: NSWindow) -> NativeThreadRowView? {
    guard let contentView = window.contentView, window.isKeyWindow
    else { return nil }
    let point =
      contentView.superview?.convert(window.mouseLocationOutsideOfEventStream, from: nil)
      ?? window.mouseLocationOutsideOfEventStream
    var view = contentView.hitTest(point)
    while let current = view {
      if let table = current as? InboxTableView {
        let index = table.row(at: table.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        guard index >= 0 else { return nil }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NativeThreadRowView
      }
      if let row = current as? NativeThreadRowView {
        let location = row.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return row.visibleRect.contains(location) ? row : nil
      }
      view = current.superview
    }
    return nil
  }

  private func setHovered(_ value: Bool) {
    if value {
      if Self.hoveredRow !== self {
        Self.hoveredRow?.setHovered(false)
        Self.hoveredRow = self
      }
    } else if Self.hoveredRow === self {
      Self.hoveredRow = nil
    }
    guard hovered != value || (!value && pressed) else { return }
    hovered = value
    if !value { pressed = false }
    updateBackground()
    refreshVisibilityForHover()
    window?.invalidateCursorRects(for: self)
  }

  private func configureActions() {
    let accent = resolvedAccent()
    doneButton.image = NSImage(
      systemSymbolName: done ? "checkmark.circle.fill" : "checkmark",
      accessibilityDescription: done ? "Mark as not done" : "Mark as done")
    doneButton.contentTintColor = done ? accent : .secondaryLabelColor
    doneButton.toolTip = done ? "Mark as not done" : "Mark as done"
    doneButton.setAccessibilityLabel(done ? "Mark as not done" : "Mark as done")

    readButton.image = NSImage(
      systemSymbolName: unread ? "envelope.badge" : "envelope.open",
      accessibilityDescription: unread ? "Mark as read" : "Mark as unread")
    readButton.contentTintColor = .secondaryLabelColor
    readButton.toolTip = unread ? "Mark as read" : "Mark as unread"
    readButton.setAccessibilityLabel(unread ? "Mark as read" : "Mark as unread")

    archiveButton.image = NSImage(
      systemSymbolName: "archivebox", accessibilityDescription: "Archive")
    archiveButton.contentTintColor = .secondaryLabelColor
    archiveButton.toolTip = "Archive"
    archiveButton.setAccessibilityLabel("Archive")

    pinButton.image = NSImage(
      systemSymbolName: pinned ? "pin.fill" : "pin",
      accessibilityDescription: pinned ? "Unpin" : "Pin")
    pinButton.contentTintColor = pinned ? accent : .secondaryLabelColor
    pinButton.toolTip = pinned ? "Unpin" : "Pin"
    pinButton.setAccessibilityLabel(pinned ? "Unpin" : "Pin")
  }

  private func refreshVisibilityForHover() {
    if hovered { configureActions() }
    dateField.isHidden = hovered
    doneButton.isHidden = !hovered
    readButton.isHidden = !hovered
    archiveButton.isHidden = !hovered
    pinButton.isHidden = !hovered
  }

  private func updateBackground() {
    let color: NSColor
    if pressed {
      color = NSColor(white: 0.5, alpha: 0.18)
    } else if hovered {
      color = NSColor(white: 0.5, alpha: 0.10)
    } else {
      color = .clear
    }
    layer?.backgroundColor = color.cgColor
  }

  public override func accessibilityPerformPress() -> Bool {
    action?("open")
    return true
  }

  private func isInVisibleButton(_ point: NSPoint) -> Bool {
    guard hovered else { return false }
    for button in [doneButton, readButton, archiveButton, pinButton] {
      if !button.isHidden && button.frame.contains(point) {
        return true
      }
    }
    return false
  }

  private func layoutRow() {
    let width = bounds.width
    let height = bounds.height
    guard width > 0 && height > 0 else { return }

    let outer: CGFloat = 8
    let gap: CGFloat = 8
    let dotColumnWidth: CGFloat = 8
    let trailingWidth: CGFloat = 134

    let senderWidth = min(220, floor(width * 0.22))

    let dotX = outer
    dotView.frame = NSRect(
      x: dotX + (dotColumnWidth - 7) / 2,
      y: (height - 7) / 2,
      width: 7,
      height: 7
    )

    var senderX = dotX + dotColumnWidth + gap
    if let icon = senderIcon {
      icon.setFrameOrigin(NSPoint(x: senderX, y: (height - icon.frame.height) / 2))
      senderX += icon.frame.width + gap
    }
    let trailingX = width - outer - trailingWidth
    let subjectX = senderX + senderWidth + gap
    let subjectWidth = max(0, trailingX - gap - subjectX)

    let hasCount = messageCount > 1
    let countWidth: CGFloat = hasCount ? 20 : 0
    let attachmentWidth: CGFloat = hasAttachments ? 18 : 0
    let inlineGap: CGFloat = 6
    var senderRemainder = senderWidth
    if hasCount {
      senderRemainder -= countWidth + inlineGap
    }
    if hasAttachments {
      senderRemainder -= attachmentWidth + inlineGap
    }
    let senderTextWidth = max(0, senderRemainder)
    let textHeight: CGFloat = 18
    let senderY = (height - textHeight) / 2
    senderField.frame = NSRect(x: senderX, y: senderY, width: senderTextWidth, height: textHeight)
    var cursorX = senderX + senderTextWidth
    if hasCount {
      cursorX += inlineGap
      countField.frame = NSRect(x: cursorX, y: senderY, width: countWidth, height: textHeight)
      cursorX += countWidth
    } else {
      countField.frame = .zero
    }
    if hasAttachments {
      cursorX += inlineGap
      attachmentView.frame = NSRect(x: cursorX, y: (height - 18) / 2, width: 18, height: 18)
    } else {
      attachmentView.frame = .zero
    }

    if showsPreviewText() {
      let innerGap: CGFloat = 8
      let subjectLimit = max(0, floor((subjectWidth - innerGap) * 0.7))
      let subjectAlloc = min(subjectLimit, self.subjectWidth)
      let previewAlloc = max(0, subjectWidth - subjectAlloc - innerGap)
      subjectField.frame = NSRect(x: subjectX, y: senderY, width: subjectAlloc, height: textHeight)
      previewField.frame = NSRect(
        x: subjectX + subjectAlloc + innerGap, y: senderY, width: previewAlloc, height: textHeight)
    } else {
      subjectField.frame = NSRect(x: subjectX, y: senderY, width: subjectWidth, height: textHeight)
      previewField.frame = .zero
    }

    let trailingY = (height - 34) / 2
    dateField.frame = NSRect(x: trailingX, y: (height - 22) / 2, width: trailingWidth, height: 22)

    let buttonHeight: CGFloat = 30
    let buttonY = trailingY + (34 - buttonHeight) / 2
    let buttonWidth: CGFloat = 32
    let buttonGap: CGFloat = 2
    doneButton.frame = NSRect(x: trailingX, y: buttonY, width: buttonWidth, height: buttonHeight)
    readButton.frame = NSRect(
      x: trailingX + (buttonWidth + buttonGap), y: buttonY, width: buttonWidth, height: buttonHeight
    )
    archiveButton.frame = NSRect(
      x: trailingX + (buttonWidth + buttonGap) * 2, y: buttonY, width: buttonWidth,
      height: buttonHeight)
    pinButton.frame = NSRect(
      x: trailingX + (buttonWidth + buttonGap) * 3, y: buttonY, width: buttonWidth,
      height: buttonHeight)
  }

  private func resolvedAccent() -> NSColor {
    if let color = NativeThreadRowView.color(fromHex: accentHex) {
      return color
    }
    return NativeThreadRowView.color(fromHex: effectiveAppearance.bestMatch(from: [.aqua,.darkAqua]) == .darkAqua ? "#73B9DF" : "#5AA3CC") ?? .controlAccentColor
  }

  private static func color(fromHex hex: String) -> NSColor? {
    var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if cleaned.hasPrefix("#") {
      cleaned.removeFirst()
    }
    if cleaned.count == 3 {
      var expanded = ""
      for character in cleaned {
        expanded.append(character)
        expanded.append(character)
      }
      cleaned = expanded
    }
    guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
    let red = CGFloat((value >> 16) & 0xFF) / 255
    let green = CGFloat((value >> 8) & 0xFF) / 255
    let blue = CGFloat(value & 0xFF) / 255
    return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
  }

  private static func makeLabel(font: NSFont, color: NSColor, alignment: NSTextAlignment)
    -> NSTextField
  {
    let field = NSTextField(labelWithString: "")
    field.isEditable = false
    field.isSelectable = false
    field.isBezeled = false
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.lineBreakMode = .byTruncatingTail
    field.usesSingleLineMode = true
    field.cell?.truncatesLastVisibleLine = true
    field.cell?.lineBreakMode = .byTruncatingTail
    field.font = font
    field.textColor = color
    field.alignment = alignment
    return field
  }

  private static func makeButton() -> NSButton {
    let button = NSButton(frame: NSRect(x: 0, y: 0, width: 32, height: 30))
    button.isBordered = false
    button.bezelStyle = .regularSquare
    button.imagePosition = .imageOnly
    button.imageScaling = .scaleProportionallyDown
    return button
  }
}

private struct MailRow: Decodable {
  let id, sender, subject, snippet, date: String
  let logo, initials: String?
  let count: Int
  let unread, done, pinned, attachment: Bool
}

// Send clicks directly to the recycled row or its hover controls. The table
// scrolls the rows but has no separate selection state.
private final class InboxTableView: NSTableView {
  private weak var pressedRow: NativeThreadRowView?

  override func mouseDown(with event: NSEvent) {
    let index = row(at: convert(event.locationInWindow, from: nil))
    guard index >= 0, let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? NativeThreadRowView else { return }
    pressedRow = cell
    cell.mouseDown(with: event)
  }

  override func mouseUp(with event: NSEvent) {
    pressedRow?.mouseUp(with: event)
    pressedRow = nil
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if hit is NSButton { return hit }
    let index = row(at: convert(point, from: superview))
    // Only mail rows need custom click routing. Let SwiftUI handle the category buttons.
    guard index >= 0, let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? NativeThreadRowView,
      let parent = cell.superview else { return hit }
    return cell.hitTest(parent.convert(point, from: superview)) as? NSButton ?? self
  }
}

private final class MailTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  private static let cellID = NSUserInterfaceItemIdentifier("mail")
  let table = InboxTableView()
  let tabs: MailTabs
  var rows: [MailRow] = []
  var previews = true
  var senderIcons = false
  var remote = false
  var send: ((String) -> Void)?
  var nextSegment = "0"

  func requestNextIfNeeded(_ index: Int) {
    guard nextSegment != "0", index >= rows.count - 8 else { return }
    nextSegment = "0"
    DispatchQueue.main.async { [weak self] in self?.send?("next:") }
  }

  init(tabs: MailTabs) {
    self.tabs = tabs
    super.init()
    table.headerView = nil
    table.style = .plain
    table.gridStyleMask = []
    table.intercellSpacing = .zero
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .none
    table.rowHeight = 42
    table.usesAutomaticRowHeights = false
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    let column = NSTableColumn(identifier: Self.cellID)
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.delegate = self
    table.dataSource = self
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count + 1 }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row tableRow: Int) -> NSView? {
    if tableRow == 0 { return tabs.view }
    let index = tableRow - 1
    let row = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? NativeThreadRowView
      ?? NativeThreadRowView(frame: .zero)
    row.identifier = Self.cellID
    requestNextIfNeeded(index)
    let item = rows[index]
    row.rowKey = item.id
    row.sender = item.sender
    row.updateIcon(initials: senderIcons ? item.initials : nil, logo: remote ? item.logo ?? "" : "")
    row.subject = item.subject
    row.preview = item.snippet
    row.dateText = item.date
    row.messageCount = item.count
    row.unread = item.unread
    row.done = item.done
    row.pinned = item.pinned
    row.hasAttachments = item.attachment
    row.showPreview = previews
    row.action = { [weak self] action in
      let op: String
      switch action {
      case "open": op = item.unread ? "openUnread" : "open"
      case "read": op = item.unread ? "read" : "unread"
      default: op = action
      }
      self?.send?(op + ":" + item.id)
    }
    row.refresh()
    return row
  }
}

final class MailList: ExactNativeInstance {
  private let scroll = NSScrollView()
  private let source: MailTable
  private var payload = ""
  private var listContext = ""
  override var view: NSView { scroll }

  init(_ props: [String:String], _ events: ExactNativeEvents) throws {
    source = MailTable(tabs: MailTabs(props, events))
    super.init(events: events)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
    source.table.autoresizingMask = [.width]
    scroll.documentView = source.table
    source.send = { events.message($0) }
    try setProps(props)
  }

  override func setProps(_ props: [String:String]) throws {
    source.tabs.setProps(props)
    let next = props["threadRows"] ?? "[]"
    let context = props["listContext"] ?? ""
    let previews = props["previews"] == "true"
    let senderIcons = props["senderIcons"] == "true"
    let remote = props["remote"] == "true"
    if next != payload || previews != source.previews || senderIcons != source.senderIcons || remote != source.remote {
      source.senderIcons = senderIcons
      source.remote = remote
      if next != payload {
        source.rows = try JSONDecoder().decode([MailRow].self, from: Data(next.utf8))
        payload = next
      }
      source.previews = previews
      source.table.reloadData()
    }
    source.nextSegment = props["nextSegment"] ?? "0"
    if context != listContext {
      listContext = context
      if !source.rows.isEmpty { source.table.scrollRowToVisible(0) }
    }
    let visible = source.table.rows(in: source.table.visibleRect)
    if NSMaxRange(visible) > 1 { source.requestNextIfNeeded(NSMaxRange(visible) - 2) }
  }
}

import SwiftUI

struct MailTint: ViewModifier {
    @Environment(\.colorScheme) var scheme
    func body(content: Content) -> some View {
        content.tint(scheme == .dark
            ? Color(red: 115/255, green: 185/255, blue: 223/255)
            : Color(red: 90/255, green: 163/255, blue: 204/255))
    }
}

extension View {
    @ViewBuilder func prominentMailButton() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent).modifier(MailTint())
        } else {
            self.buttonStyle(.borderedProminent).modifier(MailTint())
        }
    }
}

struct SearchActivity: View {
    let status: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(status).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

final class MailTabs: ExactNativeInstance {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    override var view: NSView { host }
    init(_ props: [String:String], _ events: ExactNativeEvents) {
        super.init(events: events)
        setProps(props)
    }
    override func setProps(_ p: [String:String]) {
        host.rootView = AnyView(HStack(spacing: 22) {
            ForEach(["Inbox", "Pinned"], id: \.self) { [events] name in
                let count = Int(p[name.lowercased()] ?? "") ?? 0
                let label = name + "  " + count.formatted()
                let unit = count == 1 ? "conversation" : "conversations"
                let description = name == "Inbox" ? "unread \(unit)" : unit
                let selected = name == p["page"]
                Button(label) { events.message(name) }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(height: 2)
                                .offset(y: 6)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("\(name), \(count) \(description)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            if let status = p["searchStatus"], !status.isEmpty {
                SearchActivity(status: status)
            } else if p["searchFailed"] == "true" {
                Button { [events] in events.message("retry") } label: {
                    Label("Retry Gmail search", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .medium))
                .help("Some Gmail results are unavailable")
            }
        }.padding(.leading, 26).padding(.trailing, 10))
    }
}

private struct MailContact: Decodable {
    let kind: String
    let name: String?
    let address: String?
    let rawValue: String

    var label: String {
        if let name, !name.isEmpty { return name }
        return address ?? rawValue
    }
}

private struct ContactButton: View {
    let contact: MailContact
    let account: String
    let busy: Bool
    let events: ExactNativeEvents
    @State private var showing = false
    @State private var copied = false

    private func compose(_ email: String) {
        showing = false
        events.message("composeTo:" + email)
    }

    private func search(_ email: String) {
        showing = false
        var target = URLComponents()
        target.scheme = "https"
        target.host = "mail.google.com"
        target.path = "/mail/u/"
        target.queryItems = [URLQueryItem(name: "authuser", value: account)]
        target.fragment = "search/from:" + email
        if let url = target.url { NSWorkspace.shared.open(url) }
    }

    var body: some View {
        Button(contact.label) {
            copied = false
            showing = true
        }
        .font(contact.kind == "from" ? .system(size: 13, weight: .semibold) : .system(size: 12))
        .lineLimit(1)
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 34)).foregroundStyle(Color(red: 0.78, green: 0.70, blue: 0.66))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(contact.label).font(.system(size: 14, weight: .semibold))
                        if let email = contact.address {
                            HStack(spacing: 5) {
                                Button(email) { compose(email) }
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(email, forType: .string)
                                    copied = true
                                } label: {
                                    Image(systemName: copied ? "checkmark" : "square.on.square")
                                }.accessibilityLabel(copied ? "Address copied" : "Copy email address")
                            }.font(.system(size: 11)).foregroundStyle(.blue)
                        }
                    }
                }.padding(14)
                if let email = contact.address, !email.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        Button("Compose an Email", systemImage: "square.and.pencil") { compose(email) }
                        Button { search(email) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Search Emails from")
                                    Text(email).font(.system(size: 10))
                                }
                            } icon: { Image(systemName: "magnifyingglass") }
                        }
                        if contact.kind == "from" {
                            Button("Block Sender", systemImage: "hand.raised") {
                                showing = false
                                events.message("block:" + account + "\n" + email.lowercased())
                            }.disabled(busy).foregroundStyle(.red)
                        }
                    }.font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
                }
            }.buttonStyle(.plain).frame(width: 298, alignment: .leading)
        }
    }
}

final class MailAddressView: ExactNativeInstance {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    override var view: NSView { host }

    init(_ props: [String:String], _ events: ExactNativeEvents) {
        super.init(events: events)
        setProps(props)
    }

    override func setProps(_ p: [String:String]) {
        let data = Data((p["contacts"] ?? "").utf8)
        let contacts = (try? JSONDecoder().decode([MailContact].self, from: data)) ?? []
        let visible = contacts.filter { $0.kind == "from" || $0.kind == "to" }
        host.rootView = AnyView(HStack(spacing: 5) { [events] in
            ForEach(visible.indices, id: \.self) { i in
                if visible[i].kind == "to" {
                    Text(i == visible.firstIndex(where: { $0.kind == "to" }) ? "to" : ",")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ContactButton(contact: visible[i], account: p["account"] ?? "", busy: p["busy"] == "true", events: events)
            }
            Button { events.message("details") } label: {
                Image(systemName: p["expanded"] == "true" ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10))
            }.accessibilityLabel("Address details")
            Spacer(minLength: 0)
        }.buttonStyle(.plain))
    }
}

import ExactAppModules
import SwiftUI

private struct ReviewMessage: Decodable, Identifiable {
    let thread, id, subject, date: String
    var key: String { id + "\n" + thread }
}

private struct ReviewSender: Decodable, Identifiable {
    let account, email, name, initials, logo: String
    let blocked, globalBlock: Bool
    let reviews: [ReviewMessage]
    var id: String { account + "\n" + email }
}

private struct ReviewIcon: NSViewRepresentable {
    let initials, source: String
    let size: CGFloat

    func makeNSView(context: Context) -> SenderIconView { SenderIconView(size: size) }
    func updateNSView(_ view: SenderIconView, context: Context) {
        view.update(initials: initials, source: source)
    }
    static func dismantleNSView(_ view: SenderIconView, coordinator: ()) { view.cancel() }
}

private struct ReviewRow: View {
    let message: ReviewMessage
    let recipient: String?
    let busy: Bool
    let send: (String) -> Void
    @State private var hovered = false

    var body: some View {
        Button { send("open:" + message.key) } label: {
            HStack(spacing: 10) {
                Text(message.subject)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(message.date).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .background(.primary.opacity(hovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(recipient.map { message.subject + " · " + $0 } ?? message.subject)
        .contextMenu {
            Button(role: .destructive) { send("trash:" + message.key) } label: {
                Label("Move to Trash", systemImage: "trash")
            }.disabled(busy)
        }
    }
}

private struct SenderCard: View {
    let sender: ReviewSender
    let accountPicture: String
    let manyAccounts, busy, trashing, remote: Bool
    let send: (String) -> Void
    @State private var expanded = false
    @State private var confirming = false
    @Environment(\.colorScheme) private var scheme

    private var header: some View {
        HStack(spacing: 10) {
            ReviewIcon(initials: sender.initials, source: remote ? sender.logo : "", size: 38)
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(sender.name).font(.system(size: 14, weight: .semibold))
                if sender.name != sender.email {
                    Text(sender.email).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(sender.email)
            HStack(spacing: 8) {
                if trashing {
                    SearchActivity(status: "Moving to Trash…")
                } else {
                    Button(sender.blocked ? "Unblock" : "Allow") { send("approved:" + sender.id) }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    Menu {
                        Text(sender.account)
                        if !sender.blocked {
                            Button { send("blocked:" + sender.id) } label: {
                                Label("Block on this account", systemImage: "nosign")
                            }
                        }
                        if sender.globalBlock && sender.blocked {
                            Button { send("unblockAll:" + sender.id) } label: {
                                Label("Unblock across all accounts", systemImage: "checkmark.shield")
                            }
                        } else {
                            Button { send("blockAll:" + sender.id) } label: {
                                Label("Block across all accounts", systemImage: "hand.raised")
                            }
                        }
                        Button(role: .destructive) { confirming = true } label: {
                            Label("Trash all from sender…", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 22, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("More actions for " + sender.name)
                    .help("Sender actions")
                }
            }
            .fixedSize()
            .disabled(busy)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 8).padding(.bottom, 6)
            ForEach(sender.reviews.prefix(expanded ? sender.reviews.count : 2), id: \.key) { message in
                ReviewRow(message: message, recipient: manyAccounts ? sender.account : nil, busy: busy, send: send)
            }
            if sender.reviews.count > 2 {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                        Text(expanded ? "Show less" : "Show \(sender.reviews.count - 2) more")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.top, 15).padding(.bottom, 9)
        // Reserve space for two subjects and the disclosure even on shorter cards.
        .frame(height: expanded && sender.reviews.count > 2 ? nil : 150, alignment: .topLeading)
        .background(scheme == .dark ? Color.white.opacity(0.055) : Color.white,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            ReviewIcon(initials: String(sender.account.prefix(1)).uppercased(), source: accountPicture, size: 20)
                .frame(width: 20, height: 20)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Received by " + sender.account)
                .help("Received by " + sender.account)
                .padding(.trailing, 18).padding(.bottom, 11)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.045), radius: 6, y: 2)
        .alert("Move all mail from this sender to Trash?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) { send("trashSender:" + sender.id) }
        } message: {
            Text("This moves all messages from \(sender.email) to Gmail Trash in \(sender.account). This includes archived mail and messages you haven’t downloaded. " +
                 (sender.blocked ? "The sender will stay blocked." : "New mail from this address will appear in Gatekeeper again."))
        }
    }
}

private struct Gatekeeper: View {
    let senders: [ReviewSender]
    let pictures: [String: String]
    let props: [String: String]
    let send: (String) -> Void
    private let spacing: CGFloat = 14
    private let cardWidth: CGFloat = 580

    private var gridWidth: CGFloat {
        let count = CGFloat(senders.count)
        return min(1320, count * cardWidth + (count - 1) * spacing)
    }

    var body: some View {
        let blocked = props["blocked"] == "true"
        let query = props["query"] ?? ""
        if senders.isEmpty {
            if props["reviewLoading"] == "true" {
                ProgressView().controlSize(.small)
            } else {
                ContentUnavailableView(!query.isEmpty ? "No matches" : blocked ? "No blocked senders" : "All caught up",
                    systemImage: !query.isEmpty ? "magnifyingglass" : blocked ? "nosign" : "checkmark.shield",
                    description: Text(!query.isEmpty ? "Try another name or subject." : blocked ? "Senders you block will appear here." : "New senders will appear here for review."))
            }
        } else {
            ScrollView {
                let columns = [GridItem(.adaptive(minimum: 410), spacing: spacing, alignment: .top)]
                LazyVGrid(columns: columns, spacing: spacing) {
                    ForEach(senders) { sender in
                        SenderCard(sender: sender, accountPicture: pictures[sender.account] ?? "",
                                   manyAccounts: props["manyAccounts"] == "true",
                                   busy: props["busy"] == "true", trashing: props["trashingSender"] == sender.id,
                                   remote: props["remote"] == "true", send: send)
                            .frame(maxWidth: cardWidth)
                    }
                }
                .frame(maxWidth: gridWidth)
                .padding(.horizontal, 24).padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }
            .id((blocked ? "blocked:" : "new:") + query)
        }
    }
}

final class GatekeeperView: ExactNativeInstance {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var payload = ""
    private var senders: [ReviewSender] = []
    override var view: NSView { host }

    init(_ props: [String:String], _ events: ExactNativeEvents) throws {
        super.init(events: events)
        try setProps(props)
    }

    override func setProps(_ props: [String:String]) throws {
        let next = props["senderRows"] ?? ""
        if next != payload {
            senders = next.isEmpty ? [] : try JSONDecoder().decode([ReviewSender].self, from: Data(next.utf8))
            payload = next
        }
        host.rootView = AnyView(Gatekeeper(senders: senders, pictures: imageMap(props["accountPictures"]), props: props) { [events] in events.message($0) })
    }
}

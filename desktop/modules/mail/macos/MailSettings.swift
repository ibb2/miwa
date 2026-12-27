import ExactAppModules
import SwiftUI

struct MailSettings: View {
    let props: [String:String]
    let events: ExactNativeEvents
    @State private var tab = 0
    @State private var confirmation = ""
    private let tabs = [("Offline","arrow.down.circle"),("Inbox","tray.full"),("Notifications","bell.badge"),
                        ("Accounts","person.crop.circle"),("Data","internaldrive")]
    private var accounts: [String] { (props["accounts"] ?? "").split(separator: "\n").map(String.init) }
    private var busy: Bool { props["busy"] == "true" }
    private var downloading: Bool { props["downloading"] == "true" }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ForEach(tabs.indices, id: \.self) { i in
                    let button = Button { tab = i } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tabs[i].1).font(.system(size: 19))
                            Text(tabs[i].0).font(.system(size: 11, weight: tab == i ? .semibold : .regular))
                        }.frame(width: 68, height: 46)
                    }.accessibilityLabel(tabs[i].0).accessibilityValue(tab == i ? "Selected" : "").focusable(false)
                    if tab == i { button.prominentMailButton() }
                    else if #available(macOS 26, *) { button.buttonStyle(.glass).foregroundStyle(.secondary) }
                    else { button.foregroundStyle(.secondary) }
                }
            }.padding(.top, 16).padding(.bottom, 12)
            Form {
                switch tab {
                case 0: offline
                case 1:
                    Section("Inbox appearance") {
                        toggle("remoteImages","photo","Load remote images","Show sender logos and images when you open mail. Senders may be able to tell when you open a message.")
                        toggle("senderIcons","person.crop.circle","Show sender icons","Show logos beside sender names in the inbox. Initials appear when remote images are off or a logo is unavailable.")
                        toggle("previews","text.alignleft","Show message previews","Include a short excerpt below each email’s subject.")
                    }
                case 2: notifications
                case 3: connected
                default:
                    Section("Storage") {
                        row("internaldrive","Clear local data","Remove downloaded messages, attachments and sync history, and reset preferences. Your Gmail accounts remain connected.") {
                            Button("Clear data…",role: .destructive) { confirmation = "clear" }.disabled(busy)
                        }
                    }
                    Section("About") {
                        row("envelope","Miwa","Your Gmail inboxes, together on your Mac.") { EmptyView() }
                    }
                }
                if let text = props["syncStatus"], !text.isEmpty { Text(text).foregroundStyle(.secondary) }
                if let text = props["problem"], !text.isEmpty { Text(text).foregroundStyle(.red) }
            }.formStyle(.grouped).id(tab)
        }
        .alert(confirmation == "clear" ? "Clear local data?" : "Disconnect \(confirmation)?",
               isPresented: Binding(get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = "" } })) {
            Button("Cancel", role: .cancel) {}
            Button(confirmation == "clear" ? "Clear data" : "Disconnect",role: .destructive) {
                events.message(confirmation == "clear" ? "clear" : "disconnect:"+confirmation)
            }
        } message: { Text("Downloaded mail will be removed from this Mac.") }
    }
    private var offline: some View {
        Group {
            Section("Offline mail") {
                row("arrow.down.circle","Initial mail download","Download up to 1,000 inbox emails per account. New mail syncs automatically afterwards.") {
                    Button("Download all",systemImage: "arrow.down") { events.message("download:") }.disabled(busy || downloading || accounts.isEmpty)
                }
                toggle("autoAttachments","paperclip","Download attachments automatically","Save attachments up to 2 MB for offline use as mail syncs. Larger files download when selected.")
            }
            Section("Mailboxes") {
                if accounts.isEmpty { empty("Add a Gmail account in Accounts to start downloading mail.") }
                ForEach(accounts,id: \.self) { email in
                    row("tray",email,"") {
                        Button("Download") { events.message("download:"+email) }.disabled(busy || downloading)
                    }
                }
            }
        }
    }
    private var connected: some View {
        Section("Connected accounts") {
            if accounts.isEmpty {
                row("person.crop.circle","Connect your first account","Add a Gmail account to bring its inbox into Miwa.") { EmptyView() }
            }
            ForEach(accounts,id: \.self) { email in
                row("person.crop.circle","Gmail",email) {
                    if (props["photoAccounts"] ?? "").split(separator: "\n").contains(Substring(email)) {
                        Label("Contact photos", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Enable contact photos…") { events.message("photos:"+email) }
                            .disabled(busy)
                            .help("Allow read access to Google Contacts to show sender photos.")
                    }
                    Button("Disconnect…",role: .destructive) { confirmation = email }.disabled(busy)
                }
            }
            row("person.crop.circle.badge.plus","Add a Gmail account","") {
                Button("Connect Gmail") { events.message("connect") }.disabled(busy).prominentMailButton()
            }
        }
    }
    private var notifications: some View {
        Group {
            Section("New mail") {
                toggle("notify","bell.badge","Notify about new mail","Show a system notification when new mail arrives. The first prompt registers Miwa in System Settings – Notifications.")
                if props["denied"] == "true" {
                    row("bell.slash","Notifications are blocked","Allow Miwa in System Settings – Notifications to receive new-mail alerts.") {
                        Button("Open Settings") {
                            if let url = URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            Section("Alerts") {
                toggle("sound","speaker.wave.2","Play a sound","Ping when a new-mail notification arrives.")
                toggle("badge","app.badge","Show unread badge","Mirror the unread count on the Dock icon.")
                toggle("previewAlerts","envelope.open","Show sender and subject","Turn off to keep notifications generic.")
            }
            Section("Mailboxes") {
                if accounts.isEmpty { empty("Add a Gmail account in Accounts to choose which inboxes notify.") }
                ForEach(accounts,id: \.self) { email in
                    row("tray",email,"Notify about new mail in this inbox.") {
                        Toggle(email,isOn: Binding(get: { !(props["silenced"] ?? "").split(separator: "\n").contains(Substring(email)) },
                                                   set: { _ in events.message("mute:"+email) })).labelsHidden().toggleStyle(.switch)
                    }
                }
            }
            Section("Quiet hours") {
                toggle("quiet","moon","Silence at night","Hold notifications during the hours below.")
                hour("startHour","Quiet from")
                hour("endHour","Quiet until")
            }
        }
    }
    private func hour(_ key: String, _ label: String) -> some View {
        let value = Int(props[key] ?? "") ?? 0
        return row("moon",label,"") {
            HStack {
                Button { events.message(key+":"+String((value+23)%24)) } label: { Image(systemName:"minus") }
                Text("\(value % 12 == 0 ? 12 : value % 12) \(value < 12 ? "AM" : "PM")").frame(width: 55)
                Button { events.message(key+":"+String((value+1)%24)) } label: { Image(systemName:"plus") }
            }.disabled(props["quiet"] != "true")
        }
    }
    private func empty(_ caption: String) -> some View {
        row("tray","No mailboxes connected",caption) { EmptyView() }
    }
    private func toggle(_ key: String,_ icon: String,_ title: String,_ caption: String) -> some View {
        row(icon,title,caption) {
            Toggle(title,isOn: Binding(get: { props[key] == "true" },set: { _ in events.message(key) })).labelsHidden().toggleStyle(.switch)
        }
    }
    private func row<Control:View>(_ icon: String,_ title: String,_ caption: String,@ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 20) {
            Image(systemName: icon).font(.system(size:22)).foregroundStyle(.tint).modifier(MailTint()).frame(width:30)
            VStack(alignment:.leading,spacing:5) {
                Text(title).font(.system(size:13,weight:.medium))
                if !caption.isEmpty { Text(caption).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
            }.frame(maxWidth:.infinity,alignment:.leading)
            control().buttonStyle(.bordered).fixedSize(horizontal:true,vertical:false)
        }.padding(.vertical,10)
    }
}

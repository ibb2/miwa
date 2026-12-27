# Miwa

Miwa is a macOS Gmail reader built with [Expo Exact 3](https://github.com/expo/exact). It combines inboxes from multiple accounts and keeps downloaded conversations in SQLite for offline reading.

## Run on macOS

Install Xcode 27.1 or newer, Rust through rustup and Bun. From the repository root, set up the pinned Exact 3 checkout alongside Miwa. If you already have Exact 2 in `../exact`, keep that checkout separate.

```sh
git clone https://github.com/expo/exact.git ../exact3
git -C ../exact3 checkout 9f6263b95b0eb3d73650ed45d9113dd5aac12b98
(cd ../exact3 && bun install --frozen-lockfile && cargo build --locked -p exact-cli --bin exact)
(cd desktop && bun install --frozen-lockfile)
bun run macos
```

Set `EXACT3` to an absolute checkout path if you keep the SDK elsewhere. Run `bun run typecheck` to check TypeScript and Contract, `cd desktop && bun run build` to build a local release, or `bun run package:macos` from the root for a DMG. The first native build takes several minutes.

### Upgrading an existing Mac

Quit the older app first. The native mail module uses the existing Exact 2 SQLite layout under `~/Library/Application Support/exact/com.ib.miwa/data` and the same Keychain service. Back up your local mail before switching versions. A change in code signing may prompt macOS to request Keychain access or require Google sign-in again. Check preferences after upgrading, especially notifications and remote images. Exact 3 manages persisted UI preferences separately.

See the [macOS benchmark report](benchmarks/README.md) for measurements and reproduction steps.

## Connect Gmail

Choose **Connect Gmail** in the empty inbox. To add another account, press **⌘,** and open **Accounts**. The Exact app uses its own Keychain entries and SQLite database. Connect each account again when moving from the React Native app. The Google OAuth client must allow the bundle ID `com.ib.miwa` and have the Gmail API enabled. The app requests `gmail.modify` to change read status, archive threads and move messages to Trash.

In **Settings → Offline**, choose **Download all** or **Download** beside one account. Miwa downloads up to 1,000 inbox conversations per account and checks Gmail history every minute afterwards. Hover over the progress ring beside the inbox selector to see how many inbox emails have downloaded out of the total. Miwa retries failed conversations on the next sync. Settings lets you resume an interrupted download or disconnect an account. Attachments download when selected by default. Enable **Settings → Offline → Download attachments automatically** to cache files up to 2 MiB as mail syncs. Larger files still download on demand. Small files that Gmail includes in the message arrive with the email. Sender logos load by default in Gatekeeper and the reader. Remote images load when you open mail. This may tell senders that you opened a message. Turn off **Settings → Inbox → Load remote images** to block them.

The account switcher shows your Google profile photo when available, with your email initial as a fallback. **Settings → Inbox → Show sender icons** adds icons beside sender names in the mail list. This option defaults to off. With remote images disabled, the list shows initials instead of logos.

Sender icons use the sender’s domain. Miwa requests site icons from Google using the domain alone, with direct icons for selected brands. For personal photos, enable the People API in the Google Cloud project and choose **Settings → Accounts → Enable contact photos** for each mailbox. Google requests read access to contacts. Miwa matches the exact sender address and skips default profile images. Turning off remote images also stops these lookups.

Gatekeeper shows one card per sender and receiving account. Choose a mailbox before opening Gatekeeper to review just that account, or use All inboxes to see them together. Hover over a card’s account avatar to see the receiving address. Allow, Block and Unblock apply to that mailbox. Choose **Block across all accounts** from the ⋯ menu to block the address everywhere, including accounts you connect later. These decisions are local to Miwa. **Trash all** moves messages from that exact address to Gmail Trash in the receiving account only, including archived mail and mail you haven’t downloaded. Right-click a subject to trash a single message. Trashing mail keeps the sender’s status, so a new sender can appear again when they write.

Pinning and marking done are local actions. Press **⌘F** to search downloaded mail in the selected account or All inboxes. Searches stay on this Mac, including **Search Emails from** in the reader.

Combine words or quoted phrases with `from:` (or `sender:`), `subject:`, `body:`, `filename:` (or `attachment:`), `has:attachment`, `is:read`, `is:unread` and `is:pinned`. The `body:` filter searches only message bodies. Prefix a term with `-` to exclude it. For example, `from:alex "project plan" -filename:draft` finds matching conversations in the current view. Sender and subject matches rank above body matches, with newer conversations first for equal scores. Reply and forward open the system mail composer.

## Source

- [desktop/app.contract](desktop/app.contract) defines the screens, controls and saved settings.
- [desktop/mailbox.ts](desktop/mailbox.ts) handles mailbox queries, SQLite storage and actions.
- [desktop/modules/mail](desktop/modules/mail) defines the Exact 3 native operations and AppKit views. [worker.ts](desktop/worker.ts) runs the bundled TypeScript in JavaScriptCore on a serial queue. Only the bundled code can call the storage and Google APIs.
- [desktop/gmail.ts](desktop/gmail.ts) manages Google sessions, downloads and history sync.
- [desktop/mail](desktop/mail) contains the search, MIME and history helpers shared with React Native.
- [MailViewer.swift](desktop/modules/mail/macos/MailViewer.swift) renders formatted messages in WebKit with email scripts disabled.

The [React Native setup](README.react-native.md) covers the original implementation, available through `bun run macos:rn`.

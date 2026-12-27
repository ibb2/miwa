# Miwa

Miwa is a macOS Gmail reader built with [Expo Exact](https://github.com/expo/exact). It combines inboxes from multiple accounts and keeps downloaded conversations in SQLite for offline reading.

## Run on macOS

Install Xcode 27.1 or newer, Rust through rustup and Bun. The app expects an Exact checkout beside the Miwa repository. From the repository root, run the following on a fresh machine.

```sh
git clone https://github.com/expo/exact.git ../exact
git -C ../exact checkout a68d4e9ecdcb4d1135ed427208e23977ed8b669d
(cd ../exact && bun scripts/exact.mjs setup)
(cd desktop && bun install --frozen-lockfile)
bun run macos
```

If the sibling checkout is already set up, install the desktop dependencies and run `bun run macos`. To build without launching, run `cd desktop && bun run build`. Run `bun run typecheck` to regenerate Contract types and check the TypeScript data module. Run `bun run package:macos` to build a release DMG.

## Connect Gmail

Choose **Connect Gmail** in the empty inbox. To add another account, press **⌘,** and open **Accounts**. The Exact app uses its own Keychain entries and SQLite database. Connect each account again when moving from the React Native app. The Google OAuth client must allow the bundle ID `com.ib.miwa` and have the Gmail API enabled. The app requests `gmail.modify` to change read status, archive threads and move messages to Trash.

In **Settings → Offline**, choose **Download all** or **Download** beside one account. Miwa downloads up to 1,000 inbox conversations per account and checks Gmail history every minute afterwards. Hover over the progress ring beside the inbox selector to see how many inbox emails have downloaded out of the total. Miwa retries failed conversations on the next sync. Settings lets you resume an interrupted download or disconnect an account. Attachments download when selected by default. Enable **Settings → Offline → Download attachments automatically** to cache files up to 2 MiB as mail syncs. Larger files still download on demand. Small files that Gmail includes in the message arrive with the email. Sender logos load by default in Gatekeeper and the reader. Remote images load when you open mail. This may tell senders that you opened a message. Turn off **Settings → Inbox → Load remote images** to block them.

The account switcher shows your Google profile photo when available, with your email initial as a fallback. **Settings → Inbox → Show sender icons** adds icons beside sender names in the mail list. This option defaults to off. With remote images disabled, the list shows initials instead of logos.

Sender icons use the sender’s domain. Miwa requests site icons from Google using the domain alone, with direct icons for selected brands. For personal photos, enable the People API in the Google Cloud project and choose **Settings → Accounts → Enable contact photos** for each mailbox. Google requests read access to contacts. Miwa matches the exact sender address and skips default profile images. Turning off remote images also stops these lookups.

Gatekeeper shows one card per sender and receiving account. Choose a mailbox before opening Gatekeeper to review just that account, or use All inboxes to see them together. Hover over a card’s account avatar to see the receiving address. Allow, Block and Unblock apply to that mailbox. Choose **Block across all accounts** from the ⋯ menu to block the address everywhere, including accounts you connect later. These decisions are local to Miwa. **Trash all** moves messages from that exact address to Gmail Trash in the receiving account only, including archived mail and mail you haven’t downloaded. Right-click a subject to trash a single message. Trashing mail keeps the sender’s status, so a new sender can appear again when they write.

Pinning and marking done are local actions. Press **⌘F** to search the selected Gmail account or all connected accounts in All inboxes. Downloaded mail is searched locally. In the Inbox tab, Miwa also sends your query to Gmail to find older, sent and archived mail. Spam and Trash are excluded. Scroll for more results. Opening a result saves that conversation for offline reading. Pinned and Gatekeeper searches stay local.

Combine words or quoted phrases with `from:` (or `sender:`), `subject:`, `body:`, `filename:` (or `attachment:`), `has:attachment`, `is:read`, `is:unread` and `is:pinned`. The `body:` filter searches only message bodies locally and uses general text search on Gmail. Prefix a term with `-` to exclude it. For example, `from:alex "project plan" -filename:draft` finds matching conversations in the current view. Sender and subject matches rank above body matches, with newer conversations first for equal scores. Reply and forward open the system mail composer.

## Source

- [desktop/app.contract](desktop/app.contract) defines the screens, controls and saved settings.
- [desktop/app.ts](desktop/app.ts) handles mailbox queries, SQLite storage and actions.
- [desktop/gmail.ts](desktop/gmail.ts) manages Google sessions, downloads and history sync.
- [desktop/mail](desktop/mail) contains the search, MIME and history helpers shared with React Native.
- [MailViewer.swift](desktop/modules/apple/MailViewer.swift) renders formatted messages in WebKit with email scripts disabled.

The [React Native setup](README.react-native.md) covers the original implementation, available through `bun run macos:rn`.

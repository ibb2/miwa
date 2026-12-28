import AppKit
import ExactAppModules
import Foundation
import UserNotifications

import struct ExactModules.CallContext

extension MailModule {
  func mailbox(context: CallContext, args: LocalMail_MailboxArgs) async throws -> Mailbox {
    if try await worker.needsSignIn() {
      return Mailbox(
        hasMail: false, needsDownload: false, hiddenDone: false, accounts: [],
        threadRows: "[]", senderRows: "[]", total: 0, inbox: 0, pins: 0, pendingCount: 0, blockedCount: 0)
    }
    return try await worker.call(
      "mailbox",
      [
        args.account, args.page, args.query, args.showDone, args.senderIcons, args.locale,
        args.zone, args.now,
      ])
  }
  func accountPictures(context: CallContext, args: LocalMail_AccountPicturesArgs) async throws
    -> AccountPictures
  {
    try await worker.call("accountPictures", [args.slots])
  }
  func conversation(context: CallContext, args: LocalMail_ConversationArgs) async throws -> Detail {
    try await worker.call("conversation", [args.id, args.messageId, args.locale, args.zone])
  }
  func portraits(context: CallContext, args: LocalMail_PortraitsArgs) async throws -> InlineImages {
    try await worker.call("portraits", [args.id, args.senders, args.slots])
  }
  func inlineImages(context: CallContext, args: LocalMail_InlineImagesArgs) async throws
    -> InlineImages
  {
    try await worker.call("inlineImages", [args.id, args.messageId, args.slots])
  }
  func update(context: CallContext, args: LocalMail_UpdateArgs) async throws -> ResultInfo {
    let result: ResultInfo = try await worker.call(
      "update",
      [args.op, args.id, args.value, args.now, args.muted, args.slots, args.autoAttachments])
    if !result.path.isEmpty {
      let filename = (result.path as NSString).lastPathComponent
      let source = MailStore.attachments.appendingPathComponent(filename)
      let panel = NSSavePanel()
      panel.nameFieldStringValue = filename
      if await panel.begin() == .OK, let url = panel.url {
        try Data(contentsOf: source).write(to: url, options: .atomic)
      }
    }
    return result
  }
}

extension MailModule {
  func composeEmail(context: CallContext, args: LocalMail_ComposeEmailArgs) async throws -> Bool {
    guard let compose = NSSharingService(named: .composeEmail) else {
      throw MailError("No email composer available")
    }
    compose.recipients = args.to
    compose.subject = args.subject
    compose.perform(withItems: [args.body])
    return true
  }

  func requestNotificationPermission(
    context: CallContext, args: LocalMail_RequestNotificationPermissionArgs
  ) async throws -> Bool {
    try await UNUserNotificationCenter.current().requestAuthorization(options: [
      .alert, .badge, .sound,
    ])
  }

  func setAppBadge(context: CallContext, args: LocalMail_SetAppBadgeArgs) async throws -> Bool {
    NSApp.dockTile.badgeLabel = args.contents > 0 ? String(Int(args.contents)) : nil
    return true
  }

  func showNotification(context: CallContext, args: LocalMail_ShowNotificationArgs) async throws
    -> Bool
  {
    let message = UNMutableNotificationContent()
    message.title = args.title
    message.body = args.body
    if !args.silent { message.sound = .default }
    try await UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: UUID().uuidString, content: message, trigger: nil))
    return true
  }
}

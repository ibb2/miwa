import CryptoKit
import Foundation
import SQLite3
import Security

struct MailError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

// Accessed only on the mail worker's serial queue.
final class MailStore {
  private var db: OpaquePointer?
  private let identity = Bundle.main.bundleIdentifier ?? "com.ib.miwa"
  static let callback =
    "com.googleusercontent.apps.611007919856-aj6ui4cnma1qojqi0iggbo1g8emg8p66:/oauthredirect"
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  static var attachments: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("mail")
  }

  deinit { sqlite3_close_v2(db) }

  func hasAccounts() throws -> Bool {
    try open()
    guard try !run(["sql": "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='accounts'"]).isEmpty
    else { return false }
    return try !run(["sql": "SELECT 1 FROM accounts LIMIT 1"]).isEmpty
  }

  private func open() throws {
    guard db == nil else { return }
    let root = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    // Keep the original path and schema, including downloaded files and sender decisions.
    let directory = root.appendingPathComponent("exact/\(identity)/data")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if sqlite3_open(directory.appendingPathComponent("miwa.db").path, &db) != SQLITE_OK {
      let error = failure()
      sqlite3_close_v2(db)
      db = nil
      throw error
    }
    sqlite3_busy_timeout(db, 5000)
  }

  private func failure() -> MailError { MailError(String(cString: sqlite3_errmsg(db))) }

  @discardableResult private func run(_ command: [String: Any]) throws -> [[Any]] {
    guard let db, let sql = command["sql"] as? String else { throw MailError("Invalid query") }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
    defer { sqlite3_finalize(statement) }
    let args = command["params"] as? [Any] ?? []
    guard args.count == sqlite3_bind_parameter_count(statement) else {
      throw MailError("Missing query argument")
    }
    for (index, arg) in args.enumerated() {
      let i = Int32(index + 1)
      let code: Int32
      switch arg {
      case let text as String:
        code = sqlite3_bind_text(statement, i, text, Int32(text.utf8.count), transient)
      case let number as NSNumber:
        code = sqlite3_bind_int64(statement, i, number.int64Value)
      case is NSNull: code = sqlite3_bind_null(statement, i)
      default:
        code = try bytes(arg).withUnsafeBytes {
          sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), transient)
        }
      }
      guard code == SQLITE_OK else { throw failure() }
    }
    var rows: [[Any]] = []
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return rows
      case SQLITE_ROW:
        rows.append(
          (0..<sqlite3_column_count(statement)).map { i -> Any in
            switch sqlite3_column_type(statement, i) {
            case SQLITE_INTEGER: return sqlite3_column_int64(statement, i)
            case SQLITE_FLOAT: return sqlite3_column_double(statement, i)
            case SQLITE_TEXT: return String(cString: sqlite3_column_text(statement, i))
            case SQLITE_BLOB:
              let data =
                sqlite3_column_blob(statement, i).map {
                  Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, i)))
                } ?? Data()
              return blob(data)
            default: return NSNull()
            }
          })
      default: throw failure()
      }
    }
  }

  private func credential(_ operation: String, _ name: String, _ value: String?) throws -> Any {
    guard (0..<16).contains(where: { name == "gmail.session" + String($0) }) else {
      throw MailError("Unknown session")
    }
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: identity, kSecAttrAccount: name,
    ]
    var status: OSStatus
    if operation == "get" {
      query[kSecReturnData] = true
      var item: CFTypeRef?
      status = SecItemCopyMatching(query as CFDictionary, &item)
      if let data = item as? Data { return String(decoding: data, as: UTF8.self) }
    } else if operation == "set", let value {
      let fields = [kSecValueData: Data(value.utf8)]
      status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
      if status == errSecItemNotFound {
        query[kSecValueData] = fields[kSecValueData]
        status = SecItemAdd(query as CFDictionary, nil)
      }
      guard status == errSecSuccess else {
        throw MailError("Cannot save Google session (\(status))")
      }
    } else {
      status = SecItemDelete(query as CFDictionary)
    }
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw MailError("Cannot access Google session (\(status))")
    }
    return NSNull()
  }

  private func blob(_ data: Data) -> [String: String] { ["base64": data.base64EncodedString()] }
  private func bytes(_ value: Any?) throws -> Data {
    guard let key = (value as? [String: String])?["base64"], let data = Data(base64Encoded: key)
    else { throw MailError("Invalid mail data") }
    return data
  }

  func handle(_ op: String, _ input: Any) throws -> Any {
    let args = input as? [String: Any] ?? [:]
    let text = input as? String ?? ""
    switch op {
    case "open": try open()
    case "close":
      sqlite3_close_v2(db)
      db = nil
    case "query", "execute": return try run(args)
    case "transaction":
      guard let commands = input as? [[String: Any]] else { throw MailError("Invalid transaction") }
      try run(["sql": "BEGIN IMMEDIATE"])
      do {
        for command in commands { try run(command) }
        try run(["sql": "COMMIT"])
      } catch {
        _ = try? run(["sql": "ROLLBACK"])
        throw error
      }
    case "get", "forget": return try credential(op, text, nil)
    case "set": return try credential(op, args["key"] as? String ?? "", args["value"] as? String)
    case "mkdir":
      try FileManager.default.createDirectory(
        at: Self.attachments, withIntermediateDirectories: true)
    case "save":
      let name = (args["path"] as? NSString)?.lastPathComponent ?? ""
      guard !name.isEmpty, !name.hasPrefix(".") else { throw MailError("Invalid filename") }
      try bytes(args["bytes"]).write(
        to: Self.attachments.appendingPathComponent(name), options: .atomic)
    case "callback": return Self.callback
    case "origin":
      guard let url = URL(string: text), url.scheme == "https", let host = url.host,
        url.user == nil, url.password == nil,
        url.port == nil || url.port == 443
      else { throw MailError("Invalid Google URL") }
      return "https://" + host.lowercased()
    case "random":
      guard let n = input as? Int, (1...65536).contains(n) else {
        throw MailError("Invalid random byte count")
      }
      var data = Data(count: n)
      guard
        data.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) })
          == errSecSuccess
      else { throw MailError("Random source unavailable") }
      return blob(data)
    case "sha256": return try blob(Data(SHA256.hash(data: bytes(input))))
    case "encode": return blob(Data(text.utf8))
    case "decode": return try String(decoding: bytes(input), as: UTF8.self)
    case "atob":
      guard let data = Data(base64Encoded: text) else { throw MailError("Invalid base64") }
      return String(data: data, encoding: .isoLatin1) ?? ""
    case "btoa": return text.data(using: .isoLatin1)?.base64EncodedString() ?? ""
    default: throw MailError("Unknown mail operation")
    }
    return NSNull()
  }
}

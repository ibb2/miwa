import AppKit
import AuthenticationServices
import JavaScriptCore

// JSCore and SQLite stay on one queue. Network replies return to that queue,
// allowing a local search or thread read while another request is downloading.
final class MailWorker: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.ib.miwa.mail", qos: .userInitiated)
  private var context: JSContext?
  private let store = MailStore()
  private var sequence = 0
  private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
  private static let transport = URLSession(
    configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  // Once the runtime is active, it owns all mailbox reads, including refreshes
  // after connect and disconnect. Serialize this first check with those writes.
  func needsSignIn() async throws -> Bool {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        continuation.resume(with: Result { try context == nil && !store.hasAccounts() })
      }
    }
  }

  @MainActor func call<T: Decodable>(_ source: String, _ args: [Any]) async throws -> T {
    let payload = try JSONSerialization.data(withJSONObject: args)
    let result: Data = try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        do {
          let js = try runtime()
          let values = try JSONSerialization.jsonObject(with: payload)
          sequence += 1
          pending[sequence] = continuation
          js.objectForKeyedSubscript("invokeMail").call(withArguments: [sequence, source, values])
          if let exception = js.exception {
            js.exception = nil
            pending.removeValue(forKey: sequence)?.resume(throwing: MailError(exception.toString()))
          }
        } catch { continuation.resume(throwing: error) }
      }
    }
    return try JSONDecoder().decode(T.self, from: result)
  }

  private func runtime() throws -> JSContext {
    if let context { return context }
    guard let js = JSContext(), let url = Bundle.main.url(forResource: "mail", withExtension: "js")
    else { throw MailError("Missing mail worker") }
    let sync: @convention(block) (String, String) -> String = { [store] operation, payload in
      do {
        let args = try JSONSerialization.jsonObject(
          with: Data(payload.utf8), options: .fragmentsAllowed)
        let value = try store.handle(operation, args)
        return String(
          decoding: try JSONSerialization.data(withJSONObject: ["value": value]), as: UTF8.self)
      } catch {
        let data = try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription]
        )
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
      }
    }
    let request: @convention(block) (Int, String, String) -> Void = {
      [weak self] id, operation, payload in
      guard let self else { return }
      Task {
        do {
          let response = try await self.request(operation, payload)
          self.resolve(id, "", response)
        } catch { self.resolve(id, error.localizedDescription, "") }
      }
    }
    let finish: @convention(block) (Int, String, String) -> Void = {
      [weak self] id, error, result in
      guard let continuation = self?.pending.removeValue(forKey: id) else { return }
      if error.isEmpty {
        continuation.resume(returning: Data(result.utf8))
      } else {
        continuation.resume(throwing: MailError(error))
      }
    }
    js.setObject(sync, forKeyedSubscript: "nativeCall" as NSString)
    js.setObject(request, forKeyedSubscript: "nativeRequest" as NSString)
    js.setObject(finish, forKeyedSubscript: "finishMail" as NSString)
    js.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
    if let exception = js.exception { throw MailError(exception.toString()) }
    context = js
    return js
  }

  private func resolve(_ id: Int, _ error: String, _ result: String) {
    queue.async { [self] in
      context?.objectForKeyedSubscript("resolveRequest").call(withArguments: [id, error, result])
    }
  }

  private func request(_ operation: String, _ payload: String) async throws -> String {
    let json = try JSONSerialization.jsonObject(
      with: Data(payload.utf8), options: .fragmentsAllowed)
    if operation == "authorize", let value = json as? String, let url = URL(string: value),
      url.scheme == "https", url.host == "accounts.google.com"
    {
      return try await GoogleSignIn().open(url)
    }
    guard operation == "fetch", let input = json as? [String: Any],
      let address = input["url"] as? String,
      let url = URL(string: address), url.scheme == "https", url.port == nil,
      [
        "gmail.googleapis.com", "people.googleapis.com", "oauth2.googleapis.com",
        "accounts.google.com",
      ].contains(url.host ?? "")
    else { throw MailError("Unexpected Google endpoint") }
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = input["method"] as? String
    request.allHTTPHeaderFields = input["headers"] as? [String: String]
    request.httpBody = (input["body"] as? String).map { Data($0.utf8) }
    let (data, response) = try await Self.transport.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MailError("Missing Google response")
    }
    let reply: [String: Any] = [
      "status": http.statusCode, "headers": http.allHeaderFields,
      "text": String(decoding: data, as: UTF8.self),
    ]
    return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
  }
}

@MainActor
private final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
  }
  func open(_ url: URL) async throws -> String {
    defer { session = nil }
    return try await withCheckedThrowingContinuation { continuation in
      let scheme = URL(string: MailStore.callback)?.scheme
      let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
        response, error in
        if let response {
          continuation.resume(returning: response.absoluteString)
        } else {
          continuation.resume(throwing: error ?? MailError("Sign-in cancelled"))
        }
      }
      session = auth
      auth.presentationContextProvider = self
      if !auth.start() {
        continuation.resume(throwing: MailError("Could not start Google sign-in"))
      }
    }
  }
}

import BackgroundTasks
import Foundation
import Security
import UserNotifications

private final class AlertSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum MessageAlerts {
  private static let id = (Bundle.main.bundleIdentifier ?? "com.oodexf.LiLite") + ".messages"
  private static let key = "alerts.owner"
  private static let countKey = "alerts.previousCount"
  private static var fields: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: id,
     kSecAttrAccount as String: "active"]
  }
  static var enabled: Bool { UserDefaults.standard.string(forKey: key) != nil }
  static func setEnabled(_ value: Bool) async throws {
    guard value else { try await AccountJar.shared.configureAlerts(nil); return }
    guard let user = try await AccountJar.shared.current() else { throw ServiceError("请先登录") }
    guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    else { throw ServiceError("请允许消息通知") }
    try Task.checkCancellation()
    try await AccountJar.shared.configureAlerts(user.id)
  }
  fileprivate static func enable(_ user: Identity) throws {
    guard let token = user.alertSession, !token.isEmpty, !token.contains(";"),
      token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ServiceError("请重新登录") }
    try disable()
    var f = fields
    f[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    f[kSecValueData as String] = Data(token.utf8)
    guard SecItemAdd(f as CFDictionary, nil) == errSecSuccess else { throw ServiceError("无法保存消息凭据") }
    UserDefaults.standard.set(user.id, forKey: key)
    do { try schedule() } catch { try disable(); throw error }
  }
  static func disable() throws {
    UserDefaults.standard.removeObject(forKey: key)
    UserDefaults.standard.removeObject(forKey: countKey)
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
    clearNotice()
    let status = SecItemDelete(fields as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw ServiceError("无法删除消息凭据") }
  }
  private static func clearNotice() {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [id])
    center.removeDeliveredNotifications(withIdentifiers: [id])
  }
  private static func token() -> String? {
    var f = fields
    f[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(f as CFDictionary, &result) == errSecSuccess,
      let bytes = result as? Data else { return nil }
    return String(data: bytes, encoding: .utf8)
  }
  static func reconcile(_ user: Identity?) throws {
    guard enabled else { return }
    if user?.id != UserDefaults.standard.string(forKey: key) || user?.alertSession == nil || user?.alertSession != token() {
      try disable()
    }
  }
  private static func schedule() throws {
    guard enabled else { return }
    let request = BGAppRefreshTaskRequest(identifier: id)
    request.earliestBeginDate = Date().addingTimeInterval(900)
    try BGTaskScheduler.shared.submit(request)
  }
  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
      let work = Task {
        do {
          try? schedule()
          try await refresh()
          task.setTaskCompleted(success: true)
        } catch { task.setTaskCompleted(success: false) }
      }
      task.expirationHandler = { work.cancel() }
    }
    try? schedule()
  }
  private struct Response: Decodable { let code: Int, data: IMUnreadFields? }
  private static func refresh() async throws {
    let defaults = UserDefaults.standard
    guard let owner = defaults.string(forKey: key), let session = token() else { return }
    func check() throws {
      try Task.checkCancellation()
      guard owner == defaults.string(forKey: key), token() == session else { throw CancellationError() }
    }
    let mask = UnreadTotals.visibleMask(defaults.object(forKey: "badge.messageMask") as? Int ?? 31,
      hideLikes: defaults.bool(forKey: "inbox.hideLikes"))
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    let client = URLSession(configuration: config, delegate: AlertSession(), delegateQueue: nil)
    defer { client.invalidateAndCancel() }
    func fields(_ url: String) async throws -> [String: Int64] {
      try check()
      guard let url = URL(string: url) else { throw URLError(.badURL) }
      var request = URLRequest(url: url, timeoutInterval: 9)
      request.httpShouldHandleCookies = false
      request.setValue("SESSDATA=" + session, forHTTPHeaderField: "Cookie")
      request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
      let (bytes, response) = try await client.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
      let reply = try JSONDecoder().decode(Response.self, from: bytes)
      guard reply.code == 0, let data = reply.data else { throw URLError(.badServerResponse) }
      return data.values
    }
    let pm = mask & 1 == 0 ? [:] : try await fields("https://api.vc.bilibili.com/session_svr/v1/session_svr/single_unread?build=0&mobi_app=web&unread_type=0&web_location=333.1365")
    let feed = mask & 30 == 0 ? [:] : try await fields("https://api.bilibili.com/x/msgfeed/unread?build=0&mobi_app=web")
    let count = UnreadTotals.messages(mask, pm, feed)
    try check()
    if count > defaults.integer(forKey: countKey) {
      let content = UNMutableNotificationContent()
      content.title = "未读消息"
      content.body = "你有 \(count) 条未读消息"
      content.sound = .default
      try await UNUserNotificationCenter.current().add(.init(identifier: id, content: content, trigger: nil))
      do { try check() } catch { clearNotice(); throw error }
    } else if count == 0 { clearNotice() }
    defaults.set(count, forKey: countKey)
  }
}

extension AccountJar {
  fileprivate func configureAlerts(_ owner: String?) throws {
    guard let owner else { try MessageAlerts.disable(); return }
    let s = try state()
    guard s.active == owner, let user = s.accounts.first(where: { $0.id == owner })
    else { throw ServiceError("账号已切换") }
    try MessageAlerts.enable(user)
  }
}

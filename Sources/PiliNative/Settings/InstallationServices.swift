import UIKit
import UserNotifications

@MainActor enum AppIcons {
  static var current: String? { UIApplication.shared.alternateIconName }
  static var available: [AppIconChoice] {
    guard UIApplication.shared.supportsAlternateIcons else { return [.init(name: nil)] }
    return AppIconChoice.catalog(Bundle.main.infoDictionary ?? [:], pad: UIDevice.current.userInterfaceIdiom == .pad)
  }
  static func select(_ choice: AppIconChoice) async throws {
    guard UIApplication.shared.applicationState == .active, available.contains(choice) else {
      throw ServiceError("此安装包不支持该图标")
    }
    guard current != choice.name else { return }
    try await UIApplication.shared.setAlternateIconName(choice.name)
  }
}

@MainActor enum InstallationLinks {
  static var refreshApps: [RefreshApp] { RefreshApp.allCases.filter { UIApplication.shared.canOpenURL($0.url) } }
  static func open(_ app: RefreshApp) async throws {
    guard refreshApps.contains(app), await UIApplication.shared.open(app.url) else { throw ServiceError("无法打开续签应用") }
  }
  /// Only after the user picks a specific package. Installation is confirmed by the external installer.
  static func openInstaller(_ release: UpstreamRelease, package: String) async throws {
    guard let url = release.installerURL(package: package), UIApplication.shared.canOpenURL(url),
      await UIApplication.shared.open(url) else { throw ServiceError("无法打开安装器，请从版本页下载") }
  }
}

@MainActor enum SigningReminder {
  typealias Frequency = InstallationProfile.Frequency
  private static let key = "installation.reminder.frequency"
  private static let expiryKey = "installation.reminder.expiration"
  private static let ids = (0..<6).map { "installation.expiry.\($0)" }
  private static var updating = false
  static var frequency: Frequency { Frequency(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .off }
  static func reconcile() async {
    guard frequency != .off else { return }
    guard let profile = InstallationProfile.current(), profile.expires > Date() else { try? await set(.off); return }
    guard UserDefaults.standard.object(forKey: expiryKey) as? Date != profile.expires else { return }
    do { try await set(frequency, prompt: false) }
    catch { await DiagnosticJournal.shared.add("签名提醒", "更新到期提醒失败") }
  }
  static func set(_ value: Frequency, prompt: Bool = true) async throws {
    guard !updating else { throw ServiceError("正在更新签名提醒") }
    updating = true
    defer { updating = false }
    let center = UNUserNotificationCenter.current()
    let defaults = UserDefaults.standard
    func clear() {
      center.removePendingNotificationRequests(withIdentifiers: ids)
      center.removeDeliveredNotifications(withIdentifiers: ids)
      defaults.removeObject(forKey: expiryKey)
      defaults.removeObject(forKey: key)
    }
    guard value != .off else { clear(); return }
    guard let profile = InstallationProfile.current() else { throw ServiceError("未找到适用于此安装包的签名描述文件") }
    if prompt {
      guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw ServiceError("请先允许通知") }
    }
    let dates = value.dates(expires: profile.expires, now: Date())
    guard !dates.isEmpty else { clear(); throw ServiceError("签名已到期或即将到期，请立即续签") }
    clear()
    do {
      for (id, date) in zip(ids, dates) {
        let content = UNMutableNotificationContent()
        content.title = "轻哩签名即将到期"
        content.body = "请在 \(profile.expires.formatted(date: .abbreviated, time: .shortened)) 前刷新签名。"
        content.sound = .default
        let components = Calendar.current.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute,.second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        try await center.add(.init(identifier: id, content: content, trigger: trigger))
      }
      defaults.set(profile.expires, forKey: expiryKey)
      defaults.set(value.rawValue, forKey: key)
    } catch { clear(); throw error }
  }
}

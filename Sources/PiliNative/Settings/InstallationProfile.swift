import Foundation

/// Informational only. The embedded plist describes provisioning, not a certificate trust decision.
struct InstallationProfile: Equatable {
  enum Kind: String { case personal, development, adHoc, enterprise, distribution }
  let kind: Kind, expires: Date
  static func current(bundle: Bundle = .main) -> Self? {
    guard let file = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
      let id = bundle.bundleIdentifier, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
    return parse(data, bundleID: id)
  }
  static func parse(_ data: Data, bundleID: String) -> Self? {
    guard !bundleID.isEmpty, data.count <= 8 * 1024 * 1024,
      let start = data.range(of: Data("<plist".utf8)),
      let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
      let p = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound),
        options: [], format: nil) as? [String: Any],
      let expires = p["ExpirationDate"] as? Date, let created = p["CreationDate"] as? Date, expires > created,
      let ent = p["Entitlements"] as? [String: Any], let full = ent["application-identifier"] as? String,
      let dot = full.firstIndex(of: "."), dot != full.startIndex else { return nil }
    let pattern = String(full[full.index(after: dot)...])
    guard pattern == bundleID || pattern == "*" || (pattern.hasSuffix(".*") && bundleID.hasPrefix(pattern.dropLast()))
    else { return nil }
    let kind: Kind
    if p["ProvisionsAllDevices"] as? Bool == true { kind = .enterprise }
    else if let devices = p["ProvisionedDevices"] as? [String], !devices.isEmpty {
      if ent["get-task-allow"] as? Bool == true {
        kind = p["LocalProvision"] as? Bool == true ? .personal : .development
      } else { kind = .adHoc }
    } else { kind = .distribution }
    return .init(kind: kind, expires: expires)
  }
  enum Frequency: String, CaseIterable {
    case off, once, daily, twiceDaily
    func dates(expires: Date, now: Date) -> [Date] {
      let hours: [Int]
      switch self {
      case .off: return []
      case .once: hours = [24]
      case .daily: hours = [72, 48, 24]
      case .twiceDaily: hours = [72, 60, 48, 36, 24, 12]
      }
      let dates = hours.map { expires.addingTimeInterval(-3600 * Double($0)) }.filter { $0 > now }
      if dates.isEmpty && expires.timeIntervalSince(now) > 120 { return [now.addingTimeInterval(60)] }
      return dates
    }
  }
}

enum RefreshApp: String, CaseIterable {
  case altstore, sidestore
  var url: URL { URL(string: rawValue + "://")! }
}

struct AppIconChoice: Identifiable, Equatable {
  let name: String?
  var id: String { name ?? "AppIcon" }
  static func catalog(_ info: [String: Any], pad: Bool) -> [Self] {
    let group = (pad ? info["CFBundleIcons~ipad"] : nil) ?? info["CFBundleIcons"]
    let icons = (group as? [String: Any])?["CFBundleAlternateIcons"] as? [String: Any] ?? [:]
    return [Self(name: nil)] + icons.keys.sorted().compactMap { key in
      guard !key.isEmpty, key != "AppIcon", icons[key] is [String: Any] else { return nil }
      return Self(name: key)
    }
  }
}

import SwiftUI

/// Comment times as the official client writes them: "刚刚", "5分钟前", "3小时前", "昨天 00:48",
/// "2天前" within a week, then "12-03" this year and "2024-12-03" before.
enum ReplyTime {
  static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "刚刚" }
    if seconds < 3600 { return "\(Int(seconds / 60))分钟前" }
    if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))小时前" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      f.dateFormat = "HH:mm"
      return "昨天 " + f.string(from: date)
    }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
      to: calendar.startOfDay(for: now)).day ?? 0
    if days < 7 { return "\(days)天前" }
    f.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MM-dd" : "yyyy-MM-dd"
    return f.string(from: date)
  }
}

/// Colours of the official comment area (2026-12 client).
enum ReplyPalette {
  /// "共7条回复 >": the official link blue, in both appearances.
  static let link = Color(uiColor: UIColor { t in
    t.userInterfaceStyle == .dark
      ? UIColor(red: 0.38, green: 0.65, blue: 0.93, alpha: 1)
      : UIColor(red: 0.13, green: 0.48, blue: 0.80, alpha: 1)
  })
  /// The reply preview box: a shade off the page background.
  static let previewBox = Color(uiColor: UIColor { t in
    t.userInterfaceStyle == .dark
      ? UIColor(red: 0.125, green: 0.13, blue: 0.14, alpha: 1)
      : UIColor(red: 0.957, green: 0.961, blue: 0.969, alpha: 1)
  })
  /// The video page under the player: white, and in dark mode the official dark grey rather than
  /// black.
  static let page = Color(uiColor: UIColor { t in
    t.userInterfaceStyle == .dark
      ? UIColor(red: 0.075, green: 0.078, blue: 0.086, alpha: 1)
      : .systemBackground
  })
}

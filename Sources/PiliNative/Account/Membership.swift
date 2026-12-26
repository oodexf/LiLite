import Foundation

/// The nav endpoint reports B coins separately from the ordinary coin balance (money).
struct Membership: Decodable {
  let mid: Int64, uname: String
  let active: Bool, annual: Bool
  let expires: Date?, card: String?, bCoins: Decimal?, autoRenew: Bool?
  private struct VIP: Decodable {
    let status: Int?, type: Int?, due_date: Int64?, vip_pay_type: Int?, label: Label?
  }
  private struct Label: Decodable { let text: String? }
  private enum Keys: String, CodingKey {
    case mid, uname, vip, vipType, vipStatus, vipDueDate, vip_pay_type, vipPayType, wallet
  }
  private enum Balance: String, CodingKey { case bcoin_balance }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    mid = try c.decode(Int64.self, forKey: .mid)
    uname = try c.decode(String.self, forKey: .uname)
    let vip = try? c.decode(VIP.self, forKey: .vip)
    active = ((try? c.decode(Int.self, forKey: .vipStatus)) ?? vip?.status) == 1
    annual = ((try? c.decode(Int.self, forKey: .vipType)) ?? vip?.type) == 2
    card = vip?.label?.text
    let pay = (try? c.decode(Int.self, forKey: .vip_pay_type)) ?? (try? c.decode(Int.self, forKey: .vipPayType)) ?? vip?.vip_pay_type
    autoRenew = pay == 1 ? true : pay == 0 ? false : nil
    let due = (try? c.decode(Int64.self, forKey: .vipDueDate)) ?? vip?.due_date
    expires = due.flatMap { value in
      guard value > 0 else { return nil }
      return Date(timeIntervalSince1970: Double(value) / (value >= 100_000_000_000 ? 1000 : 1))
    }
    let wallet = try? c.nestedContainer(keyedBy: Balance.self, forKey: .wallet)
    if let amount = try? wallet?.decode(Decimal.self, forKey: .bcoin_balance) { bCoins = amount }
    else if let amount = try? wallet?.decode(String.self, forKey: .bcoin_balance),
      amount.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil {
      bCoins = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX"))
    } else { bCoins = nil }
  }
  enum Page: String, CaseIterable {
    case subscribe = "https://account.bilibili.com/big"
    case manageRenewal = "https://big.bilibili.com/mobile/continuity"
    case wallet = "https://pay.bilibili.com/pay-v2-web/bcoin_index"
    var url: URL { URL(string: rawValue)! }
  }
}

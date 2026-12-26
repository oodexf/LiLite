import Foundation

@main struct CheckListen {
  struct Item: Identifiable { let id: Int }
  static func main() {
    var rows = [Item]()
    for id in 0...105 { rows = ListenPolicy.record(Item(id: id), in: rows) }
    precondition(rows.count == 100 && rows.last?.id == 6)
    rows = ListenPolicy.record(Item(id: 10), in: rows)
    precondition(rows.first?.id == 10 && rows.count == 100 && Set(rows.map(\.id)).count == 100)
    for flags in 0..<16 {
      let record = ListenPolicy.mayRecord(signedIn: flags & 1 != 0, heartbeat: flags & 2 != 0,
        offline: flags & 4 != 0, preview: flags & 8 != 0)
      precondition(record == [0, 2, 3].contains(flags))
    }
    for flags in 0..<8 {
      let warm = ListenPolicy.mayWarm(wifi: flags & 1 != 0, expensive: flags & 2 != 0, constrained: flags & 4 != 0)
      precondition(warm == (flags == 1))
    }
    precondition(ListenPolicy.neighbors(0, count: 1).isEmpty)
    precondition(ListenPolicy.neighbors(1, count: 3) == [2, 0])
    precondition(ListenPolicy.neighbors(2, count: 3) == [1])
  }
}

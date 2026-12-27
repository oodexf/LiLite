import Foundation

@main struct CheckDashMovie {
  static func words(_ values: [UInt32]) -> Data {
    var result = Data()
    for var n in values.map({ $0.bigEndian }) { withUnsafeBytes(of: &n) { result.append(contentsOf: $0) } }
    return result
  }
  static func box(_ tag: String, _ body: Data) -> Data {
    words([UInt32(body.count + 8)]) + Data(tag.utf8) + body
  }
  static func initial(_ codec: String, _ sets: [UInt8], trim: UInt32 = 0) -> Data {
    var config = Data(repeating: 0, count: 22)
    config.append(UInt8(sets.count))
    for id in sets { config += Data([id, 0, 1, 0, 2, id << 1, 1]) }
    let entry = box(codec, Data(repeating: 0, count: 78) + box("hvcC", config))
    let table = box("stbl", box("stsd", words([0, 1]) + entry))
    let minf = box("minf", box("vmhd", Data()) + box("dinf", Data()) + table)
    let time = words([0, 0, 0, 1000, 0, 0])
    let handler = box("hdlr", words([0, 0]) + Data("vide".utf8))
    let mdia = box("mdia", box("mdhd", time) + handler + minf)
    let tkhd = box("tkhd", words([0, 0, 0, 1]) + Data(repeating: 0, count: 68))
    let edit = box("edts", box("elst", words([0, 1, 0, trim, 65536])))
    return box("moov", box("mvhd", time) + box("trak", tkhd + edit + mdia))
  }
  static func fragment(_ at: Int64, _ time: UInt32, pair: Bool) -> DashMovie.Fragment {
    let tfhd = box("tfhd", words([0x20022, 1, 1, 0x10000]))
    let tfdt = box("tfdt", words([0, time]))
    func head(_ offset: UInt32) -> Data {
      var run: [UInt32] = [0x01000b05, pair ? 2 : 1, offset, 0, 40, 3, 5]
      if pair { run += [40, 4, UInt32.max - 4] }
      return box("moof", box("traf", tfhd + tfdt + box("trun", words(run))))
    }
    let data = head(UInt32(head(0).count + 8))
    return .init(span: ByteSpan(at, at + 999), head: data)
  }
  static func main() throws {
    let a = fragment(1000, 2000, pair: true), b = fragment(3000, 2080, pair: false)
    func movie(_ tag: String, _ sets: [UInt8], trim: UInt32 = 0) throws -> DashMovie {
      try DashMovie(video: .init(initial: initial(tag, sets, trim: trim), fragments: [a, b], after: 3), audio: nil)
    }
    func table(_ m: DashMovie, _ name: String) -> Data {
      let d = m.header, p = d.range(of: Data(name.utf8))!.upperBound
      let size = d[(p - 8)..<(p - 4)].reduce(0) { $0 * 256 + Int($1) }
      return d.subdata(in: p..<(p + size - 8))
    }
    let sets: [UInt8] = [32, 33, 34], m = try movie("hev1", sets)
    let h = Int64(m.header.count), off = UInt32(h)
    precondition(m.seconds == 5.12 && m.size == h + 10)
    precondition(table(m, "stts") == words([0, 1, 3, 40]))
    precondition(table(m, "ctts") == words([1 << 24, 3, 1, 5, 1, UInt32.max - 4, 1, 5]))
    precondition(table(m, "stss") == words([0, 2, 1, 3]))
    precondition(table(m, "stsc") == words([0, 2, 1, 2, 1, 2, 1, 1]))
    precondition(table(m, "stsz") == words([0, 0, 3, 3, 4, 3]))
    precondition(table(m, "co64") == words([0, 2, 0, off, 0, off + 7]))
    let empty: UInt32 = .max
    precondition(table(m, "elst") == words([1 << 24, 3, 0, 2000, empty, empty, 65536,
      0, 120, 0, 0, 65536, 0, 3000, empty, empty, 65536]))
    let trimmed = try movie("dvhe", sets, trim: 2020)
    precondition(table(trimmed, "elst") == words([1 << 24, 2, 0, 100, 0, 20, 65536, 0, 3000, empty, empty, 65536]))
    precondition(table(m, "stsd").range(of: Data("hvc1".utf8)) != nil)
    precondition(table(trimmed, "stsd").range(of: Data("dvh1".utf8)) != nil)
    for id in sets {
      do { _ = try movie("hev1", sets.filter { $0 != id }); fatalError("missing parameter set") }
      catch DashMovie.Problem.unsupported {}
    }
    let x = a.span.lower + Int64(a.head.count + 8), y = b.span.lower + Int64(b.head.count + 8)
    precondition(m.parts(h - 2, h + 1) == [.header(Int(h - 2)..<Int(h)), .media(lane: 0, ByteSpan(x, x + 1))])
    precondition(m.parts(h + 5, h + 8) == [.media(lane: 0, ByteSpan(x + 5, x + 6)), .media(lane: 0, ByteSpan(y, y + 1))])
    precondition(m.parts(-1, h).isEmpty && m.parts(h, m.size).isEmpty)
    for (data, need) in [(Data(), 16), (a.head.dropLast(), a.head.count), (words([1, 0]), 16)] {
      do { _ = try DashMovie.moofEnd(data); fatalError("short head") }
      catch DashMovie.Problem.short(let n) { precondition(n == need) }
    }
    for token in ["abc", "00000000000000000001nws_multipart_boundary"] {
      let sep = "\r\n--\(token)"
      let one = sep + "\r\nContent-Range: bytes 8-10/20\r\n\r\nxyz"
      let two = sep + "\r\nX: y\r\ncontent-range: bytes 0-2/20\r\n\r\nabc"
      func parse(_ s: String) -> [Data?] {
        DashMovie.multipart(Data(s.utf8), wanted: [ByteSpan(1, 2), ByteSpan(8, 10)])
      }
      precondition(parse(one + two + sep + "--") == [Data("bc".utf8), Data("xyz".utf8)])
      precondition(parse(one + sep + "--") == [nil, Data("xyz".utf8)])
      precondition(parse(one + two) == [nil, nil])
      precondition(parse(one + two + sep + "\r\n") == [nil, nil])
      precondition(parse(one + sep + "\r\n\r\nabc" + sep + "--") == [nil, nil])
    }
    print("DashMovie OK")
  }
}

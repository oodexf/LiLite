import Foundation

/// AVPlayer treats an HLS item above 2× as a scan: it drops the forward buffer, fetches segments
/// again and shows only keyframes (one per 5 s DASH fragment here). A file-based asset decodes
/// every frame at those rates. This lays the DASH tracks out as one non-fragmented MP4: the init
/// segments give the sample descriptions, every moof gives the sample tables, and each fragment's
/// payload stays where it is in the original resource, read through the bridge's byte window.
struct DashMovie {
  enum Problem: Error { case malformed, unsupported, short(Int) }
  struct Fragment { let span: ByteSpan, head: Data }
  /// `after`: seconds of this track that follow the last fragment given (0 when it is the last).
  struct Track { let initial: Data, fragments: [Fragment]; var after: Double = 0 }
  enum Part: Equatable { case header(Range<Int>), media(lane: Int, ByteSpan) }
  private struct Chunk { let lane: Int, source: ByteSpan, at: Int64 }
  let header: Data
  private let chunks: [Chunk]
  let size: Int64
  let seconds: Double

  init(video: Track, audio: Track?) throws {
    var tracks = [try Layout(video, lane: 0)]
    if let audio { tracks.append(try Layout(audio, lane: 1)) }
    guard tracks[0].handler == fourcc("vide"), tracks.dropFirst().allSatisfy({ $0.handler == fourcc("soun") })
    else { throw Problem.unsupported }
    // Interleave by decode time, the order a sequential reader needs both tracks in.
    var order: [(time: Double, lane: Int, index: Int)] = []
    for (lane, t) in tracks.enumerated() {
      // A seek can leave the two tracks with different leading empty edits.
      let lead = t.edits.first.flatMap { $0.media == -1 ? $0.duration : nil } ?? 0
      for (i, c) in t.chunks.enumerated() {
        order.append((Double(lead + c.time) / Double(t.timescale), lane, i))
      }
    }
    order.sort { $0.time != $1.time ? $0.time < $1.time : ($0.lane, $0.index) < ($1.lane, $1.index) }
    let scale: UInt32 = 1000
    let ftyp = Self.brands(video.initial)
    let length = Self.movie(tracks, scale: scale, offsets: tracks.map { [UInt64](repeating: 0, count: $0.chunks.count) }).count
    let start = Int64(ftyp.count + length + 16)
    var offsets = tracks.map { [UInt64](repeating: 0, count: $0.chunks.count) }
    var placed: [Chunk] = []
    placed.reserveCapacity(order.count)
    var at = start
    for o in order {
      let c = tracks[o.lane].chunks[o.index]
      offsets[o.lane][o.index] = UInt64(at)
      placed.append(Chunk(lane: tracks[o.lane].lane, source: c.source, at: at))
      at += c.source.count
    }
    let moov = Self.movie(tracks, scale: scale, offsets: offsets)
    guard moov.count == length else { throw Problem.malformed }
    var head = ftyp + moov
    head += Self.u32(1) + Array("mdat".utf8) + Self.u64(UInt64(at - start + 16))
    header = Data(head)
    chunks = placed
    size = at
    seconds = tracks.map { Double($0.presented) / Double($0.timescale) }.max() ?? 0
  }

  /// The original resources that hold `lower...upper` of the movie, in order.
  func parts(_ lower: Int64, _ upper: Int64) -> [Part] {
    guard lower >= 0, upper >= lower, upper < size else { return [] }
    var result: [Part] = []
    if lower < Int64(header.count) {
      result.append(.header(Int(lower)..<Int(min(upper + 1, Int64(header.count)))))
    }
    var lo = 0, hi = chunks.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if chunks[mid].at + chunks[mid].source.count <= lower { lo = mid + 1 } else { hi = mid }
    }
    var i = lo
    while i < chunks.count, chunks[i].at <= upper {
      let c = chunks[i]
      let a = max(lower, c.at) - c.at, b = min(upper, c.at + c.source.count - 1) - c.at
      if a <= b { result.append(.media(lane: c.lane, ByteSpan(c.source.lower + a, c.source.lower + b))) }
      i += 1
    }
    return result
  }

  /// Bytes a fragment head must hold to contain its whole moof box.
  static func moofEnd(_ head: Data) throws -> Int {
    let b = [UInt8](head)
    return try Atom.moof(b).end
  }

  /// Pieces of a multipart/byteranges body. Some CDNs label it application/octet-stream without a
  /// boundary parameter, so take the boundary from the body and trust each part's Content-Range.
  static func multipart(_ body: Data, wanted: [ByteSpan]) -> [Data?] {
    let b = [UInt8](body)
    var p = 0
    while p < b.count, b[p] == 13 || b[p] == 10 { p += 1 }
    func line() -> ArraySlice<UInt8>? {
      var e = p
      while e + 1 < b.count, !(b[e] == 13 && b[e + 1] == 10) { e += 1 }
      guard e + 1 < b.count else { return nil }
      defer { p = e + 2 }
      return b[p..<e]
    }
    guard let first = line(), first.count > 2, first.starts(with: [45, 45]) else {
      return wanted.map { _ in nil }
    }
    let boundary = Array(first)
    var parts: [(ByteSpan, Range<Int>)] = []
    var closed = false
    while parts.count < wanted.count {
      var span: ByteSpan?
      while let l = line(), !l.isEmpty {
        let text = String(decoding: l, as: UTF8.self).lowercased()
        guard text.hasPrefix("content-range:") else { continue }
        let spec = text.dropFirst(14).trimmingCharacters(in: .whitespaces)
        let fields = spec.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard span == nil, spec.hasPrefix("bytes "), fields.count == 2,
          let s = ByteSpan(String(fields[0])), fields[1] == "*" || (Int64(fields[1]) ?? 0) > s.upper
        else { return wanted.map { _ in nil } }
        span = s
      }
      guard let span, span.count <= Int64(b.count - p) else { return wanted.map { _ in nil } }
      let n = Int(span.count)
      parts.append((span, p..<(p + n)))
      p += n
      guard p + 2 <= b.count, b[p] == 13, b[p + 1] == 10 else { return wanted.map { _ in nil } }
      p += 2
      guard b.count - p >= boundary.count, b[p..<p + boundary.count].elementsEqual(boundary) else {
        return wanted.map { _ in nil }
      }
      p += boundary.count
      if b.count - p >= 2, b[p] == 45, b[p + 1] == 45 { closed = true; break }
      guard b.count - p >= 2, b[p] == 13, b[p + 1] == 10 else { return wanted.map { _ in nil } }
      p += 2
    }
    guard closed else { return wanted.map { _ in nil } }
    return wanted.map { w in
      guard let (s, r) = parts.first(where: { $0.0.lower <= w.lower && $0.0.upper >= w.upper }) else { return nil }
      let from = r.lowerBound + Int(w.lower - s.lower)
      return Data(b[from..<(from + Int(w.count))])
    }
  }
}

fileprivate func fourcc(_ s: StaticString) -> UInt32 {
  s.withUTF8Buffer { $0.reduce(0) { $0 << 8 | UInt32($1) } }
}

private struct Atom {
  let kind: UInt32, start: Int, body: Int, end: Int
  static func list(_ b: [UInt8], _ from: Int, _ to: Int) throws -> [Atom] {
    var result: [Atom] = []
    var p = from
    while p < to {
      let a = try one(b, p, to)
      result.append(a)
      p = a.end
    }
    return result
  }
  static func one(_ b: [UInt8], _ p: Int, _ to: Int) throws -> Atom {
    guard p >= 0, to - p >= 8, to <= b.count else { throw DashMovie.Problem.malformed }
    var size = Int(DashMovie.read(b, p, 4)), body = p + 8
    if size == 1 {
      guard to - p >= 16 else { throw DashMovie.Problem.malformed }
      let big = DashMovie.read(b, p + 8, 8)
      guard big <= UInt64(Int32.max) else { throw DashMovie.Problem.malformed }
      size = Int(big)
      body = p + 16
    } else if size == 0 {
      size = to - p
    }
    guard size >= body - p, size <= to - p else { throw DashMovie.Problem.malformed }
    return Atom(kind: UInt32(DashMovie.read(b, p + 4, 4)), start: p, body: body, end: p + size)
  }
  /// The first moof in a fragment's head. Boxes before it (styp, prft, emsg) are skipped.
  static func moof(_ b: [UInt8]) throws -> Atom {
    var p = 0
    while true {
      guard b.count - p >= 8 else { throw DashMovie.Problem.short(p + 16) }
      var size = Int(DashMovie.read(b, p, 4))
      if size == 1 {
        guard b.count - p >= 16 else { throw DashMovie.Problem.short(p + 16) }
        let big = DashMovie.read(b, p + 8, 8)
        guard big <= UInt64(Int32.max) else { throw DashMovie.Problem.malformed }
        size = Int(big)
      }
      guard size >= 8 else { throw DashMovie.Problem.malformed }
      let kind = UInt32(DashMovie.read(b, p + 4, 4))
      if kind == fourcc("moof") {
        guard p + size <= b.count else { throw DashMovie.Problem.short(p + size) }
        return try one(b, p, p + size)
      }
      guard kind != fourcc("mdat") else { throw DashMovie.Problem.malformed }
      guard p + size <= b.count else { throw DashMovie.Problem.short(p + size + 16) }
      p += size
    }
  }
  func children(_ b: [UInt8], skip: Int = 0) throws -> [Atom] { try Atom.list(b, body + skip, end) }
  func child(_ b: [UInt8], _ kind: StaticString) throws -> Atom {
    guard let a = try children(b).first(where: { $0.kind == fourcc(kind) }) else { throw DashMovie.Problem.malformed }
    return a
  }
}

extension DashMovie {
  static func read(_ b: [UInt8], _ at: Int, _ n: Int) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<n { v = v << 8 | UInt64(b[at + i]) }
    return v
  }
  fileprivate static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
  fileprivate static func u32(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
  fileprivate static func u64(_ v: UInt64) -> [UInt8] { [56, 48, 40, 32, 24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
  fileprivate static func box(_ kind: String, _ body: [UInt8]) -> [UInt8] {
    u32(UInt32(body.count + 8)) + Array(kind.utf8) + body
  }
  fileprivate static func full(_ kind: String, _ version: UInt8, _ flags: UInt32, _ body: [UInt8]) -> [UInt8] {
    box(kind, [version, UInt8(flags >> 16 & 0xff), UInt8(flags >> 8 & 0xff), UInt8(flags & 0xff)] + body)
  }

  /// Keep the source brands that apply to a plain file and drop the DASH-only ones.
  fileprivate static func brands(_ initial: Data) -> [UInt8] {
    var brands = ["isom", "iso2", "mp41"].map { fourcc_(Array($0.utf8)) }
    let b = [UInt8](initial)
    if let ftyp = try? Atom.list(b, 0, b.count).first(where: { $0.kind == fourcc("ftyp") }), ftyp.end - ftyp.body >= 8 {
      var p = ftyp.body + 8
      while p + 4 <= ftyp.end {
        let brand = UInt32(read(b, p, 4))
        if ![fourcc("dash"), fourcc("msdh"), fourcc("msix")].contains(brand), !brands.contains(brand) { brands.append(brand) }
        p += 4
      }
    }
    return box("ftyp", Array("isom".utf8) + u32(512) + brands.flatMap { u32($0) })
  }
  private static func fourcc_(_ s: [UInt8]) -> UInt32 { s.reduce(0) { $0 << 8 | UInt32($1) } }

  fileprivate static func movie(_ tracks: [Layout], scale: UInt32, offsets: [[UInt64]]) -> [UInt8] {
    let lengths = tracks.map { $0.duration(in: scale) }
    var mvhd = u64(0) + u64(0) + u32(scale) + u64(lengths.max() ?? 0) + u32(0x0001_0000) + u16(0x0100)
    mvhd += [UInt8](repeating: 0, count: 10) + Layout.identity + [UInt8](repeating: 0, count: 24)
    mvhd += u32(UInt32(tracks.count + 1))
    var body = full("mvhd", 1, 0, mvhd)
    for (i, t) in tracks.enumerated() {
      body += t.trak(id: UInt32(i + 1), scale: scale, offsets: offsets[i])
    }
    return box("moov", body)
  }
}

/// One DASH track reduced to what a non-fragmented trak needs.
private struct Layout {
  struct Chunk { let source: ByteSpan, first: Int, count: Int, time: UInt64 }
  static let identity: [UInt8] = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000]
    .flatMap { DashMovie.u32($0) }
  let lane: Int
  var handler: UInt32 = 0, timescale: UInt32 = 0, language: [UInt8] = [0x55, 0xc4]
  var layer: UInt16 = 0, group: UInt16 = 0, volume: UInt16 = 0, width: UInt32 = 0, height: UInt32 = 0
  var matrix = Layout.identity
  var hdlr: [UInt8] = [], mediaHeader: [UInt8] = [], dinf: [UInt8] = [], stsd: [UInt8] = []
  // Edits in this track's media timescale; -1 marks an empty edit.
  var edits: [(duration: UInt64, media: Int64)] = []
  var durations: [UInt32] = [], sizes: [UInt32] = [], offsets: [Int32] = [], sync: [UInt32] = []
  var chunks: [Chunk] = []
  var total: UInt64 = 0

  init(_ track: DashMovie.Track, lane: Int) throws {
    self.lane = lane
    let b = [UInt8](track.initial)
    guard let moov = try Atom.list(b, 0, b.count).first(where: { $0.kind == fourcc("moov") }) else {
      throw DashMovie.Problem.malformed
    }
    let top = try moov.children(b)
    let traks = top.filter { $0.kind == fourcc("trak") }
    guard traks.count == 1, let mvhd = top.first(where: { $0.kind == fourcc("mvhd") }) else {
      throw DashMovie.Problem.unsupported
    }
    guard mvhd.end - mvhd.body >= 16, mvhd.end - mvhd.body >= (b[mvhd.body] == 1 ? 24 : 16) else { throw DashMovie.Problem.malformed }
    let movieScale = UInt32(DashMovie.read(b, mvhd.body + (b[mvhd.body] == 1 ? 20 : 12), 4))
    let trak = traks[0]
    let tkhd = try trak.child(b, "tkhd")
    guard tkhd.end - tkhd.body >= 24 else { throw DashMovie.Problem.malformed }
    let v1 = b[tkhd.body] == 1
    let id = UInt32(DashMovie.read(b, tkhd.body + (v1 ? 20 : 12), 4))
    var p = tkhd.body + (v1 ? 44 : 32)
    guard p + 52 <= tkhd.end else { throw DashMovie.Problem.malformed }
    layer = UInt16(DashMovie.read(b, p, 2)); group = UInt16(DashMovie.read(b, p + 2, 2))
    volume = UInt16(DashMovie.read(b, p + 4, 2))
    p += 8
    matrix = Array(b[p..<p + 36])
    width = UInt32(DashMovie.read(b, p + 36, 4)); height = UInt32(DashMovie.read(b, p + 40, 4))
    let mdia = try trak.child(b, "mdia")
    let mdhd = try mdia.child(b, "mdhd")
    guard mdhd.end - mdhd.body >= 24 else { throw DashMovie.Problem.malformed }
    let m1 = b[mdhd.body] == 1
    timescale = UInt32(DashMovie.read(b, mdhd.body + (m1 ? 20 : 12), 4))
    let lang = mdhd.body + (m1 ? 32 : 20)
    guard timescale > 0, movieScale > 0, lang + 2 <= mdhd.end else { throw DashMovie.Problem.malformed }
    language = Array(b[lang..<lang + 2])
    let hd = try mdia.child(b, "hdlr")
    guard hd.end - hd.body >= 12 else { throw DashMovie.Problem.malformed }
    handler = UInt32(DashMovie.read(b, hd.body + 8, 4))
    hdlr = Array(b[hd.start..<hd.end])
    let minf = try mdia.child(b, "minf")
    for a in try minf.children(b) {
      if [fourcc("vmhd"), fourcc("smhd"), fourcc("sthd"), fourcc("nmhd")].contains(a.kind) {
        mediaHeader = Array(b[a.start..<a.end])
      }
      if a.kind == fourcc("dinf") { dinf = Array(b[a.start..<a.end]) }
    }
    let box = try minf.child(b, "stbl").child(b, "stsd")
    let entries = try box.children(b, skip: 8)
    // Protected or multi-description tracks stay on HLS.
    guard !mediaHeader.isEmpty, !dinf.isEmpty, entries.count == 1, DashMovie.read(b, box.body + 4, 4) == 1,
      ![fourcc("encv"), fourcc("enca")].contains(entries[0].kind)
    else { throw DashMovie.Problem.unsupported }
    stsd = Array(b[box.start..<box.end])
    // HLS takes hev1/dvhe; a movie file only plays the out-of-band entries. Retag this copy when
    // the configuration box already holds every parameter set, as hvc1/dvh1 require.
    let entry = entries[0]
    if entry.kind == fourcc("hev1") || entry.kind == fourcc("dvhe") {
      guard entry.end - entry.body > 78,
        let config = try Atom.list(b, entry.body + 78, entry.end).first(where: { $0.kind == fourcc("hvcC") }),
        Self.parameterSets(b, config)
      else { throw DashMovie.Problem.unsupported }
      let at = entry.start + 4 - box.start
      stsd.replaceSubrange(at..<at + 4, with: Array((entry.kind == fourcc("hev1") ? "hvc1" : "dvh1").utf8))
    }
    var originals: [(UInt64, Int64)] = []
    if let edts = try trak.children(b).first(where: { $0.kind == fourcc("edts") }),
      let elst = try edts.children(b).first(where: { $0.kind == fourcc("elst") }) {
      guard elst.end - elst.body >= 8 else { throw DashMovie.Problem.malformed }
      let e1 = b[elst.body] == 1, n = Int(DashMovie.read(b, elst.body + 4, 4)), w = e1 ? 20 : 12
      guard n <= 8, elst.body + 8 + n * w <= elst.end else { throw DashMovie.Problem.malformed }
      for i in 0..<n {
        let q = elst.body + 8 + i * w
        let d = DashMovie.read(b, q, e1 ? 8 : 4)
        let raw = DashMovie.read(b, q + (e1 ? 8 : 4), e1 ? 8 : 4)
        let media = e1 ? Int64(bitPattern: raw) : Int64(Int32(bitPattern: UInt32(raw)))
        guard DashMovie.read(b, q + (e1 ? 16 : 8), 4) == 0x0001_0000 else { throw DashMovie.Problem.unsupported }
        guard d <= UInt64.max / UInt64(timescale) else { throw DashMovie.Problem.malformed }
        originals.append((d * UInt64(timescale) / UInt64(movieScale), media))
      }
    }
    var defaults: (desc: UInt32, duration: UInt32, size: UInt32, flags: UInt32) = (1, 0, 0, 0)
    if let mvex = top.first(where: { $0.kind == fourcc("mvex") }) {
      for trex in try mvex.children(b) where trex.kind == fourcc("trex") && trex.end - trex.body >= 24 {
        guard DashMovie.read(b, trex.body + 4, 4) == id else { continue }
        defaults = (UInt32(DashMovie.read(b, trex.body + 8, 4)), UInt32(DashMovie.read(b, trex.body + 12, 4)),
          UInt32(DashMovie.read(b, trex.body + 16, 4)), UInt32(DashMovie.read(b, trex.body + 20, 4)))
      }
    }
    var start: UInt64?
    for f in track.fragments {
      try add(f, track: id, defaults: defaults, start: &start)
    }
    guard !durations.isEmpty, let start else { throw DashMovie.Problem.malformed }
    edits = try Self.edits(originals, start: start, total: total,
      after: UInt64(max(0, track.after) * Double(timescale)))
  }

  /// Whether an hvcC carries at least one VPS, SPS and PPS.
  private static func parameterSets(_ b: [UInt8], _ config: Atom) -> Bool {
    guard config.end - config.body >= 23 else { return false }
    var p = config.body + 23, found = Set<UInt8>()
    for _ in 0..<Int(b[config.body + 22]) {
      guard p + 3 <= config.end else { return false }
      let type = b[p] & 0x3f, count = Int(DashMovie.read(b, p + 1, 2))
      p += 3
      for _ in 0..<count {
        guard p + 2 <= config.end else { return false }
        let n = Int(DashMovie.read(b, p, 2))
        guard n > 0, p + 2 + n <= config.end else { return false }
        p += 2 + n
      }
      if count > 0 { found.insert(type) }
    }
    return found.isSuperset(of: [32, 33, 34])
  }

  /// Sample tables count decode time from the first given fragment (`start` in the source's media
  /// time). Keep every sample's original presentation time: shift by the source's leading empty
  /// edits and media start, and pad the end so a window of fragments keeps the full duration.
  private static func edits(_ originals: [(UInt64, Int64)], start: UInt64, total: UInt64, after: UInt64) throws
    -> [(duration: UInt64, media: Int64)]
  {
    var empty: UInt64 = 0, media: Int64 = 0, seen = false
    for (i, e) in originals.enumerated() {
      if e.1 == -1 {
        guard !seen else { throw DashMovie.Problem.unsupported }
        guard e.0 <= UInt64(Int64.max) - empty else { throw DashMovie.Problem.malformed }
        empty += e.0
        continue
      }
      // One media edit, last. Fragmented files leave its duration 0 or approximate.
      guard i == originals.count - 1, e.1 >= 0 else { throw DashMovie.Problem.unsupported }
      media = e.1
      seen = true
    }
    // Source media time x presents at empty + x - media; here x = y + start.
    guard start <= UInt64(Int64.max) - empty else { throw DashMovie.Problem.malformed }
    var lead = Int64(empty) + Int64(start) - media, from: Int64 = 0
    if lead < 0 { from = -lead; lead = 0 }
    guard UInt64(from) < total else { throw DashMovie.Problem.unsupported }
    guard lead > 0 || from > 0 || after > 0 || !originals.isEmpty else { return [] }
    var result: [(duration: UInt64, media: Int64)] = []
    if lead > 0 { result.append((UInt64(lead), -1)) }
    result.append((total - UInt64(from), from))
    guard UInt64(lead) + total <= UInt64.max / 1000, after <= UInt64.max / 1000 - total - UInt64(lead) else {
      throw DashMovie.Problem.malformed
    }
    if after > 0 { result.append((after, -1)) }
    return result
  }

  private mutating func add(
    _ f: DashMovie.Fragment, track: UInt32, defaults: (desc: UInt32, duration: UInt32, size: UInt32, flags: UInt32),
    start: inout UInt64?
  ) throws {
    let b = [UInt8](f.head)
    let moof = try Atom.moof(b)
    let origin = f.span.lower + Int64(moof.start)
    var first = true, found = false
    for traf in try moof.children(b) where traf.kind == fourcc("traf") {
      let parts = try traf.children(b)
      guard let tfhd = parts.first(where: { $0.kind == fourcc("tfhd") }), tfhd.end - tfhd.body >= 8 else {
        throw DashMovie.Problem.malformed
      }
      defer { first = false }
      guard UInt32(DashMovie.read(b, tfhd.body + 4, 4)) == track else { continue }
      guard !found, !parts.contains(where: { [fourcc("senc"), fourcc("saiz"), fourcc("saio")].contains($0.kind) })
      else { throw DashMovie.Problem.unsupported }
      found = true
      let flags = UInt32(DashMovie.read(b, tfhd.body, 4)) & 0xff_ffff
      var p = tfhd.body + 8
      func take(_ n: Int) throws -> UInt64 {
        guard p + n <= tfhd.end else { throw DashMovie.Problem.malformed }
        defer { p += n }
        return DashMovie.read(b, p, n)
      }
      var base = origin
      if flags & 1 != 0 { base = Int64(bitPattern: try take(8)) }
      else if flags & 0x2_0000 == 0 && !first { throw DashMovie.Problem.unsupported }
      let desc = flags & 2 != 0 ? UInt32(try take(4)) : defaults.desc
      let dDuration = flags & 8 != 0 ? UInt32(try take(4)) : defaults.duration
      let dSize = flags & 0x10 != 0 ? UInt32(try take(4)) : defaults.size
      let dFlags = flags & 0x20 != 0 ? UInt32(try take(4)) : defaults.flags
      guard desc == 1, flags & 0x1_0000 == 0 else { throw DashMovie.Problem.unsupported }
      if let tfdt = parts.first(where: { $0.kind == fourcc("tfdt") }) {
        guard tfdt.end - tfdt.body >= 8 else { throw DashMovie.Problem.malformed }
        let v1 = b[tfdt.body] == 1
        guard tfdt.body + (v1 ? 12 : 8) <= tfdt.end else { throw DashMovie.Problem.malformed }
        let time = DashMovie.read(b, tfdt.body + 4, v1 ? 8 : 4)
        guard time <= UInt64(Int64.max) else { throw DashMovie.Problem.malformed }
        if let s = start {
          // A gap or overlap has no place in a single sample table.
          let expected = s + total
          guard (time > expected ? time - expected : expected - time) <= 2 else { throw DashMovie.Problem.unsupported }
        } else {
          start = time
        }
      } else if start == nil {
        start = 0
      }
      var end = base
      for trun in parts where trun.kind == fourcc("trun") {
        guard trun.end - trun.body >= 8 else { throw DashMovie.Problem.malformed }
        let version = b[trun.body]
        let tf = UInt32(DashMovie.read(b, trun.body, 4)) & 0xff_ffff
        let count = Int(DashMovie.read(b, trun.body + 4, 4))
        var q = trun.body + 8
        var data = end
        if tf & 1 != 0 {
          guard q + 4 <= trun.end else { throw DashMovie.Problem.malformed }
          let offset = Int64(Int32(bitPattern: UInt32(DashMovie.read(b, q, 4))))
          guard !base.addingReportingOverflow(offset).overflow else { throw DashMovie.Problem.malformed }
          data = base + offset
          q += 4
        }
        var firstFlags: UInt32?
        if tf & 4 != 0 {
          guard q + 4 <= trun.end else { throw DashMovie.Problem.malformed }
          firstFlags = UInt32(DashMovie.read(b, q, 4))
          q += 4
        }
        let width = [0x100, 0x200, 0x400, 0x800].filter { tf & UInt32($0) != 0 }.count * 4
        guard count > 0, count <= 1_000_000 - durations.count, q + count * width <= trun.end else { throw DashMovie.Problem.malformed }
        let firstSample = durations.count
        var bytes: Int64 = 0
        for i in 0..<count {
          let duration = tf & 0x100 != 0 ? UInt32(DashMovie.read(b, q, 4)) : dDuration
          if tf & 0x100 != 0 { q += 4 }
          let size = tf & 0x200 != 0 ? UInt32(DashMovie.read(b, q, 4)) : dSize
          if tf & 0x200 != 0 { q += 4 }
          var sample = i == 0 ? (firstFlags ?? dFlags) : dFlags
          if tf & 0x400 != 0 { sample = UInt32(DashMovie.read(b, q, 4)); q += 4 }
          var offset: Int32 = 0
          if tf & 0x800 != 0 {
            let raw = UInt32(DashMovie.read(b, q, 4))
            guard version != 0 || raw <= UInt32(Int32.max) else { throw DashMovie.Problem.unsupported }
            offset = Int32(bitPattern: raw)
            q += 4
          }
          durations.append(duration)
          sizes.append(size)
          offsets.append(offset)
          if sample & 0x1_0000 == 0 || handler == fourcc("soun") { sync.append(UInt32(durations.count)) }
          bytes += Int64(size)
        }
        guard bytes > 0, data >= f.span.lower, data <= f.span.upper, bytes <= f.span.upper - data + 1 else { throw DashMovie.Problem.malformed }
        chunks.append(Chunk(source: ByteSpan(data, data + bytes - 1), first: firstSample, count: count, time: total))
        for i in firstSample..<durations.count { total += UInt64(durations[i]) }
        end = data + bytes
      }
    }
    guard found else { throw DashMovie.Problem.malformed }
  }

  /// Presentation length in the media timescale.
  var presented: UInt64 {
    edits.isEmpty ? total : edits.reduce(0) { $0 + $1.duration }
  }
  func duration(in scale: UInt32) -> UInt64 { presented * UInt64(scale) / UInt64(timescale) }

  func trak(id: UInt32, scale: UInt32, offsets chunkOffsets: [UInt64]) -> [UInt8] {
    typealias M = DashMovie
    var tkhd = M.u64(0) + M.u64(0) + M.u32(id) + M.u32(0) + M.u64(duration(in: scale)) + M.u64(0)
    tkhd += M.u16(layer) + M.u16(group) + M.u16(volume) + M.u16(0) + matrix + M.u32(width) + M.u32(height)
    var body = M.full("tkhd", 1, 7, tkhd)
    if !edits.isEmpty {
      let rows = edits.flatMap { e in
        M.u64(e.duration * UInt64(scale) / UInt64(timescale)) + M.u64(UInt64(bitPattern: e.media)) + M.u32(0x0001_0000)
      }
      body += M.box("edts", M.full("elst", 1, 0, M.u32(UInt32(edits.count)) + rows))
    }
    let mdhd = M.u64(0) + M.u64(0) + M.u32(timescale) + M.u64(total) + language + M.u16(0)
    // Tables run to megabytes for long 4K tracks: write them in place.
    var stbl = stsd
    stbl.reserveCapacity(stsd.count + sizes.count * 12 + chunkOffsets.count * 8 + sync.count * 4 + 256)
    stbl.full("stts", 0, 0) { w in
      let at = w.count
      w.put(UInt32(0))
      var runs: UInt32 = 0, i = 0
      while i < durations.count {
        var j = i
        while j < durations.count, durations[j] == durations[i] { j += 1 }
        w.put(UInt32(j - i)); w.put(durations[i]); runs += 1; i = j
      }
      w.patch(at, runs)
    }
    if offsets.contains(where: { $0 != 0 }) {
      stbl.full("ctts", offsets.contains { $0 < 0 } ? 1 : 0, 0) { w in
        let at = w.count
        w.put(UInt32(0))
        var runs: UInt32 = 0, i = 0
        while i < offsets.count {
          var j = i
          while j < offsets.count, offsets[j] == offsets[i] { j += 1 }
          w.put(UInt32(j - i)); w.put(UInt32(bitPattern: offsets[i])); runs += 1; i = j
        }
        w.patch(at, runs)
      }
    }
    if sync.count < durations.count {
      stbl.full("stss", 0, 0) { w in w.put(UInt32(sync.count)); for n in sync { w.put(n) } }
    }
    stbl.full("stsc", 0, 0) { w in
      let at = w.count
      w.put(UInt32(0))
      var entries: UInt32 = 0, last = -1
      for (n, c) in chunks.enumerated() where c.count != last {
        w.put(UInt32(n + 1)); w.put(UInt32(c.count)); w.put(UInt32(1)); entries += 1; last = c.count
      }
      w.patch(at, entries)
    }
    stbl.full("stsz", 0, 0) { w in
      if let size = sizes.first, sizes.allSatisfy({ $0 == size }) {
        w.put(size); w.put(UInt32(sizes.count))
      } else {
        w.put(UInt32(0)); w.put(UInt32(sizes.count)); for n in sizes { w.put(n) }
      }
    }
    stbl.full("co64", 0, 0) { w in w.put(UInt32(chunkOffsets.count)); for n in chunkOffsets { w.put(n) } }
    let minf = mediaHeader + dinf + M.box("stbl", stbl)
    body += M.box("mdia", M.full("mdhd", 1, 0, mdhd) + hdlr + M.box("minf", minf))
    return M.box("trak", body)
  }
}

fileprivate extension Array where Element == UInt8 {
  mutating func put(_ v: UInt32) {
    append(UInt8(truncatingIfNeeded: v >> 24)); append(UInt8(truncatingIfNeeded: v >> 16))
    append(UInt8(truncatingIfNeeded: v >> 8)); append(UInt8(truncatingIfNeeded: v))
  }
  mutating func put(_ v: UInt64) { put(UInt32(truncatingIfNeeded: v >> 32)); put(UInt32(truncatingIfNeeded: v)) }
  mutating func patch(_ at: Int, _ v: UInt32) {
    self[at] = UInt8(truncatingIfNeeded: v >> 24); self[at + 1] = UInt8(truncatingIfNeeded: v >> 16)
    self[at + 2] = UInt8(truncatingIfNeeded: v >> 8); self[at + 3] = UInt8(truncatingIfNeeded: v)
  }
  /// A full box whose body `fill` appends after the header; the size is written afterwards.
  mutating func full(_ kind: String, _ version: UInt8, _ flags: UInt32, _ fill: (inout [UInt8]) -> Void) {
    let at = count
    put(UInt32(0)); append(contentsOf: kind.utf8); put(UInt32(version) << 24 | flags & 0xff_ffff)
    fill(&self)
    patch(at, UInt32(count - at))
  }
}

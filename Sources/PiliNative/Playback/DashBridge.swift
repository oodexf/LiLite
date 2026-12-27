import Foundation
import Network

extension BiliAPI {
  func formats(_ bvid: String, cid: Int64, language: String? = nil, expectedAccount: String? = nil, forCache: Bool = false)
    async throws -> DashFormats
  {
    struct Play: Decodable {
      let dash: DashFormats?, language: SpokenCatalog?, cur_language: String?,
        volume: AudioMeasurements?
    }
    var f = [
      "bvid": bvid, "cid": String(cid), "qn": "129", "fnver": "0", "fnval": "4048", "fourk": "1",
    ]
    f["voice_balance"] = AudioFilterChoice.requestsProcessing ? "1" : "0"
    f["cur_language"] = language
    let owner = try await AccountJar.shared.current(.role(.video))?.id ?? ""
    if let expectedAccount, expectedAccount != owner { throw ServiceError("视频账号已切换") }
    f.merge(ArchiveStreamGrant.requestFields(guest: owner.isEmpty)) { current, _ in current }
    func request(_ quality: Int) async throws -> ArchiveGrantResponse<Play> {
      var fields = f; fields["qn"] = String(quality)
      return try await read("/x/player/wbi/playurl", try await sign(fields), expectedAccount: owner, as: ArchiveGrantResponse<Play>.self)
    }
    let packet = try await request(129)
    guard !packet.grant.protected, !forCache || packet.grant.permitsCache else { throw ServiceError("此媒体无法用于该播放方式") }
    let p = packet.body
    guard let d = p.dash else { throw ServiceError("这个视频没有分轨播放地址") }
    var result = d.filteringVideo { packet.grant.permits($0, guest: owner.isEmpty) }.withLanguages(p.language, p.cur_language, volume: p.volume)
    result.isPreview = packet.grant.preview
    if let missing = result.missingBelowHighest(packet.grant.advertisedQualities.filter { packet.grant.permits($0, guest: owner.isEmpty) }) {
      do {
        let supplemental = try await request(missing)
        guard (try await AccountJar.shared.current(.role(.video))?.id ?? "") == owner else { throw ServiceError("视频账号已切换") }
        if !supplemental.grant.protected, !forCache || supplemental.grant.permitsCache,
          supplemental.grant.preview == result.isPreview, supplemental.body.cur_language == p.cur_language,
          let added = supplemental.body.dash {
          result = result.mergingVideo(added.filteringVideo { supplemental.grant.permits($0, guest: owner.isEmpty) })
        }
      } catch { try Task.checkCancellation() }
    }
    guard (try await AccountJar.shared.current(.role(.video))?.id ?? "") == owner else { throw ServiceError("视频账号已切换") }
    return result
  }
}
struct HLSVariant { let quality: Int, title: String }
enum StreamQuality {
  static func name(_ q: Int) -> String {
    [
      129: "HDR Vivid", 100: "智能修复", 127: "8K", 126: "杜比视界", 125: "HDR", 120: "4K", 116: "1080P60",
      112: "1080P 高码率", 80: "1080P",
      74: "720P60", 64: "720P", 32: "480P", 16: "360P", 6: "240P",
    ][q] ?? "\(q)"
  }
}
private struct TrackIndex {
  let stream: DashStream
  let audio: Bool
  let initial: ByteSpan
  let fragments: [IndexedSegment]
  var earliest: Double = 0
  func playlist(converting: Bool) -> Data {
    var lines = [
      "#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-PLAYLIST-TYPE:VOD",
      "#EXT-X-TARGETDURATION:\(Int(ceil(fragments.map(\.seconds).max() ?? 1)))",
      "#EXT-X-MEDIA-SEQUENCE:0",
    ]
    if !converting { lines.append("#EXT-X-MAP:URI=\"init.mp4\"") }
    for (i, s) in fragments.enumerated() {
      if converting { lines.append("#EXT-X-MAP:URI=\"init-\(i).mp4\"") }
      lines += ["#EXTINF:\(s.seconds),", "\(i).m4s"]
    }
    lines += ["#EXT-X-ENDLIST", ""]
    return Data(lines.joined(separator: "\n").utf8)
  }
}
final class DashBridge: PictureTimingSource, @unchecked Sendable {
  private let token = UUID().uuidString
  private let queue = DispatchQueue(label: "pilinative.dash")
  private var waitingForPort = true  // accessed only on the listener queue
  private var listener: NWListener?
  var rateLimit: RangeHTTPStatus? { transport?.rateLimit }
  private let transport: RangeTransport?, buffer = MediaBufferSession()
  private let expectedOwner: String?, expectedRole: AccountRole
  private let local: OfflineDecoderSource?
  private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]
  private var demands: [ObjectIdentifier: (String, Int)] = [:]
  private let modes: [NativeVideoRoute]?
  private let decoder = DecoderSegments(), audioDecoder = DecoderSegments()
  private var audioFilter = "", filteredAudioRate: Int?
  private let decodePressure: MediaBufferPressure
  private let fallbackLock = NSLock()
  private var alternatives: [NativeVideoRoute] = []
  private var encoding: DecoderFragment.Encoding?
  private(set) var decodeRoute: NativeVideoRoute = .direct
  private let ref: URL?
  private var tracks: [String: TrackIndex] = [:]
  private(set) var videoSignal = NativeMediaSignal(), audioSignal = NativeMediaSignal()
  private func signal(_ track: TrackIndex) async throws -> NativeMediaSignal {
    guard track.initial.count <= 4 * 1024 * 1024 else { return .init() }
    let data: Data
    do {
      data = try await bytes(track.stream, track.initial, audio: track.audio)
    } catch {
      // Only the playlist hints are optional. Never retry a stopped or rate-limited session.
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      if let rateLimit { throw rateLimit }
      if let status = error as? RangeHTTPStatus, status.isRateLimit { throw status }
      try await authorize()
      return .init()
    }
    try Task.checkCancellation()
    return (try? NativeMediaSignal.read(data, audio: track.audio, codec: track.stream.codecs)) ?? .init()
  }
  private let movieLock = NSLock()
  private var movies: [String: DashMovie] = [:], movieOrder: [String] = [], movieServed: String?
  private var movieWindows: [String: MovieWindow] = [:], movieFocus = 0.0
  private typealias HeadRead = Task<[Data?], Error>
  private var headReads: [UUID: HeadRead] = [:]
  private var focusRevision = 0
  private var gathering: Task<Void, Never>?, listenPort: UInt16?
  private let gatherTransport: RangeTransport?
  private var clockEnds: [Double] = []
  private var clockOrigin = 0.0
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private let prefixes: [URL: Data]
  convenience init(reference: URL, decoding: [NativeVideoRoute]? = nil, expectedOwner: String? = nil, expectedRole: AccountRole = .video, prefixes: [URL: Data] = [:]) {
    self.init(reference: reference, local: nil, decoding: decoding, expectedOwner: expectedOwner, expectedRole: expectedRole, prefixes: prefixes)
  }
  convenience init(local: OfflineDecoderSource, decoding: [NativeVideoRoute]? = nil) {
    self.init(reference: nil, local: local, decoding: decoding)
  }
  private func authorize() async throws {
    if let local { try await local.authorize() }
    if let expectedOwner, (try await AccountJar.shared.current(.role(expectedRole))?.id ?? "") != expectedOwner {
      throw ServiceError("播放账号已切换")
    }
  }
  private init(reference: URL?, local: OfflineDecoderSource?, decoding: [NativeVideoRoute]?, expectedOwner: String? = nil, expectedRole: AccountRole = .video, prefixes: [URL: Data] = [:]) {
    self.prefixes = prefixes
    self.expectedOwner = expectedOwner
    self.expectedRole = expectedRole
    self.local = local
    transport = local == nil ? RangeTransport(stopOnRateLimit: true) : nil
    gatherTransport = local == nil ? RangeTransport(stopOnRateLimit: true, connections: 8) : nil
    ref = reference
    modes = decoding
    let pool = decoder
    let audioPool = audioDecoder
    decodePressure = MediaBufferPressure {
      Task {
        await pool.trim()
        await audioPool.trim()
      }
    }
  }
  var remainingDecoderRoutes: [NativeVideoRoute] { fallbackLock.withLock { alternatives } }
  func takeRemainingDecoderRoutes() -> [NativeVideoRoute] {
    fallbackLock.withLock {
      let rest = alternatives
      alternatives = []
      return rest
    }
  }
  private func converted(_ index: Int, track: TrackIndex, mode: NativeVideoRoute) async throws
    -> DecoderFragment
  {
    try await decoder.load(index) {
      try Task.checkCancellation()
      guard track.initial.lower == 0, track.initial.count <= 4 * 1024 * 1024,
        track.fragments.indices.contains(index)
      else { throw DecoderProblem.size }
      let initial = try await self.bytes(track.stream, track.initial, audio: false)
      let wanted = track.fragments[index].bytes
      for n in stride(from: index, through: max(0, index - 4), by: -1) {
        let begin = track.fragments[n].bytes.lower
        guard begin >= 0, wanted.upper >= begin, wanted.upper - begin < 48 * 1024 * 1024 else {
          throw DecoderProblem.size
        }
        let bytes = try await self.bytes(
          track.stream, ByteSpan(begin, wanted.upper), audio: false,
          end: track.fragments.last?.bytes.upper)
        do {
          return try await DecoderSegment.convert(
            initial: initial, media: bytes, source: begin, target: wanted.lower, index: index,
            route: mode)
        } catch DecoderProblem.keyframe { if n == 0 { throw DecoderProblem.keyframe } }
      }
      throw DecoderProblem.keyframe
    }
  }
  // Both AVKit's local rendition and the independent device audio clock read the same granted
  // track, init data and bounded preroll. For an active sound effect reuse its cached output.
  var clockFPS: Double? { tracks["v"]?.stream.frameRate }
  func clockIndex(at time:Double)->Int? {
    guard time.isFinite,time>=0,!clockEnds.isEmpty,time < clockEnds.last! else {return nil}
    var lo=0,hi=clockEnds.count
    while lo<hi {let m=lo+(hi-lo)/2;if clockEnds[m]<=time {lo=m+1}else{hi=m}}
    return lo
  }
  func clockPart(_ n:Int) async throws -> ClockAudioPart? {
    try await authorize()
    guard let track=tracks["a"],track.fragments.indices.contains(n),AudioSegment.supports(track.stream.codecs) else{return nil}
    let raw:ClockPCM
    if !audioFilter.isEmpty{
      let active=try await processedAudio(n,track:track)
      let offset=Int64(active.initial.count)
      raw=try await ClockPCM.decode(initial:active.initial,media:active.media,offset:offset,target:.init(offset,offset+Int64(active.media.count)-1))
    }else{
      let (prefix,media,span,target)=try await audioWindow(n,track:track)
      raw=try await ClockPCM.decode(initial:prefix,media:media,offset:span.lower,target:target)
    }
    try await authorize();try Task.checkCancellation()
    let start=Double(raw.startSample)/Double(raw.rate)-clockOrigin
    // A discontinuity outside this playlist's advertised time base must retain the native renderer.
    guard start.isFinite,abs(start-(clockEnds[n]-track.fragments[n].seconds))<0.5 else{throw DecoderProblem.unsupported}
    return .init(index:n,start:start,pcm:raw)
  }
  private func audioWindow(_ n:Int,track:TrackIndex) async throws -> (Data,Data,ByteSpan,ByteSpan) {
      let target = track.fragments[n].bytes
      // AAC overlap and optional filter look-ahead must be available even after a non-linear seek.
      let window = self.audioFilter.contains("norm=") ? 7.0 : 0.08
      var a = n
      var b = n
      var time = 0.0
      while a > 0, time < window, n - a < 12,
        target.upper - track.fragments[a - 1].bytes.lower < 32 * 1024 * 1024
      {
        a -= 1
        time += track.fragments[a].seconds
      }
      time = 0
      while b + 1 < track.fragments.count, time < window, b - n < 12,
        track.fragments[b + 1].bytes.upper - track.fragments[a].bytes.lower < 48 * 1024 * 1024
      {
        b += 1
        time += track.fragments[b].seconds
      }
      let span = ByteSpan(track.fragments[a].bytes.lower, track.fragments[b].bytes.upper)
      guard span.count <= 48 * 1024 * 1024 else { throw DecoderProblem.size }
      let prefix = try await self.bytes(track.stream, track.initial, audio: true)
      let media = try await self.bytes(
        track.stream, span, audio: true, end: track.fragments.last?.bytes.upper)
      return (prefix,media,span,target)
  }
  private func processedAudio(_ n: Int, track: TrackIndex) async throws -> DecoderFragment {
    try await audioDecoder.load(n) {
      let (prefix,media,span,target)=try await self.audioWindow(n,track:track)
      return try await AudioSegment.convert(
        initial: prefix, media: media, offset: span.lower, target: target, index: n,
        filter: self.audioFilter)
    }
  }
  private func bytes(_ stream: DashStream, _ span: ByteSpan, audio: Bool, end: Int64? = nil)
    async throws -> Data
  {
    let seconds = UserDefaults.standard.object(forKey: "play.bufferSeconds") as? Double ?? 16
    let horizon = MediaBufferPolicy.horizon(
      after: span.upper, end: end, bitsPerSecond: stream.bandwidth, seconds: seconds)
    return try await buffer.window.read(
      lane: audio ? 1 : 0, from: span.lower, through: span.upper, endOfMedia: horizon,
      parallel: !audio && end != nil && local == nil && !VODAcceleration.enabled,
      deferForecast: local == nil
    ) { a, b in
      if audio, let prefix = self.listenPrefix, a < prefix.packet.data.count,
        stream.routes(audio: true).first == prefix.url {
        try await self.authorize()
        let end = min(b + 1, Int64(prefix.packet.data.count))
        let bytes = prefix.packet.data.subdata(in: Int(a)..<Int(end))
        if end > b { return bytes }
        return try await bytes + self.fetch(stream, ByteSpan(end, b), audio: true)
      }
      return try await self.fetch(stream, ByteSpan(a, b), audio: audio)
    }
  }
  private let acceleration = VODAcceleration()
  private var listenPrefix: ListenPrefix?
  private func fetch(_ stream: DashStream, _ span: ByteSpan, audio: Bool) async throws -> Data {
    if let local { return try await local.read(span, audio: audio) }
    guard let ref, let transport else { throw URLError(.unsupportedURL) }
    var last: Error = URLError(.cannotConnectToHost)
    let urls = stream.routes(audio: audio)
    if !audio, VODAcceleration.enabled,
      !urls.contains(where: { span.lower < Int64(prefixes[$0]?.count ?? 0) }) {
      try await authorize()
      if let data = try await acceleration.video(span.lower, span.upper, urls: urls, reference: ref, transport: transport) {
        try await authorize()
        return data
      }
    }
    for url in urls {
      try Task.checkCancellation()
      try await authorize()
      do {
        if let prefix = prefixes[url], span.lower >= 0, span.lower < prefix.count {
          let stop = min(Int64(prefix.count), span.upper + 1)
          let head = prefix.subdata(in: Int(span.lower)..<Int(stop))
          if stop > span.upper { return head }
          return try await head + fetch(stream, ByteSpan(stop, span.upper), audio: audio)
        }
        let bytes = try await request(url, reference: ref, range: "bytes=\(span.lower)-\(span.upper)") {
          try await transport.read($0, limit: Int(span.count))
        }
        try await authorize()
        return bytes
      } catch {
        if let rateLimit { throw rateLimit }
        last = error
      }
    }
    throw last
  }
  /// App-issued addresses (the listener's audio) want the app player; a 403 tries the other.
  private func request<T>(
    _ url: URL, reference ref: URL, range: String, _ send: (URLRequest) async throws -> T
  ) async throws -> T {
    func make(_ identity: MediaClientIdentity) -> URLRequest {
      var r = URLRequest(url: url)
      // Web addresses keep the request they always made (Referer, the session's own agent).
      if identity == .appPlayer { identity.apply(to: &r, reference: ref) }
      else { r.setValue(ref.absoluteString, forHTTPHeaderField: "Referer") }
      r.setValue(range, forHTTPHeaderField: "Range")
      r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      return r
    }
    let identity = MediaClientIdentity.expected(for: url)
    do { return try await send(make(identity)) }
    catch let error where MediaClientIdentity.refused(error) { return try await send(make(identity.other)) }
  }
  private func index(_ stream: DashStream, audio: Bool) async throws -> TrackIndex {
    if let local {
      guard let source = audio ? local.audio : local.video else { throw LocalIndexIssue.invalid }
      return .init(
        stream: stream, audio: audio, initial: source.initial, fragments: source.fragments)
    }
    guard let initRange = ByteSpan(stream.SegmentBase.Initialization),
      let indexes = ByteSpan(stream.SegmentBase.indexRange)
    else { throw SegmentIndex.Invalid.malformed }
    let indexData: Data
    // Most DASH tracks put the init box immediately before SIDX. Keep both in the
    // normal window so HDR signalling and AVPlayer's map can reuse the same response.
    if initRange.upper + 1 == indexes.lower, indexes.upper - initRange.lower < 128 * 1024,
      !audio, [125, 126, 129].contains(stream.id)
    {
      do {
        let prefix = try await bytes(stream, ByteSpan(initRange.lower, indexes.upper), audio: false)
        indexData = Data(prefix.suffix(Int(indexes.count)))
      } catch {
        // A server refusing a combined range must not make optional metadata mandatory.
        try Task.checkCancellation()
        if error is CancellationError { throw error }
        if let rateLimit { throw rateLimit }
        if let status = error as? RangeHTTPStatus, status.isRateLimit { throw status }
        try await authorize()
        indexData = try await bytes(stream, indexes, audio: false)
      }
    } else {
      indexData = try await bytes(stream, indexes, audio: audio)
    }
    let t = try SegmentIndex.timeline(indexData, beginning: indexes.lower)
    return .init(stream: stream, audio: audio, initial: initRange, fragments: t.segments, earliest: t.start)
  }
  var isProgressive: Bool { local?.remote != nil }
  func legacyRendition(audio: Bool, url: URL) -> LegacyDURLPlaylist.Rendition? {
    let lane = audio ? "a" : "v"
    guard let t = tracks[lane], !t.fragments.isEmpty else { return nil }
    let base = url.lastPathComponent == "master.m3u8" ? url.deletingLastPathComponent() : url.deletingLastPathComponent().deletingLastPathComponent()
    return .init(
      base: base.appendingPathComponent(lane + "/index.m3u8"),
      playlist: t.playlist(converting: audio ? !audioFilter.isEmpty : decodeRoute.converts),
      duration: t.fragments.reduce(0) { $0 + $1.seconds },
      bandwidth: audio ? (filteredAudioRate ?? t.stream.bandwidth) : t.stream.bandwidth)
  }
  func legacyPiece(audio: Bool, initial: Bool) async throws -> Data {
    try await authorize()
    guard let track = tracks[audio ? "a" : "v"], !track.fragments.isEmpty else { throw LocalIndexIssue.invalid }
    let converting = audio ? !audioFilter.isEmpty : decodeRoute.converts
    if initial {
      if converting { return try await (audio ? processedAudio(0, track: track) : converted(0, track: track, mode: decodeRoute)).initial }
      return try await bytes(track.stream, track.initial, audio: audio)
    }
    var result = Data()
    for (n, fragment) in track.fragments.enumerated() {
      let bytes: Data
      if converting { bytes = try await (audio ? processedAudio(n, track: track) : converted(n, track: track, mode: decodeRoute)).media }
      else { bytes = try await self.bytes(track.stream, fragment.bytes, audio: audio) }
      guard result.count <= 48 * 1024 * 1024 - bytes.count else { throw DecoderProblem.size }
      result.append(bytes)
    }
    return result
  }
  func cancelDemands() {
    queue.async {
      self.jobs.values.forEach { $0.cancel() }
      self.jobs.removeAll()
      self.demands.removeAll()
      self.connections.values.forEach { $0.cancel() }
    }
  }
  func reopenProgressive(routes: [NativeVideoRoute]) async throws -> (bridge: DashBridge, url: URL)
  {
    guard let local, local.remote != nil else { throw LocalIndexIssue.invalid }
    return try await ProgressiveDecoderBridge.start(local, routes: routes)
  }
  func startLocal() async throws -> URL {
    guard let local else { throw LocalIndexIssue.invalid }
    try await local.authorize()
    return try await start(video: local.videoStream, audio: local.audioStream, volume: local.volume)
  }
  func start(video: DashStream, audio: DashStream?, volume: AudioMeasurements? = nil) async throws
    -> URL
  {
    try Task.checkCancellation()
    async let videoIndex = index(video, audio: false)
    if let audio{try await prepareAudio(audio,volume:volume)}
    let videoTrack = try await videoIndex
    tracks["v"] = videoTrack
    let available = DecoderOptions.routes(video)
    let candidates = (modes ?? available).filter { available.contains($0) }
    guard !candidates.isEmpty else { throw DecoderProblem.unsupported }
    var selected = false
    for (i, mode) in candidates.enumerated() {
      try Task.checkCancellation()
      if mode.converts {
        do { encoding = try await converted(0, track: videoTrack, mode: mode).encoding } catch let e
          as DecoderProblem
        {
          await decoder.reset()
          if i == candidates.count - 1 { throw e }
          continue
        }
      }
      decodeRoute = mode
      fallbackLock.withLock { alternatives = Array(candidates.dropFirst(i + 1)) }
      selected = true
      break
    }
    guard selected else { throw DecoderProblem.unsupported }
    if decodeRoute == .direct && ([125,126,129].contains(video.id) || video.codecs.lowercased().hasPrefix("dv") || local != nil) {
      videoSignal = try await signal(videoTrack)
    }
    if let a=tracks["a"] {
      clockOrigin=min(a.earliest,videoTrack.earliest)
      var time=a.earliest-clockOrigin
      clockEnds=a.fragments.map { time += $0.seconds; return time }
    }
    let url=try await openListener(playlist:"master.m3u8")
    if let audio,AudioSegment.supports(audio.codecs){PictureTimingRegistry.shared.add(url,source:self)}
    return url
  }
  private func prepareAudio(_ audio:DashStream,volume:AudioMeasurements?)async throws{
    let a=try await index(audio,audio:true)
    guard !a.fragments.isEmpty else{throw SegmentIndex.Invalid.malformed}
    tracks["a"]=a
    if audio.codecs.lowercased() == "ec-3" { audioSignal = try await signal(a) }
    audioFilter=AudioSegment.supports(audio.codecs) ? AudioFilterChoice.current(volume):""
    if !audioFilter.isEmpty{
      let fragment=try await processedAudio(0,track:a)
      filteredAudioRate=Int(min(50_000_000,max(Double(audio.bandwidth),Double(fragment.media.count)*8*1.4/max(0.001,a.fragments[0].seconds))))
    }
  }
  func startAudio(_ audio:DashStream,volume:AudioMeasurements?, prefix: ListenPrefix? = nil)async throws->URL{
    listenPrefix = prefix
    try Task.checkCancellation();try await authorize()
    try await prepareAudio(audio,volume:volume)
    if let a = tracks["a"] {
      clockOrigin = a.earliest
      var time = 0.0
      clockEnds = a.fragments.map { time += $0.seconds; return time }
    }
    return try await openListener(playlist:"a/index.m3u8")
  }
  private func openListener(playlist:String)async throws->URL{
    try Task.checkCancellation()
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let l = try NWListener(using: params)
    listener = l
    let port: UInt16 = try await withCheckedThrowingContinuation { cont in
      l.stateUpdateHandler = { state in
        guard self.waitingForPort else { return }
        switch state {
        case .ready:
          self.waitingForPort = false
          if let p = l.port {
            cont.resume(returning: p.rawValue)
          } else {
            cont.resume(throwing: URLError(.cannotConnectToHost))
          }
        case .failed(let e):
          self.waitingForPort = false
          cont.resume(throwing: e)
        case .cancelled:
          self.waitingForPort = false
          cont.resume(throwing: CancellationError())
        default: break
        }
      }
      l.newConnectionHandler = { [weak self] conn in
        guard let self else {
          conn.cancel()
          return
        }
        self.connections[ObjectIdentifier(conn)] = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
          guard let conn else { return }
          switch state {
          case .cancelled, .failed:
            let key = ObjectIdentifier(conn)
            self?.jobs.removeValue(forKey: key)?.cancel()
            self?.demands.removeValue(forKey: key)
            self?.connections.removeValue(forKey: key)
          default: break
          }
        }
        conn.start(queue: self.queue)
        self.receive(conn, Data())
      }
      l.start(queue: queue)
    }
    listenPort = port
    return URL(string: "http://127.0.0.1:\(port)/\(token)/\(playlist)")!
  }
  /// Cancel old fragment transfers that are far from an explicit seek. Cached bytes remain valid.
  func seek(to seconds: Double) {
    guard seconds.isFinite, seconds >= 0 else { return }
    focusGather(on: seconds)
    queue.async {
      for (lane, track) in self.tracks {
        var t = 0.0
        let target =
          track.fragments.firstIndex { f in
            t += f.seconds
            return t > seconds
          } ?? max(0, track.fragments.count - 1)
        if lane == "v" && self.decodeRoute.converts { Task { await self.decoder.seek(target) } }
        if lane == "a" && !self.audioFilter.isEmpty {
          Task { await self.audioDecoder.seek(target) }
        }
        let obsolete = self.demands.filter { $0.value.0 == lane && abs($0.value.1 - target) > 2 }
          .map(\.key)
        for key in obsolete {
          self.jobs.removeValue(forKey: key)?.cancel()
          self.connections[key]?.cancel()
          self.demands[key] = nil
        }
      }
    }
  }
  func close() {
    Task {
      await decoder.stop()
      await audioDecoder.stop()
    }
    movieLock.withLock { gathering }?.cancel()
    buffer.close()
    transport?.close()
    gatherTransport?.close()
    queue.async {
      self.listener?.cancel()
      self.listener = nil
      for c in self.connections.values { c.cancel() }
      self.connections.removeAll()
      self.jobs.values.forEach { $0.cancel() }
      self.jobs.removeAll()
      self.demands.removeAll()
    }
  }
  private func receive(_ c: NWConnection, _ buffer: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] d, _, done, err in
      guard let self, let d, !d.isEmpty, err == nil else {
        c.cancel()
        return
      }
      var accumulated = buffer
      accumulated.append(d)
      guard accumulated.count <= 16384 else {
        c.cancel()
        return
      }
      guard let text = String(data: accumulated, encoding: .utf8), text.contains("\r\n\r\n") else {
        if done { c.cancel() } else { self.receive(c, accumulated) }
        return
      }
      let key = ObjectIdentifier(c)
      let path = text.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst()
        .first?.split(separator: "/")
      if let parts = path, parts.count == 3, parts[0] == self.token[...],
        let part = DecoderFragment.request(String(parts[2])),
        let track = self.tracks[String(parts[1])],
        track.fragments.indices.contains(part.index)
      {
        self.demands[key] = (String(parts[1]), part.index)
      }
      self.jobs[key] = Task {
        await self.serve(c, text)
        self.queue.async {
          self.jobs[key] = nil
          self.demands[key] = nil
        }
      }
    }
  }
  private func serve(_ c: NWConnection, _ request: String) async {
    let lines = request.components(separatedBy: "\r\n")
    let fields = (lines.first ?? "").split(separator: " ")
    guard fields.count == 3, fields[0] == "GET" || fields[0] == "HEAD" else {
      reply(c, 405)
      return
    }
    let path = fields[1].split(separator: "/").map(String.init)
    guard path.first == token else {
      reply(c, 404)
      return
    }
    do { try await authorize() } catch { reply(c, 403); return }
    let head = fields[0] == "HEAD"
    if path.count == 2 && path[1] == "master.m3u8", let video = tracks["v"] {
      let audio = tracks["a"]
      var m = "#EXTM3U\n#EXT-X-VERSION:7\n"
      if audio != nil {
        m +=
          "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"原声\",DEFAULT=YES,AUTOSELECT=YES\(audioSignal.audioAttributes),URI=\"a/index.m3u8\"\n"
      }
      let attrs: String
      if decodeRoute.converts {
        // The local encoder now supplies video; do not advertise the original AV1/HEVC codec.
        let w = min(8192, max(1, video.stream.width ?? 1920))
        let h = min(4608, max(1, video.stream.height ?? 1080))
        let videoRate = max(450000, min(35_000_000, w * h * 6))
        var fields = [
          "BANDWIDTH="
            + String(
              videoRate + min(12_000_000, max(0, filteredAudioRate ?? audio?.stream.bandwidth ?? 0))
            )
        ]
        if let encoding {
          if let codec = encoding.codec {
            var all = [codec]
            if let a = (audioFilter.isEmpty ? audio?.stream.codecs : "alac"), !a.isEmpty,
              a.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                  || $0 == 46 || $0 == 45
              })
            {
              all.append(a)
            }
            fields.append("CODECS=\"" + all.joined(separator: ",") + "\"")
          }
          if encoding.width > 0 && encoding.height > 0 {
            fields.append("RESOLUTION=\(encoding.width)x\(encoding.height)")
          }
          fields.append("VIDEO-RANGE=" + encoding.range)
        }
        if audio != nil { fields.append("AUDIO=\"audio\"") }
        attrs = fields.joined(separator: ",")
      } else {
        attrs = video.stream.masterAttributes(
          audio: audio?.stream, audioCodec: audioFilter.isEmpty ? nil : "alac",
          audioRate: filteredAudioRate) + videoSignal.attributes
      }
      m += "#EXT-X-STREAM-INF:" + attrs + "\nv/index.m3u8\n"
      reply(c, 200, Data(m.utf8), type: "application/vnd.apple.mpegurl", head: head)
      return
    }
    if path.count == 2 && path[1].hasPrefix("movie-") {
      let key = path[1]
      guard let movie = movieLock.withLock({ () -> DashMovie? in
        if movies[key] != nil { movieServed = key }
        return movies[key]
      }) else { reply(c, 404); return }
      await serveMovie(c, lines, head: head, movie: movie)
      return
    }
    guard path.count == 3, let track = tracks[path[1]] else {
      reply(c, 404)
      return
    }
    if path[2] == "index.m3u8" {
      reply(
        c, 200,
        track.playlist(converting: track.audio ? !audioFilter.isEmpty : decodeRoute.converts),
        type: "application/vnd.apple.mpegurl", head: head)
      return
    }
    if track.audio ? !audioFilter.isEmpty : decodeRoute.converts {
      guard let part = DecoderFragment.request(path[2]),
        track.fragments.indices.contains(part.index)
      else {
        reply(c, 404)
        return
      }
      let n = part.index
      let initFile = part.initial
      do {
        let fragment =
          try await track.audio
          ? processedAudio(n, track: track) : converted(n, track: track, mode: decodeRoute)
        let segment = initFile ? fragment.initial : fragment.media
        try Task.checkCancellation()
        let count = Int64(segment.count)
        if let line = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
          let raw = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces).lowercased()
          guard let r = RelayRange(raw, length: count) else {
            reply(c, 416, extra: "Content-Range: bytes */\(count)\r\n")
            return
          }
          let part = head ? Data() : segment.subdata(in: Int(r.first)..<Int(r.last + 1))
          reply(
            c, 206, part, type: track.audio ? "audio/mp4" : "video/mp4", head: head,
            length: r.last - r.first + 1,
            extra: "Content-Range: bytes \(r.first)-\(r.last)/\(count)\r\n")
        } else {
          reply(
            c, 200, head ? Data() : segment, type: track.audio ? "audio/mp4" : "video/mp4",
            head: head, length: count)
        }
      } catch { if !Task.isCancelled { reply(c, 502) } }
      return
    }
    let span: ByteSpan
    if path[2] == "init.mp4" {
      span = track.initial
    } else if path[2].hasSuffix(".m4s"), let i = Int(path[2].dropLast(4)),
      track.fragments.indices.contains(i)
    {
      span = track.fragments[i].bytes
    } else {
      reply(c, 404)
      return
    }
    var from: Int64 = 0
    var end = span.count - 1
    var hdr = ""
    if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
      let v =
        range.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces)
        .lowercased() ?? ""
      guard let range = RelayRange(v, length: span.count) else {
        reply(c, 416, extra: "Content-Range: bytes */\(span.count)\r\n")
        return
      }
      from = range.first
      end = range.last
      hdr = "Content-Range: bytes \(from)-\(end)/\(span.count)\r\n"
    }
    do {
      let body =
        head
        ? Data()
        : try await bytes(
          track.stream, ByteSpan(span.lower + from, span.lower + end), audio: track.audio,
          end: path[2] == "init.mp4" ? nil : track.fragments.last?.bytes.upper)
      reply(
        c, hdr.isEmpty ? 200 : 206, body, type: path[1] == "a" ? "audio/mp4" : "video/mp4",
        head: head, length: end - from + 1, extra: hdr)
    } catch { reply(c, 502) }
  }
  // MARK: File-based movie for rates above 2×

  /// Only the original samples can sit in one table: converted video and processed audio stay on HLS.
  var movieSupported: Bool {
    decodeRoute == .direct && audioFilter.isEmpty && tracks["v"] != nil && local?.remote == nil
  }
  /// A built movie: same timeline as the HLS item, media only between `lower` and `upper` seconds.
  struct MovieWindow: Equatable { let url: URL, lower: Double, upper: Double, complete: Bool }
  /// The newest movie that holds `seconds` and at least `ahead` seconds after it (or the end).
  func movie(covering seconds: Double, ahead: Double) -> MovieWindow? {
    movieLock.withLock {
      movieOrder.reversed().compactMap { movieWindows[$0] }.first {
        seconds >= $0.lower && ($0.complete || $0.upper - seconds >= ahead)
      }
    }
  }
  /// Gathers every fragment's moof in the background, ahead of `seconds` first, and rebuilds the
  /// movie each time the gathered window doubles. Uses its own connections so playback reads
  /// never queue behind it. Idempotent.
  func gatherMovie(from seconds: Double) {
    movieLock.withLock {
      guard gathering == nil, movieSupported else { return }
      movieFocus = seconds.isFinite ? max(0, seconds) : 0
      gathering = Task.detached(priority: .utility) { [weak self] in await self?.gather() }
    }
  }
  // A seek must wake the collector even if all eight requests are waiting on a cold CDN.
  private func focusGather(on seconds: Double) {
    let obsolete: [HeadRead] = movieLock.withLock {
      let previous = movieFocus
      movieFocus = seconds
      guard abs(previous - seconds) >= 10,
        !movieWindows.values.contains(where: { seconds >= $0.lower && ($0.complete || seconds + 30 <= $0.upper) })
      else { return [] }
      focusRevision &+= 1
      return Array(headReads.values)
    }
    obsolete.forEach { $0.cancel() }
  }
  private func gather() async {
    let lanes = ["v", "a"].compactMap { l in tracks[l].map { (l, $0) } }
    guard let port = listenPort, lanes.first?.0 == "v",
      lanes.allSatisfy({ !$0.1.fragments.isEmpty && $0.1.fragments.count <= 20_000 })
    else { return }
    var initial: [String: Data] = [:], heads: [String: [Data?]] = [:], pending: [String: IndexSet] = [:]
    var singles: [String: IndexSet] = [:], origin: [String: Int] = [:], multipart = local == nil
    var revision = 0, seconds = -1.0, retained = 0, guesses: [String: Int64] = [:]
    do {
      try await authorize()
      for (l, t) in lanes {
        heads[l] = Array(repeating: nil, count: t.fragments.count)
        pending[l] = IndexSet(integersIn: t.fragments.indices)
        singles[l] = []
      }
      var built = 0.0, installed: [String: Range<Int>] = [:]
      func refocus() {
        let (focus, current) = movieLock.withLock { (movieFocus, focusRevision) }
        guard seconds != focus || current != revision else { return }
        revision = current
        seconds = focus
        built = 0
        for (l, t) in lanes {
          var end = 0.0
          origin[l] = t.fragments.firstIndex { end += $0.seconds; return end > focus } ?? t.fragments.count - 1
        }
      }
      func rebuild(final: Bool) throws {
        guard initial.count == lanes.count else { return }
        var windows: [String: Range<Int>] = [:]
        for (l, t) in lanes {
          guard let h = heads[l], let f0 = origin[l], h[f0] != nil else { return }
          var lo = f0, hi = f0 + 1
          while lo > 0, h[lo - 1] != nil { lo -= 1 }
          while hi < t.fragments.count, h[hi] != nil { hi += 1 }
          windows[l] = lo..<hi
        }
        // Seconds after the playhead that every track holds.
        var ahead = Double.infinity
        for (l, t) in lanes {
          guard let w = windows[l] else { return }
          ahead = min(ahead, t.fragments[..<w.upperBound].reduce(0) { $0 + $1.seconds } - seconds)
        }
        guard windows != installed, final || ahead >= max(32, built * 2) else { return }
        try installMovie(lanes, initial, heads, windows, port: port)
        built = ahead
        installed = windows
      }
      refocus()
      try await withThrowingTaskGroup(of: (String, [Int], [Data?]?).self) { group in
        // Neither the init nor a trial batch should serialize the first window.
        for (l, t) in lanes {
          group.addTask { (l, [], [try await self.gatherRead(t.stream, t.initial, audio: t.audio)]) }
        }
        var turn = 0, active = 0
        func fill() {
          while active < (multipart ? 8 : 4) {
            guard let index = (turn..<(turn + lanes.count)).first(where: {
              pending[lanes[$0 % lanes.count].0]?.isEmpty == false
            }) else { return }
            turn = (index + 1) % lanes.count
            let (l, t) = lanes[index % lanes.count]
            guard let f = origin[l], let first = pending[l]?.integerGreaterThanOrEqualTo(f) ?? pending[l]?.first else { return }
            let single = !multipart || singles[l]?.contains(first) == true
            // After a distant seek spend all eight slots on the next 40 seconds.
            let front = first >= f && first < f + 8
            let count = single ? 1 : (front ? (revision == 0 ? 4 : 2) : 12)
            var end = first + 1
            while end < first + count, pending[l]?.contains(end) == true, singles[l]?.contains(end) != true { end += 1 }
            pending[l]?.remove(integersIn: first..<end)
            active += 1
            let g = Array(first..<end), guess = guesses[l] ?? 4096
            let id = UUID(), version = revision
            group.addTask {
              // Register before waiting, including a seek racing with task creation.
              let read: HeadRead = Task {
                try Task.checkCancellation()
                if g.count == 1 { return [try await self.gatherHead(t, first, guess)] }
                return try await self.ranges(t, g, guess)
              }
              let stale = self.movieLock.withLock {
                self.headReads[id] = read
                return version != self.focusRevision
              }
              defer { self.movieLock.withLock { self.headReads[id] = nil } }
              if stale { read.cancel() }
              do {
                let result = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
                return (l, g, result)
              } catch {
                if read.isCancelled { return (l, g, nil) }
                if g.count == 1 { throw error }
                return (l, g, [])
              }
            }
          }
        }
        fill()
        while let (l, g, result) = try await group.next() {
          try Task.checkCancellation()
          if let rateLimit = gatherTransport?.rateLimit { throw rateLimit }
          if !g.isEmpty { active -= 1 }
          if g.isEmpty {
            initial[l] = result?.first ?? nil
          } else if let answers = result {
            if multipart, g.count > 1, !answers.contains(where: { $0 != nil }) {
              multipart = false
            }
            for (j, i) in g.enumerated() {
              guard j < answers.count, let d = answers[j], let n = try? DashMovie.moofEnd(d) else {
                pending[l]?.insert(i)
                singles[l]?.insert(i)
                continue
              }
              // Size future requests from actual moofs without a blocking trial request.
              guesses[l] = max(guesses[l] ?? 4096, min(64 * 1024, Int64(n) + 256))
              retained += n
              guard retained <= 16 * 1024 * 1024 else { throw DashMovie.Problem.unsupported }
              heads[l]?[i] = d.subdata(in: d.startIndex..<(d.startIndex + n))
            }
          } else {
            // Preemption is neither a failed multipart probe nor a reason to retry singly.
            pending[l]?.insert(integersIn: g[0]..<(g[0] + g.count))
          }
          refocus()
          try rebuild(final: false)
          refocus()
          fill()
        }
      }
      try rebuild(final: true)
    } catch {
      // Optional: playback above 2× keeps HLS's scanning.
    }
  }
  private func installMovie(
    _ lanes: [(String, TrackIndex)], _ initial: [String: Data], _ heads: [String: [Data?]],
    _ windows: [String: Range<Int>], port: UInt16
  ) throws {
    var parts: [String: DashMovie.Track] = [:]
    var lower = 0.0, upper = Double.infinity, complete = true
    for (l, t) in lanes {
      guard let w = windows[l], let initial = initial[l], let h = heads[l] else { return }
      let fragments = try w.map { i -> DashMovie.Fragment in
        guard let d = h[i] else { throw DashMovie.Problem.malformed }
        return .init(span: t.fragments[i].bytes, head: d)
      }
      let before = t.fragments[..<w.lowerBound].reduce(0) { $0 + $1.seconds }
      let inside = t.fragments[w].reduce(0) { $0 + $1.seconds }
      let after = t.fragments[w.upperBound...].reduce(0) { $0 + $1.seconds }
      parts[l] = .init(initial: initial, fragments: fragments, after: after)
      lower = max(lower, before)
      upper = min(upper, before + inside)
      complete = complete && w.count == t.fragments.count
    }
    guard let video = parts["v"], let v = windows["v"] else { return }
    let movie = try DashMovie(video: video, audio: parts["a"])
    let audio = windows["a"].map { "-\($0.lowerBound)-\($0.upperBound)" } ?? ""
    let key = "movie-\(v.lowerBound)-\(v.upperBound)\(audio).mp4"
    let url = URL(string: "http://127.0.0.1:\(port)/\(token)/\(key)")!
    movieLock.withLock {
      movies[key] = movie
      movieOrder.removeAll { $0 == key }
      movieOrder.append(key)
      // Keep the newest few and whichever the player still reads.
      while movieOrder.count > 3, let old = movieOrder.first(where: { $0 != movieServed && $0 != key }) {
        movieOrder.removeAll { $0 == old }
        movies[old] = nil
        movieWindows[old] = nil
      }
      movieWindows[key] = MovieWindow(url: url, lower: lower, upper: upper, complete: complete)
    }
    if let a = tracks["a"], AudioSegment.supports(a.stream.codecs) { PictureTimingRegistry.shared.add(url, source: self) }
  }
  /// The start of fragment `i` up to its whole moof, growing the read once if the guess was short.
  private func gatherHead(_ t: TrackIndex, _ i: Int, _ guess: Int64) async throws -> Data {
    let span = t.fragments[i].bytes
    var want = guess
    for _ in 0..<4 {
      let d = try await gatherRead(t.stream, ByteSpan(span.lower, min(span.upper, span.lower + want - 1)), audio: t.audio)
      do {
        _ = try DashMovie.moofEnd(d)
        return d
      } catch DashMovie.Problem.short(let n) where Int64(n) > want && n <= 4 * 1024 * 1024 && want < span.count {
        want = Int64(n)
      }
    }
    throw DashMovie.Problem.malformed
  }
  private func gatherRead(_ stream: DashStream, _ span: ByteSpan, audio: Bool) async throws -> Data {
    let cached = await buffer.window.held(audio ? 1 : 0, from: span.lower, through: span.upper)
    if cached.count == span.count { return cached }
    if let local { return try await local.read(span, audio: audio) }
    guard let ref, let transport = gatherTransport else { throw URLError(.unsupportedURL) }
    var last: Error = URLError(.cannotConnectToHost)
    for url in stream.routes(audio: audio) {
      try Task.checkCancellation()
      try await authorize()
      do {
        let d = try await request(url, reference: ref, range: "bytes=\(span.lower)-\(span.upper)") {
          try await transport.read($0, limit: Int(span.count))
        }
        try await authorize()
        return d
      } catch {
        if error is CancellationError { throw error }
        if let status = error as? RangeHTTPStatus, status.isRateLimit { throw status }
        last = error
      }
    }
    throw last
  }
  /// Fragment heads `indices` of one track in a single request; nil where the answer fell short.
  /// The bilivideo CDN answers up to 32 ranges per request (more get 416).
  private func ranges(_ t: TrackIndex, _ indices: [Int], _ guess: Int64) async throws -> [Data?] {
    guard let ref, let transport = gatherTransport else { throw URLError(.unsupportedURL) }
    let spans = indices.map { i in
      let s = t.fragments[i].bytes
      return ByteSpan(s.lower, min(s.upper, s.lower + guess - 1))
    }
    let value = "bytes=" + spans.map { "\($0.lower)-\($0.upper)" }.joined(separator: ",")
    let limit = Int(spans.reduce(0) { $0 + $1.count }) + spans.count * 256 + 1024
    var last: Error = URLError(.cannotConnectToHost)
    for url in t.stream.routes(audio: t.audio) {
      try Task.checkCancellation()
      try await authorize()
      do {
        let body = try await request(url, reference: ref, range: value) {
          try await transport.multipart($0, limit: limit)
        }
        try await authorize()
        return DashMovie.multipart(body, wanted: spans)
      } catch {
        if error is CancellationError { throw error }
        if let status = error as? RangeHTTPStatus, status.isRateLimit || status.code == 200 { throw status }
        if (error as? URLError)?.code == .badServerResponse { throw error }
        last = error
      }
    }
    throw last
  }
  private func serveMovie(_ c: NWConnection, _ lines: [String], head: Bool, movie: DashMovie) async {
    var first: Int64 = 0, last = movie.size - 1, extra = ""
    if let line = lines.first(where: { $0.lowercased().hasPrefix("range:") }) {
      let v = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces).lowercased()
      guard let r = RelayRange(v, length: movie.size) else {
        reply(c, 416, extra: "Content-Range: bytes */\(movie.size)\r\n")
        return
      }
      first = r.first
      last = r.last
      extra = "Content-Range: bytes \(first)-\(last)/\(movie.size)\r\n"
    }
    let status = extra.isEmpty ? "200 OK" : "206 Partial Content"
    let header = "HTTP/1.1 \(status)\r\nContent-Type: video/mp4\r\nContent-Length: \(last - first + 1)\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
    defer { c.cancel() }
    guard await send(c, Data(header.utf8)), !head else { return }
    // AVPlayer reads a file through one long sequential request. The moov goes out at once; media
    // comes in 2 MiB pieces, four in flight, sent in order. Each piece pays the CDN's first-byte
    // delay, so a single reader would stall above 2×. Closing the connection cancels the rest.
    let size: Int64 = 2 * 1024 * 1024, h = Int64(movie.header.count)
    func bounds(_ k: Int64) -> (Int64, Int64) {
      let a = first < h ? (k == 0 ? first : h + (k - 1) * size) : first + k * size
      let b = first < h && k == 0 ? min(last, h - 1) : min(last, a + size - 1)
      return (a, b)
    }
    @Sendable func load(_ a: Int64, _ b: Int64) async throws -> Data {
      var piece = Data()
      for part in movie.parts(a, b) {
        switch part {
        case .header(let r): piece.append(movie.header.subdata(in: r))
        case .media(let lane, let span):
          guard let track = tracks[lane == 0 ? "v" : "a"] else { throw URLError(.badServerResponse) }
          piece.append(try await movieMedia(track, span))
        }
      }
      guard Int64(piece.count) == b - a + 1 else { throw URLError(.networkConnectionLost) }
      return piece
    }
    let flight = MovieFlight()
    await withTaskCancellationHandler {
      var k: Int64 = 0
      while !Task.isCancelled {
        let (a, _) = bounds(k)
        guard a <= last else { break }
        var j = k
        while j < k + 4 {
          let (ja, jb) = bounds(j)
          guard ja <= last else { break }
          flight.start(j) { try await load(ja, jb) }
          j += 1
        }
        guard let data = try? await flight.take(k), await send(c, data) else { break }
        k += 1
      }
      flight.cancel()
    } onCancel: {
      flight.cancel()
    }
  }
  /// Media a movie needs: what this bridge already holds (the movie before it, or the HLS item),
  /// then the rest from the CDN, kept for whichever item takes over next.
  private func movieMedia(_ t: TrackIndex, _ span: ByteSpan) async throws -> Data {
    let window = buffer.window, lane = t.audio ? 1 : 0
    return try await window.movie(lane, from: span.lower, through: span.upper) { [self] start, end in
      try await fetch(t.stream, ByteSpan(start, end), audio: t.audio)
    }
  }
  /// Piece reads of one movie response, keyed by piece number.
  private final class MovieFlight: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Int64: Task<Data, Error>] = [:], stopped = false
    func start(_ k: Int64, _ work: @escaping @Sendable () async throws -> Data) {
      lock.withLock {
        guard !stopped, tasks[k] == nil else { return }
        tasks[k] = Task { try await work() }
      }
    }
    func take(_ k: Int64) async throws -> Data {
      guard let t = lock.withLock({ tasks[k] }) else { throw CancellationError() }
      defer { lock.withLock { tasks[k] = nil } }
      return try await t.value
    }
    func cancel() {
      let pending = lock.withLock {
        stopped = true
        defer { tasks.removeAll() }
        return tasks.values
      }
      pending.forEach { $0.cancel() }
    }
  }
  private func send(_ c: NWConnection, _ data: Data) async -> Bool {
    await withCheckedContinuation { cont in
      c.send(content: data, completion: .contentProcessed { cont.resume(returning: $0 == nil) })
    }
  }
  private func reply(
    _ c: NWConnection, _ code: Int, _ content: Data = Data(), type: String = "text/plain",
    head: Bool = false, length: Int64? = nil, extra: String = ""
  ) {
    let phrase =
      [
        200: "OK", 206: "Partial Content", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed",
        416: "Range Not Satisfiable", 502: "Bad Gateway",
      ][code] ?? "Error"
    var d = Data(
      "HTTP/1.1 \(code) \(phrase)\r\nContent-Type: \(type)\r\nContent-Length: \(length ?? Int64(content.count))\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
        .utf8)
    if !head { d.append(content) }
    c.send(content: d, completion: .contentProcessed { _ in c.cancel() })
  }
}

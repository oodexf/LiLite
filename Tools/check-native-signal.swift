import Foundation

@main struct CheckSignal {
  static func box(_ type: String, _ body: Data) -> Data {
    var size = UInt32(body.count + 8).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) } + Data(type.utf8) + body
  }
  static func sample(_ type: String, _ boxes: Data) -> Data {
    let sound = type == "ec-3"
    let desc = box(type, Data(count: sound ? 28 : 78) + boxes)
    let table = box("stsd", Data(count: 7) + Data([1]) + desc)
    let handler = box("hdlr", Data(count: 8) + Data((sound ? "soun" : "vide").utf8))
    let media = box("mdia", handler + box("minf", box("stbl", table)))
    return box("moov", box("trak", media))
  }
  static func main() throws {
    func color(_ n: UInt8) -> Data { box("colr", Data("nclx".utf8) + Data([0,9,0,n,0,9,0])) }
    func video(_ boxes: Data, _ codec: String = "hvc1.2.4.L153.b0") throws -> String {
      try NativeMediaSignal.read(sample(String(codec.prefix(4)), boxes), audio: false, codec: codec).attributes
    }
    let checks = try [video(color(16)), video(color(18)), video(color(1)),
      video(box("dvcC", Data([1,0,10,61,0])), "dvh1.05.07"),
      video(box("dvvC", Data([1,0,16,61,64]))), video(box("dvvC", Data([1,0,16,53,16])))]
    precondition(checks == [",VIDEO-RANGE=PQ", ",VIDEO-RANGE=HLG", "", ",VIDEO-RANGE=PQ",
      ",VIDEO-RANGE=HLG,SUPPLEMENTAL-CODECS=\"dvh1.08.07/db4h\"", ",VIDEO-RANGE=PQ,SUPPLEMENTAL-CODECS=\"dvh1.08.06/db1p\""])
    func audio(_ data: [UInt8]) throws -> String {
      try NativeMediaSignal.read(sample("ec-3", box("dec3", Data(data))), audio: true, codec: "ec-3").audioAttributes
    }
    let atmos = try audio([0,0,0,0,0,1,16]), plain = try audio([0,0,0,0,0])
    precondition(atmos == ",CHANNELS=\"16/JOC\"" && plain.isEmpty)
    let full = sample("hvc1", color(16))
    for i in 0..<full.count {
      let partial = try? NativeMediaSignal.read(full.prefix(i), audio: false, codec: "hvc1")
      precondition(partial?.range == nil)
    }
    func blocked(_ fps: Double, _ h: Int = 1080, _ mask: Int = 0) -> Bool {
      MPVOutputPolicy.blockReason(width: 1920, height: h, fps: fps, hdr: mask & 1 != 0,
        speed: mask & 2 == 0 ? 1 : 2, picture: mask & 4 != 0, lowPower: mask & 8 != 0,
        hot: mask & 16 != 0, sync: mask & 32 == 0) != nil
    }
    for fps in [23.976,24,25,29.97,30] { precondition(!blocked(fps)) }
    for bit in 0...5 { precondition(blocked(24,1080,1 << bit)) }
    precondition(blocked(60) && blocked(24,1440))
    precondition(MPVOutputPolicy.channels(dolby: true, speaker: true, bluetooth: false, maximum: 6) == "stereo")
    precondition(MPVOutputPolicy.channels(dolby: true, speaker: false, bluetooth: true, maximum: 6) == "5.1,stereo")
    precondition(MPVOutputPolicy.channels(dolby: true, speaker: false, bluetooth: true, maximum: 2) == "auto-safe")
  }
}

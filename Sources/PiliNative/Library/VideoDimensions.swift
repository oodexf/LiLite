import Foundation

struct VideoDimensions: Decodable, Hashable {
  let width: Int?, height: Int?
  var vertical: Bool? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return width < height
  }

  struct Page: Decodable {
    let cid: Int64
    let dimension: VideoDimensions?
  }

  static func find(in pages: [Page], cid: Int64?) -> VideoDimensions? {
    guard let cid, cid > 0 else { return pages.first?.dimension }
    return pages.first { $0.cid == cid }?.dimension
  }
}

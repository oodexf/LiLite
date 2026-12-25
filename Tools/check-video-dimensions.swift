import Foundation

@main struct CheckVideoDimensions {
  static func main() throws {
    let input = #"[{"cid":1,"dimension":{"width":720,"height":1280}},{"cid":2,"dimension":{"width":720,"height":720}}]"#
    let pages = try JSONDecoder().decode([VideoDimensions.Page].self, from: Data(input.utf8))
    precondition(VideoDimensions.find(in: pages, cid: nil)?.vertical == true)
    precondition(VideoDimensions.find(in: pages, cid: 2)?.vertical == false)
    precondition(VideoDimensions.find(in: pages, cid: 3) == nil)
    precondition(VideoDimensions(width: 0, height: 720).vertical == nil)
    precondition(VideoDimensions(width: 1280, height: 720).vertical == false)
  }
}

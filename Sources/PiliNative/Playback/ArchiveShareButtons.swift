import SwiftUI

struct ArchiveShareButtons:View {
  let normal:URL
  /// Title and cover for the share card (QQ / 微信 get 【标题】链接 instead of a bare link, #12).
  var title=""
  var cover:URL?=nil
  var kind:SharePayload.Kind = .video
  let precise:()->URL?
  @Environment(\.openURL) private var open
  @State private var issue:String?
  var body:some View{
    ShareButton(payload:SharePayload(kind:kind,title:title,url:normal),coverURL:cover)
    Button("复制链接",systemImage:"link"){UIPasteboard.general.string=normal.absoluteString}
    Button("复制当前进度链接",systemImage:"timer"){UIPasteboard.general.string=(precise() ?? normal).absoluteString}
    Button("用其他应用打开",systemImage:"arrow.up.forward.app"){open(normal){opened in if !opened{issue="无法打开这个链接"}}}
      .alert("打开链接",isPresented:.init(get:{issue != nil},set:{if !$0{issue=nil}})){Button("好"){}}
      message:{Text(issue ?? "")}
  }
}

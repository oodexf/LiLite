import Foundation

@main struct CheckShareContent {
  static func main() {
    let url = URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")!
    let ok = Data(#"{"code":0,"data":{"content":"https://b23.tv/test"}}"#.utf8)
    let hostile = Data(#"{"code":0,"data":{"content":"https://b23.tv.example.org/test"}}"#.utf8)
    let blocked = Data(#"{"code":-412}"#.utf8)
    precondition(ShareContent.resolve(url, status: 200, data: ok).host == "b23.tv")
    precondition(ShareContent.resolve(url, status: 412, data: ok) == url)
    for data in [blocked, hostile, Data()] {
      precondition(ShareContent.resolve(url, status: 200, data: data) == url)
    }
    for id in ["com.tencent.xin.sharetimeline", "com.tencent.mqq.ShareExtension"] {
      precondition(ShareContent.message(title: "标题", url: url, activity: id) == "【标题】" + url.absoluteString)
    }
    precondition(ShareContent.message(title: "标题", url: url, activity: "com.apple.UIKit.activity.CopyToPasteboard") == nil)
  }
}

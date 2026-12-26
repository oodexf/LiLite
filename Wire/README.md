# 私信、动态与直播协议

Swift 类型来自固定上游提交中的 Protobuf 描述符，并保留上游声明的字段编号、oneof、map 和跨文件引用。直播数据包使用系统 zlib，以及 Apple Compression 框架的 Brotli 解码；Linux 上的对照测试使用 libbrotlidec。业务代码位于主包，Wire 不依赖 Flutter 或 UIKit

在 WSL 使用 `/usr/bin/python3 ../Checks/generate_wire.py /path/to/protoc-gen-swift` 重新生成。生成器和运行库固定为 [Apple SwiftProtobuf 1.32.0](https://github.com/apple/swift-protobuf/tree/1.32.0)，许可见其 [Apache-2.0 LICENSE](https://github.com/apple/swift-protobuf/blob/1.32.0/LICENSE.txt)。包依赖固定到同一 Git 提交

## 画质试用协议子集

Protos/quality_trial.proto 只描述 PlayViewUnite 的请求字段和返回的 QnTrialInfo，其他返回字段不用于授权。字段编号对照 [Player 接口](https://github.com/aaa1115910/bv/blob/master/bili-api/grpc/proto/bilibili/app/playerunite/v1/playerunite.proto) 与 [PiliPlus 的 VideoVod、QnTrialInfo 描述符](https://github.com/bggRGjQaUbCoE/PiliPlus/blob/main/lib/grpc/bilibili/playershared.pbjson.dart)。在 Wire 目录使用锁定版本的 protoc-gen-swift 和 protoc 重新生成。

```bash
protoc -I Protos --swift_out=Sources/PiliWire/Generated quality_trial.proto
```

状态请求不设置 is_need_trial。只有用户明确操作时才请求试用，禁止自动重试。trial_able 是资格提示，start 和 time_length 保留服务端原值，不能由它们自行推算授权。实际可用流仍由播放接口决定。移动端与网页播放接口是否共用试用授权尚待符合资格的账号验证。

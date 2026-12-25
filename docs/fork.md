# Fork 构建配置

完成媒体依赖准备后，运行 `./build.sh --sim`。默认 Bundle ID 是 `com.oodexf.LiLite`。Xcode 直接构建时在工程 Build Settings 修改 PILI_BUNDLE_ID，在 Signing & Capabilities 设置团队。使用 --sign-dev 且未指定标识符时，默认加上 XTL-团队ID. 前缀。命令行签名时设置以下环境变量，再运行 `./build.sh --sign` 或 `./build.sh --sign-personal`。

```bash
export PILI_BUNDLE_ID=com.example.LiLite
export PILI_TEAM=你的开发团队ID
```

默认仍准备 Firebase SDK，但没有项目配置，遥测入口直接返回。要启用时，在自己的 Firebase 项目为相同 Bundle ID 注册 iOS 应用，将配置文件保存在仓库外，再执行以下命令。

```bash
export LILITE_FIREBASE_PLIST="$HOME/Private/GoogleService-Info.plist"
./build.sh --prepare
```

Xcode 使用最近一次准备的配置。要关闭时，执行 `unset LILITE_FIREBASE_PLIST` 并重新执行 `./build.sh --prepare`，然后重新构建。请勿提交配置或签名材料。

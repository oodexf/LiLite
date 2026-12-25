# 在 Apple Silicon Mac 上从零构建

安装完整 Xcode，首次打开并完成组件安装，在设置中下载 iOS 模拟器运行时，创建一台 iPhone 模拟器。项目最低 iOS 17，媒体库只编译 arm64。以下命令使用 Homebrew，不修改系统 Python。

```bash
xcodebuild -version
xcrun simctl list devices available
brew install meson ninja pkgconf
git clone https://github.com/oodexf/LiLite.git
cd LiLite
python3 -m pip install --target build/python 'Jinja2==3.1.6'
export PYTHONPATH="$PWD/build/python"
# 可选，各 worktree 设成同一路径
export PILI_VENDOR_DIR="$HOME/.cache/lilite/vendor"
time ./build.sh --prepare
time ./build.sh --sim
swift test --package-path Wire
swift test --package-path ArchiveKit
```

先准备真机和模拟器的媒体库，再打开 LiLite.xcodeproj 或用 --sim 编译、安装并启动。已有模拟器在运行时优先使用它，否则会自动启动第一台可用 iPhone。多台设备时用 PILI_SIM 指定已开机设备的 UDID。模拟器无需签名团队。

## 缓存和排错

- 不设 PILI_VENDOR_DIR 时沿用各 worktree 自己的 MediaKit/Vendor。底层源码和中间产物默认已缓存在 ~/.cache/piliplus-native/tools。启用共享缓存后首次生成双平台 XCFramework、头文件和 MPV 重链接材料，其他 worktree 通过 rsync 取本地副本。Xcode 版本、构建脚本或补丁变化后重新生成。自定义 iOS SDK 或字幕重链接路径时跳过共享缓存。仅使用自己控制的专用缓存目录。
- xcodebuild 找不到 SDK 时，检查 Xcode 设置里的 Command Line Tools 是否指向完整 Xcode。找不到 pkg-config 时检查 Homebrew 的 bin 目录是否在 PATH 中。
- libplacebo 报 No module named jinja2 时，在当前 worktree 按上面步骤安装依赖并导出 PYTHONPATH。新开终端时也要重新导出环境变量。
- 下载中断时检查 GitHub、FFmpeg 等源站的网络连接，再重跑原命令。校验不符时核对日志对应的归档文件和脚本中固定的版本及摘要，勿跳过校验。SwiftPM 提示缺少本地二进制目标时先完成 --prepare。
- Wire 的在线用例默认跳过，不需要账号即可运行离线测试。

## 耗时参考

本机 Xcode 27.3、iOS 27.2 模拟器，首次准备分两次累计约 3 分钟（中间补装 Jinja2），首次模拟器编译约 3 分钟。网络、机器负载和缓存会影响时间。若系统找不到 Simulator 图形应用，脚本仍会用 simctl 安装并启动，可用 xcrun simctl list devices booted 确认设备状态。

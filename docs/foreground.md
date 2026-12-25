# 回前台响应排查

在 Instruments 同时记录 Points of Interest、Time Profiler 和 Hangs。先打开首页，切后台 5 秒、30 秒、5 分钟再切回，每次在半秒内点击另一标签。重复锁屏解锁、视频后台、听视频后台和画中画。对齐触摸事件、主线程调用栈和标签内容实际变化，区分底栏展开、视图重建和线程阻塞。

ForegroundToFrame 从 willEnterForeground 开始，激活后第二次 CADisplayLink 回调结束。仅收到激活通知时从激活开始，可能包含冷启动或系统弹窗返回。排除 cancelled=1 的中断样本。这个时间是主线程恢复调度且有过一次提交机会的近似值，无法证明触摸已经送达。MPVResumeRenderer 单独计量主线程等待渲染队列的耗时。

## 静态检查

| 监听点 | 主线程和异步工作 | 处理 |
|---|---|---|
| PiliNativeApp | 睡眠计时器和刷新率同步更新。未读角标在主线程整理状态，网络查询分派到任务组。会员经验由独立 actor 执行 | 保留即时状态更新，经验任务延后 600 ms，失活取消等待 |
| Downloads | 激活通知在主队列触发，等待索引和账号后遍历清单，存储操作异步执行 | 合并尚未开始的重试，延后 750 ms，再检查激活状态 |
| MPVPlayer | 恢复时 setSuspended(false) 用 queue.sync 等待释放和重建渲染上下文，rebindVideo 在核心队列异步执行。画中画、睡眠和续播在主线程协调 | 优先测量同步等待。保留上下文先于视频轨重绑的顺序 |
| PresentationSession | 主线程检查播放器、可见窗口、会话归属和画中画，更新显示链路，必要时挂起声音 | 保留时序，关注多实例时遍历成本 |
| UpscaleSurface、BulletOverlay | SwiftUI 激活时恢复增强画面分支和弹幕图层输入，可能触发布局和渲染 | 保留可见画面恢复，实测首帧耗时 |
| ScreenAwake、Typography | 同步更新禁止休眠标志和显示设置页最大刷新率 | 保留 UIKit 主线程访问 |
| Feed、Inbox、DiscoveryExtras | 主线程判断可见性、搜索提示五分钟缓存和时间线开关，异步更新提示、未读计数或时间线 | 无证据表明网络等待会阻塞主线程 |
| NativeNotebook、Compose、DynamicEditView | 非激活时保存草稿 | 恢复时跳过 |
| ArchiveCoinPicker、PlayerGestures、PlayerKeyboard、ScreenResume | 非激活时取消交互、释放长按或处理离开状态，键盘还读取激活状态决定可用性 | 没有发现激活时批量同步工作 |

以上覆盖 18 个文件。静态检查不能确定底栏失灵的根因。底栏代理、收起状态和根视图身份由前端另查。

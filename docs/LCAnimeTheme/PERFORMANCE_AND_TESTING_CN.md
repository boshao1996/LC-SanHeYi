# 性能优化设计、验证状态与已知问题

## 一、面向大型 iOS 移植游戏的性能保护设计

LiveContainer 常用于运行高内存占用的大型移植游戏，LCAnimeTheme 从架构层面保证美化模块**仅在 LiveContainer 主界面运行，绝不抢占游戏内存、GPU 与音频资源**：

1. **Guest 进程零侵入守卫 (`LCATHostBridge +isLiveContainerHostUI`)**：
   - 在 `__attribute__((constructor))` 入口严格检查 `NSUserDefaults.isLiveProcess`、`lcGuestAppId`、`guestAppInfo`、`isSideStore` 与 `lcMainBundle`。
   - 一旦处于任意 Guest 游戏进程或 LiveProcess 扩展中，构造函数立即 `return`，**零 UI、零定时器、零缓存、零 Hook**。
2. **游戏启动前全资源释放 (`LCATPrepareForGameLaunchNotification`)**：
   - 在调用 `livecontainer-launch` 前立刻触发：
     - 停止 `CAEmitterLayer` 粒子发射器并清空粒子 Cell；
     - 暂停并彻底销毁 `AVQueuePlayer` / `AVPlayerLooper` / `AVPlayerLayer` 视频壁纸；
     - 立即停止 `AVAudioPlayer` 背景音乐与角色语音，并通过 `AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation` 归还系统音频会话；
     - 清空 `NSCache` 图标/封面缓存、卸载背景大图与看板娘内存纹理；
     - 停止 `CMMotionManager` 陀螺仪视差更新。
3. **多任务窗口自动休眠**：
   - 主界面发现定时器自动检测 LiveContainer 多任务窗口（`DecoratedAppSceneViewController` / `AppSceneViewController` / `VirtualWindowsHostView`）；多任务运行游戏期间自动暂停粒子、视频、呼吸动画与 BGM，关闭窗口后恢复。
4. **ImageIO 硬件下采样与异步解码**：
   - 所有静态壁纸与封面均通过 `CGImageSourceCreateThumbnailAtIndex` 在串行后台队列按屏幕分辨率上限（最高 2200px）解码，避免 4K/8K 原图解码暴涨内存；GIF 动画帧数封顶 48 帧且分辨率上限 900px。
5. **系统低功耗与极简模式**：
   - 自动响应 iOS 系统低功耗模式（`NSProcessInfoPowerStateDidChangeNotification`），并内置手动「低功耗模式」与「极简零动画模式」。

---

## 二、已完成的自动化验证（CI 环境）

> 本节仅记录已在 GitHub Actions `macos-latest`（macOS 26.7.2 + Xcode 26.6 / iPhoneOS 26.5 SDK）实际执行并通过的检查项目。

- [x] **iOS arm64 零告警编译验证**：`xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -dynamiclib -fobjc-arc -Wall -Wextra` 零错误零警告编译产出 `LCAnimeTheme.dylib`（体积约 830 KB）。
- [x] **Mach-O 二进制校验 (`scripts/verify_macho.py`)**：确认产物为 thin `arm64`（非 `arm64e`）、iOS 真机平台 (`PLATFORM_IOS = 2`)、`MH_DYLIB`、install_name 为 `@rpath/LCAnimeTheme.dylib`，且 100% 仅依赖 `/System/Library/Frameworks/*` 与 `/usr/lib/*`（无 CydiaSubstrate 硬依赖）。
- [x] **代码签名结构验证**：`codesign --verify --strict` 通过（用户真机安装前仍须在 LiveContainer 内用个人证书重签）。
- [x] **宿主侧安全单元测试 (`Tests/LCAnimeThemeTests.m`，全部 21 项断言 PASS)**：
  - 路径穿越拦截测试（拒绝 `../`、绝对路径、反斜杠）
  - 扩展名白名单测试（拒绝 `.dylib` / `.sh` / `.js`）
  - ZIP 压缩/解压与 CRC32 校验测试
  - 防 ZIP 炸弹体积超限拦截测试
  - 默认主题包 `KanameRana_Default.lctheme`（11 个素材文件，约 1.65 MB）真实解包与 `manifest.json` 校验测试
  - 十六进制颜色解析、WCAG 对比度与版本号比较测试

---

## 三、未经真机实测的功能清单（诚实标注）

以下功能已完成源码实现并通过 iOS SDK 编译，但**尚未在物理 iPhone 设备上完成实机验证**，请真机使用者测试并反馈：

- [ ] **LiveContainer 3.8.x / Live2 / Live3 真机冷启动挂载耗时与顶栏/底栏几何对齐**（不同 iOS 版本大标题折叠高度可能存在细微像素偏移）
- [ ] **iOS 26 / iOS 27 真机原生 `UIGlassEffect` 液态玻璃光学效果**（当前以运行时动态反射调用 `effectWithStyle:` / `setInteractive:` / `setTintColor:`，若未来 beta 变更私有/公有方法签名会自动降级至系统磨砂液态玻璃）
- [ ] **MP4 / GIF 动态壁纸在真机连续切换前后台与启动大型游戏后的真实内存峰值（MB）与帧率表现**
- [ ] **背景音乐与大型游戏音频会话切换的真机兼容性**（不同游戏引擎对 `AVAudioSession` 恢复时机敏感度不同）
- [ ] **与 `LCFloatingMenu`（微珠）、`LCQuickLaunch`、SideStore、LocalDevVPN 的同机共存回归测试**
- [ ] **iPhone 横屏游戏主机模式与 iPad 分屏/横屏适配**
- [ ] **实验性本地 Live2D HTML 看板娘在真机 `WKWebView` 的透明渲染与释放表现**

---

## 四、已知限制与注意事项

1. **上游 `TweakLoader` 单文件跳过机制**：LiveContainer 原版 `TweakLoader.m` 当全局 `Tweaks` 文件夹内条目数 `<= 1` 时直接返回不加载任何插件；请确保全局 Tweaks 目录内至少有 2 个条目。
2. **必须用当前证书重签**：CI 产物自带的 ad-hoc 签名无法在非越狱真机直接加载，导入 LiveContainer 后必须在 Tweaks 页面点击签名。
3. **Live2D Cubism SDK 许可边界**：Live2D Cubism Core 为专有闭源库，本开源模块不打包专有 `.a`/`.framework`；当前通过透明 PNG 呼吸动画 + 实验性本地 `WKWebView` HTML 入口提供扩展能力。
4. **隐藏应用严格模式**：若 LiveContainer 设置开启了「严格隐藏（Strict Hiding）」，原生 `livecontainer-launch` URL 接口不会搜索隐藏列表；如需从美化启动器直接启动隐藏应用，请关闭「严格隐藏」（Face ID 锁定保护仍保持有效）。
5. **单次卸载与原生内存列表同步**：从美化界面隐藏/卸载应用会直接修改磁盘元数据，建议执行卸载后彻底重启一次 LiveContainer 以同步原生 SwiftUI 缓存。

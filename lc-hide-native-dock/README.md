# LC-HideNativeDock

独立插件：针对 vaeann/LiveContainer 二合一（设置组含悬浮坞宽度/呼吸灯/侧滑速切/展开模糊/摇一摇隐藏，键 `LCDockWidth` 等存 App Group defaults）的原生坞，只屏蔽贴边把手，不动坞管理器本身，与 LC-SanHeYi 三合一互不依赖，可单独注入。

## 效果

- 默认开启：原生贴边把手（运行时类名 `LiveContainerSwiftUI.LCHiddenDockHandleView`，含单任务时 `LCSingleTaskHandleKeeper` 放在 alert-1 窗口里的那只）不显示、不可点；把手是点按展开/侧拉/侧滑速切的唯一呼出入口，压掉它坞面就呼不出来。开启时已展开在屏的坞面一并压掉（已被微珠接管隐藏的坞面不碰）。
- 绝不拦截 `MultitaskDockManager` 的 `showDock`/`toggleDockCollapse`/`toggleDockVisibility`/`showDockFromHidden` 入口：三合一微珠接管靠管理器状态与 `windowHostingView`，上一版误拦把整只坞关了，已修正。
- LC 设置 →「多任务」页底部有「关闭原生坞把手」开关条，关掉即恢复把手。
- 三合一微珠/切换器视图类名前缀白名单，永不触碰。

## 构建

GitHub Actions 工作流 `Build LC-HideNativeDock`（手动触发，或推送 `lc-hide-native-dock/**` 时触发），产物 artifact 内含 `LC-HideNativeDock.dylib`。本地构建：`bash scripts/build.sh`（需 Xcode）。

Developed By Boshao VX:BoShao_Btc

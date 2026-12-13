# LC-HideNativeDock

独立插件：屏蔽 LiveContainer 原生多任务悬浮坞，与 LC-SanHeYi 三合一互不依赖，可单独注入。

## 效果

- 默认开启屏蔽：LC 原生坞把手和坞面都不显示、不能呼出（源头拦截 `MultitaskDockManager.showDock` 等 @objc 入口，坞视图不进窗口层级，不是事后藏视图）。
- LC 设置 →「多任务」页底部有「关闭 LC 原生坞」开关条，关掉即恢复原生坞。
- 多任务窗口本身不受影响，应用注册表照常；只拦坞的显示/呼出。

## 构建

GitHub Actions 工作流 `Build LC-HideNativeDock`（手动触发，或推送 `lc-hide-native-dock/**` 时触发），产物 artifact 内含 `LC-HideNativeDock.dylib`。本地构建：`bash scripts/build.sh`（需 Xcode）。

Developed By Boshao VX:BoShao_Btc

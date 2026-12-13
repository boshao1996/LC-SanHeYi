# LC-HideNativeDock

独立插件：针对 vaeann/LiveContainer 二合一（设置组含悬浮坞宽度/呼吸灯/侧滑速切/展开模糊/摇一摇隐藏，键 `LCDockWidth` 等存 App Group defaults）的原生坞，只屏蔽贴边把手，不动坞管理器本身，与 LC-SanHeYi 三合一互不依赖，可单独注入。

## 效果

- 默认开启：原生贴边把手（运行时类名 `LiveContainerSwiftUI.LCHiddenDockHandleView`，含单任务时 `LCSingleTaskHandleKeeper` 放在 alert-1 窗口里的那只）不显示、不可点；把手是点按展开/侧拉/侧滑速切的唯一呼出入口，压掉它坞面就呼不出来。开启时已展开在屏的坞面一并压掉（已被微珠接管隐藏的坞面不碰）。
- 绝不拦截 `MultitaskDockManager` 的 `showDock`/`toggleDockCollapse`/`toggleDockVisibility`/`showDockFromHidden` 入口：三合一微珠接管靠管理器状态与 `windowHostingView`，上一版误拦把整只坞关了，已修正。
- LC 设置 →「多任务」页底部有「关闭原生坞把手」开关条，关掉即恢复把手。
- 三合一微珠/切换器视图类名前缀白名单，永不触碰。

## 构建

GitHub Actions 工作流 `Build LC-HideNativeDock`（手动触发，或推送 `lc-hide-native-dock/**` 时触发），矩阵同批编译三变体隔离包，本地构建：`VARIANT=A bash scripts/build.sh`（需 Xcode）。

## 三变体（run7 真机无用后同批隔离，一次只装一个）

- `LC-HideNativeDock_A.dylib`：把手类 hook 加强版。不再因类未注册 early-return（guest 经典进程 TweakLoader 先于 LiveContainerSwiftUI.framework 加载，上一版构造器在此退出、单任务把手压不到），dyld 新镜像回调 + 0.3 秒×40 重试扫描，类出现即装 hook；开关换新键避免旧版关开关的持久化 NO 永久禁用。
- `LC-HideNativeDock_B.dylib`：A 的基础上写 App Group 标志 `LCShakeHandleHidden=YES`（suite 名进程内经 `LCSharedUtils.appGroupID` 取，不写死）。管理器与 keeper 都 obey 该标志。注意标志持久化：删插件后把手仍隐藏，先在设置页关本插件开关写回 NO 再删。
- `LC-HideNativeDock_C.dylib`：A 的基础上方法级拦截，keeper 入口 `bootstrapSingleTaskHandle` 开关开启时 no-op，单任务把手永不 attach；不掐多任务会话。

Developed By Boshao VX:BoShao_Btc

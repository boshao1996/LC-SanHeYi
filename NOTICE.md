# NOTICE

LC三合一是下面三个项目的合并衍生作品。合并后的整体按 **AGPL-3.0** 分发。

## 悬浮微珠模块 — LCFloatingMenu

- 作品：LCFloatingMenu — LiveContainer 悬浮微珠/快捷切换插件（含 LCOrbit 核心）
- 作者：dompling（<https://github.com/dompling>）
- 仓库：<https://github.com/dompling/LC-SS-widget-export>
- 许可：GNU Affero General Public License v3.0
- 本仓库采用的版本：1.0.49

对应源码：`Sources/FloatingMenu/LCFloatingMenu.m`、`Sources/LCOrbit/`。类名保留 `FM*` / `LCOrbit*` 前缀，未改名。融合时关闭其自更新，检查更新统一走 LC三合一模块设置；左横屏自适应（方向解锁）默认开启。

## 更新与源管理模块 — LCAppUpdater

- 作品：LCAppUpdater — LiveContainer 宿主侧的源管理与应用更新插件
- 作者：RainHuih（<https://github.com/RainHuih/LCAppUpdater>）；选择性同步 RainHuih 原版 1.5.23 的加密/锁定源解锁、更新通知与相关修复（下载相关未同步）；另选择性同步原版 2.0.1 的 4 项：标签与 IPA 版本不一致不再误报更新、关联仓库暂无 IPA 显示已关联、HTTP 插件源保存警告、角标不闪烁与源页搜索收键盘（非全量同步 2.0.1）
- 许可：MIT License（Copyright (c) 2026 LCAppUpdater contributors）
- 本仓库采用的版本：1.5.20（fork 基底）+ 选择性同步原版 1.5.23 解锁/通知/修复 + 选择性同步原版 2.0.1 上述 4 项

对应源码：`Sources/Updater/`（含多线程下载模块，类名保留 `LCUpdater*` / `LCS*` 前缀）。

合并时的改动：

- 三模块入口增加旧插件冲突检测（按文件名认原版三插件及更旧同类），命中时整体停用并弹窗提供「清理旧插件」
- 移除浮动入口与长按手势，入口改为网格页「管理与更新」按钮
- 自身更新统一走 LC三合一检查更新（只查正式版 Latest）
- 源页网格默认关闭，保留开关

## 合并时的统一改动

- 身份：dylib 名 / Release 仓库 / Asset 前缀 / install name 改为 `LC-SanHeYi`。
- 悬浮微珠模块（LCFloatingMenu，作者 dompling）：自动检查更新默认开启，手动检查转交 LC三合一模块设置；左横屏自适应（方向解锁）默认开启。
- 更新模块：入口与手势收敛到网格页「管理与更新」。
- 三个模块共用 `-DLCSTRENGTHEN_VERSION` 注入的版本号。

## 第三方组件

不引入任何第三方库源码，只链接系统框架：

```
Foundation  UIKit  QuartzCore  CoreGraphics  PhotosUI  LocalAuthentication
ImageIO  AVFoundation  CoreMotion  CoreText  CoreMedia  GameController
UserNotifications  UniformTypeIdentifiers  Security  libz
```

## 美化模块 — LCAnimeTheme

- 作品：LCAnimeTheme — LiveContainer 二次元液态玻璃美化模块
- 作者：123huaiyy（<https://github.com/123huaiyy>）
- 仓库：<https://github.com/123huaiyy/LCAnimeTheme>
- 许可：MIT License（见 LICENSE-LCAnimeTheme）
- 本仓库采用的版本：以 1.4.1 为融合基底，另选择性同步 1.4.2/1.4.3 的第 2、4–7 项（添加到主屏幕保存图标/应用剪辑、卸载钥匙串清理、JIT 脚本 auto/Geode.js/maciOS.js、StikDebug 3.3.0 显示名称、空闲巡检省电）；另选择性同步 1.4.4 不冲突新项（横屏独立布局策略、布局增至九种、图标圆角去白边、背景图内置裁剪、液态玻璃色彩跟随主题；冲突处保留本地代码，搜索框等已删功能不带回）；未同步第 1 项长按多任务/启动；第 3 项原生应用设置入口因无桥兜底与「游戏详情与设置」重复已去掉；未实现 LCBuiltInThemeHostBridge 桥类，相关功能使用上游独立模式兜底实现

对应源码：`Sources/LCAT*.h`、`Sources/LCAT*.m`（主题资源内嵌生成，无独立 assets 目录），文档在 `docs/LCAnimeTheme/`。类名保留 `LCAT*` 前缀，未改名。

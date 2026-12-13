# NOTICE

LCStrengthen 是下面三个项目的合并衍生作品。合并后的整体按 **AGPL-3.0** 分发。

## 图标网格模块 — LCGridLayout

- 作品：LCGridLayout — LiveContainer 宿主侧图标网格插件
- 原始作者：Kan9e（<https://github.com/Kan9e>）
- 原始仓库：<https://github.com/Kan9e/LCGridLayout>
- 许可：GNU Affero General Public License v3.0
- 本仓库采用的版本：wdlaoshu/LCGridLayout 1.2.2（在 Kan9e v24 基础上二次开发）

对应源码：上游为 `Sources/LCGridKit.m`；**无网格版已移除该模块，不再包含其代码**，此处保留署名以说明衍生来源。

## 悬浮微珠模块 — LCFloatingMenu

- 作品：LCFloatingMenu — LiveContainer 悬浮微珠/快捷切换插件（含 LCOrbit 核心）
- 作者：dompling（<https://github.com/dompling>）
- 仓库：<https://github.com/dompling/LC-SS-widget-export>
- 许可：GNU Affero General Public License v3.0

对应源码：`Sources/FloatingMenu/LCFloatingMenu.m`、`Sources/LCOrbit/`。类名保留 `FM*` / `LCOrbit*` 前缀，未改名。融合时关闭其自更新，检查更新统一走 LC三合一模块设置；左横屏自适应（方向解锁）默认开启。

## 更新与源管理模块 — LCAppUpdater

- 作品：LCAppUpdater — LiveContainer 宿主侧的源管理与应用更新插件
- 作者：LCAppUpdater contributors（<https://github.com/wdlaoshu/LCAppUpdater>）
- 许可：MIT License（Copyright (c) 2026 LCAppUpdater contributors）
- 本仓库采用的版本：1.5.20

对应源码：`Sources/Updater/`（23 个文件，类名保留 `LCUpdater*` / `LCS*` 前缀）。

合并时的改动：

- 构造函数增加旧插件冲突检测，命中时整体停用（与 1.7.9 的保护一致）
- 移除浮动入口与长按手势，入口改为网格页「管理与更新」按钮
- 自身更新（`LCUpdaterSelfUpdate`）整体停用，更新通道统一由 `LGUpdateChecker` 负责
- 源页网格默认关闭，保留开关

## 合并时的统一改动

- 身份：dylib 名 / Release 仓库 / Asset 前缀 / install name / 更新状态键 / 日志与数据目录改为 `LCStrengthen`；设置项键名保留 `LCGridLayout.*` 以便老用户升级不丢布局。
- 悬浮微珠模块（LCFloatingMenu，作者 dompling）：自动检查更新默认开启，手动检查转交 LC三合一模块设置；左横屏自适应（方向解锁）默认开启。
- 更新模块：自带更新器停用，避免两个更新通道互相覆盖；入口与手势收敛到网格页。
- 三个模块共用 `-DLCSTRENGTHEN_VERSION` 注入的版本号。

## 第三方组件

不引入任何第三方库源码，只链接系统框架：

```
Foundation  UIKit  QuartzCore  CoreGraphics  PhotosUI  LocalAuthentication
CoreHaptics  ImageIO  AVKit  AVFoundation  UniformTypeIdentifiers  libz
```

## 美化模块 — LCAnimeTheme

- 作品：LCAnimeTheme — LiveContainer 二次元液态玻璃美化模块
- 作者：123huaiyy（<https://github.com/123huaiyy>）
- 仓库：<https://github.com/123huaiyy/LCAnimeTheme>
- 许可：MIT License（见 LICENSE-LCAnimeTheme）
- 本仓库采用的版本：以 1.4.1 为融合基底，另选择性同步 1.4.2/1.4.3 的第 2、4–7 项（添加到主屏幕保存图标/应用剪辑、卸载钥匙串清理、JIT 脚本 auto/Geode.js/maciOS.js、StikDebug 3.3.0 显示名称、空闲巡检省电）；未同步第 1 项长按多任务/启动；第 3 项原生应用设置入口因无桥兜底与「游戏详情与设置」重复已去掉；未实现 LCBuiltInThemeHostBridge 桥类，相关功能使用上游独立模式兜底实现

对应源码：`Sources/LCAT*.h`、`Sources/LCAT*.m`，主题资源在 `assets/`，文档在 `docs/LCAnimeTheme/`。类名保留 `LCAT*` 前缀，未改名。

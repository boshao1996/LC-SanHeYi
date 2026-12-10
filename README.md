# LC三合一

**给 LiveContainer 3.8.0+ 的宿主增强插件**：把多任务侧边栏换成一个可拖动的贴边微珠 + 切换抽屉，带应用更新与软件源管理，并融合了桌面网格布局主题（二次元液态玻璃美化、九套内置主题、看板娘与背景音乐）。已去掉图标网格 LCGridLayout 及插件自身的检查更新入口。

基于 [wdlaoshu/LCStrengthen](https://github.com/wdlaoshu/LCStrengthen) v1.8.5 修改，**已去掉图标网格 LCGridLayout**，保留多任务切换器与更新模块，并合并了 [123huaiyy/LCAnimeTheme](https://github.com/123huaiyy/LCAnimeTheme) v1.4.1 二次元液态玻璃美化模块。

一个 dylib、一次签名。改的是宿主自己的界面，**不改 IPA、不打包应用、不要求越狱**。

许可：[AGPL-3.0](LICENSE) · 当前版本 **1.8.5** · 产物 `LC三合一_v<版本>.dylib`，由 GitHub Actions 自动构建（见 Actions 页 artifact）。

---

## 它解决什么问题

LiveContainer 里有两件事一直别扭：

1. **多任务侧边栏是系统给的固定样式**，位置、大小、图标状态都不能调；单开应用想快速切走也没有入口。
2. **应用更新与软件源管理**没有统一入口，要逐个应用手动核对版本。

本版把这两块各自做成一个模块，编译进同一个 dylib：

| 模块 | 负责 | 生效位置 |
| --- | --- | --- |
| **切换器模块**（`LC*`，来自 LCSwitcher 1.4.11） | 贴边微珠、切换抽屉、缩放/画中画/全屏、多任务侧边栏接管 | LC 宿主多任务模式 |
| **更新模块**（`LCUpdater*` / `LCS*`，来自 LCAppUpdater 1.5.20） | 应用更新、已安装列表、软件源管理、插件导入与更新、源页网格 | LC 宿主主进程 |
| **美化模块**（`LCAT*`，来自 LCAnimeTheme 1.4.1） | 二次元液态玻璃主题启动器、九套内置主题、看板娘、背景音乐、`.lctheme` 主题包 | LC 宿主主进程 |

---

## 功能总览

### 一、侧边栏切换器（多任务模式）

**贴边微珠**
- 贴边光条闲置自动半隐，进入应用约 0.2 秒出现；**大小 70%–160% 可调**（设置 → 液态边框大小），单开与多任务实时共用
- 向屏幕内侧轻滑或轻点微珠 → 呼出抽屉；普通滑动不会误拖微珠
- 按住 0.5 秒后拖动 → 震动解锁位移，可上下调高度、拖到左右边缘自动吸附并记住
- 5 种样式（极简光条 / 无框毛玻璃 / 青紫霓虹 / 黑曜圆珠 / 极光液态），可调折叠透明度

**切换抽屉**
- 紧凑 4 列图标网格，居中不占满屏，超出部分滚动
- 展示样式：列表 / 3 列 / 4 列 / 5 列 / **轮盘**（贴边竖排轮盘：上下拖动切换、松手吸附、循环滚动，焦点位放大并显示名称；功能栏竖排在右侧）

三态一眼区分：**前台**彩色图标 + 绿框 + 绿点；**后台运行**彩色无绿点；**未运行**灰度
- 轻点：前台应用最小化 / 后台应用置顶 / 未运行应用直接启动
- 长按：关闭对应多任务子进程

**底部功能栏**
- 主页：短按最小化所有窗口回主页；长按关闭所有运行中的子进程
- 缩放：50%–200%，5% 步进，点百分比胶囊回 100%，每个应用独立记忆
- 画中画：多任务走原生 `PiPManager.shared`，单开走 `AVPictureInPictureController`
- 全屏：对接原生 `toggleDockCollapse()`，对所有子进程一键无顶栏全屏
- 微珠设置：也能从 LC「设置 → 多任务」右上角的「微珠设置」进入

**接管原生侧边栏**
- 在 `MultitaskDockSwiftView` 挂载的同一帧立即隐藏原生侧边栏，杜绝闪现
- 不新建 `UIWindow`、不抢 `rootViewController`，挂在宿主 keyWindow 顶层
- `.appex` 多任务子进程内绝不重复显示

### 二、管理与更新（来自 LCAppUpdater）

五标签管理器：

- **更新**：扫描已安装应用的源版本，列出可更新项，交给 LiveContainer 原生安装流程
- **已安装**：按源分组查看本机应用与当前版本
- **软件源**：添加 / 删除 JSON 源与 GitHub 仓库源，查看每个源的刷新状态并单独重试
- **插件**：导入 / 更新 dylib 与 deb，可选「从 GitHub 仓库导入」，导入后自动绑定更新源
- **设置**：缓存与 TTL、GitHub Token、配置备份

源页网格（把 LC 的「源」页换成 3/4 列网格）默认关闭，可在该管理器的设置里打开；它与 LC 共用同一份源缓存，15 分钟 TTL，不会重复拉取。

### 三、桌面网格布局主题（来自 LCAnimeTheme）

融合了 LCAnimeTheme 二次元液态玻璃美化模块，把「我的应用」页换成主题启动器：

- **桌面网格布局**：iOS 桌面式网格，2–6 列、图标大小、间距、圆角、边框与发光可调，长按拖动排序；另有原版列表、游戏卡片、横向封面、大型海报、极简图标共六种布局可切换
- **九套内置二次元主题**一键切换，默认要乐奈·抹茶主题；支持自定义背景、看板娘、背景音乐与 `.lctheme` 主题包导入
- **每款应用独立外观**：自定义名称、图标、封面、主题色与简介，不修改原 IPA 与存档
- iOS 26/27 原生液态玻璃，低版本自动回退毛玻璃材质

详细说明见 `docs/LCAnimeTheme/`。

### 四、更新说明

本版已去掉插件去 GitHub 自动检查/更新自身的功能。到本仓库 Actions 页下载新 artifact，或手动触发工作流生成 Release。

---

## 从旧插件迁移（重要）

同时安装原版 LCStrengthen / LCSwitcher / LCAnimeTheme 的独立 dylib 和本版，会因为**类名相同、Hook 相同**而互相递归，表现为 LiveContainer 一启动就闪退。

1.7.9 起有保护：检测到旧插件时，本版会停用全部功能并弹窗提示，弹窗里有「清理旧插件」按钮，可直接删掉旧 dylib（不动其它文件），删完到 Tweaks 点签名、完全退出重开即可。

也可以手动处理：LC → Tweaks → 删除旧条目 → 签名 → 完全退出 LC。

## 安装

要求：**LiveContainer 3.8.0+**、**iOS 16.0+**、arm64。

1. Actions 页下载 artifact，取出 `LC三合一_v<版本>.dylib`
2. LC → **Tweaks** → 全局根目录 → **Import Tweak** 导入
3. 点 Tweaks 页的**签名按钮**，用当前证书重签
4. **Settings** 拉到最底部连点版本号 5 次 → **Developer Settings** → 打开 **Load Tweaks to LiveContainer Itself**
5. **完全划掉退出 LC** 再打开

> 全局 Tweaks 只有 1 个条目时上游 `TweakLoader` 会跳过加载，目录里至少留两个条目。
>
> 从原版 LCStrengthen / LCSwitcher 过来：**先把旧 dylib 删掉再装这一个**，否则同一份代码会被加载多次。


---

## 构建

```bash
bash scripts/build.sh
# 产物 dist/LC三合一_v<版本>.dylib，完整日志 logs/build.log
```

脚本要求完整 Xcode 及其 iPhoneOS SDK，并且只在编译、签名校验、Mach-O 平台/架构/依赖检查全部通过后才复制产物；任一步失败即退出。CI 用 `.github/workflows/build.yml`（`macos-26-intel`）自动构建，推送到 `main` 产出 artifact，手动运行可选择同时创建 Release。

源码结构：

```
Sources/LCNoGridCompat.m   冲突检测 / 版本号 / 手动更新提示
Sources/LCSwitcherKit.m   切换器模块（LC*）
Sources/LCSwitcherKit.tail.m 切换器设置与入口
Sources/Updater/*.m       更新模块（LCUpdater* / LCS*，23 个文件）
Sources/LCSwitcher.h      切换器对外声明
scripts/build.sh          编译成一个 dylib
scripts/verify_macho.py   Mach-O 平台/架构/依赖/签名校验
VERSION                   版本号（决定产物文件名）
```


---

## 与原版的区别

原版由图标网格、切换器、更新三个模块合并而成；本版去掉图标网格模块（LCGridLayout，`Sources/LCGridKit.m` 不再编译），切换器与更新模块保持原样，并融合 LCAnimeTheme 桌面网格布局主题模块（`Sources/LCAT*.m`）。

网格模块原先提供的冲突检测、版本号接口，由 `Sources/LCNoGridCompat.m` 补齐；插件去 GitHub 自动更新自身的功能已去掉。

---

## 已知限制

- 依赖 LC 3.8.x 的界面结构与 TweakLoader 行为，LC 大版本变动可能需要跟进
- ad hoc 签名无效，必须在 LC 内用当前证书重签

---

## 版本规则

- **修订号**（1.0.x）：修 bug、调交互
- **次版本号**（1.x.0）：加功能
- 正式版直接 `v<版本>`，测试版 `v<版本>-betaNN`

---

## 使用统计与隐私

- **上报内容**：随机生成的安装 UUID（首次启动时创建，存在 App 组 defaults）、版本号、日期。仅此三项。
- **不上报**：IP（服务端不落库）、机型、系统版本、已安装应用、任何账号信息。
- **频率**：每次冷启动最多一次，按本地日期去重；失败静默，不影响使用。
- **关闭方式**：设置 → 诊断 → 关闭「匿名使用统计」；关闭后不再发送任何请求。
- **用途**：只用于「今日/累计使用人数」一个数字，展示在设置页。
- **服务端**：Cloudflare Worker + D1，源码在 `server/`，可自行核对；数据按 `(日期, 安装 UUID)` 去重，无法反推个人。

## 许可与来源

本仓库是下列三个项目的合并衍生作品，按 **AGPL-3.0** 分发（AGPL 的 copyleft 要求覆盖整体）：

- **LCSwitcher** — 切换器模块。作者 Oily / Gnoix（[wdlaoshu/lcswitcher](https://github.com/wdlaoshu/lcswitcher)），MIT；MIT 与 AGPL 兼容，合并后整体按 AGPL-3.0 分发，原作者署名保留。

- **LCAppUpdater** — 更新与源管理模块（[wdlaoshu/LCAppUpdater](https://github.com/wdlaoshu/LCAppUpdater) 1.5.20），MIT；合并后整体按 AGPL-3.0 分发，原作者署名保留。

- **LCAnimeTheme** — 桌面网格布局主题（美化）模块。作者 123huaiyy（[123huaiyy/LCAnimeTheme](https://github.com/123huaiyy/LCAnimeTheme) v1.4.1），MIT（见 `LICENSE-LCAnimeTheme`）；合并后整体按 AGPL-3.0 分发，原作者署名保留。

完整署名与改动记录见 [NOTICE.md](NOTICE.md)。`LICENSE` 为 AGPL-3.0 原文，未做修改。

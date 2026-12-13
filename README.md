# LC三合一

**给 LiveContainer 3.8.0+ 的宿主增强插件**：把多任务侧边栏换成一个可拖动的贴边微珠 + 悬浮坞，带应用更新与软件源管理，并融合了桌面网格布局主题（二次元液态玻璃美化、九套内置主题）。

基于 [wdlaoshu/LCStrengthen](https://github.com/wdlaoshu/LCStrengthen) v1.8.5 修改，**已去掉图标网格 LCGridLayout**，保留更新模块，并合并了 [dompling/LCFloatingMenu](https://github.com/dompling/LC-SS-widget-export) 悬浮微珠切换与 [123huaiyy/LCAnimeTheme](https://github.com/123huaiyy/LCAnimeTheme) 二次元液态玻璃美化模块（以 v1.4.1 为融合基底，另选择性同步 v1.4.2/v1.4.3 的第 2、4–7 项，见下）。

一个 dylib、一次签名。改的是宿主自己的界面，**不改 IPA、不打包应用、不要求越狱**。

许可：[AGPL-3.0](LICENSE) · 当前正式版 **v2.4** · 测试版 **v2.5** · 产物 `LC-SanHeYi_v<版本>.dylib`，由 GitHub Actions 自动构建（见 Actions 页 artifact）。

另有独立插件 [`lc-hide-native-dock/`](lc-hide-native-dock/)（LC-HideNativeDock，单独编译一个 dylib 屏蔽 LC 原生悬浮坞，与三合一互不依赖）。

---

## 它解决什么问题

LiveContainer 里有三件事一直别扭：

1. **应用切换不顺手**：多任务侧边栏是系统给的固定样式，位置、大小、图标状态都不能调；单开应用想快速切走、回 APP 界面或关闭任务也没有入口，后台还容易被系统回收。新融合的 **LCFloatingMenu（作者 dompling）** 悬浮微珠解决这一块：贴边微珠呼出悬浮坞（贴边竖排图标、房子回 APP 界面，图标逐个弹出，展开不遮页面；多任务开关默认关闭，没开就是严格单任务：坞里点应用走宿主窗口启动、只保留当前一个任务（其他任务自动关闭），不经典重启、不退 iOS 桌面；坞/列表点应用都按 LC 原生坞效果打开——旧窗口让位露出压暗的 LC 列表，目标窗口带圆角从坞侧滑入、弹簧展开全屏，冷开等 guest 出画面再滑入不白屏，坞保留到到位再收（切换器卡片展开不叠播）；开多任务后切换 App 保留其他任务，当前/最近打开同步排最上，红叉可关闭当前任务回列表、房子回 APP 列表（经典单开与多任务都可靠回 APP 页签，不被残留启动链接带回原应用）、关闭/回家立即收坞、坞点应用到位后收坞，只剩悬浮球不残留展开、也不误关在列表里单击打开的坞，坞展开贴边不裁图标），收藏、回 APP 界面、关闭任务、后台保活与共享插件管理一处搞定。
2. **应用更新与软件源管理**没有统一入口，要逐个应用手动核对版本。
3. **主界面太素**：应用列表样式固定，不能换桌面网格布局、主题与背景。

本版把这三块各自做成一个模块，编译进同一个 dylib：

| 模块 | 负责 | 生效位置 |
| --- | --- | --- |
| **悬浮微珠模块**（`FM*` / `LCOrbit*`，来自 LCFloatingMenu，作者 dompling） | 贴边微珠、悬浮坞、回 APP 界面/关闭任务、收藏、后台保活、共享插件管理 | LC 宿主与游客应用 |
| **更新模块**（`LCUpdater*` / `LCS*`，来自 LCAppUpdater 1.5.20） | 应用更新、已安装列表、软件源管理、插件导入与更新、源页网格 | LC 宿主主进程 |
| **美化模块**（`LCAT*`，来自 LCAnimeTheme 1.4.1 基底 + 1.4.2/1.4.3 第 2、4–7 项） | 二次元液态玻璃主题启动器、九套内置主题 | LC 宿主主进程 |

---

## 功能总览

### 一、悬浮微珠切换（来自 LCFloatingMenu，作者 dompling）

- 贴边微珠：轻点/内滑呼出悬浮坞；未开多任务时双击或长按悬浮球都进入悬浮按钮设置（长按时长跟随设置「微珠：切换手势」里的长按时长），开多任务时双击切换 iPad/iPhone 布局；单击/双击用原版系统点按识别判定。悬浮球大小、小圆点闪烁间隔、小圆点颜色在设置「悬浮按钮外观」里管理，透明度、位置与外观可调
- 多任务（设置里手动开启，默认关闭）切换器为原版效果：大卡片叠放横滑、入场逐个淡入弹出、点卡展开全屏、上拖关闭任务；关掉最后一个运行任务自动回 APP 列表并收起切换器
- 快速回 LC 主页、重启当前应用、关闭当前/全部任务
- 收藏应用、排序与单应用设置
- 后台保活与音乐保护、全局共享插件管理、SideStore 入口
- 设置导入导出与外观/手势自定义

### 二、管理与更新（来自 LCAppUpdater）

五标签管理器：

- **更新**：扫描已安装应用的源版本，列出可更新项，交给 LiveContainer 原生安装流程，下载胶囊显示对应软件图标
- **已安装**：按源分组查看本机应用与当前版本
- **软件源**：添加 / 删除 JSON 源与 GitHub 仓库源，查看每个源的刷新状态并单独重试
- **插件**：导入 / 更新 dylib 与 deb，可选「从 GitHub 仓库导入」，导入后自动绑定更新源
- **设置**：源管理、检查 LC三合一 更新、恢复上一版本(vX.X)、GitHub 仓库入口

源页网格（把 LC 的「源」页换成两列卡片 / 4 列网格 / 横排卡片）默认关闭，可在该管理器的设置里打开；它与 LC 共用同一份源缓存，15 分钟 TTL，不会重复拉取。

### 三、桌面网格布局主题（来自 LCAnimeTheme）

融合了 LCAnimeTheme 二次元液态玻璃美化模块，把「我的应用」页换成主题启动器：

- **桌面网格布局**：iOS 桌面式网格，2–6 列、图标大小、间距、圆角、边框与发光可调，长按拖动排序；另有原版列表、游戏卡片、横向封面、大型海报、极简图标共六种布局可切换
- APP 页顶部无胶囊导航，分类条直接排在 APP 标题下方；左下角蓝色圆按钮为主题入口、右下角同款圆按钮为布局入口，布局按钮图标随当前选中布局（与布局菜单选中项同一图标，白色显示，切换当帧同步、不先空圆后出图标）
- **九套内置二次元主题**，默认要乐奈·抹茶主题；支持自定义背景导入；主题美化自动识别日夜默认开启，按本机时间在日间/夜间主题间自动切换（06:00–18:00 日间、18:00–06:00 夜间；日间从浅色 5 套、夜间从深色 4 套中各选一套）
- **每款应用独立外观**：自定义名称、图标、封面、主题色与简介，不修改原 IPA 与存档
- iOS 26/27 原生液态玻璃，低版本自动回退毛玻璃材质
- **上游 v1.4.2/v1.4.3 选择性同步（第 2、4–7 项）**：长按菜单「添加到主屏幕」补齐保存应用图标 / 创建应用剪辑（独立模式兜底）、卸载并删除数据容器时清理钥匙串、JIT 脚本补 `auto` / `Geode.js` / `maciOS.js`、内置 StikDebug 3.3.0 显示名称、空闲巡检省电（守卫 1.2 秒、切回原版界面停稳态轮询、跳过冗余控制器搜索）。未同步第 1 项长按多任务/启动，未实现 `LCBuiltInThemeHostBridge` 桥类；第 3 项跳转原生应用设置无桥时只能兜底打开游戏详情、与已有「游戏详情与设置」重复，已按要求去掉该「设置」入口

详细说明见 `docs/LCAnimeTheme/`。

### 四、更新说明

本版已去掉插件去 GitHub 自动检查/更新自身的功能。到本仓库 Actions 页下载新 artifact，或手动触发工作流生成 Release。

---

## 从旧插件迁移（重要）

同时安装原版 LCStrengthen / LCFloatingMenu / LCAnimeTheme 的独立 dylib 和本版，会因为**类名相同、Hook 相同**而互相递归，表现为 LiveContainer 一启动就闪退。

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
> 从原版 LCStrengthen / LCFloatingMenu 过来：**先把旧 dylib 删掉再装这一个**，否则同一份代码会被加载多次。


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
Sources/FloatingMenu/*.m  悬浮微珠模块（LCFloatingMenu，作者 dompling）
Sources/LCOrbit/*.m       LCOrbit 核心（作者 dompling）
Sources/Updater/*.m       更新模块（LCUpdater* / LCS*，23 个文件）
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

- **LCFloatingMenu** — 悬浮微珠切换模块。作者 dompling（[dompling/LC-SS-widget-export](https://github.com/dompling/LC-SS-widget-export)），AGPL-3.0；合并后整体按 AGPL-3.0 分发，原作者署名保留。

- **LCAppUpdater** — 更新与源管理模块（[wdlaoshu/LCAppUpdater](https://github.com/wdlaoshu/LCAppUpdater) 1.5.20），MIT；合并后整体按 AGPL-3.0 分发，原作者署名保留。

- **LCAnimeTheme** — 桌面网格布局主题（美化）模块。作者 123huaiyy（[123huaiyy/LCAnimeTheme](https://github.com/123huaiyy/LCAnimeTheme)），MIT（见 `LICENSE-LCAnimeTheme`）；融合基底为 v1.4.1，另选择性同步 v1.4.2/v1.4.3 第 2、4–7 项（未同步第 1 项长按多任务/启动；第 3 项原生应用设置入口因无桥兜底与「游戏详情与设置」重复已去掉；未实现 `LCBuiltInThemeHostBridge` 桥类，相关功能走独立模式兜底）；合并后整体按 AGPL-3.0 分发，原作者署名保留。

完整署名与改动记录见 [NOTICE.md](NOTICE.md)。`LICENSE` 为 AGPL-3.0 原文，未做修改。

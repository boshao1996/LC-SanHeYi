# LC三合一

**给 LiveContainer 3.8.0+ 的宿主增强插件**：微珠 + 悬浮坞多任务、应用更新与软件源管理、桌面网格主题美化，三合一。

一个 dylib、一次签名。改宿主界面，**不改 IPA、不打包应用、不要求越狱**。

姊妹插件：[LC-iOSNative](https://github.com/boshao1996/LC-iOSNative) —— iOS原生桌面插件（原生桌面、进应用与关闭动画、软件源/模块/设置/商店），两处设置页均有其仓库入口互链。

许可：[AGPL-3.0](LICENSE) · 当前正式版 **v3.6**（Latest），只发正式版 · 产物 `LC-SanHeYi_v<版本>.dylib`，由 GitHub Actions 自动构建（见 Actions 页 artifact）。

---

## 功能总览

### 一、主题美化（来自 LCAnimeTheme，作者 123huaiyy）

- **九种布局**：原版列表、iOS 桌面网格（默认）、二次元游戏卡片、横向游戏封面、大型海报、极简图标、横幅磁贴、聚合文件夹、精选混合桌面；列数/图标/间距/圆角/边框/发光可调，长按拖动排序
- **九套主题**：默认日间乐奈·抹茶、夜间星海，自动日夜默认开（06:00–18:00 日间 / 18:00–06:00 夜间）
- **自定义**：背景图导入裁剪、主色/文字/边框三色、字体、玻璃效果、智能取色、预设图案；低功耗停 GIF 只取首帧
- **分类**：默认「全部 → ★置顶 → 大型游戏 → 模拟器 → 工具 → +分类」，可加自定义分类，置顶永远最前
- **按钮与弹窗**：左下主题钮、右下布局钮、分类胶囊；全插件统一液态玻璃弹窗，按钮/弹窗样式各四选一
- 每应用独立名称/图标/封面/主题色/简介，不改原 IPA；底部状态小胶囊（存储 / 证书）默认开

### 二、微珠与多任务（来自 LCFloatingMenu，作者 dompling）

- **悬浮球**：可拖动贴边，大小 36 / 48 / 72（默认 72），红点闪烁、闲置淡化、摇一摇隐藏、横屏自动隐藏
- **手势**：单击开悬浮坞、双击新布局、三击 iPhone 布局、长按 iPad 布局（多任务关时双击/长按进设置），拖动移动
- **悬浮坞**：贴边竖排图标、房子回 APP 列表、红叉关当前任务、收藏置顶、隐藏连带锁定
- **多任务**默认开（切换器横滑、上拖关闭），应用栏默认开，左横屏自适应默认开
- **后台保活**默认开、60 分钟，省电保护默认开
- 微珠关掉后，在 LC 列表页**双指长按屏幕**进微珠设置页重新打开
- **GitHub 加速代理**：设置里可开关、测速选线，自更新/源下载/宠物下载失败自动换线
- **闪退日志**：闪退自动记录异常/信号、调用栈与崩前步骤，设置「日志」可查看、复制、分享、清空，闪退后下次打开弹窗提示
- **宠物形象**：微珠设置页进宠物商店，免费下载形象（Codex Pets / Clawd 官方）换悬浮球样子

### 三、源与更新（来自 LCAppUpdater，作者 RainHuih）

管理与更新**五页**：更新、已安装、软件源、插件、设置。

- **内置源**：默认添加 OneDuo 官方源、热门软件合集、AltGallery，只种一次，删后不加回
- **软件源**：JSON 源（AltStore / SideStore / 全能签自动识别）与 GitHub 仓库源，失败可重试；源页网格默认关
- **本地优先**：进源页先显本地快照、后台增量刷新，上万个源不卡顿
- **应用更新**：单个或全部更新自动逐个装完；可绑定更新源、跳过版本
- **自身更新**：自动检测默认开、只查正式版 Latest，支持立即更新/恢复上一版/跳过

### 四、应用管理与插件

- **长按管理**：启动、置顶、分类、隐藏（连带锁定）、卸载（保留 / 删除数据、删钥匙串）
- **插件中心**：导入 / 更新 dylib 与 deb，可从 GitHub 仓库导入并绑定更新源；共享插件同步
- **JIT**：快捷开关与多脚本（auto / Geode / maciOS 等），StikDebug 显示名称
- **旧插件冲突检测**：装有旧版同类插件时整体停用防闪退，提示先删旧 dylib

---

## 从旧插件迁移（重要）

同时装原版 LCAppUpdater / LCFloatingMenu / LCAnimeTheme 独立 dylib 与本版，会因**类名相同、Hook 相同**互相递归，LC 一启动就闪退。

保护：按文件名检测到原版三插件（及更旧 LCGridLayout / LCSwitcher / LCStrengthen）时，本版三模块全部停用并弹窗，「清理旧插件」按钮可直接删掉检测到的旧 dylib；删完到 Tweaks 点签名、完全退出重开。改过文件名的检测不到，须手动删除：LC → Tweaks → 删除旧条目 → 签名 → 完全退出 LC。

## 安装

要求：**LiveContainer 3.8.0+**、**iOS 16.0+**、arm64。

1. Actions 页下载 artifact，取出 `LC-SanHeYi_v<版本>.dylib`
2. 官方新版 LC：dylib 放 `Tweaks/UIAddOns`，进模块页 `UIAddOns` 文件夹点**签名按钮**重签，设置 → 插件管理打开本插件
3. 旧版 LC：LC → **Tweaks** → 全局根目录 → **Import Tweak** 导入，点签名按钮重签，**Settings** 连点版本号 5 次 → **Developer Settings** → 打开 **Load Tweaks to LiveContainer Itself**
4. **完全划掉退出 LC** 再打开

> 全局 Tweaks 只有 1 个条目时上游 `TweakLoader` 会跳过加载，目录里至少留两个条目。

---

## 构建

```bash
bash scripts/build.sh
# 产物 dist/LC-SanHeYi_v<版本>.dylib，完整日志 logs/build.log
```

需完整 Xcode 与 iPhoneOS SDK，编译、签名与 Mach-O 检查全过才出产物。CI 用 `.github/workflows/build.yml`（`macos-26-intel`）自动构建，推送 `main`（改动 `Sources/`、`scripts/`、`VERSION` 或工作流）产出 artifact，手动运行可同时发 Release。

源码结构：

```
Sources/LCAT*.m/.h        主题美化（LCAnimeTheme，123huaiyy）
Sources/FloatingMenu/     悬浮微珠（LCFloatingMenu，dompling）
Sources/LCOrbit/          LCOrbit 核心（dompling）
Sources/SDK/              LCOrbit 模块接口头文件
Sources/Updater/          更新与源管理（LCUpdater* / LCS*，36 个文件）
Sources/LCNoGridCompat.m  旧插件冲突检测与清理 / 版本号
scripts/build.sh          编译成一个 dylib
scripts/verify_macho.py   Mach-O 平台/架构/依赖/签名校验
VERSION                   版本号（决定产物文件名）
```

---

## 已知限制

- 依赖 LC 3.8.x 界面结构与 TweakLoader 行为，LC 大版本变动可能需跟进
- ad hoc 签名无效，必须在 LC 内用当前证书重签

---

## 版本规则

- 版本号递增，只发正式版，当前正式版 **v3.6** 为 Latest；同版本号修复删旧附件同标签覆盖重发，说明在原有条目后补新增项
- Release 标题、附件包名、插件内部版本号三者对上
- 替换发布不升版：删旧 Release 与同名标签后同标签重发，刷新发布时间

---

## 许可与来源

三项目合并衍生，整体按 **AGPL-3.0** 分发，作者署名保留：

- **LCFloatingMenu** — 悬浮微珠（dompling，[dompling/LC-SS-widget-export](https://github.com/dompling/LC-SS-widget-export)，1.0.52 选择性同步），AGPL-3.0
- **LCAppUpdater** — 更新与源管理（RainHuih，[RainHuih/LCAppUpdater](https://github.com/RainHuih/LCAppUpdater)，2.0.1 选择性同步），MIT
- **LCAnimeTheme** — 主题美化（123huaiyy，[123huaiyy/LCAnimeTheme](https://github.com/123huaiyy/LCAnimeTheme)，1.4.4），MIT（见 `LICENSE-LCAnimeTheme`）

完整署名与改动记录见 [NOTICE.md](NOTICE.md)。`LICENSE` 为 AGPL-3.0 原文，未做修改。

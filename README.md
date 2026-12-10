# LCStrengthen-NoGrid（无网格版）

**给 LiveContainer 3.8.0+ 的宿主增强插件**：把多任务侧边栏换成一个可拖动的贴边微珠 + 切换抽屉，并带应用更新与软件源管理。

基于 [wdlaoshu/LCStrengthen](https://github.com/wdlaoshu/LCStrengthen) v1.8.5 修改，**已去掉图标网格 LCGridLayout**，只保留多任务切换器与更新模块。「我的应用」页保持 LiveContainer 原生列表。

一个 dylib、一次签名。改的是宿主自己的界面，**不改 IPA、不打包应用、不要求越狱**。

许可：[AGPL-3.0](LICENSE) · 当前版本 **1.8.5** · 产物 `LCStrengthen-NoGrid_v<版本>.dylib`，由 GitHub Actions 自动构建（见 Actions 页 artifact）。

---

## 功能总览

### 一、侧边栏切换器（多任务模式）

**贴边微珠**
- 贴边光条闲置自动半隐，进入应用约 0.2 秒出现；**大小 70%–160% 可调**（设置 → 液态边框大小），单开与多任务实时共用
- 向屏幕内侧轻滑或轻点微珠 → 呼出抽屉；普通滑动不会误拖微珠
- 按住 0.5 秒后拖动 → 震动解锁位移，可上下调高度、拖到左右边缘自动吸附并记住
- 5 种样式（极简光条 / 无框毛玻璃 / 青紫霓虹 / 黑曜圆珠 / 极光液态），可调折叠透明度

**切换抽屉**
- 紧凑图标排布，居中不占满屏，超出部分滚动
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

### 三、更新说明

本版**不走原版 LCStrengthen 更新通道**，避免更新把已去掉的功能装回来；检查更新时只会提示手动更新。到本仓库 Actions 页下载新 artifact，或手动触发工作流生成 Release。

---

## 从旧插件迁移（重要）

不要与原版 LCStrengthen / LCGridLayout / LCSwitcher 同时安装：类名相同、Hook 相同，会互相递归，表现为 LiveContainer 一启动就闪退。

本版保留冲突保护：检测到旧插件时停用全部功能并弹窗提示。手动处理：LC → Tweaks → 删除旧 dylib 条目 → 签名 → 完全退出 LC，再装本版。

## 安装

要求：**LiveContainer 3.8.0+**、**iOS 16.0+**、arm64。

1. Actions 页下载 artifact，取出 `LCStrengthen-NoGrid_v<版本>.dylib`
2. LC → **Tweaks** → 全局根目录 → **Import Tweak** 导入
3. 点 Tweaks 页的**签名按钮**，用当前证书重签
4. **Settings** 拉到最底部连点版本号 5 次 → **Developer Settings** → 打开 **Load Tweaks to LiveContainer Itself**（把插件加载到 LiveContainer 本身）
5. **完全划掉退出 LC** 再打开

> 全局 Tweaks 只有 1 个条目时上游 `TweakLoader` 会跳过加载，目录里至少留两个条目。

---

## 构建

推送到 `main` 或手动运行 `.github/workflows/build.yml`（GitHub Actions，`macos-26-intel`）即自动构建，产物在运行页 artifact 下载；手动运行可选择同时创建 Release。

本地构建（需完整 Xcode 及其 iPhoneOS SDK）：

```bash
bash scripts/build.sh
# 产物 dist/LCStrengthen-NoGrid_v<版本>.dylib，完整日志 logs/build.log
```

源码结构：

```
Sources/LCSwitcherKit.m      切换器模块（LC*）
Sources/LCSwitcherKit.tail.m  切换器设置与入口
Sources/LCNoGridCompat.m     冲突检测 / 版本号 / 手动更新提示
Sources/Updater/*.m          更新模块（LCUpdater* / LCS*）
Sources/LCSwitcher.h         切换器对外声明
scripts/build.sh             编译成一个 dylib
scripts/verify_macho.py      Mach-O 平台/架构/依赖/签名校验
VERSION                      版本号（决定产物文件名）
```

---

## 已知限制

- 依赖 LC 3.8.x 的界面结构与 TweakLoader 行为，LC 大版本变动可能需要跟进
- 宿主多任务模式下不接管旋转与窗口缩放（由 LC 自己管理）
- ad hoc 签名无效，必须在 LC 内用当前证书重签

## 许可与来源

本仓库是 [wdlaoshu/LCStrengthen](https://github.com/wdlaoshu/LCStrengthen) 的修改版，按 **AGPL-3.0** 分发。切换器模块来自 LCSwitcher（作者 Oily / Gnoix，MIT），更新模块来自 LCAppUpdater（MIT）；原作者署名保留，完整署名与改动记录见 [NOTICE.md](NOTICE.md)。`LICENSE` 为 AGPL-3.0 原文，未做修改。

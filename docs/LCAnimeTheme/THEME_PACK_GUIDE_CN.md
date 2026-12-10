# `.lctheme` 主题包制作与安全规范教程

`.lctheme` 是标准的 ZIP 压缩文件（重命名扩展名为 `.lctheme`），用于在用户之间安全地打包、分享和一键导入完整二次元主题。

---

## 一、推荐目录结构

```text
MyCustomTheme/
├── manifest.json          # 必填：主题配置清单（UTF-8 JSON）
├── preview.png            # 可选：主题包预览图（建议 960x600）
├── portrait_bg.jpg        # 可选：竖屏壁纸（支持 png/jpg/jpeg/heic/gif/mp4/mov）
├── landscape_bg.jpg       # 可选：横屏独立壁纸
├── font.ttf               # 可选：自定义全局字体（.ttf 或 .otf）
├── mascot.png             # 可选：透明背景看板娘立绘
├── voices/                # 可选：角色点击语音（mp3/aac/wav/m4a）
│   └── greeting_1.m4a
├── bgm/                   # 可选：主界面背景音乐（mp3/aac/wav/m4a）
│   └── main_theme.mp3
└── decor/                 # 可选：装饰小图标素材
    └── badge.png
```

---

## 二、`manifest.json` 字段说明

```json
{
  "formatVersion": 1,
  "id": "kaname-rana-matcha",
  "name": "乐奈 · 抹茶野猫 (Kaname Rāna)",
  "author": "YourName",
  "version": "1.0.0",
  "description": "薄荷抹茶与琥珀/宝石蓝异色瞳液态玻璃主题",
  "themePresetId": "rana_matcha",
  "layoutMode": 2,
  "colors": {
    "primary": "#47C778",
    "text": "#17332A",
    "cardBorder": "#B8F5D4"
  },
  "background": {
    "portrait": "portrait_bg.jpg",
    "landscape": "landscape_bg.jpg",
    "blur": 0.08,
    "brightness": 0.0,
    "opacity": 0.96,
    "scale": 1.0,
    "offsetX": 0.0,
    "offsetY": 0.0,
    "parallax": true
  },
  "particles": {
    "enabled": true,
    "type": "rana_matcha",
    "density": 24,
    "speed": 0.85
  },
  "glass": {
    "enabled": true,
    "preferNativeLiquidGlass": true,
    "intensity": 0.78,
    "cardOpacity": 0.72
  },
  "font": "font.ttf",
  "mascot": {
    "enabled": true,
    "image": "mascot.png",
    "x": 0.82,
    "y": 0.76,
    "scale": 0.92,
    "opacity": 0.95,
    "aboveApps": false,
    "breathing": true,
    "dialogues": [
      "抹茶芭菲……还有吗？",
      "今天想打开哪款游戏？"
    ],
    "timeGreetings": {
      "dawn": "早安～",
      "morning": "上午好！",
      "afternoon": "午后适合喝抹茶！",
      "evening": "傍晚好，准备开局吗？",
      "night": "夜深了，注意休息哦～"
    }
  },
  "voices": ["voices/greeting_1.m4a"],
  "bgm": ["bgm/main_theme.mp3"],
  "decor": {
    "paw": "decor/rana_paw.png"
  },
  "preview": "preview.png"
}
```

### 可用内置预设 ID (`themePresetId`)
`rana_matcha`（乐奈·抹茶）、`sakura_dream`（樱梦）、`star_sea`（星海）、`moon_glow`（月辉）、`ice_crystal`（冰璃）、`crimson_night`（绯夜）、`emerald_forest`（翡翠）、`morning_dawn`（晨曦）、`phantom_butterfly`（幻蝶）。

### 可用粒子类型 (`particles.type`)
`none`、`rana_matcha`、`sakura`、`starlight`、`moon_mist`、`snowflake`、`spider_lily`、`emerald_firefly`、`dawn_motes`、`butterfly`。

### 布局编号 (`layoutMode`)
`1` = iOS 桌面网格、`2` = 二次元游戏卡片、`3` = 横向游戏封面、`4` = 大型海报展示、`5` = 极简图标模式。

---

## 三、如何打包 `.lctheme`

1. **手机端直接导出（最简单）**：在 LiveContainer 内配置好壁纸、配色、字体、看板娘与音乐后，进入 **「主题美化 → 导出当前配置为 .lctheme 主题包」** 即可一键生成并分享。
2. **电脑端手动打包**：
   ```bash
   python3 scripts/pack_default_theme.py ./MyCustomTheme ./MyCustomTheme.lctheme
   ```
   或直接选中文件夹内的**全部文件**（注意 `manifest.json` 必须位于压缩包根目录）压缩为 ZIP 后改名为 `.lctheme`。

---

## 四、导入安全校验规则（零代码执行保证）

`LCATZipArchive` 在解压任何 `.lctheme` 前都会执行严格校验：
- **格式与完整性**：校验 ZIP EOCD、中央目录与每个条目的 CRC32。
- **防路径穿越**：拒绝 `..`、绝对路径 `/`、反斜杠 `\`、控制字符及 UNIX 符号链接。
- **扩展名白名单**：仅允许 `.json`、`.png`、`.jpg`、`.jpeg`、`.heic`、`.gif`、`.mp4`、`.mov`、`.ttf`、`.otf`、`.mp3`、`.aac`、`.wav`、`.m4a`。任何 `.dylib`、`.sh`、`.js`、`.html`、`.plist` 或可执行文件都会被直接拦截拒绝。
- **防 ZIP 炸弹**：单包最多 200 个文件、单文件解压上限 50 MB、总解压上限 150 MB。

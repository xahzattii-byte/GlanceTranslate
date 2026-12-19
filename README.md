<div align="center">

# 划译 · GlanceTranslate

**在 macOS 任意位置划词即译。** 选中文字 → 弹出液态玻璃小工具条 → 查词 / 整句翻译 / 发音 / 复制。

`macOS 26+` · `Swift + AppKit` · `本地词库优先，联网只在你要的那一瞬间`

[效果预览](#效果预览) · [能做什么](#能做什么) · [隐私](#隐私) · [安装](#安装) · [从源码构建](#从源码构建) · [工作原理](#工作原理) · [许可](#许可)

</div>

---

## 效果预览

<div align="center">
  <img src="docs/screenshot-actionbar.png" width="700" alt="划词后弹出的三键工具条">
  <p><sub>划词后弹出迷你工具条：翻译 / 发音 / 复制。闲置 0.5 秒自动消失，鼠标悬停时保留，移开后 0.3 秒收走。</sub></p>
</div>

<div align="center">
  <img src="docs/screenshot-word.png" width="700" alt="单词卡片">
  <p><sub>单词模式：英美音标、词性、中文释义、考试标签</sub></p>
</div>

<div align="center">
  <img src="docs/screenshot-examples.png" width="700" alt="单词例句">
  <p><sub>释义下方是 3 条双语例句，目标词加粗，下方小字浅色中文</sub></p>
</div>

<div align="center">
  <img src="docs/screenshot-sentence.png" width="700" alt="整句翻译">
  <p><sub>整句模式：原文 + 译文，通常 50–150 毫秒出结果</sub></p>
</div>

<div align="center">
  <img src="docs/screenshot-online-fallback.png" width="700" alt="在线词库兜底">
  <p><sub>本地没收录的词会自动走在线词库，不用点「重新翻译」</sub></p>
</div>

## 能做什么

- **全局划词取词**：Word、PDF、浏览器、XMind、终端……任何能选中文字的地方都算数。取词优先走 macOS 辅助功能接口，读不到时自动退回「模拟 Cmd+C 读剪贴板并原样还原」。
- **单词模式**：英美音标、词性、中文释义、考试标签、真人发音音频；释义下方附 **3 条双语例句**，目标单词加粗。
- **整句模式**：原文 + 译文，支持中英互译；**优先用 macOS 系统自带的离线翻译**，装了语言包后断网也能翻（菜单栏可一键下载，中英约 465 MB），在线服务只作兜底。
- **一键发音**：不弹窗，直接用离线系统语音朗读选中内容，中英文自动切换音色。
- **不挡点击**：浮窗的鼠标命中范围**只有可见的小窗本身**，屏幕其它区域的按钮照常可点；动画期间也按光标位置动态穿透，不会吞掉点击。
- **原生液态玻璃**：外围是系统 `NSGlassEffectView`（带边缘折射高光），信息区是可调透明度的磨砂卡片；玻璃通透度、内容区毛玻璃、弹出动画速度都能在菜单栏里调。
- **菜单栏常驻**：8 档玻璃通透度、8 档内容区毛玻璃、6 档弹出动画速度、离线翻译、离线语言包、兼容模式、在线增强、自动消失等开关都在菜单栏里。

## 隐私

- **不收集任何数据**：没有账号、没有遥测、没有崩溃上报、不保存划词历史。
- **本地词库优先**：随包 55,000 条常用词条，单词查询**默认全程离线**。
- **联网是显式的**：装了系统离线语言包后，整句翻译**全程本地完成、不联网**（菜单栏「离线翻译」可关）；只有离线不可用或你关掉它时，选中的文本才会发往在线翻译服务。点「发音」走的是离线系统语音。
- **不偷改剪贴板**：兼容模式读取剪贴板后会把原内容（含富文本多格式）完整还原。

## 安装

### 从源码运行

本项目只用 Command Line Tools 就能构建，不需要完整 Xcode：

```bash
git clone https://github.com/xahzattii-byte/GlanceTranslate.git
cd GlanceTranslate
./build.sh
open build/GlanceTranslate.app
```

`build.sh` 会自动下载 ECDICT（约 66 MB，仅首次）并生成随包词库，然后 ad-hoc 签名。

> 首次打开若被 Gatekeeper 拦截，右键 → 打开。

### 系统要求

- macOS 26 或更高（液态玻璃依赖 `NSGlassEffectView`）
- Apple Silicon（arm64）。Intel Mac 可改 `build.sh` 里的 `-target` 后重新编译。

### 授权辅助功能

App 是菜单栏常驻程序（`LSUIElement`），**首次划词需要辅助功能权限**：

**系统设置 → 隐私与安全性 → 辅助功能 → 添加「划译」并打开开关**。

授权后立即生效，无需重启。若某次划词没反应，先用菜单栏的「辅助功能：检查授权」确认状态。

## 从源码构建

```
GlanceTranslate/
├── Sources/
│   ├── main.swift             # App 入口、菜单栏、授权引导
│   ├── SelectionMonitor.swift # 全局取词（AX + Cmd+C 兜底）
│   ├── Windows.swift          # 悬浮窗、液态玻璃容器、弹出动画、自动消失
│   ├── Views.swift            # 工具条 / 16:9 结果窗口、单词与句子卡片
│   ├── Services.swift         # 本地词库、在线词典、并发竞速翻译、朗读
│   ├── Settings.swift         # 玻璃 / 卡片 / 动画档位
│   └── Diagnostics.swift      # 日志（~/Library/Logs/GlanceTranslate.log）
├── Resources/
│   ├── local_dict.json        # 离线词库（由 tools/fetch_dictionary.sh 生成）
│   └── LICENSE.ECDICT         # ECDICT 原始许可
├── tools/
│   ├── fetch_dictionary.sh    # 下载 ECDICT 并生成词库
│   ├── build_local_dict.py    # 词库抽取脚本
│   └── make_icon.swift        # 生成 App 图标
├── docs/                      # README 截图与详细设计文档
├── build.sh                   # 一键构建 + ad-hoc 签名
└── Info.plist
```

常用命令：

```bash
./build.sh                       # 构建并签名到 build/GlanceTranslate.app
bash tools/fetch_dictionary.sh   # 只重建离线词库
```

调试参数（构建后可直接运行）：

```bash
./build/GlanceTranslate.app/Contents/MacOS/GlanceTranslate --demo-bar      # 只弹工具条
./build/GlanceTranslate.app/Contents/MacOS/GlanceTranslate --demo-sentence  # 整句示例
./build/GlanceTranslate.app/Contents/MacOS/GlanceTranslate --word armature  # 查任意词
```

更多设计细节见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

### 签名说明

`build.sh` 用 ad-hoc 签名，并把 designated requirement 固定为 bundle id
（`=designated => identifier "com.workbuddy.glancetranslate"`），这样重新编译后
辅助功能授权不会失效。未做 Apple 开发者签名与公证，公开分发前请自行配置。

## 工作原理

### 取词

1. **AX 优先**：读取焦点元素的 `AXSelectedText` / `AXSelectedTextMarkerRange` / `AXStringForRange`（含 Word / WebKit 的 text marker range）。
2. **兼容兜底**：AX 读不到时，向前台应用发一次 `Cmd + C`，读取剪贴板中的选中文本，**随后把剪贴板原内容恢复**，再弹出工具条。

只有「拖动选择」或「双击选词」才触发，普通单击不会发送复制指令。

### 翻译为什么快

整句翻译**优先在本地完成**：macOS 自带的系统翻译框架（`Translation`）在语言包安装后完全离线运行，实测首次约 0.7–0.8 秒、之后约 0.1–0.2 秒，不依赖任何网络。语言包未安装或本地模型没给出结果时，自动退回在线服务。

在线服务不按顺序排队，而是**并发竞速**：先发最快的服务，若 350 毫秒内没返回就并行拉起下一个，谁先返回可用译文就用谁；某个服务快速失败时立刻换下一个，失败的服务会被暂时拉黑（限流 25 秒、不可达 3 分钟），不再浪费请求去撞墙。相同句子再次翻译直接命中内存缓存。

菜单栏「离线语言包」可一键下载系统语言包（中英约 465 MB，系统级资产、不占软件体积）；「离线翻译（系统）」开关可以关掉本地优先。在线兜底实测：Google 网页端点约 0.4–0.6 秒，MyMemory 约 1.3–1.9 秒。

### 单词查询

本地 ECDICT 词库命中就立即离线显示；本地没收录的词会**自动**用在线词典补全中文释义（复用同一次音标请求，不额外联网、不用点「重新翻译」）。

## 已知限制

- **离线整句翻译需要先下载系统语言包**（菜单栏「离线语言包」，中英约 465 MB）。下载前或关掉离线翻译时，整句翻译仍依赖在线服务；单词模式不受影响。
- **辅助功能权限是硬要求**。受保护内容（DRM、密码框、部分沙盒网页）既取不到文本也无法复制。
- **公开分发需自行签名**：仓库里的构建脚本只做 ad-hoc 签名，未公证。
- 二进制目标为 `arm64-apple-macosx26.0`，Intel Mac 需改 target 重新编译。
- 开机自启、历史记录、应用黑白名单暂未实现。

## 致谢与许可

- 离线词库来自开源项目 [ECDICT](https://github.com/skywind3000/ECDICT)（MIT），由 `tools/build_local_dict.py` 从 77 万词表中抽取常用 / 考试词汇与词形还原映射。
- 整句翻译优先使用 macOS 系统 `Translation` 框架（离线）；在线兜底使用 Google 翻译、有道翻译与 MyMemory 公开接口。单词音标 / 例句使用有道词典开放接口。
- 朗读使用 `AVSpeechSynthesizer`（系统内置，离线）。

本项目以 **MIT** 协议开源，见 [LICENSE](LICENSE)。

如果这个工具对你有用，欢迎点个 ⭐️ 或提 Issue。

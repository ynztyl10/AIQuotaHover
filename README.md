# AIQuotaHover — 纯原生单进程 macOS 悬停 AI 额度小组件栏

<p>
  <a href="https://github.com/ynztyl10/AIQuotaHover/releases/tag/v1.1.0"><img src="https://img.shields.io/badge/Release-v1.1.0-2563EB?style=flat-square" alt="Release v1.1.0"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square&logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.10+">
  <img src="https://img.shields.io/badge/Dependencies-Zero-0EA5E9?style=flat-square" alt="Zero Dependencies">
  <img src="https://img.shields.io/badge/License-MIT-10B981?style=flat-square" alt="MIT License">
</p>

**AIQuotaHover** 是使用 Swift / SwiftUI 构建的 macOS 菜单栏工具。鼠标悬停在图标上即可查看各服务的剩余额度与刷新倒计时，移开后面板自动收起。应用本身没有第三方 Swift 包依赖。部分服务接入会使用本机已安装的官方 CLI。

---

## 界面完整截图

| 1. 悬停即显 · Bento 实时额度看板 | 2. `✦ 一键添加` · 自动识别本机已装客户端 |
| :---: | :---: |
| <img src="docs/screenshots/01-hover-dashboard.png" width="440" alt="悬停即显 Bento 实时额度看板"> | <img src="docs/screenshots/02-one-click-store.png" width="440" alt="傻瓜式一键添加主流 Agent"> |
| **3. 独立设置 · 账号配置从卡片进入（示例数据）** | **4. 自由拖拽排序 · 拖至顶栏一键移除卡片** |
| <img src="docs/screenshots/06-independent-settings.png" width="440" alt="独立设置页，仅包含刷新周期、状态栏和开机启动选项"> | <img src="docs/screenshots/04-drag-remove.png" width="440" alt="卡片直接拖拽排序与一键移除"> |

---

## 核心特性

- **原生菜单栏应用**：服务按需添加。Gemini 从本机客户端同步，应用无需启动本地网络服务。
- **零点击悬停即显（Hover to Peek）**：鼠标停驻在状态栏图标 `260ms` 展开（防止划过菜单栏点击邻近图标时误弹），移出自动穿透收起；动态感知刘海屏/外接显示器菜单栏高度与右上角通知横幅（如钉钉消息横幅）自动让位；支持按住 `⌘ Command` 自由拖拽调整菜单栏位置。
- **全输入法零干扰守护（Generic IME Protection）**：
  - 自定义 `SilentHostingView` + `.nonactivatingPanel`，普通查看与按钮操作不主动申请键盘焦点；
  - 结束 Key 编辑、点击其他应用或隐藏浮窗时，通过 AppKit 窗口流程释放输入焦点；授权结束后不再自动切换系统输入法。
- **傻瓜式一键添加 + 自由拖拽排序/移除**：
  - 面板右上角点 **`+ 添加`**，自动扫描并置顶**「本机已装 / 桌面端已装」**的服务；
  - **卡片直接管理**：在主看板移除、拖拽排序，右键「账号与配置」换号或编辑 Key。独立「设置」仅保留全局选项，不再有「已添加／已启用」管理页。重新添加先复用已有登录或配置并显示 loading；确认缺失或过期才提示登录，网络失败只提示重试。各卡片查询完成后立即显示结果；
  - 主面板支持**直接按住卡片拖拽互换位置**，拖至面板顶部垃圾桶区（或点击卡片右上角 `×`）即可一键移出看板（保留已存凭证，随时可一键加回）。
- **网络与代理 100% 通用**：零硬编码代理端口，完全复用 macOS 原生 `URLSession` 系统网络栈，自动兼容直连、系统代理、PAC 脚本及 TUN 模式，并支持系统休眠唤醒后自动恢复刷新。

---

## 支持矩阵与能力边界说明

| 服务名称 | 额度类型 | 一键接入方式 | 展示内容 |
| :--- | :--- | :--- | :--- |
| **Cursor** | 订阅月度配额 (`月`) | 自动识别 `Cursor.app`，面板一键登录 `cursor.com`（支持 Cookie 自动轮换） | Pro / Team 月度快速额度剩余 `%` + 重置倒计时 |
| **Claude / Claude Code** | 周期配额 (`5h` / `周`) | 复用官方 Claude Code 登录；未登录时通过默认浏览器完成官方登录 | 最紧缺窗口剩余 `%` + 重置倒计时 |
| **ChatGPT / Codex** | 周期配额 (`5h` / `周`) | 只读无副作用读取 `~/.codex/auth.json` 或面板一键网页登录 | 最紧缺窗口剩余 `%` + 重置倒计时 |
| **WorkBuddy / CodeBuddy** | 订阅 / 资源包积分 | 自动识别 `WorkBuddy.app` / `~/.workbuddy`，面板同域隔离扫码登录 | 剩余积分 `%`、剩余点数 + 周期过期倒计时 |
| **Qoder** | 订阅 / 资源包积分 | 自动检测本机 `Qoder.app` / `Qoder IDE.app`，首次点「一键授权」钥匙串 | 剩余积分 `%`、剩余点数 + 重置倒计时 |
| **千问 Work** | 个人 / 企业积分 | 自动检测本机 `QwenWorkCN.app`，首次点「一键授权」钥匙串 | 剩余积分 `%`、剩余点数 + 重置倒计时 |
| **DSH 桌面端 / DeepSeek** | 账户充值+赠金余额 | 原生支持 `DeepSeek Harness.app` (`com.deepseek.dsh`) / `~/.dsh` 或网页一键登录 / API Key | 实时人民币 `¥` / 美元 `$` 账户总余额 |
| **GitHub Copilot** | 月度高级请求 (`月`) | 自动读取本机 IDE `github-copilot` 配置或一键调用 `gh` CLI 授权 | 每月高级请求剩余 `%`、剩余次数 + 重置倒计时 |
| **Gemini** | 对话配额 | 在 Gemini Mac 客户端打开用量限额页，点击卡片同步 | 五小时及每周窗口的剩余比例和重置时间 |
| **Google Antigravity** | 模型组配额 | 自动识别桌面端、IDE 或 `agy`，在目录中添加。查询需本机已登录的官方 CLI 1.1.11+ | 最低剩余比例、对应模型组和窗口。悬停在组名上可查看各组窗口 |
| **豆包 / 火山方舟套餐** | 周期配额 (`5h` / `周` / `月`) | 原生 `HMAC-SHA256` 签名直连方舟 `GetSeatInfoUsage`（填入 `AK:SK`） | 字节 Agent / Coding Plan 最紧约束窗口 `%` + 倒计时 |
| **智谱 GLM (Coding Plan)** | 周期配额 (`5h` / `周`) | 一键添加后粘贴 BigModel Key（内置直达领 Key 链接） | 实时 5h 与周窗口剩余 `%` + 重置倒计时 |
| **MiniMax (Coding Plan)** | 周期配额 (`5h` / `周`) | 一键添加后粘贴 M-Plan Key（兼容国内外双域名） | 实时 5h 与周窗口剩余 `%` + 重置倒计时 |
| **Kimi / Kimi Code** | 智能双模 (`周/5h` 或 `¥`) | 一键添加后粘贴 Key，自动识别 Kimi Code 套餐余量或 Moonshot 余额 | 编程套餐剩余 `%` 或实时 `¥` 余额 |

> **其他主流客户端边界说明**：字节 C 端 **豆包工作桌面端**（`doubao.com/work`）与 **Trae** 在网关层强制校验动态风控签名（`a_bogus` + TTNet 指纹），未开放个人积分接口（字节系编码/Agent 套餐请使用上方官方 **豆包 / 火山方舟套餐** 席位接口）；**Windsurf**（私有 gRPC 会话）与 **阿里云百炼 Coding Plan**（暂无公开余量 GET 接口）同样不在一键列表中提供伪支持。
>
> Gemini 卡片显示当前 Gemini 客户端的对话额度。Antigravity 卡片刷新时短暂运行 `agy -p /usage --output-format json`，展示当前 CLI 账号的模型额度。[Google 官方 CLI 指南](https://antigravity.google/docs/cli/tutorial)

### 同步 Gemini 对话额度

打开 Gemini Mac 客户端的「设置 → 用量限额」，在菜单栏的 Gemini 卡片点「从 Gemini 同步」。首次使用时，在 macOS「隐私与安全性 → 辅助功能」允许 AIQuotaHover 读取界面。卡片保存读到的剩余比例、重置提示和同步时间，下一次手动同步时更新。「网页」会在系统当前默认浏览器打开 Google 官方用量页。

---

## 安装与构建

### 方式一：下载 Release 直接运行
1. 从 [GitHub Releases (v1.1.0)](https://github.com/ynztyl10/AIQuotaHover/releases/tag/v1.1.0) 下载最新 `AIQuotaHover-v1.1.0-macOS.zip` 解压，将 `AIQuotaHover.app` 拖入 `/Applications`（或 `~/Applications`）。
2. 首次打开未公证开源应用若遇 macOS Gatekeeper 提示，可执行一次：
   ```bash
   xattr -cr /Applications/AIQuotaHover.app
   open -a /Applications/AIQuotaHover.app
   ```

### 方式二：源码一键编译安装
> 环境要求：macOS 14.0+，Xcode / Command Line Tools（Swift 5.10+）

```bash
git clone https://github.com/ynztyl10/AIQuotaHover.git
cd AIQuotaHover
make setup-signing # 首次创建固定的本地签名身份，以后继续复用
make install
```

### 打包 Release 分发包
```bash
CODE_SIGN_IDENTITY="Developer ID Application: 你的签名身份" make package VERSION=1.1.0
# 产物输出至 dist/AIQuotaHover-v1.1.0-macOS.zip
```

---

## 隐私与安全设计

本地编译安装会对完整 `.app` 签名。`make setup-signing` 首次创建本地开发证书并将私钥导入用户钥匙串，不添加系统信任根、不修改其他应用的授权。首次签名可能需要允许 `codesign` 使用该私钥。证书指纹保存在 `~/Library/Application Support/AIQuotaHover/Signing/identity.sha1`，后续安装和打包默认复用；身份不可用时停止安装，不自动换证书或降级为临时签名。

从旧临时签名迁移到固定证书时，macOS 可能要求重新确认一次辅助功能或钥匙串授权。后续保持相同证书和 Bundle ID，避免构建变化造成的身份失配。Gemini 同步会等待辅助功能授权生效，并在用量限额页就绪后继续读取。Qoder / 千问 Work 显示“等待授权”和“读取额度”两个阶段，授权成功只刷新对应卡片；取消不会请求额度，后台以禁止弹窗的方式检测权限恢复。

本地开发证书用于本机持续构建，不能作为公开分发的信任身份；公开发布使用下面的 Developer ID + 公证流水线。设置 `CODE_SIGN_IDENTITY="证书名称或 SHA-1"` 可以显式覆盖本地身份，后续版本保持同一身份。不要删除或重新生成本地签名私钥，否则需要重新授权。

- **纯本地直连**：所有请求均由你的 Mac 直接发往对应 AI 官方接口，无任何第三方中转服务器或遥测上报。
- **同域严格隔离与静默存储**：Web 登录按域名边界隔离 Cookie/Token 重放，「切换账号」完整清理 `WKWebsiteDataStore`；本地密钥与冷启动快照均以 `0600` 权限保存在 `~/.config/ai-quota-hover/`；对 `~/.codex/auth.json` 等外部 CLI 凭证保持纯只读无副作用访问。
- **免完全磁盘访问权限**：不扫描、不读取任何外部浏览器（Safari / Chrome / Edge）的本地隐私数据库。

---

## 目录结构

```text
├── Package.swift                            # 应用无外部运行时依赖；测试使用 ViewInspector
├── Sources/
│   ├── AIQuotaHover/                        # 悬浮状态栏主应用
│   │   ├── HoverApp.swift                   # 悬停状态机、SilentHostingView 与动态屏幕几何避让
│   │   ├── ProviderCatalog.swift            # 服务注册表、协议常量与环境探测
│   │   ├── QuotaPanelView.swift             # Bento 小组件网格、加载/异常恢复态与拖拽移除交互
│   │   ├── SettingsView.swift               # 添加目录、独立设置与单卡片账号配置
│   │   ├── WebLoginController.swift         # 会话强隔离的瞬态原生登录窗（空闲 0MB WebView 驻留）
│   │   ├── DesktopConnectionController.swift# 桌面客户端授权生命周期与静默连接恢复
│   │   ├── ClaudeCLI.swift                  # 官方 Claude Code CLI 登录与交互式 /usage 额度提取
│   │   ├── AntigravityQuota.swift           # Google Antigravity (agy) 模型组配额读取
│   │   ├── GeminiDesktopQuota.swift         # Gemini Mac 客户端用量限额解析
│   │   ├── GeminiSyncController.swift       # Gemini 辅助功能同步控制器
│   │   ├── Models.swift                     # 通用 Carbon IME 守卫、数据驱动并发刷新与本地快照缓存
│   │   └── PublicBalanceProviders.swift     # 原生 async/await 请求引擎、多窗口最紧约束与 Cookie 轮换
│   └── CodexBarLocalBridge/                 # 进程内 QuotaAdapters 静态库（Qoder / 千问Work / DSH）
├── Tests/                                   # 单元、UI 交互与发布门禁测试套件（覆盖率 ≥95%）
├── docs/screenshots/                        # README 高清界面完整截图
├── setup-local-signing.sh / sign-app.sh     # 本地固定开发签名与正式发布签名校验
├── package-app.sh / notarize-release.sh     # 应用包组装、Apple 公证与归档校验
├── install.sh                               # 源码一键编译安装脚本
├── Makefile                                 # 构建、测试与 Release 打包指令
└── .github/workflows/                       # CI 覆盖率门禁与 GitHub Release 自动流水线
```

---

### 测试与全项目覆盖率

使用支持 Swift Testing 的 Swift 6 工具链运行 `make test`。此命令执行 Swift 单元测试、UI 状态与交互测试，以及隔离 Apple 凭据的发布脚本测试，输出 `coverage-report/summary.json`。

验收范围是 `Sources/` 下所有 Swift 文件，包括 SwiftUI、AppKit、历史适配器和登录流程。按 LLVM 实测的可执行行汇总，精确值必须达到 95%；不会把第三方依赖或测试代码计入分母，缺少任何源文件的覆盖数据也会失败。PR 和发布流水线使用相同门禁。

测试通过临时目录、独立 UserDefaults、模拟 HTTP、虚拟客户端和可注入的系统接口隔离账号数据，不要求真实登录、辅助功能授权或 Apple 发布凭据。签名与公证测试验证失败阻断和归档流程，不能替代使用正式 Apple 凭据进行的发行验收。

若本机 Command Line Tools 的默认 SDK 与编译器不匹配，可显式设置 `SWIFT_TEST_SDK`；需要指定测试框架路径时设置 `SWIFT_TEST_FRAMEWORKS`。例如：

```bash
SWIFT_TEST_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
SWIFT_TEST_FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
make test
```


### Claude Code 连接

先安装官方 [Claude Code](https://code.claude.com/docs/en/setup)，在卡片点「连接 Claude Code」。已有 CLI 订阅账号登录时直接复用；未登录时执行官方 `claude auth login --claudeai`，由 macOS 默认浏览器完成登录，不需要浏览器扩展，也不复制 OAuth Token 或浏览器 Cookie。仅登录 Claude 桌面 App 不等同于已登录 Claude Code。

账号必须具备 Claude Code 使用资格，具体套餐以官方授权页为准；免费网页版账号不能通过此通道读取对话额度。若授权页要求升级，取消连接即可，无需重复登录，也不要用 API Key 代替订阅额度。应用使用 CLI 交给浏览器的原始自动回调地址，不改写授权参数、不打开终端打印的手动验证码备用链接。该地址只在私有临时目录中短暂传递，结束或取消后清理。

界面依次显示「检查登录…」「等待登录…」「读取额度…」；等待登录时可点卡片上的取消按钮，或在该卡片的「账号与配置」中点「取消」。后台只刷新主动连接成功过的 CLI，登录过期后等待用户再次连接。API Key / Console 登录不能代表订阅额度，会提示改用订阅账号。首次使用 CLI 的引导若尚未完成，请先在终端运行一次 `claude`，再连接。

额度来自官方 CLI 的交互式 `/usage`，在专用空目录中运行，关闭工具、Hooks 和 MCP。仅两项主要窗口都完整时更新数据；失败保留旧额度并标为过期，初次连接失败不显示百分比。重置时间保留 CLI 原文，可悬停查看；不把含糊的相对时间换算成不准确的倒计时。CLI 界面可能随版本变动，解析失败会明确提示重试，不伪造额度。

### 正式发布：Developer ID 签名与 Apple 公证

维护者需要 Apple Developer Program 的 **Developer ID Application** 证书（包含私钥的 `.p12`）和可用于公证的 App Store Connect 团队 API Key。配置仓库 Settings → Secrets and variables → Actions：

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Secret | `APPLE_CERTIFICATE_P12_BASE64` | 含私钥的 Developer ID Application P12 的 Base64 |
| Secret | `APPLE_CERTIFICATE_PASSWORD` | P12 导出密码 |
| Variable | `APPLE_TEAM_ID` | 固定的开发者 Team ID |
| Secret | `NOTARY_KEY_P8` | App Store Connect API 私钥 P8 的完整文本 |
| Secret | `NOTARY_KEY_ID` | API Key ID |
| Secret | `NOTARY_ISSUER_ID` | API Issuer ID |

私钥和密码只放 GitHub Secrets，不提交仓库；本地自签名证书不上传。流水线仅允许 GitHub 托管的临时 runner，使用临时钥匙串，退出时销毁导入的证书及密钥文件。

1. 先从 Actions 手动运行 **Sign, Notarize and Release macOS App**，填写如 `1.1.0` 的版本号。手动运行只生成供下载检查的产物，不发布 Release。
2. 流水线运行测试、构建 arm64/x86_64 通用二进制，校验两种架构，用 Developer ID 对完整 App 签名，开启 Hardened Runtime 和安全时间戳。
3. 使用 `notarytool` 提交并等待 Accepted，保存公证报告；随后 staple 票据、校验签名与 Gatekeeper，再重新打 ZIP。
4. 解压最终 ZIP，再次验证签名、票据与 Gatekeeper，生成 SHA-256。任何阶段失败都会阻止发布，不回退到本地证书或临时签名。
5. 确认手动产物后，推送对应 `v1.1.0` 标签，成功的流水线才上传 ZIP 和 SHA-256 到 GitHub Release。

保持 `com.local.ai-quota-hover` Bundle ID 和同一个开发者 Team，依赖 Apple 默认生成的 designated requirement 保持升级身份连续；不要为正式证书设置逐版本哈希绑定，也不要在更新脚本里重置 TCC 或重新签名下载的 App。公证票据用于验证发布者和 Gatekeeper，不替用户授予辅助功能或钥匙串权限。首次安装、从旧自签名版迁移到 Developer ID、授权撤销或系统策略变化仍可能需要确认，无法保证所有权限永不再弹窗。公开版用户正常覆盖到 `/Applications` 即可，不运行开发用的 `install.sh`。

相关脚本：`package-app.sh` 组装固定 Bundle ID；`sign-app.sh` 区分本地/正式身份；`ci-release.sh` 管理 CI 临时钥匙串和通用构建；`notarize-release.sh` 完成公证及最终归档校验。没有配置上述 Apple 凭据时，正式发布会明确失败，不会生成冒充已公证的发布版。

---

## License

MIT License. See [LICENSE](LICENSE).

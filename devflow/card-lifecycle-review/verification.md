# 全卡片 review 验证记录

日期：2026-11-29。范围：全部 14 个 provider，移除/重新添加/账号配置入口、登录复用、loading 与失败恢复。

## 结果

- Swift：146 项测试、28 个 suite 全通过；脚本：8 项测试全通过。
- 全项目 18 个 Swift 源文件（包含 UI）行覆盖率：9540/9965 = 95.7351%，门槛 95%。
- 本轮变更的可执行 Swift 行覆盖率：305/319 = 95.6113%，门槛 90%。基线为本轮开始时共享工作区快照，不混入另一 session 的历史未提交改动。
- Release 编译通过。保留既有 Swift 6 并发捕获迁移警告和 SwiftPM native build-system 弃用警告；本轮没有提升语言模式。
- 四轮独立 Codex review 的边界问题均已修复；最终结论见 codex-review.md。最后的顶部「同步中」显示修正另有先红后绿回归测试。
- 8 张原生 SwiftUI 明/暗渲染图已检查。测试与界面证据使用合成凭据，不代表所有真实账号服务都已逐一联网验收，详见 ui-verification.md。

## 修复与回归重点

1. 14 张卡片移除重加均保留主/次凭据，配置入口对应正确卡片；Claude 复用本地订阅，Copilot 优先已有 Token。
2. 读取与授权进度统一传递到卡片及账号配置；缺客户端不显示无效按钮，启动失败有明确原因与重试。
3. 移除重加、账号配置修改后拒绝旧请求和轮换 Cookie 回写；换号失败保留原有效登录，成功后才提交新凭据与额度。
4. 修改账号立即清掉旧账号额度和磁盘缓存，最后一项缓存也会清空；重启不会恢复旧账号余额。
5. 同账号网络失败保留缓存值，但显示本次失败原因；网页登录失败与关闭后保留有效重试入口，顶部不再误报同步中。

## 集成与安装

- 修改前后 SHA256 核对通过：共享工作区自隔离以来无并发改动；只回写 14 个本轮变化的源码/测试文件，原文件备份在 devflow/.artifacts/card-lifecycle-review/before-integration。
- 共享源码与已测试候选 manifest 完全一致；git diff --check 通过。未 commit/push。
- 已安装并启动 /Applications/AIQuotaHover.app，严格签名校验通过；沿用固定证书 3218D3AF07E291C3256E83B1A319B9C7401D1486，未重置 TCC/钥匙串或删除用户凭据。
- 启动后的磁盘快照更新，ChatGPT、Antigravity、DSH 三项记录为非 stale；未打印账号凭据或读取其他真实账号内容。

## 证据与复现

完整日志与 LCOV：devflow/.artifacts/card-lifecycle-review。全项目摘要及验证源码哈希：coverage-report/。

```sh
SWIFT_TEST_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
SWIFT_TEST_FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
bash Scripts/test-coverage.sh
```

设置 AIQUOTA_CARD_UI_DIR 为输出目录可同时生成原生 UI 截图；无此变量时只跳过可选截图测试，全部行为测试仍执行。

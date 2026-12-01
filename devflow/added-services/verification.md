# 验证记录 — 2026-11-29

验证快照：`/tmp/AIQuotaHover-added-services-check`。最终安装前已比较 `Sources/` 与工作区完全一致；18 个 Swift 源码的 SHA-256 记录位于 `devflow/.artifacts/added-services/source-manifest.json`。未 commit/push。

| 检查 | 结果 |
| --- | --- |
| TDD 首轮 | 4 个测试先出现真实断言失败（11 个问题），再实现后通过；日志 `tdd-red.log` |
| CR 回归 | `review-red.log`、`review2-red.log`、`review3-red.log` 分别记录迟到结果、占位卡、凭据落盘与后台重连的失败断言 |
| 最终 Swift 全测 | **114 项 / 23 个 suite 全通过**，含原生渲染测试；`tdd-green.log` |
| 全项目 Swift 行覆盖率 | **9431 / 9846 = 95.7851%**，包含全部 `Sources/**/*.swift`、历史功能、UI，无文件排除；原有 ≥95% 门禁通过 |
| 默认单元测试命令复验 | 不设置截图环境变量再次全测通过，全项目覆盖率仍为 **95.7851%**；`default-unit-tests.log` / `default-unit-coverage.json` |
| 四个变更生产文件的增量可执行行覆盖率 | **254 / 258 = 98.4496%**，DevFlow ≥90% 门禁通过；未覆盖 4 行已逐行列在 JSON 中 |
| Python 测试 | 8 项全部通过，含发布流程和覆盖率门禁；`python-tests.log` |
| 发布构建 | SDK 26.5，Swift Release 构建通过；`release-build.log` |
| Codex CR | 四轮；首轮与后续明确发现的问题均修复，最终两个未关闭项由独立审查确认关闭；最终加强断言的全量运行亦已通过 |
| 原生渲染 | 添加／管理两页，浅色／深色共 4 张 AppKit 截图人工检查，见 `ui-verification.md` |
| 本机安装 | `/Applications/AIQuotaHover.app`，固定证书签名、严格校验通过，LaunchAgent 已启动 |
| 真实菜单栏点击验收 | 等待用户确认；不计为已完成 |
| diff 格式 | `git diff --check` 通过 |

机器证据目录：`devflow/.artifacts/added-services/`（gitignore，避免提交日志与编译产物）。最终候选源文件一致性经 `diff -qr` 检查，`change.patch` 保存相对本轮基线的最终补丁。

测试命令（快照下）：

```sh
AIQUOTA_UI_EVIDENCE_DIR=/Users/yangling/workspace/AIQuotaHover/devflow/.artifacts/added-services/ui \
swift test --package-path /tmp/AIQuotaHover-added-services-check --build-system native --disable-xctest --enable-code-coverage \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  -Xswiftc -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -F/Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks
```

全项目门禁：`Scripts/coverage_report.py`，输入快照 `.build/arm64-apple-macosx/debug/codecov/AIQuotaHover.json`，`--root` 指向快照，无覆盖率排除项。

增量门禁：LLVM `llvm-cov export --format=lcov` 输出到 `coverage.lcov`，再执行：

```sh
python3 devflow/added-services/changed-coverage.py devflow/.artifacts/added-services/coverage.lcov \
  --source-root /tmp/AIQuotaHover-added-services-check \
  --baseline devflow/.artifacts/added-services/baseline \
  --output devflow/.artifacts/added-services/changed-coverage.json
```

安装签名标识仍为 `identifier "com.local.ai-quota-hover" and certificate root = H"3218d3af07e291c3256e83b1a319b9c7401d1486"`。没有更换证书、重置 TCC 或重新请求客户端凭据授权。

## 跨会话整合复核

核对另一会话「安装 AIQuotaHover 插件」（`01a224d8-d1cc-7e82-a34a-09c1aa9ade75`）的最终记录；检查时该会话处于 idle。其依赖注入、UI 状态测试、额度解析与登录校验修复，以及 CI／发布 ≥95% 门禁均保留。共同修改的 Models、SettingsView、QuotaPanelView、WebLoginController 与相关测试已整合；当前 `Sources/`、`Tests/` 与最终安装快照逐文件一致。

在当前工作区重新运行 `Scripts/test-coverage.sh`（`.build-review`，SDK 26.5）：**114 项 Swift 测试、8 项 Python 测试通过，全部 Swift 源码行覆盖率 9431/9846 = 95.7851%**。脚本前后两次源码哈希校验均通过，确认测试期间 Sources、Tests、Scripts、包配置与发布脚本未变化。已安装应用的固定签名严格校验通过；`git diff --check` 通过。日志及哈希清单归档为 `cross-session-check.log`、`cross-session-source-manifest.json`，并更新根目录 `coverage-report` 的验证日志与源码清单。

本结论针对复核时的集成状态；未提交或推送，真实菜单栏操作验收仍待用户反馈。

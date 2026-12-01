首轮第 1 项已修复，Copilot 重加会保留已存 Token。第 2–5 项在常规路径生效，但仍有以下 P1/P2。

**本次功能仍暴露的问题**

- **P1 · 旧网页登录仍能覆盖凭据。** 例如 ChatGPT 换号验证期间移除服务，旧窗口会先保存新 Token，再执行已受保护的卡片回调。重加后可能读取错误账号。应在写凭据前校验本次添加是否仍有效。[WebLoginController.swift:407](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/WebLoginController.swift:407) · [Models.swift:709](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:709)
- **P2 · 旧刷新会删掉新占位卡。** A 刷新期间移除 A、添加 B，旧刷新按启动时的列表整体替换 `items`，看板会再次显示空状态，直到 B 查询结束。提交时应保留期间新增的卡片。[Models.swift:1023](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:1023) · [Models.swift:1070](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:1070)
- **P2 · DeepSeek 网页凭据过期仍显示“待查询”。** 余额占位卡丢弃 `windowLabel`，设置页靠该字段识别过期，导致目录缺少重新登录入口。应独立保存查询状态。[Models.swift:1100](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:1100) · [SettingsView.swift:603](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/SettingsView.swift:603)
- **P2 · Copilot 过期卡片的“一键连接”无响应。** 装有 `gh` 且已存 Token 过期时，看板仍分派连接动作，处理函数却直接返回。应打开 Token 编辑器。[Models.swift:966](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:966) · [Models.swift:641](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:641)
- **P2 · 忙碌时移除后无法立即重加。** Qoder 等待授权时点击移除，目录仍优先显示进度和“移除”，直到旧任务结束。应优先为已移除服务显示“添加”，并隔离旧任务回调。[SettingsView.swift:221](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/SettingsView.swift:221) · [Models.swift:802](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:802)

**既有 P2 · Gemini 同步竞态。** 同步中移除再添加，新同步因旧任务仍在运行而跳过，旧结果随后写入新卡。应在移除时取消任务，并在提交前校验添加版本。[Models.swift:753](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:753) · [Models.swift:770](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:770)

仅静态核对冻结候选、回归用例及原生渲染测试。未构建、启动应用或读取凭据，未验证最新测试结果。
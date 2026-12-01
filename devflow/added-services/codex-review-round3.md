静态复核六项，**四项已关闭，两项仍有阻塞**。

1. **P1 未关闭。** Cursor 换号验证期间移除服务，若在途响应携带轮换 Cookie，`fetchCursor` 会先持久化凭据，返回后才检查 `sessionID`。旧请求仍可覆盖已存账号。[PublicBalanceProviders.swift:671](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/PublicBalanceProviders.swift:671) · [WebLoginController.swift:435](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/WebLoginController.swift:435)
2. **已关闭。** 旧刷新提交时会保留期间新增且仍启用的占位卡。
3. **已关闭。** DeepSeek 余额占位卡保留“过期”标签，目录据此显示“立即登录”。
4. **已关闭。** 已存 Copilot Token 时，卡片的“一键连接”会打开对应编辑器。
5. **P2 部分关闭。** Qoder 可立即重加。Claude 后台刷新期间移除再添加时，移除逻辑未清空 `claudeRefreshState`，旧进度回调也未校验添加版本，重加触发的 `connectClaude()` 会直接返回。[Models.swift:847](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:847) · [Models.swift:1024](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:1024) · [Models.swift:724](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:724)
6. **已关闭。** Gemini 移除后可立即重新同步，旧任务的结果和清理逻辑均校验添加版本。

仅静态核对冻结源码、补丁及回归用例。未构建或运行测试，未操作 UI 或访问凭据。
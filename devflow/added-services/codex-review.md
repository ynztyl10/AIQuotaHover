冻结候选中的两项发现均可关闭。

1. **Cursor（P1）已关闭。** 常规验证和剪贴板验证都在写入轮换 Cookie 前核对会话 ID 和完成状态。移除服务会使旧会话失效。延迟响应回归断言取消时保留原 Cookie，有效会话保存新 Cookie。[写入检查](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/WebLoginController.swift:379) · [回归断言](/tmp/AIQuotaHover-added-services-check/Tests/AIQuotaHoverTests/AddedServicesTests.swift:326)
2. **Claude（P2）已关闭。** 移除时取消后台任务并清空刷新状态，版本检查会丢弃旧进度。重连会等待旧任务结束，再次读取登录状态。回归断言状态共读取两次，且解析出的剩余额度为 19%。[重连逻辑](/tmp/AIQuotaHover-added-services-check/Sources/AIQuotaHover/Models.swift:741) · [回归断言](/tmp/AIQuotaHover-added-services-check/Tests/AIQuotaHoverTests/AddedServicesTests.swift:359)

本次仅做只读源码核查。Cursor 的延迟响应测试覆盖常规入口，剪贴板入口经源码确认。据你提供的信息，上轮全量 114 项通过，最终加强断言的运行结果待确认。